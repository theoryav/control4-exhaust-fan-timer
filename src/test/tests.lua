dofile("src/test/harness.lua")

-- 1. Basic: light on -> fan on; off -> run-on 15 min -> fan off
boot()
check("idle at boot", PROPS_OUT["State"] == "Idle" and not fanOn())
setLight(101, 80) advance(1)
check("fan on when shower light on", fanOn())
check("state running", PROPS_OUT["State"] == "Exhaust on (lights on)")
check("lights on text", PROPS_OUT["Lights Currently On"] == "Shower Light")
setLight(101, 0) advance(1)
check("fan still on during run-on", fanOn() and PROPS_OUT["State"] == "Run-on timer")
advance(60)
check("remaining shown", PROPS_OUT["Time Remaining"] == "14:00")
advance(14 * 60)
check("fan off after run-on", not fanOn() and PROPS_OUT["State"] == "Idle")
local fired = table.concat(EVENTS, ",")
check("events fired", fired:find("Exhaust Turned On") and fired:find("Run%-On Timer Started") and fired:find("Exhaust Turned Off"))

-- 2. Light back on during run-on cancels timer, fan stays on
boot()
setLight(101, 50) advance(1)
setLight(101, 0) advance(300)
setLight(102, 100) advance(1)
check("timer cancelled, running", fanOn() and PROPS_OUT["State"] == "Exhaust on (lights on)")
advance(3600)
check("fan stays on while vanity on", fanOn())
setLight(102, 0) advance(15 * 60 + 2)
check("off after second run-on", not fanOn())

-- 3. Multiple lights: fan stays until ALL off
boot()
setLight(101, 100) setLight(102, 100) advance(1)
setLight(101, 0) advance(1)
check("still running with one light on", PROPS_OUT["State"] == "Exhaust on (lights on)")
setLight(102, 0) advance(1)
check("run-on after all off", PROPS_OUT["State"] == "Run-on timer")

