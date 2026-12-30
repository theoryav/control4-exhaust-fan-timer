--[[
	Exhaust Fan Timer
	THEORY - Steven Stogrin

	Watches a set of trigger lights. When any trigger light is on, the selected
	exhaust device(s) turn on. When all trigger lights are off, a run-on timer
	starts; when it expires the exhaust device(s) turn off.
]]

DRIVER_VERSION = "2026.12.30.1"
UPDATE_REPO = "theoryav/control4-exhaust-fan-timer"
DRIVER_FILE = "Exhaust Fan Timer.c4z"   -- published file name (has spaces)
require("hub_reporter")
require("theory_updater")

-- ===========================================================================
-- State
-- ===========================================================================
local TRIGGER = {}          -- array of proxy device ids
local EXHAUST = {}          -- array of proxy device ids
local VARS = {}             -- [devId] = { level = varId|nil, state = varId|nil }
local CACHE = {}            -- [devId] = { [varId] = strValue }
local WATCHED = {}          -- [devId] = { varId, ... } currently registered

local MODE = "IDLE"         -- IDLE | DELAY | RUNNING | RUN_ON | MANUAL
local COUNTDOWN_END = nil   -- os.time() when countdown expires
local LIGHTS_ON_SINCE = nil
local IGNORE_FAN_UNTIL = 0  -- ignore fan state briefly after we command it
local READY = false

local TIMERS = {}
local ACTIVITY = {}
local LAST_LIGHTS_TEXT, LAST_REMAIN_TEXT = nil, nil

local P = {
	enabled = true,
	minLevel = 1,
	onDelay = 60,
	runOnMin = 15,
	manualAutoOff = false,
	manualMin = 30,
	debug = false,
}

local MODE_TEXT = {
	IDLE = "Idle",
	DELAY = "Waiting (fan start delay)",
	RUNNING = "Exhaust on (lights on)",
	RUN_ON = "Run-on timer",
	MANUAL = "Manual auto-off timer",
}

-- ===========================================================================
-- Helpers
-- ===========================================================================
local function dbg(s)
	if P.debug then print("[ExhaustFanTimer] " .. tostring(s)) end
	if HubReporter and HubReporter.capture then pcall(HubReporter.Log, "debug", tostring(s)) end
end

local function now() return os.time() end

local function activity(s)
	dbg(s)
	table.insert(ACTIVITY, 1, os.date("%H:%M:%S") .. " " .. s)
	while #ACTIVITY > 12 do table.remove(ACTIVITY) end
	C4:UpdateProperty("Recent Activity", table.concat(ACTIVITY, " | "))
	if HubReporter and HubReporter.capture then
		pcall(HubReporter.Log, "info", s)
		pcall(HubReporter.PushState)
	end
end

local function killTimer(name)
	local t = TIMERS[name]
	if t then
		pcall(function() t:Cancel() end)
		TIMERS[name] = nil
	end
end

local function setTimer(name, ms, fn, repeating)
	killTimer(name)
	TIMERS[name] = C4:SetTimer(ms, function(timer)
		if not repeating then TIMERS[name] = nil end
		local ok, err = pcall(fn, timer)
		if not ok then print("[ExhaustFanTimer] timer " .. name .. " error: " .. tostring(err)) end
	end, repeating and true or false)
end

local function parseIds(value)
	local ids, seen = {}, {}
	for id in string.gmatch(tostring(value or ""), "%d+") do
		local n = tonumber(id)
		if n and not seen[n] then
			seen[n] = true
			table.insert(ids, n)
		end
	end
	return ids
end

local function deviceExists(id)
	local ok, r = pcall(C4.GetProxyDevicesById, C4, id)
	if not ok then return true end -- API missing in this OS: assume present
	return r ~= nil
end

local function deviceName(id)
	local ok, n = pcall(C4.GetDeviceDisplayName, C4, id)
	if ok and n and n ~= "" then return n end
	return "Device " .. tostring(id)
end

