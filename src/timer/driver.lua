-- Copyright (c) 2026-2027 Steven Stogrin and THEORY. MIT licence, see LICENSE in the source repository.
--[[
	Exhaust Fan Timer
	THEORY - Steven Stogrin

	Runs exhaust fans from the lights in a room.
	  Shower lights:    the fan starts when one goes on (optional start delay).
	  Clean air lights: the fan starts once one has been on for a set time.
	When the lights go off the fan runs on for a set time, then turns off.
	Run-on times can differ between a warm and a cold season. The season comes from
	an outdoor temperature sensor (any device with a temperature variable), from the
	calendar, or is fixed. A humidity sensor can keep a shower run going until the
	room is back down to a target humidity, always with a maximum time as a backstop.
]]

DRIVER_VERSION = "2027.01.01.2"
UPDATE_REPO = "theoryav/control4-exhaust-fan-timer"
DRIVER_FILE = "exhaust_fan_timer.c4z"   -- published file name
require("hub_reporter")
require("theory_updater")

-- ===========================================================================
-- State
-- ===========================================================================
local SHOWER, CLEAN, EXHAUST = {}, {}, {}   -- arrays of proxy device ids
local VARS = {}             -- [devId] = { level = varId|nil, state = varId|nil }
local CACHE = {}            -- [devId] = { [varId] = strValue }
local WATCHED = {}          -- [devId] = { varId, ... } currently registered

-- per light group: on, since (light on time), demand (fan wanted), endAt (run-on end), maxAt (humidity backstop)
local G = {
	shower = { on = false, demand = false },
	clean = { on = false, demand = false },
	cmd = { on = false, demand = false },   -- Turn Exhaust On / Start Run-On Timer
}
local OURS = false          -- the driver turned the fan on (so it may turn it off)
local SUPPRESSED = false    -- fan turned off by hand: wait for a light to come on again
local MANUAL_END = nil      -- manual auto-off end time
local IGNORE_FAN_UNTIL = 0  -- ignore fan state briefly after we command it
local MODE = "IDLE"
local READY = false
local APPLYING = false      -- a preset is writing properties

local TIMERS = {}
local ACTIVITY = {}
local LAST = {}             -- last text written per property/variable

-- sensors: humidity and outdoor temperature
local SENSOR = {
	humidity = { label = "Humidity", prefix = "Humidity" },
	outdoor = { label = "Outdoor Temperature", prefix = "Outdoor Temperature" },
}
local SEASON = nil          -- "Warm" | "Cold"
local SEASON_WHY = ""

local P = {
	enabled = true, minLevel = 1, showerDelay = 0,
	manualAutoOff = false, manualMin = 30, debug = false,
	seasonMode = "Auto", scale = "Celsius", coldBelow = 10, warmAbove = 15,
	coldStart = 11, coldEnd = 3, sensorTimeoutH = 12,
	Warm = { showerRunOn = 20, humTarget = 0, humMax = 60, cleanDelay = 5, cleanRunOn = 10 },
	Cold = { showerRunOn = 20, humTarget = 0, humMax = 60, cleanDelay = 5, cleanRunOn = 10 },
}

local MODE_TEXT = {
	IDLE = "Idle",
	DELAY = "Waiting (start delay)",
	RUNNING = "Exhaust on (lights on)",
	RUN_ON = "Run-on timer",
	HUMIDITY = "Run-on until humidity drops",
	MANUAL = "Manual auto-off timer",
	SUPPRESSED = "Fan turned off by hand",
}

local MONTHS = { "January", "February", "March", "April", "May", "June", "July",
	"August", "September", "October", "November", "December" }

-- Presets: values written to the properties when a preset is picked
local PRESET_PROPS = {
	"Shower Start Delay (seconds)", "Season Mode",
	"Warm: Shower Run-On (minutes)", "Warm: Shower Humidity Target (%)", "Warm: Shower Maximum Run-On (minutes)",
	"Warm: Clean Air Start Delay (minutes)", "Warm: Clean Air Run-On (minutes)",
	"Cold: Shower Run-On (minutes)", "Cold: Shower Humidity Target (%)", "Cold: Shower Maximum Run-On (minutes)",
	"Cold: Clean Air Start Delay (minutes)", "Cold: Clean Air Run-On (minutes)",
}
local PRESETS = {
	["Standard - clear humidity all year"] = {
		"0", "Auto (outdoor temperature)", "20", "0", "60", "5", "10", "20", "0", "60", "5", "10" },
	["Dry winter - keep humidity when cold"] = {
		"0", "Auto (outdoor temperature)", "20", "0", "60", "5", "10", "1", "60", "15", "10", "3" },
	["Simple timer"] = {
		"60", "Always warm", "15", "0", "60", "5", "15", "15", "0", "60", "5", "15" },
}

-- ===========================================================================
-- Helpers
-- ===========================================================================
local function dbg(s)
	if P.debug then print("[ExhaustFanTimer] " .. tostring(s)) end
	if HubReporter and HubReporter.capture then pcall(HubReporter.Log, "debug", tostring(s)) end