-- 4. Manual fan off during run-on cancels timer
boot()
setLight(101, 100) advance(1)
setLight(101, 0) advance(10)
setLight(201, 0) advance(1)
check("manual off cancels run-on", PROPS_OUT["State"] == "Idle")
local n = #SENT
advance(20 * 60)
check("no further commands", #SENT == n)

-- 5. Fan start delay; quick blip doesn't start fan
boot({ ["Fan Start Delay (seconds)"] = "30" })
setLight(101, 100) advance(10)
check("delay pending", not fanOn() and PROPS_OUT["State"] == "Waiting (fan start delay)")
setLight(101, 0) advance(60)
check("blip ignored", not fanOn() and PROPS_OUT["State"] == "Idle")
setLight(101, 100) advance(31)
check("on after delay", fanOn())

-- 6. User scenario with defaults: 60 s start delay, 15 min run-on
boot({ ["Fan Start Delay (seconds)"] = "60" })
setLight(101, 100) advance(30)
check("fan not started in first 60 s", not fanOn())
setLight(101, 0) advance(20 * 60)
check("short use never starts fan", not fanOn())
setLight(101, 100) advance(61)
check("fan starts after 60 s", fanOn())
setLight(101, 0) advance(60)
check("fan still on 1 min after lights off", fanOn() and PROPS_OUT["State"] == "Run-on timer")
advance(13 * 60)
check("fan still on at 14 min", fanOn())
advance(62)
check("fan off after 15 min", not fanOn())

-- 7. Minimum level threshold
boot({ ["Minimum Level Counted As On (%)"] = "20" })
setLight(101, 10) advance(1)
check("below threshold ignored", not fanOn())
setLight(101, 25) advance(1)
check("above threshold on", fanOn())

-- 8. Manual fan auto-off
boot({ ["Manual Fan On Auto-Off"] = "Yes", ["Manual Fan On Auto-Off Time (minutes)"] = "10" })
setLight(201, 100) advance(1)
check("manual timer started", PROPS_OUT["State"] == "Manual auto-off timer")
advance(10 * 60 + 1)
check("manual auto-off", not fanOn() and PROPS_OUT["State"] == "Idle")
boot()
setLight(201, 100) advance(3600)
check("manual fan left alone", fanOn() and PROPS_OUT["State"] == "Idle")

-- 9. Our own OFF does not trigger manual timer
boot({ ["Manual Fan On Auto-Off"] = "Yes" })
setLight(101, 100) advance(1)
setLight(101, 0) advance(15 * 60 + 10)
check("idle after run-on, no manual loop", not fanOn() and PROPS_OUT["State"] == "Idle")

-- 10. Disabled
boot({ ["Automation Enabled"] = "No" })
setLight(101, 100) advance(5)
check("disabled does nothing", not fanOn())

-- 11. Run-on 0 -> off immediately
boot({ ["Run-On Time (minutes)"] = "0" })
setLight(101, 100) advance(1)
setLight(101, 0) advance(1)
check("run-on 0 off immediately", not fanOn())

-- 12. Restart during run-on resumes with remaining time
boot()
setLight(101, 100) advance(1)
setLight(101, 0) advance(5 * 60)
local saved = PersistData
KEEP_DEV = DEV
boot(nil, saved)
check("resumed run-on", PROPS_OUT["State"] == "Run-on timer")
advance(10 * 60)
check("off at original end time", not fanOn())

-- 13. Commands
boot()
ExecuteCommand("Turn Exhaust On", {}) advance(10)
check("cmd on -> run-on started", fanOn() and PROPS_OUT["State"] == "Run-on timer")
ExecuteCommand("Turn Exhaust Off Now", {}) advance(1)
check("cmd off", not fanOn() and PROPS_OUT["State"] == "Idle")
ExecuteCommand("Set Run-On Time", { Minutes = "5" })
check("set run-on prop", PROPS_OUT["Run-On Time (minutes)"] == "5")
ExecuteCommand("Start Run-On Timer", {}) advance(1)
check("start run-on cmd", fanOn() and PROPS_OUT["State"] == "Run-on timer")
advance(5 * 60)
check("off after 5 min", not fanOn())
ExecuteCommand("LUA_ACTION", { ACTION = "TEST_ON" }) advance(1)
check("test action", fanOn())

-- 14. Removed device skipped
boot({ ["Trigger Lights"] = "101,999" })
setLight(101, 100) advance(1)
check("works with missing device", fanOn())

-- 15. Debug Mode turns itself off after 10 minutes
boot({ ["Debug Mode"] = "On" })
advance(9 * 60)
check("debug still on at 9 min", PROPS_OUT["Debug Mode"] ~= "Off")
advance(61)
check("debug auto-off at 10 min", PROPS_OUT["Debug Mode"] == "Off")

-- 16. Fresh install: defaults from driver.xml, nothing selected, no PersistData
local function xmlDefaults()
	local f = assert(io.open("src/timer/driver.xml")) local x = f:read("*a") f:close()
	local t = {}
	for body in x:gmatch("<property>(.-)</property>") do
		local n = body:match("<name>(.-)</name>")
		local ty = body:match("<type>(.-)</type>")
		if n and ty ~= "LABEL" then t[n] = body:match("<default>(.-)</default>") or "" end
	end
	return t
end
local d = xmlDefaults()
check("xml has updater props", d["Current Version"] ~= nil and d["Automatic Updates"] == "Off")
check("xml has no Driver Version", d["Driver Version"] == nil)
local okBoot, errBoot = pcall(boot, d, nil, true)
check("fresh install boots (" .. tostring(errBoot) .. ")", okBoot)
check("fresh install idle", PROPS_OUT["State"] == "Idle")
check("fresh install diagnostics", PROPS_OUT["Device Diagnostics"] == "No devices selected")
check("current version shown", PROPS_OUT["Current Version"] == DRIVER_VERSION)
advance(3600)
check("fresh install still idle after an hour", PROPS_OUT["State"] == "Idle" and #SENT == 0)
-- empty PersistData table and a half-written one
check("boots with empty PersistData", pcall(boot, d, {}, true))
check("boots with partial PersistData", pcall(boot, d, { ExhaustRunOn = { mode = "RUN_ON" } }, true))

-- 17. Updater reads releases.json for this repo
boot()
advance(90)
check("update check requested", #URL_GETS >= 1 and URL_GETS[1]:find("theoryav/control4%-exhaust%-fan%-timer/main/releases.json") ~= nil)
check("updater uses store file name", TheoryUpdater.cfg.file == "exhaust_fan_timer.c4z")
local f = io.open("releases.json")
if f then
	local j = f:read("*a") f:close()
	local m = TheoryUpdater.JsonDecode(j)
	if m then
		local e = TheoryUpdater.EntriesFor(m, "exhaust_fan_timer.c4z")
		check("manifest has entry", #e >= 1 and e[1].version == DRIVER_VERSION)
		check("manifest url", e[1] and e[1].file.url:find("/c4z/" .. DRIVER_VERSION .. "/exhaust_fan_timer%.c4z$") ~= nil)
		check("withdrawn 2026.12.30.1 hidden", #TheoryUpdater.EntriesFor(m, "Exhaust Fan Timer.c4z") == 0)
	end
end
STORE_NAME = nil  -- older OS without GetDriverFileName result
boot()
check("falls back to published name", TheoryUpdater.cfg.file == "exhaust_fan_timer.c4z")
STORE_NAME = "exhaust_fan_timer.c4z"

-- 18. Driver Hub: register, read-only diagnostics report, state
HUB_ID = 900
boot()
setLight(101, 100) advance(1)
setLight(101, 0) advance(60)
local reg
for _, m in ipairs(HUB_SENT) do if m.cmd == "HUB_REGISTER" then reg = m end end
check("registers with hub", reg ~= nil)
local rep = DiagnosticsReport()
check("report has state", rep:find("State: Run%-on timer") ~= nil)
check("report has device diagnostics", rep:find("Trigger: Shower Light %[101%]") ~= nil and rep:find("Exhaust: Exhaust Fan %[201%]") ~= nil)
check("report has recent activity", rep:find("Run%-on timer started") ~= nil)
check("report has settings", rep:find("Run%-On Time %(minutes%): 15") ~= nil)
local acts = HubReporter.cfg.actions
local found = false
for _, a in ipairs(acts) do if a.id == "diagnostics_report" and a.readonly then found = true end end
check("diagnostics_report action is read-only", found)
local st = HubReporter.cfg.state()
check("hub state", st.state == "Run-on timer" and st.exhaust_on == true)
ExecuteCommand("LUA_ACTION", { ACTION = "TEST_OFF" }) advance(1)
check("normal actions still work with add-ons", not fanOn())
HUB_ID = nil

summary()