local function fmtTime(sec)
	sec = math.max(0, math.floor(sec))
	local h = math.floor(sec / 3600)
	local m = math.floor((sec % 3600) / 60)
	local s = sec % 60
	if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
	return string.format("%d:%02d", m, s)
end

local function persist()
	PersistData = PersistData or {}
	PersistData.ExhaustRunOn = {
		mode = MODE,
		countdownEnd = COUNTDOWN_END,
	}
end

-- ===========================================================================
-- Device variable discovery / caching
-- ===========================================================================
local function discoverVars(id)
	local v = {}
	local ok, t = pcall(C4.GetDeviceVariables, C4, id)
	if ok and type(t) == "table" then
		for k, info in pairs(t) do
			local name, varId
			if type(info) == "table" then
				name = info.name or info.Name or info.NAME
				varId = tonumber(info.id or info.ID or info.variableid) or tonumber(k)
			end
			if name and varId then
				name = string.upper(tostring(name))
				if name == "LIGHT_LEVEL" or name == "LEVEL" then v.level = varId
				elseif name == "LIGHT_STATE" or name == "STATE" then v.state = varId end
			end
		end
	end
	-- Fallback to the standard light proxy variable ids
	if not v.level and C4:GetDeviceVariable(id, 1001) ~= nil then v.level = 1001 end
	if not v.state and C4:GetDeviceVariable(id, 1000) ~= nil then v.state = 1000 end
	VARS[id] = v
	return v
end

local function refreshCache(id)
	local v = VARS[id] or discoverVars(id)
	CACHE[id] = CACHE[id] or {}
	for _, varId in pairs(v) do
		local val = C4:GetDeviceVariable(id, varId)
		if val ~= nil then CACHE[id][varId] = tostring(val) end
	end
end

-- Returns true/false, or nil if unknown
local function isOn(id, threshold)
	local v, c = VARS[id], CACHE[id]
	if not v or not c then return nil end
	if v.level and c[v.level] ~= nil then
		local lvl = tonumber(c[v.level]) or 0
		return lvl >= threshold
	end
	if v.state and c[v.state] ~= nil then
		local s = string.lower(c[v.state])
		return (s == "1" or s == "true" or s == "on")
	end
	return nil
end

local function anyTriggerOn()
	local on = {}
	for _, id in ipairs(TRIGGER) do
		if isOn(id, P.minLevel) then table.insert(on, deviceName(id)) end
	end
	return #on > 0, on
end

local function anyExhaustOn()
	for _, id in ipairs(EXHAUST) do
		if isOn(id, 1) then return true end
	end
	return false
end

local function unwatchAll()
	for id, vars in pairs(WATCHED) do
		for _, varId in ipairs(vars) do
			pcall(C4.UnregisterVariableListener, C4, id, varId)
		end
	end
	WATCHED = {}
end

local function watchDevice(id)
	if WATCHED[id] then return end
	local v = discoverVars(id)
	WATCHED[id] = {}
	refreshCache(id)
	for _, varId in pairs(v) do
		local ok = pcall(C4.RegisterVariableListener, C4, id, varId)
		if ok then table.insert(WATCHED[id], varId) end
	end
end

local function updateDiagnostics()
	local lines = {}
	local function add(label, list, threshold)
		for _, id in ipairs(list) do
			local v, c = VARS[id] or {}, CACHE[id] or {}
			local st = isOn(id, threshold)
			table.insert(lines, string.format("%s %s [%d] lvlVar=%s(%s) stateVar=%s(%s) => %s",
				label, deviceName(id), id,
				tostring(v.level), tostring(v.level and c[v.level]),
				tostring(v.state), tostring(v.state and c[v.state]),
				st == nil and "UNKNOWN" or (st and "ON" or "OFF")))
		end
	end
	add("Trigger:", TRIGGER, P.minLevel)
	add("Exhaust:", EXHAUST, 1)
	if #lines == 0 then lines = { "No devices selected" } end
	local text = table.concat(lines, " | ")
	C4:UpdateProperty("Device Diagnostics", text)
	return text
end