end

local function now() return os.time() end

local function setProp(name, value)
	value = tostring(value == nil and "" or value)
	if LAST["p:" .. name] ~= value then
		LAST["p:" .. name] = value
		C4:UpdateProperty(name, value)
	end
end

local function setVar(name, value)
	value = tostring(value == nil and "" or value)
	if LAST["v:" .. name] ~= value then
		LAST["v:" .. name] = value
		C4:SetVariable(name, value)
	end
end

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

-- a number from a variable value such as "47", "47%", "21.5 C" or "-3.0"; nil if none
local function toNumber(v)
	if v == nil then return nil end
	local s = string.match(tostring(v), "^%s*(-?%d+%.?%d*)")
	return s and tonumber(s) or nil
end

local function cfg() return P[SEASON or "Warm"] end

local function persist()
	PersistData = PersistData or {}
	local function g(x) return { demand = x.demand, endAt = x.endAt, maxAt = x.maxAt } end
	PersistData.ExhaustFanTimer = {
		shower = g(G.shower), clean = g(G.clean), cmd = g(G.cmd),
		ours = OURS, suppressed = SUPPRESSED, manualEnd = MANUAL_END, season = SEASON,
	}
end

-- ===========================================================================
-- Light variables: discovery / caching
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

local function lightsOn(list)
	local on = {}
	for _, id in ipairs(list) do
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

-- true when at least one exhaust device reports a state the driver can read
local function exhaustKnown()
	for _, id in ipairs(EXHAUST) do
		if isOn(id, 1) ~= nil then return true end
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

-- ===========================================================================
-- Sensors (any device with a humidity or temperature variable)
-- ===========================================================================
local AUTO = "(automatic)"
local PREFER = {
	humidity = { "HUMIDITY", "RELATIVE_HUMIDITY", "INDOOR_HUMIDITY", "HUMIDITY_LEVEL" },
	outdoor = { "OUTDOOR_TEMP_C", "OUTDOOR_TEMPERATURE_C", "OUTDOOR_TEMP", "OUTDOOR_TEMPERATURE", "TEMPERATURE_C", "TEMPERATURE", "TEMP" },
	outdoor_f = { "OUTDOOR_TEMP_F", "OUTDOOR_TEMPERATURE_F", "OUTDOOR_TEMP", "OUTDOOR_TEMPERATURE", "TEMPERATURE_F", "TEMPERATURE", "TEMP" },
}
local CONTAINS = { humidity = "HUMID", outdoor = "OUTDOOR" }

local function sensorDevice(key)
	local s = SENSOR[key]
	local manual = toNumber(Properties and Properties[s.prefix .. " Device ID"])
	if manual and manual > 0 then return manual end
	return parseIds(Properties and Properties[s.prefix .. " Sensor"])[1]
end

local function sensorStatus(key)
	local s = SENSOR[key]
	if not s.dev then return nil, "no sensor selected" end
	if not s.varId then return nil, "no matching variable on " .. deviceName(s.dev) end
	if s.value == nil then return nil, "no reading from " .. deviceName(s.dev) end
	if P.sensorTimeoutH > 0 and s.changedAt and now() - s.changedAt > P.sensorTimeoutH * 3600 then
		return nil, "stale (no change for " .. P.sensorTimeoutH .. " h)"
	end
	return s.value, nil
end

local function sensorText(key)
	local v, why = sensorStatus(key)
	if v == nil then return "Unavailable: " .. why end
	if key == "humidity" then return string.format("%g%%", v) end
	return string.format("%g %s", v, P.scale == "Fahrenheit" and "F" or "C")
end

local function setSensorValue(key, raw)
	local s = SENSOR[key]
	local v = toNumber(raw)
	if key == "humidity" and v and (v < 0 or v > 100) then v = nil end
	if v ~= s.value then
		s.value = v
		s.changedAt = now()
		dbg(s.label .. " = " .. tostring(raw))
	elseif not s.changedAt then
		s.changedAt = now()
	end
end

