-- Copyright (c) 2026-2027 Steven Stogrin and THEORY. MIT licence, see LICENSE in the source repository.
-- Mock Control4 harness for src/timer/driver.lua (run from the repo root: lua5.1 src/test/tests.lua)
package.path = "src/timer/?.lua;" .. package.path
local CLOCK, MS = 1000000, 0
local timers, nextTid = {}, 1
os.time = function() return math.floor(CLOCK) end
MONTH = 7   -- month the driver sees (os.date("%m"))
local realDate = os.date
os.date = function(fmt, t) if fmt == "%m" then return string.format("%02d", MONTH) end return realDate(fmt, t) end

DEV, SENT, EVENTS, PROPS_OUT, VARS_OUT, LISTEN, HIDDEN = {}, {}, {}, {}, {}, {}, {}

local function notify(id, varId)
	if LISTEN[id .. ":" .. varId] then OnWatchedVariableChanged(id, varId, DEV[id].vars[varId]) end
end

function setLight(id, level)
	local d = DEV[id]
	if d.vars[1001] ~= nil then d.vars[1001] = tostring(level) notify(id, 1001) end
	d.vars[1000] = level > 0 and "1" or "0"
	notify(id, 1000)
end

C4 = {}
function C4:SendToDevice(id, cmd)
	table.insert(SENT, id .. ":" .. cmd)
	if DEV[id] then
		if cmd == "ON" then setLight(id, 100) elseif cmd == "OFF" then setLight(id, 0) end
	end
end
function C4:SetTimer(ms, fn, rep)
	local t = { id = nextTid, due = MS + ms, ms = ms, fn = fn, rep = rep, alive = true }
	nextTid = nextTid + 1
	function t:Cancel() self.alive = false end
	timers[t.id] = t
	return t
end
function C4:UpdateProperty(n, v) PROPS_OUT[n] = v end
HIDDEN = {}
function C4:SetPropertyAttribs(n, a) HIDDEN[n] = (a == 1) or nil end
function C4:SetVariable(n, v) VARS_OUT[n] = v end
function C4:AddVariable(n, v) VARS_OUT[n] = v end
function C4:FireEvent(n) table.insert(EVENTS, n) end
function C4:GetDeviceVariable(id, v) return DEV[id] and DEV[id].vars[v] end
function C4:GetDeviceVariables(id)
	if not DEV[id] then return nil end
	local t = {}
	for vid, name in pairs(DEV[id].names or {}) do t[vid] = { name = name, value = DEV[id].vars[vid] } end
	if DEV[id].vars[1000] then t[1000] = { name = "LIGHT_STATE", value = DEV[id].vars[1000] } end
	if DEV[id].vars[1001] then t[1001] = { name = "LIGHT_LEVEL", value = DEV[id].vars[1001] } end
	return t
end
function C4:RegisterVariableListener(id, v)
	if not DEV[id] or DEV[id].vars[v] == nil then error("no var") end
	if DEV[id].names then LISTEN[id .. ":" .. v] = true return end
	LISTEN[id .. ":" .. v] = true
	OnWatchedVariableChanged(id, v, DEV[id].vars[v])
end
function C4:UnregisterVariableListener(id, v) LISTEN[id .. ":" .. v] = nil end
function C4:GetProxyDevicesById(id) return DEV[id] and {} or nil end
function C4:GetDeviceDisplayName(id) return DEV[id] and DEV[id].name end

-- used by the hub_reporter / theory_updater add-ons
STORE_NAME = "exhaust_fan_timer.c4z"
HUB_SENT, URL_GETS = {}, {}
function C4:GetDeviceID() return 700 end
function C4:GetDriverFileName() return STORE_NAME end
-- like the controller: a key that was never stored returns NO value at all (not nil)
function C4:PersistGetValue(k) end
function C4:PersistSetValue(k, v) end
function C4:GetDevicesByC4iName(n) if n == "driver_hub.c4z" and HUB_ID then return { [HUB_ID] = "Driver Hub" } end return {} end
function C4:GetProxyDevicesByName(n) return {} end
function C4:UpdatePropertyList(n, list, v) PROPS_OUT[n] = v end
function C4:Hash() return nil end
function C4:url()
	local t = {}
	function t:SetOptions() end
	function t:OnDone(fn) self.done = fn end
	function t:Get(url) table.insert(URL_GETS, url) end
	return t