local function rebuildWatches()
	unwatchAll()
	VARS, CACHE = {}, {}
	local function clean(list)
		local out = {}
		for _, id in ipairs(list) do
			if deviceExists(id) then table.insert(out, id) end
		end
		return out
	end
	TRIGGER = clean(TRIGGER)
	EXHAUST = clean(EXHAUST)
	for _, id in ipairs(TRIGGER) do watchDevice(id) end
	for _, id in ipairs(EXHAUST) do watchDevice(id) end
	updateDiagnostics()
end

-- ===========================================================================
-- Status reporting
-- ===========================================================================
local function setMode(m)
	if MODE ~= m then dbg("Mode " .. MODE .. " -> " .. m) end
	MODE = m
	C4:UpdateProperty("State", MODE_TEXT[m] or m)
	C4:SetVariable("STATE", MODE_TEXT[m] or m)
	if m ~= "RUN_ON" and m ~= "MANUAL" then
		COUNTDOWN_END = nil
		killTimer("tick")
		C4:UpdateProperty("Time Remaining", "")
		C4:SetVariable("TIME_REMAINING", "0")
		LAST_REMAIN_TEXT = nil
	end
	persist()
end

local function updateLiveStatus()
	local anyOn, names = anyTriggerOn()
	local txt = anyOn and table.concat(names, ", ") or "None"
	if txt ~= LAST_LIGHTS_TEXT then
		LAST_LIGHTS_TEXT = txt
		C4:UpdateProperty("Lights Currently On", txt)
	end
	C4:SetVariable("LIGHTS_ON", anyOn and "1" or "0")
	C4:SetVariable("EXHAUST_ON", anyExhaustOn() and "1" or "0")
end

-- ===========================================================================
-- Exhaust control
-- ===========================================================================
local function exhaustOn(reason)
	IGNORE_FAN_UNTIL = now() + 5
	for _, id in ipairs(EXHAUST) do
		C4:SendToDevice(id, "ON", {})
	end
	activity("Exhaust ON (" .. reason .. ")")
	C4:FireEvent("Exhaust Turned On")
end

local function exhaustOff(reason)
	IGNORE_FAN_UNTIL = now() + 5
	for _, id in ipairs(EXHAUST) do
		C4:SendToDevice(id, "OFF", {})
	end
	activity("Exhaust OFF (" .. reason .. ")")
	C4:FireEvent("Exhaust Turned Off")
end

local function tick()
	if not COUNTDOWN_END then killTimer("tick") return end
	local remain = COUNTDOWN_END - now()
	if remain <= 0 then
		local which = MODE
		killTimer("tick")
		setMode("IDLE")
		exhaustOff(which == "MANUAL" and "manual auto-off expired" or "run-on expired")
		return
	end
	local txt = fmtTime(remain)
	if txt ~= LAST_REMAIN_TEXT then
		LAST_REMAIN_TEXT = txt
		C4:UpdateProperty("Time Remaining", txt)
		C4:SetVariable("TIME_REMAINING", tostring(remain))
	end
end

local function startCountdown(seconds, mode)
	setMode(mode)
	COUNTDOWN_END = now() + seconds
	persist()
	setTimer("tick", 1000, tick, true)
	tick()
	if mode == "RUN_ON" then
		activity("Run-on timer started: " .. fmtTime(seconds))
		C4:FireEvent("Run-On Timer Started")
	else
		activity("Manual auto-off timer started: " .. fmtTime(seconds))
	end
end

local function cancelCountdown(reason)
	if MODE == "RUN_ON" or MODE == "MANUAL" then
		local wasRunOn = (MODE == "RUN_ON")
		activity("Timer cancelled (" .. reason .. ")")
		setMode("IDLE")
		if wasRunOn then C4:FireEvent("Run-On Timer Cancelled") end
	end
end