local function bindSensor(key)
	local s = SENSOR[key]
	if s.dev and s.varId and s.registered then
		pcall(C4.UnregisterVariableListener, C4, s.dev, s.varId)
	end
	s.dev, s.varId, s.varName, s.value, s.changedAt, s.registered = sensorDevice(key), nil, nil, nil, nil, false
	local names, byName = {}, {}
	if s.dev then
		local ok, t = pcall(C4.GetDeviceVariables, C4, s.dev)
		if ok and type(t) == "table" then
			for k, info in pairs(t) do
				if type(info) == "table" then
					local name = info.name or info.Name or info.NAME
					local varId = tonumber(info.id or info.ID or info.variableid) or tonumber(k)
					if name and varId then
						name = tostring(name)
						byName[name] = varId
						names[#names + 1] = name
					end
				end
			end
		end
	end
	table.sort(names)
	local listName = s.prefix .. " Variable"
	local chosen = Properties and Properties[listName]
	local items = { AUTO }
	for _, n in ipairs(names) do items[#items + 1] = n end
	pcall(C4.UpdatePropertyList, C4, listName, table.concat(items, ","), (chosen and byName[chosen]) and chosen or AUTO)
	if not (chosen and byName[chosen]) then
		chosen = nil
		local prefer = PREFER[key]
		if key == "outdoor" and P.scale == "Fahrenheit" then prefer = PREFER.outdoor_f end
		for _, want in ipairs(prefer) do
			for _, n in ipairs(names) do
				if string.upper(n) == want then chosen = n break end
			end
			if chosen then break end
		end
		if not chosen then
			for _, n in ipairs(names) do
				if string.find(string.upper(n), CONTAINS[key], 1, true) then chosen = n break end
			end
		end
	end
	if chosen then
		s.varId, s.varName = byName[chosen], chosen
		setSensorValue(key, C4:GetDeviceVariable(s.dev, s.varId))
		s.registered = pcall(C4.RegisterVariableListener, C4, s.dev, s.varId)
	end
end

local function pollSensor(key)
	local s = SENSOR[key]
	if s.dev and s.varId then setSensorValue(key, C4:GetDeviceVariable(s.dev, s.varId)) end
end

-- ===========================================================================
-- Season
-- ===========================================================================
local function inColdMonths(m)
	if P.coldStart <= P.coldEnd then return m >= P.coldStart and m <= P.coldEnd end
	return m >= P.coldStart or m <= P.coldEnd
end

local function updateSeason()
	local new, why
	local mode = P.seasonMode
	if mode == "Always warm" then new, why = "Warm", "set to always warm"
	elseif mode == "Always cold" then new, why = "Cold", "set to always cold"
	else
		local month = tonumber(os.date("%m"))
		local byMonth = inColdMonths(month) and "Cold" or "Warm"
		if mode == "By month" then
			new, why = byMonth, "by month"
		else
			local t, err = sensorStatus("outdoor")
			if t == nil then
				new, why = byMonth, "by month (outdoor temperature " .. err .. ")"
			elseif t < P.coldBelow then new, why = "Cold", "outdoor " .. sensorText("outdoor")
			elseif t > P.warmAbove then new, why = "Warm", "outdoor " .. sensorText("outdoor")
			else
				-- between the two limits: keep the current season
				new, why = SEASON or byMonth, "outdoor " .. sensorText("outdoor") .. " (between limits, no change)"
			end
		end
	end
	SEASON_WHY = why
	if new ~= SEASON then
		local old = SEASON
		SEASON = new
		if old then
			activity("Season now " .. new .. " (" .. why .. ")")
			C4:FireEvent("Season Changed")
		end
		persist()
	end
	setProp("Season", SEASON .. " (" .. why .. ")")
	setVar("SEASON", SEASON)
end

-- ===========================================================================
-- Status
-- ===========================================================================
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
	add("Shower:", SHOWER, P.minLevel)
	add("Clean air:", CLEAN, P.minLevel)
	add("Exhaust:", EXHAUST, 1)
	for _, key in ipairs({ "humidity", "outdoor" }) do
		local s = SENSOR[key]
		if s.dev then
			table.insert(lines, string.format("%s sensor: %s [%d] var=%s(%s) => %s", s.label, deviceName(s.dev), s.dev,
				tostring(s.varName), tostring(s.varId and C4:GetDeviceVariable(s.dev, s.varId)), sensorText(key)))
		end
	end
	if #lines == 0 then lines = { "No devices selected" } end
	local text = table.concat(lines, " | ")
	setProp("Device Diagnostics", text)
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
	SHOWER, CLEAN, EXHAUST = clean(SHOWER), clean(CLEAN), clean(EXHAUST)
	for _, list in ipairs({ SHOWER, CLEAN, EXHAUST }) do
		for _, id in ipairs(list) do watchDevice(id) end
	end
	bindSensor("humidity")
	bindSensor("outdoor")
	updateDiagnostics()
end

-- the next time the fan is due to stop, or nil
local function nextEnd()
	local t
	for _, g in pairs(G) do
		if g.endAt and (not t or g.endAt > t) then t = g.endAt end
	end
	return t
end

local function updateStatus(humidityHold)
	local sOn, sNames = lightsOn(SHOWER)
	local cOn, cNames = lightsOn(CLEAN)
	local names = {}
	for _, n in ipairs(sNames) do names[#names + 1] = n end
	for _, n in ipairs(cNames) do names[#names + 1] = n end
	local fanOn = anyExhaustOn()

	local mode = "IDLE"
	local remain = nil
	if MANUAL_END then mode, remain = "MANUAL", MANUAL_END - now()
	elseif SUPPRESSED and (sOn or cOn) then mode = "SUPPRESSED"
	elseif G.shower.demand or G.clean.demand then mode = "RUNNING"
	elseif nextEnd() and nextEnd() > now() then mode, remain = "RUN_ON", nextEnd() - now()
	elseif humidityHold then mode, remain = "HUMIDITY", humidityHold - now()
	elseif sOn or cOn then mode = "DELAY"
	end
	if mode == "DELAY" then
		-- time until the fan starts
		local t
		if sOn and G.shower.since then t = G.shower.since + P.showerDelay end
		if cOn and G.clean.since then
			local c = G.clean.since + cfg().cleanDelay * 60
			if not t or c < t then t = c end
		end
		remain = t and (t - now()) or nil
	end
	MODE = mode
	setProp("State", MODE_TEXT[mode])
	setVar("STATE", MODE_TEXT[mode])
	setProp("Time Remaining", remain and fmtTime(remain) or "")
	setVar("TIME_REMAINING", remain and math.max(0, math.floor(remain)) or 0)
	setProp("Lights Currently On", #names > 0 and table.concat(names, ", ") or "None")
	setVar("LIGHTS_ON", (sOn or cOn) and "1" or "0")
	setVar("EXHAUST_ON", fanOn and "1" or "0")
	setProp("Humidity", sensorText("humidity"))
	setProp("Outdoor Temperature", sensorText("outdoor"))
	local h = sensorStatus("humidity")
	setVar("HUMIDITY", h and tostring(h) or "")
end

-- ===========================================================================
-- Exhaust control
-- ===========================================================================
local function exhaustOn(reason)
	IGNORE_FAN_UNTIL = now() + 5
	OURS = true
	for _, id in ipairs(EXHAUST) do
		C4:SendToDevice(id, "ON", {})
	end
	activity("Exhaust ON (" .. reason .. ")")
	C4:FireEvent("Exhaust Turned On")
	persist()
end

local function exhaustOff(reason)
	IGNORE_FAN_UNTIL = now() + 5
	OURS = false
	for _, id in ipairs(EXHAUST) do
		C4:SendToDevice(id, "OFF", {})
	end
	activity("Exhaust OFF (" .. reason .. ")")
	C4:FireEvent("Exhaust Turned Off")
	persist()
end

local function clearPending()
	local had = false
	for _, g in pairs(G) do
		if g.endAt or g.maxAt then had = true end
		g.endAt, g.maxAt = nil, nil
	end
	G.cmd.demand = false
	return had
end

-- ===========================================================================
-- Core logic
-- ===========================================================================
local function groupStep(g, on, delaySec, runOnMin, name, humidity)
	if on then
		if not g.on then
			g.on, g.since = true, now()
			-- a light coming back on cancels this group's countdown
			if g.endAt or g.maxAt then
				g.endAt, g.maxAt = nil, nil
				if not g.demand then
					activity("Run-on cancelled: " .. name .. " light back on")
					C4:FireEvent("Run-On Timer Cancelled")
				end
			end
			if delaySec > 0 and not g.demand then
				activity(name .. " light on - fan starts in " .. fmtTime(delaySec))
			end
		end
		if not g.demand and now() - g.since >= delaySec then g.demand = true end
	else
		if g.on then
			g.on, g.since = false, nil
			if g.demand then
				g.demand = false
				g.endAt = now() + runOnMin * 60
				if humidity then g.maxAt = now() + humidity.maxMin * 60 end
				if runOnMin > 0 then
					activity(name .. " lights off - run-on " .. fmtTime(runOnMin * 60) .. " (" .. SEASON .. ")")
					C4:FireEvent("Run-On Timer Started")
				end
			else
				activity(name .. " lights off before the start delay - fan not started")
			end
		end
	end
end

local scheduleTick

function Evaluate()
	if not READY then return end
	updateSeason()

	local sOn = lightsOn(SHOWER)
	local cOn = lightsOn(CLEAN)
	local fanOn = anyExhaustOn()
	local fanSettled = now() >= IGNORE_FAN_UNTIL
	local c = cfg()

	-- a trigger light coming on clears a hand turn-off
	if SUPPRESSED and ((sOn and not G.shower.on) or (cOn and not G.clean.on)) then
		SUPPRESSED = false
		activity("Light on again - automatic control resumes")
	end

	local hum = nil
	if c.humTarget > 0 then hum = { target = c.humTarget, maxMin = math.max(c.humMax, c.showerRunOn) } end
	groupStep(G.shower, sOn, P.showerDelay, c.showerRunOn, "Shower", hum)
	groupStep(G.clean, cOn, c.cleanDelay * 60, c.cleanRunOn, "Clean air", nil)

	if not P.enabled then
		if clearPending() then activity("Automation disabled - countdown cancelled") end
		MANUAL_END = nil
		updateStatus(nil)
		persist()
		return
	end

	local t = now()
	-- countdowns that have finished
	for _, g in pairs(G) do
		if g.endAt and g.endAt <= t and not g.maxAt then g.endAt = nil end
	end

	-- humidity extension of a shower run-on
	local humidityHold = nil
	local sh = G.shower
	if sh.maxAt and (not sh.endAt or sh.endAt <= t) then
		sh.endAt = nil
		local h, why = sensorStatus("humidity")
		local target = c.humTarget
		if t >= sh.maxAt then
			activity("Humidity run-on reached its maximum time")
			sh.maxAt = nil
		elseif target <= 0 then
			sh.maxAt = nil
		elseif h == nil then
			activity("Humidity " .. tostring(why) .. " - using the run-on time only")
			sh.maxAt = nil
		elseif h <= target then
			activity(string.format("Humidity %g%% at or below %g%% - run-on done", h, target))
			sh.maxAt = nil
		else
			humidityHold = sh.maxAt
		end
	end

	local want = G.shower.demand or G.clean.demand or G.cmd.demand
		or (nextEnd() ~= nil and nextEnd() > t) or humidityHold ~= nil

	if SUPPRESSED then want = false end

	-- someone turned the fan off by hand while the driver wanted it on
	if want and OURS and fanSettled and not fanOn and exhaustKnown() then
		SUPPRESSED = true
		OURS = false
		local had = clearPending()
		humidityHold = nil
		activity(had and "Exhaust turned off by hand - countdown cancelled" or "Exhaust turned off by hand - left off")
		if had then C4:FireEvent("Run-On Timer Cancelled") end
		want = false
	end

	if want then
		MANUAL_END = nil
		if not OURS or not fanOn then
			if fanSettled or not OURS then
				local why = G.shower.demand and "shower light on" or (G.clean.demand and "clean air light on" or "run-on")
				if not fanOn or not OURS then exhaustOn(why) end
			end
		end
	else
		if OURS then
			if fanOn or not fanSettled then
				exhaustOff(MANUAL_END and "manual auto-off" or "run-on finished")
			else
				OURS = false
			end
			MANUAL_END = nil
		elseif fanOn and fanSettled and not SUPPRESSED then
			-- fan on by hand with no lights asking for it
			if P.manualAutoOff and not MANUAL_END then
				MANUAL_END = t + P.manualMin * 60
				activity("Manual fan on - auto-off in " .. fmtTime(P.manualMin * 60))
			end
			if MANUAL_END and t >= MANUAL_END then
				MANUAL_END = nil
				exhaustOff("manual auto-off expired")
			end
		elseif not fanOn and MANUAL_END and fanSettled then
			MANUAL_END = nil
			activity("Manual auto-off cancelled - fan already off")
		end
	end

	updateStatus(humidityHold)
	updateDiagnostics()
	persist()
	scheduleTick()
	-- look again once the fan has had time to follow our last command
	if t < IGNORE_FAN_UNTIL then
		setTimer("settle", (IGNORE_FAN_UNTIL - t) * 1000 + 500, Evaluate)
	end
end

-- tick once a second while something is counting down
scheduleTick = function()
	local busy = MANUAL_END or nextEnd() or G.shower.maxAt
		or (G.shower.on and not G.shower.demand) or (G.clean.on and not G.clean.demand)
	if busy then
		if not TIMERS.tick then setTimer("tick", 1000, Evaluate, true) end
	else
		killTimer("tick")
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
	for key, s in pairs(SENSOR) do
		if s.dev == idDevice and s.varId == idVariable then
			setSensorValue(key, strValue)
			scheduleEvaluate(200)
			return
		end
	end
	CACHE[idDevice] = CACHE[idDevice] or {}
	CACHE[idDevice][idVariable] = tostring(strValue)
	dbg("Var " .. tostring(idDevice) .. "/" .. tostring(idVariable) .. " = " .. tostring(strValue))
	scheduleEvaluate(200)
end

local function num(v, d) return tonumber(v) or d end

local function monthNumber(v)
	for i, m in ipairs(MONTHS) do if m == v then return i end end
	return nil
end

-- property -> setter. Preset-controlled properties switch Preset to Custom when changed by hand.
local PROPS
local function presetCheck(name, v)
	if APPLYING or not READY then return end
	local preset = Properties and Properties["Preset"]
	local values = PRESETS[preset or ""]
	if not values then return end
	for i, n in ipairs(PRESET_PROPS) do
		if n == name and values[i] ~= tostring(v) then
			if Properties then Properties["Preset"] = "Custom" end
			C4:UpdateProperty("Preset", "Custom")
			activity("Preset changed to Custom (" .. name .. " set by hand)")
		end
	end
end

local function seasonSetter(season, field, default)
	return function(v, name)
		P[season][field] = num(v, default)
		presetCheck(name, v)
		scheduleEvaluate()
	end
end

local function applyPreset(preset)
	local values = PRESETS[preset]
	if not values then return end
	APPLYING = true
	for i, n in ipairs(PRESET_PROPS) do
		if Properties then Properties[n] = values[i] end
		C4:UpdateProperty(n, values[i])
		local fn = PROPS[n]
		if fn then pcall(fn, values[i], n) end
	end
	APPLYING = false
	activity("Preset applied: " .. preset)
end

PROPS = {
	["Automation Enabled"] = function(v)
		P.enabled = (v == "Yes")
		setVar("AUTOMATION_ENABLED", P.enabled and "1" or "0")
		scheduleEvaluate()
	end,
	["Preset"] = function(v)
		if READY and PRESETS[v] then applyPreset(v) scheduleEvaluate() end
	end,
	["Shower Lights"] = function(v)
		SHOWER = parseIds(v)
		if READY then rebuildWatches() scheduleEvaluate() end
	end,
	["Clean Air Lights"] = function(v)
		CLEAN = parseIds(v)
		if READY then rebuildWatches() scheduleEvaluate() end
	end,
	["Exhaust Devices"] = function(v)
		EXHAUST = parseIds(v)
		if READY then rebuildWatches() scheduleEvaluate() end
	end,
	["Minimum Level Counted As On (%)"] = function(v) P.minLevel = num(v, 1) scheduleEvaluate() end,
	["Shower Start Delay (seconds)"] = function(v, name) P.showerDelay = num(v, 0) presetCheck(name, v) scheduleEvaluate() end,
	["Manual Fan On Auto-Off"] = function(v) P.manualAutoOff = (v == "Yes") scheduleEvaluate() end,
	["Manual Fan On Auto-Off Time (minutes)"] = function(v) P.manualMin = num(v, 30) end,

	["Season Mode"] = function(v, name)
		if v == "Always warm" or v == "Always cold" or v == "By month" then P.seasonMode = v else P.seasonMode = "Auto" end
		presetCheck(name, v)
		scheduleEvaluate()
	end,
	["Temperature Scale"] = function(v)
		P.scale = (v == "Fahrenheit") and "Fahrenheit" or "Celsius"
		if READY then bindSensor("outdoor") end
		scheduleEvaluate()
	end,
	["Cold Below (outdoor)"] = function(v) P.coldBelow = num(v, 10) scheduleEvaluate() end,
	["Warm Above (outdoor)"] = function(v) P.warmAbove = num(v, 15) scheduleEvaluate() end,
	["Cold Season Starts"] = function(v) P.coldStart = monthNumber(v) or 11 scheduleEvaluate() end,
	["Cold Season Ends"] = function(v) P.coldEnd = monthNumber(v) or 3 scheduleEvaluate() end,

	["Warm: Shower Run-On (minutes)"] = seasonSetter("Warm", "showerRunOn", 20),
	["Warm: Shower Humidity Target (%)"] = seasonSetter("Warm", "humTarget", 0),
	["Warm: Shower Maximum Run-On (minutes)"] = seasonSetter("Warm", "humMax", 60),
	["Warm: Clean Air Start Delay (minutes)"] = seasonSetter("Warm", "cleanDelay", 5),
	["Warm: Clean Air Run-On (minutes)"] = seasonSetter("Warm", "cleanRunOn", 10),
	["Cold: Shower Run-On (minutes)"] = seasonSetter("Cold", "showerRunOn", 20),
	["Cold: Shower Humidity Target (%)"] = seasonSetter("Cold", "humTarget", 0),
	["Cold: Shower Maximum Run-On (minutes)"] = seasonSetter("Cold", "humMax", 60),
	["Cold: Clean Air Start Delay (minutes)"] = seasonSetter("Cold", "cleanDelay", 5),
	["Cold: Clean Air Run-On (minutes)"] = seasonSetter("Cold", "cleanRunOn", 10),

	["Humidity Sensor"] = function() if READY then bindSensor("humidity") scheduleEvaluate() end end,
	["Humidity Device ID"] = function() if READY then bindSensor("humidity") scheduleEvaluate() end end,
	["Humidity Variable"] = function() if READY then bindSensor("humidity") scheduleEvaluate() end end,
	["Outdoor Temperature Sensor"] = function() if READY then bindSensor("outdoor") scheduleEvaluate() end end,
	["Outdoor Temperature Device ID"] = function() if READY then bindSensor("outdoor") scheduleEvaluate() end end,
	["Outdoor Temperature Variable"] = function() if READY then bindSensor("outdoor") scheduleEvaluate() end end,
	["Sensor Timeout (hours)"] = function(v) P.sensorTimeoutH = num(v, 12) scheduleEvaluate() end,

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

-- Hide settings that the current choices leave unused (shown again as soon as
-- they matter). Runs after every property change and at start-up, because
-- Composer shows every property again after an update or a restart.
function ShowHide()
	local function show(name, on) pcall(C4.SetPropertyAttribs, C4, name, on and 0 or 1) end
	local pr = Properties or {}
	local mode = pr["Season Mode"] or "Auto (outdoor temperature)"
	local auto = not (mode == "By month" or mode == "Always warm" or mode == "Always cold")
	local fixed = (mode == "Always warm" or mode == "Always cold")
	local hum = sensorDevice("humidity") ~= nil
	local out = auto and sensorDevice("outdoor") ~= nil
	show("Manual Fan On Auto-Off Time (minutes)", pr["Manual Fan On Auto-Off"] == "Yes")
	for _, n in ipairs({ "Temperature Scale", "Cold Below (outdoor)", "Warm Above (outdoor)",
		"Outdoor Temperature Sensor", "Outdoor Temperature Device ID", "Outdoor Temperature" }) do show(n, auto) end
	show("Outdoor Temperature Variable", out)
	show("Cold Season Starts", not fixed)
	show("Cold Season Ends", not fixed)
	for _, season in ipairs({ "Warm", "Cold" }) do
		local used = not (mode == "Always warm" and season == "Cold") and not (mode == "Always cold" and season == "Warm")
		show("Header " .. season, used)
		show(season .. ": Shower Run-On (minutes)", used)
		show(season .. ": Clean Air Start Delay (minutes)", used)
		show(season .. ": Clean Air Run-On (minutes)", used)
		show(season .. ": Shower Humidity Target (%)", used and hum)
		show(season .. ": Shower Maximum Run-On (minutes)", used and hum
			and (tonumber(pr[season .. ": Shower Humidity Target (%)"]) or 0) > 0)
	end
	show("Humidity Variable", hum)
	show("Humidity", hum)
	show("Sensor Timeout (hours)", hum or out)
end

function OnPropertyChanged(strProperty)
	local fn = PROPS[strProperty]
	if fn then
		local ok, err = pcall(fn, Properties[strProperty], strProperty)
		if not ok then print("[ExhaustFanTimer] property error: " .. tostring(err)) end
	end
	pcall(ShowHide)
end

function OnDriverInit()
	C4:AddVariable("STATE", "Idle", "STRING", true, false)
	C4:AddVariable("TIME_REMAINING", "0", "INT", true, false)
	C4:AddVariable("LIGHTS_ON", "0", "BOOL", true, false)
	C4:AddVariable("EXHAUST_ON", "0", "BOOL", true, false)
	C4:AddVariable("AUTOMATION_ENABLED", "1", "BOOL", true, false)
	C4:AddVariable("SEASON", "Warm", "STRING", true, false)
	C4:AddVariable("HUMIDITY", "", "STRING", true, false)
end

function OnDriverLateInit()
	for name, _ in pairs(PROPS) do
		if name ~= "Preset" then OnPropertyChanged(name) end
	end

	-- Resume countdowns that were running before a restart
	local saved = PersistData and PersistData.ExhaustFanTimer
	if type(saved) == "table" then
		for _, k in ipairs({ "shower", "clean", "cmd" }) do
			local s = saved[k]
			if type(s) == "table" then
				G[k].endAt, G[k].maxAt = tonumber(s.endAt), tonumber(s.maxAt)
				G[k].demand = s.demand == true and k ~= "cmd"
				G[k].on = G[k].demand   -- lights that were on stay "on" (no new start delay)
			end
		end
		OURS = saved.ours == true
		SUPPRESSED = saved.suppressed == true
		MANUAL_END = tonumber(saved.manualEnd)
		if saved.season == "Warm" or saved.season == "Cold" then SEASON = saved.season end
		if nextEnd() or MANUAL_END then activity("Resuming countdown after restart") end
	end

	READY = true
	pcall(ShowHide)
	rebuildWatches()
	updateSeason()
	scheduleEvaluate(1500)

	-- Driver Hub reports and GitHub updates; never let an add-on stop the driver starting
	local ok, err = pcall(HubSetup)
	if not ok then print("[ExhaustFanTimer] add-on setup error: " .. tostring(err)) end

	-- Safety poll in case a variable change is ever missed
	setTimer("poll", 30000, function()
		for _, list in ipairs({ SHOWER, CLEAN, EXHAUST }) do
			for _, id in ipairs(list) do refreshCache(id) end
		end
		pollSensor("humidity")
		pollSensor("outdoor")
		Evaluate()
	end, true)
end

function OnDriverDestroyed()
	unwatchAll()
	for _, s in pairs(SENSOR) do
		if s.dev and s.varId then pcall(C4.UnregisterVariableListener, C4, s.dev, s.varId) end
	end
	for name, _ in pairs(TIMERS) do killTimer(name) end
end

-- ===========================================================================
-- Programming commands & actions
-- ===========================================================================
local function setProperty(name, value)
	C4:UpdateProperty(name, value)
	if Properties then Properties[name] = value end
	OnPropertyChanged(name)
end

local function startCommandRun(reason)
	local minutes = math.max(cfg().showerRunOn, 1)
	SUPPRESSED = false
	G.cmd.endAt = now() + minutes * 60
	if not anyExhaustOn() or not OURS then exhaustOn(reason) end
	activity("Run-on timer started: " .. fmtTime(minutes * 60))
	C4:FireEvent("Run-On Timer Started")
end

local CMDS = {
	["Enable Automation"] = function() setProperty("Automation Enabled", "Yes") activity("Automation enabled") end,
	["Disable Automation"] = function() setProperty("Automation Enabled", "No") activity("Automation disabled") end,
	["Turn Exhaust On"] = function() startCommandRun("command") end,
	["Start Run-On Timer"] = function() startCommandRun("run-on command") end,
	["Turn Exhaust Off Now"] = function()
		clearPending()
		MANUAL_END = nil
		-- stay off until a trigger light comes on again
		SUPPRESSED = lightsOn(SHOWER) or lightsOn(CLEAN)
		exhaustOff("command")
	end,
	["Cancel Run-On Timer"] = function()
		if clearPending() then
			OURS = false   -- the fan stays on and is now treated as turned on by hand
			activity("Run-on timer cancelled (command) - fan left on")
			C4:FireEvent("Run-On Timer Cancelled")
		end
	end,
	["Set Run-On Time"] = function(p)
		local m = tonumber(p and (p.Minutes or p.MINUTES))
		if m then
			local name = (SEASON or "Warm") .. ": Shower Run-On (minutes)"
			setProperty(name, tostring(math.floor(m)))
			activity(name .. " set to " .. m)
		end
	end,
	["Set Season Mode"] = function(p)
		local v = p and (p.Mode or p.MODE)
		if v then setProperty("Season Mode", v) activity("Season Mode set to " .. v) end
	end,
	["REFRESH"] = function() rebuildWatches() scheduleEvaluate() end,
	-- test actions only send the command: the driver then sees it like a switch press
	["TEST_ON"] = function()
		for _, id in ipairs(EXHAUST) do C4:SendToDevice(id, "ON", {}) end
		activity("Test: exhaust ON sent")
	end,
	["TEST_OFF"] = function()
		for _, id in ipairs(EXHAUST) do C4:SendToDevice(id, "OFF", {}) end
		activity("Test: exhaust OFF sent")
	end,
}

function ExecuteCommand(strCommand, tParams)
	tParams = tParams or {}
	if strCommand == "LUA_ACTION" then strCommand = tParams.ACTION end
	dbg("ExecuteCommand " .. tostring(strCommand))
	local fn = CMDS[strCommand]
	if fn then
		local ok, err = pcall(fn, tParams)
		if not ok then print("[ExhaustFanTimer] command error: " .. tostring(err)) end
		scheduleEvaluate(300)
	end
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
	dbg("ReceivedFromProxy " .. tostring(idBinding) .. " " .. tostring(strCommand))
end

-- ===========================================================================
-- Driver Hub (read-only reports) and GitHub updates
-- ===========================================================================
local REPORT_SETTINGS = {
	"Automation Enabled", "Preset", "Shower Lights", "Shower Start Delay (seconds)", "Clean Air Lights",
	"Minimum Level Counted As On (%)", "Exhaust Devices", "Manual Fan On Auto-Off", "Manual Fan On Auto-Off Time (minutes)",
	"Season Mode", "Temperature Scale", "Cold Below (outdoor)", "Warm Above (outdoor)", "Cold Season Starts", "Cold Season Ends",
	"Warm: Shower Run-On (minutes)", "Warm: Shower Humidity Target (%)", "Warm: Shower Maximum Run-On (minutes)",
	"Warm: Clean Air Start Delay (minutes)", "Warm: Clean Air Run-On (minutes)",
	"Cold: Shower Run-On (minutes)", "Cold: Shower Humidity Target (%)", "Cold: Shower Maximum Run-On (minutes)",
	"Cold: Clean Air Start Delay (minutes)", "Cold: Clean Air Run-On (minutes)",
	"Humidity Sensor", "Humidity Device ID", "Humidity Variable",
	"Outdoor Temperature Sensor", "Outdoor Temperature Device ID", "Outdoor Temperature Variable",
	"Sensor Timeout (hours)", "Debug Mode",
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
	local lines = {
		"Exhaust Fan Timer " .. DRIVER_VERSION .. " (device " .. tostring(C4:GetDeviceID()) .. ")",
		"State: " .. (MODE_TEXT[MODE] or MODE) .. ((LAST["p:Time Remaining"] or "") ~= "" and (" (" .. LAST["p:Time Remaining"] .. " left)") or ""),
		"Season: " .. tostring(SEASON) .. " (" .. SEASON_WHY .. ")",
		"Humidity: " .. sensorText("humidity"),
		"Outdoor temperature: " .. sensorText("outdoor"),
		"Lights Currently On: " .. tostring(LAST["p:Lights Currently On"] or "None"),
		"Exhaust on: " .. (anyExhaustOn() and "Yes" or "No") .. (OURS and " (turned on by the driver)" or ""),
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
-- name and fall back to the published name.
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
				description = "State, season, sensors, settings, Device Diagnostics (each selected light/fan/sensor, watched variables, ON/OFF) and Recent Activity",
				run = function() return DiagnosticsReport() end },
		},
		state = function()
			return {
				state = MODE_TEXT[MODE] or MODE,
				season = SEASON,
				humidity = sensorStatus("humidity"),
				outdoor = sensorStatus("outdoor"),
				lights_on = LAST["p:Lights Currently On"] or "None",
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