end
local realSend = C4.SendToDevice
function C4:SendToDevice(id, cmd, params)
	if HUB_ID and id == HUB_ID then table.insert(HUB_SENT, { cmd = cmd, params = params }) return end
	return realSend(self, id, cmd, params)
end

function advance(sec)
	local target = MS + sec * 1000
	while true do
		local best
		for _, t in pairs(timers) do
			if t.alive and t.due <= target and (not best or t.due < best.due) then best = t end
		end
		if not best then break end
		MS = best.due
		CLOCK = 1000000 + MS / 1000
		if best.rep then best.due = best.due + best.ms else best.alive = false timers[best.id] = nil end
		best.fn(best)
	end
	MS = target
	CLOCK = 1000000 + MS / 1000
end

function reset()
	DEV = KEEP_DEV or {
		[101] = { name = "Shower Light", vars = { [1000] = "0", [1001] = "0" } },
		[102] = { name = "Vanity", vars = { [1000] = "0" } },
		[201] = { name = "Exhaust Fan", vars = { [1000] = "0" } },
		[301] = { name = "Heat Pump", names = { [5] = "HUMIDITY", [6] = "OUTDOOR_TEMP_C", [7] = "OUTDOOR_TEMP_F", [8] = "INDOOR_TEMP" },
			vars = { [5] = "", [6] = "", [7] = "", [8] = "21" } },
	}
	SENT, EVENTS, PROPS_OUT, VARS_OUT, LISTEN = {}, {}, {}, {}, {}
	timers = {}
	KEEP_DEV = nil
end

function boot(props, persist, exact)
	reset()
	Properties = {}
	for k, v in pairs(XML_DEFAULTS) do Properties[k] = v end
	if not exact then
		Properties["Shower Lights"] = "101"
		Properties["Clean Air Lights"] = "102"
		Properties["Exhaust Devices"] = "201"
	end
	for k, v in pairs(props or {}) do Properties[k] = v end
	PersistData = persist
	-- every driver load is a fresh Lua state on the controller
	HubReporter, TheoryUpdater, ExecuteCommand, OnPropertyChanged = nil, nil, nil, nil
	package.loaded["hub_reporter"], package.loaded["theory_updater"] = nil, nil
	HUB_SENT, URL_GETS = {}, {}
	dofile("src/timer/driver.lua")
	OnDriverInit()
	OnDriverLateInit()
	advance(2)
end

-- property defaults from driver.xml
XML_DEFAULTS = {}
do
	local f = assert(io.open("src/timer/driver.xml")) local x = f:read("*a") f:close()
	for body in x:gmatch("<property>(.-)</property>") do
		local n = body:match("<name>(.-)</name>")
		local ty = body:match("<type>(.-)</type>")
		if n and ty ~= "LABEL" then XML_DEFAULTS[n] = body:match("<default>(.-)</default>") or "" end
	end
end

-- set a sensor variable (as the Midea thermostat or any other device would)
function setSensor(varId, value)
	DEV[301].vars[varId] = tostring(value)
	if LISTEN["301:" .. varId] then OnWatchedVariableChanged(301, varId, tostring(value)) end
end

-- change a property as Composer would
function setProperty(name, value)
	Properties[name] = value
	OnPropertyChanged(name)
end

function fanOn() return DEV[201].vars[1000] == "1" end

local pass, fail = 0, 0
function check(name, cond)
	if cond then pass = pass + 1 else fail = fail + 1
		print("FAIL: " .. name .. "  state=" .. tostring(PROPS_OUT["State"]) .. " remain=" .. tostring(PROPS_OUT["Time Remaining"])) end
end
function summary() print(string.format("%d passed, %d failed", pass, fail)) if fail > 0 then os.exit(1) end end