-- ===========================================================================
-- Core logic
-- ===========================================================================
function Evaluate()
	if not READY then return end
	updateLiveStatus()
	updateDiagnostics()

	local lightsOn = anyTriggerOn()
	local fanOn = anyExhaustOn()
	local fanSettled = now() >= IGNORE_FAN_UNTIL

	if not P.enabled then
		killTimer("delay")
		if MODE ~= "IDLE" then
			cancelCountdown("automation disabled")
			setMode("IDLE")
		end
		LIGHTS_ON_SINCE = lightsOn and (LIGHTS_ON_SINCE or now()) or nil
		return
	end

	if lightsOn then
		if not LIGHTS_ON_SINCE then LIGHTS_ON_SINCE = now() end

		if MODE == "RUN_ON" or MODE == "MANUAL" then
			cancelCountdown("trigger light on")
		end

		if MODE == "IDLE" then
			if P.onDelay > 0 then
				setMode("DELAY")
				activity("Trigger light on - waiting " .. P.onDelay .. "s")
				setTimer("delay", P.onDelay * 1000, function()
					if MODE ~= "DELAY" then return end
					if anyTriggerOn() then
						setMode("RUNNING")
						exhaustOn("light on, delay elapsed")
					else
						setMode("IDLE")
					end
				end)
			else
				setMode("RUNNING")
				exhaustOn("trigger light on")
			end
		end
		return
	end

	-- No trigger lights on
	LIGHTS_ON_SINCE = nil

	if MODE == "DELAY" then
		killTimer("delay")
		activity("Lights off before fan start delay elapsed - fan not started")
		setMode("IDLE")
		return
	end

	if MODE == "RUNNING" then
		if fanSettled and not fanOn then
			activity("All lights off; exhaust already off")
			setMode("IDLE")
		elseif P.runOnMin <= 0 then
			setMode("IDLE")
			exhaustOff("all lights off, no run-on")
		else
			startCountdown(P.runOnMin * 60, "RUN_ON")
		end
		return
	end

	if (MODE == "RUN_ON" or MODE == "MANUAL") then
		if fanSettled and not fanOn then
			cancelCountdown("exhaust turned off manually")
		end
		return
	end

	-- IDLE, lights off: someone turned the fan on by hand?
	if MODE == "IDLE" and fanSettled and fanOn and P.manualAutoOff then
		startCountdown(P.manualMin * 60, "MANUAL")
	end
end

local function scheduleEvaluate(ms)
	setTimer("eval", ms or 200, Evaluate)
end

-- ===========================================================================
-- Director callbacks
-- ===========================================================================
function OnWatchedVariableChanged(idDevice, idVariable, strValue)
	idDevice, idVariable = tonumber(idDevice), tonumber(idVariable)
	CACHE[idDevice] = CACHE[idDevice] or {}
	CACHE[idDevice][idVariable] = tostring(strValue)
	dbg("Var " .. tostring(idDevice) .. "/" .. tostring(idVariable) .. " = " .. tostring(strValue))
	scheduleEvaluate(200)
end

local PROPS = {
	["Automation Enabled"] = function(v)
		P.enabled = (v == "Yes")
		C4:SetVariable("AUTOMATION_ENABLED", P.enabled and "1" or "0")
		scheduleEvaluate()
	end,
	["Trigger Lights"] = function(v)
		TRIGGER = parseIds(v)
		if READY then rebuildWatches() scheduleEvaluate() end
	end,
	["Exhaust Devices"] = function(v)
		EXHAUST = parseIds(v)
		if READY then rebuildWatches() scheduleEvaluate() end
	end,
	["Minimum Level Counted As On (%)"] = function(v) P.minLevel = tonumber(v) or 1 scheduleEvaluate() end,
	["Fan Start Delay (seconds)"] = function(v) P.onDelay = tonumber(v) or 60 end,
	["Run-On Time (minutes)"] = function(v) P.runOnMin = tonumber(v) or 15 end,
	["Manual Fan On Auto-Off"] = function(v) P.manualAutoOff = (v == "Yes") scheduleEvaluate() end,
	["Manual Fan On Auto-Off Time (minutes)"] = function(v) P.manualMin = tonumber(v) or 30 end,
	["Debug Mode"] = function(v)
		P.debug = (v == "On")
		if P.debug then
			-- Debug output slows the controller: switch it off after 10 minutes
			setTimer("debugOff", 10 * 60 * 1000, function()
				P.debug = false
				C4:UpdateProperty("Debug Mode", "Off")
				print("[ExhaustFanTimer] Debug Mode turned off automatically after 10 minutes")
			end)
		else
			killTimer("debugOff")
		end
	end,
}

function OnPropertyChanged(strProperty)
	local fn = PROPS[strProperty]
	if fn then
		local ok, err = pcall(fn, Properties[strProperty])
		if not ok then print("[ExhaustFanTimer] property error: " .. tostring(err)) end
	end
end

function OnDriverInit()
	C4:AddVariable("STATE", "Idle", "STRING", true, false)
	C4:AddVariable("TIME_REMAINING", "0", "INT", true, false)
	C4:AddVariable("LIGHTS_ON", "0", "BOOL", true, false)
	C4:AddVariable("EXHAUST_ON", "0", "BOOL", true, false)
	C4:AddVariable("AUTOMATION_ENABLED", "1", "BOOL", true, false)
end

function OnDriverLateInit()
	for name, _ in pairs(PROPS) do OnPropertyChanged(name) end
	READY = true
	rebuildWatches()

	-- Resume a countdown that was running before a restart
	local saved = PersistData and PersistData.ExhaustRunOn
	if saved and saved.countdownEnd and (saved.mode == "RUN_ON" or saved.mode == "MANUAL") then
		MODE = saved.mode
		COUNTDOWN_END = tonumber(saved.countdownEnd)
		C4:UpdateProperty("State", MODE_TEXT[MODE])
		activity("Resuming " .. MODE_TEXT[MODE] .. " after restart")
		setTimer("tick", 1000, tick, true)
	elseif saved and saved.mode == "RUNNING" then
		MODE = "RUNNING" -- lights were on; Evaluate decides what happens next
	else
		setMode("IDLE")
	end

	scheduleEvaluate(1500)
	-- Driver Hub reports and GitHub updates; never let an add-on stop the driver starting
	local ok, err = pcall(HubSetup)
	if not ok then print("[ExhaustFanTimer] add-on setup error: " .. tostring(err)) end
	-- Safety poll in case a variable change is ever missed
	setTimer("poll", 30000, function()
		for _, id in ipairs(TRIGGER) do refreshCache(id) end
		for _, id in ipairs(EXHAUST) do refreshCache(id) end
		Evaluate()
	end, true)
end

function OnDriverDestroyed()
	unwatchAll()
	for name, _ in pairs(TIMERS) do killTimer(name) end
end

-- ===========================================================================
-- Programming commands & actions
-- ===========================================================================
local function setProp(name, value)
	C4:UpdateProperty(name, value)
	if Properties then Properties[name] = value end
	OnPropertyChanged(name)
end

local CMDS = {
	["Enable Automation"] = function() setProp("Automation Enabled", "Yes") activity("Automation enabled") end,
	["Disable Automation"] = function() setProp("Automation Enabled", "No") activity("Automation disabled") end,
	["Turn Exhaust On"] = function()
		killTimer("delay")
		if anyTriggerOn() then
			setMode("RUNNING")
		else
			cancelCountdown("command")
			setMode("RUNNING") -- next Evaluate (lights off) starts the run-on timer
		end
		exhaustOn("command")
		scheduleEvaluate(6000)
	end,
	["Start Run-On Timer"] = function()
		killTimer("delay")
		if not anyExhaustOn() then exhaustOn("run-on command") end
		startCountdown(math.max(P.runOnMin, 1) * 60, "RUN_ON")
	end,
	["Turn Exhaust Off Now"] = function()
		killTimer("delay")
		cancelCountdown("off command")
		setMode("IDLE")
		exhaustOff("command")
	end,
	["Cancel Run-On Timer"] = function() cancelCountdown("command") end,
	["Set Run-On Time"] = function(p)
		local m = tonumber(p and (p.Minutes or p.MINUTES))
		if m then setProp("Run-On Time (minutes)", tostring(math.floor(m))) activity("Run-on time set to " .. m .. " min") end
	end,
	["REFRESH"] = function() rebuildWatches() scheduleEvaluate() end,
	["TEST_ON"] = function() exhaustOn("test action") end,
	["TEST_OFF"] = function() exhaustOff("test action") end,
}

function ExecuteCommand(strCommand, tParams)
	tParams = tParams or {}
	if strCommand == "LUA_ACTION" then strCommand = tParams.ACTION end
	dbg("ExecuteCommand " .. tostring(strCommand))
	local fn = CMDS[strCommand]
	if fn then
		local ok, err = pcall(fn, tParams)
		if not ok then print("[ExhaustFanTimer] command error: " .. tostring(err)) end
	end
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
	dbg("ReceivedFromProxy " .. tostring(idBinding) .. " " .. tostring(strCommand))
end

-- ===========================================================================
-- Driver Hub (read-only reports) and GitHub updates
-- ===========================================================================
local REPORT_SETTINGS = {
	"Automation Enabled", "Trigger Lights", "Minimum Level Counted As On (%)", "Fan Start Delay (seconds)",
	"Exhaust Devices", "Run-On Time (minutes)", "Manual Fan On Auto-Off", "Manual Fan On Auto-Off Time (minutes)",
	"Debug Mode",
}

local function prop(name)
	local v = Properties and Properties[name]
	if v == nil then return "" end
	return tostring(v)
end

local function split(text)
	local out = {}
	for part in string.gmatch(text, "[^|]+") do
		part = part:gsub("^%s+", ""):gsub("%s+$", "")
		if part ~= "" then out[#out + 1] = "  " .. part end
	end
	if #out == 0 then out[1] = "  (none)" end
	return table.concat(out, "\n")
end

function DiagnosticsReport()
	local diag = updateDiagnostics()
	local remain = COUNTDOWN_END and fmtTime(COUNTDOWN_END - now()) or ""
	local lines = {
		"Exhaust Fan Timer " .. DRIVER_VERSION .. " (device " .. tostring(C4:GetDeviceID()) .. ")",
		"State: " .. (MODE_TEXT[MODE] or MODE) .. (remain ~= "" and (" (" .. remain .. " left)") or ""),
		"Lights Currently On: " .. tostring(LAST_LIGHTS_TEXT or "None"),
		"Exhaust on: " .. (anyExhaustOn() and "Yes" or "No"),
		"",
		"Settings:",
	}
	for _, n in ipairs(REPORT_SETTINGS) do lines[#lines + 1] = "  " .. n .. ": " .. prop(n) end
	lines[#lines + 1] = ""
	lines[#lines + 1] = "Device Diagnostics:"
	lines[#lines + 1] = split(diag)
	lines[#lines + 1] = ""
	lines[#lines + 1] = "Recent Activity (newest first):"
	lines[#lines + 1] = split(table.concat(ACTIVITY, " | "))
	return table.concat(lines, "\n")
end

-- The updater replaces the file this device was added from; ask the controller for its
-- name (it has spaces) and fall back to the published name.
function StoreFileName()
	local name
	pcall(function() name = C4:GetDriverFileName() end)
	if type(name) ~= "string" or name == "" then name = DRIVER_FILE end
	return name
end

function HubSetup()
	HubReporter.Setup({
		name = "Exhaust Fan Timer",
		version = DRIVER_VERSION,
		actions = {
			{ id = "diagnostics_report", label = "Diagnostics Report", readonly = true,
				description = "State, settings, Device Diagnostics (each selected light/fan, watched variables, ON/OFF) and Recent Activity",
				run = function() return DiagnosticsReport() end },
		},
		state = function()
			return {
				state = MODE_TEXT[MODE] or MODE,
				time_remaining = COUNTDOWN_END and math.max(0, COUNTDOWN_END - now()) or 0,
				lights_on = LAST_LIGHTS_TEXT or "None",
				exhaust_on = anyExhaustOn(),
				automation_enabled = P.enabled,
			}
		end,
	})
	TheoryUpdater.Setup({
		repo = UPDATE_REPO, version = DRIVER_VERSION, file = StoreFileName(),
		log = function(m) dbg("Updater: " .. tostring(m)) end,
	})
end
