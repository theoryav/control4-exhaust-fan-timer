-- Copyright (c) 2026-2027 Steven Stogrin and THEORY. MIT licence, see LICENSE in the source repository.
dofile("src/test/harness.lua")
-- Lights: 101 = shower light (dimmer), 102 = vanity / clean air light (switch), 201 = fan, 301 = heat pump (sensors)
-- Defaults = Standard preset: shower starts at once, 20 min run-on; clean air after 5 min, 10 min run-on.
local S = function() return PROPS_OUT["State"] end

-- 1. Shower: light on -> fan on at once; off -> 20 min run-on -> off
boot()
check("idle at boot", S() == "Idle" and not fanOn())
setLight(101, 80) advance(1)
check("fan on at once with shower light", fanOn() and S() == "Exhaust on (lights on)")
check("lights on text", PROPS_OUT["Lights Currently On"] == "Shower Light")
setLight(101, 0) advance(1)
check("run-on after shower light off", fanOn() and S() == "Run-on timer")
advance(60)
check("time remaining", PROPS_OUT["Time Remaining"] == "18:59" or PROPS_OUT["Time Remaining"] == "19:00")
advance(19 * 60)
check("fan off after 20 min", not fanOn() and S() == "Idle")
local fired = table.concat(EVENTS, ",")
check("events fired", fired:find("Exhaust Turned On") and fired:find("Run%-On Timer Started") and fired:find("Exhaust Turned Off"))

-- 2. Shower light back on during run-on cancels it, fan stays on
boot()
setLight(101, 50) advance(1)
setLight(101, 0) advance(300)
setLight(101, 100) advance(1)
check("run-on cancelled, running", fanOn() and S() == "Exhaust on (lights on)")
setLight(101, 0) advance(20 * 60 + 2)
check("off after second run-on", not fanOn())

-- 3. Clean air: fan starts only after 5 min, runs 10 min after off
boot()
setLight(102, 100) advance(60)
check("clean air waiting", not fanOn() and S() == "Waiting (start delay)")
check("clean air countdown shown", PROPS_OUT["Time Remaining"] == "4:00" or PROPS_OUT["Time Remaining"] == "4:01")
advance(4 * 60 + 1)
check("clean air fan on after 5 min", fanOn() and S() == "Exhaust on (lights on)")
setLight(102, 0) advance(1)
check("clean air run-on", fanOn() and S() == "Run-on timer")
advance(10 * 60)
check("clean air off after 10 min", not fanOn())

-- 4. Clean air light off before the delay: fan never starts
boot()
setLight(102, 100) advance(120)
setLight(102, 0) advance(30 * 60)
check("short clean air use ignored", not fanOn() and #SENT == 0)

-- 5. Both: shower off while clean air light still on -> fan stays on; longest run-on wins
boot()
setLight(101, 100) setLight(102, 100) advance(1)
setLight(101, 0) advance(60)
check("fan on while clean air light on", fanOn())
advance(5 * 60)
setLight(102, 0) advance(1)
check("run-on after both off", fanOn() and S() == "Run-on timer")
advance(10 * 60 + 5)
check("still on: shower run-on (20 min) longer than clean air", fanOn())
advance(4 * 60)
check("off after shower run-on", not fanOn())

-- 6. Manual fan off during run-on cancels it; no restart until a light comes on
boot()
setLight(101, 100) advance(1)
setLight(101, 0) advance(10)
setLight(201, 0) advance(1)
check("manual off cancels run-on", S() == "Idle" and not fanOn())
local n = #SENT
advance(30 * 60)
check("no further commands", #SENT == n)
setLight(101, 100) advance(1)
check("light on again restarts", fanOn())

-- 7. Fan turned off by hand while lights on -> left off
boot()
setLight(101, 100) advance(1)
setLight(201, 0) advance(10)
check("left off while light on", not fanOn() and S() == "Fan turned off by hand")
advance(60)
check("still off", not fanOn())
setLight(101, 0) advance(25 * 60)
check("no run-on after hand off", not fanOn())

-- 8. Shower start delay (Simple timer style)
boot({ ["Shower Start Delay (seconds)"] = "30" })
setLight(101, 100) advance(10)
check("delay pending", not fanOn() and S() == "Waiting (start delay)")
setLight(101, 0) advance(60)
check("blip ignored", not fanOn() and S() == "Idle")
setLight(101, 100) advance(31)
check("on after delay", fanOn())

-- 9. Minimum level threshold
boot({ ["Minimum Level Counted As On (%)"] = "20" })
setLight(101, 10) advance(1)
check("below threshold ignored", not fanOn())
setLight(101, 25) advance(1)
check("above threshold on", fanOn())

-- 10. Manual fan auto-off
boot({ ["Manual Fan On Auto-Off"] = "Yes", ["Manual Fan On Auto-Off Time (minutes)"] = "10" })
setLight(201, 100) advance(1)
check("manual timer started", S() == "Manual auto-off timer")
advance(10 * 60 + 1)
check("manual auto-off", not fanOn() and S() == "Idle")
boot()
setLight(201, 100) advance(3600)
check("manual fan left alone", fanOn() and S() == "Idle")

-- 11. Our own OFF does not trigger the manual timer
boot({ ["Manual Fan On Auto-Off"] = "Yes" })
setLight(101, 100) advance(1)
setLight(101, 0) advance(20 * 60 + 10)
check("idle after run-on, no manual loop", not fanOn() and S() == "Idle")

-- 12. Automation disabled
boot({ ["Automation Enabled"] = "No" })
setLight(101, 100) advance(5)
check("disabled does nothing", not fanOn())

-- 13. Run-on 0 -> off at once
boot({ ["Warm: Shower Run-On (minutes)"] = "0" })
setLight(101, 100) advance(1)
setLight(101, 0) advance(2)
check("run-on 0 off at once", not fanOn())

-- 14. Restart during run-on resumes with the remaining time
boot()
setLight(101, 100) advance(1)
setLight(101, 0) advance(5 * 60)
local saved = PersistData
KEEP_DEV = DEV
boot(nil, saved)
check("resumed run-on", S() == "Run-on timer" and fanOn())
advance(15 * 60)
check("off at original end time", not fanOn())

-- 15. Restart while the clean air light is on: no new start delay, fan stays on
boot()
setLight(102, 100) advance(5 * 60 + 2)
check("clean air running", fanOn())
saved = PersistData
KEEP_DEV = DEV
boot(nil, saved)
check("still running after restart", fanOn() and S() == "Exhaust on (lights on)")

-- 16. Commands
boot()
ExecuteCommand("Turn Exhaust On", {}) advance(10)
check("cmd on -> run-on started", fanOn() and S() == "Run-on timer")
ExecuteCommand("Turn Exhaust Off Now", {}) advance(7)
check("cmd off", not fanOn() and S() == "Idle")
ExecuteCommand("Set Run-On Time", { Minutes = "5" })
check("set run-on sets current season", Properties["Warm: Shower Run-On (minutes)"] == "5")
ExecuteCommand("Start Run-On Timer", {}) advance(1)
check("start run-on cmd", fanOn() and S() == "Run-on timer")
advance(5 * 60 + 7)
check("off after 5 min", not fanOn())
ExecuteCommand("LUA_ACTION", { ACTION = "TEST_ON" }) advance(1)
check("test action", fanOn())
boot()
setLight(101, 100) advance(1)
ExecuteCommand("Turn Exhaust Off Now", {}) advance(10)
check("off now while light on stays off", not fanOn())
boot()
setLight(101, 100) advance(1) setLight(101, 0) advance(5)
ExecuteCommand("Cancel Run-On Timer", {}) advance(30 * 60)
check("cancel leaves fan on", fanOn())

-- 17. Removed device skipped
boot({ ["Shower Lights"] = "101,999" })
setLight(101, 100) advance(1)
check("works with missing device", fanOn())

-- 18. Debug Mode turns itself off after 10 minutes
boot({ ["Debug Mode"] = "On" })
advance(9 * 60)
check("debug still on at 9 min", PROPS_OUT["Debug Mode"] ~= "Off")
advance(61)
check("debug auto-off at 10 min", PROPS_OUT["Debug Mode"] == "Off")

-- ===== Seasons =====
local DRY = "Dry winter - keep humidity when cold"
local function dry(extra)
	local p = { ["Preset"] = DRY }
	for k, v in pairs(extra or {}) do p[k] = v end
	return p
end

-- 19. Season by month when there is no outdoor sensor (July warm, January cold)
MONTH = 7
boot()
check("July = warm", VARS_OUT["SEASON"] == "Warm" and PROPS_OUT["Season"]:find("by month") ~= nil)
MONTH = 1
boot()
check("January = cold", VARS_OUT["SEASON"] == "Cold")
MONTH = 7

-- 20. Preset applies values; editing one switches to Custom
boot()
setProperty("Preset", DRY)
check("preset sets cold shower run-on", Properties["Cold: Shower Run-On (minutes)"] == "1" and PROPS_OUT["Cold: Shower Run-On (minutes)"] == "1")
check("preset sets cold clean air", Properties["Cold: Clean Air Run-On (minutes)"] == "3" and Properties["Cold: Clean Air Start Delay (minutes)"] == "10")
check("preset kept", Properties["Preset"] == DRY)
setProperty("Cold: Shower Run-On (minutes)", "2")
check("hand edit -> Custom", Properties["Preset"] == "Custom" and PROPS_OUT["Preset"] == "Custom")
setProperty("Preset", "Simple timer")
check("simple timer preset", Properties["Shower Start Delay (seconds)"] == "60" and Properties["Season Mode"] == "Always warm")

-- 21. Outdoor temperature picks the season, with a dead band
local function sensorsBoot(extra)
	local p = dry({ ["Humidity Sensor"] = "301", ["Outdoor Temperature Sensor"] = "301" })
	for k, v in pairs(extra or {}) do p[k] = v end
	boot(p)
	setProperty("Preset", DRY)   -- applied after start, like a user picking it
end
sensorsBoot()
check("auto-picks OUTDOOR_TEMP_C", Properties["Outdoor Temperature Variable"] == "(automatic)" and PROPS_OUT["Outdoor Temperature Variable"] == "(automatic)")
setSensor(6, "-5") advance(1)
check("cold below 10", VARS_OUT["SEASON"] == "Cold")
check("outdoor shown", PROPS_OUT["Outdoor Temperature"] == "-5 C")
setSensor(6, "12") advance(1)
check("dead band keeps cold", VARS_OUT["SEASON"] == "Cold")
setSensor(6, "16") advance(1)
check("warm above 15", VARS_OUT["SEASON"] == "Warm")
check("season changed event", table.concat(EVENTS, ","):find("Season Changed") ~= nil)

-- 22. Fahrenheit picks OUTDOOR_TEMP_F
sensorsBoot({ ["Temperature Scale"] = "Fahrenheit", ["Cold Below (outdoor)"] = "50", ["Warm Above (outdoor)"] = "59" })
setSensor(7, "20") advance(1)
check("F sensor cold", VARS_OUT["SEASON"] == "Cold" and PROPS_OUT["Outdoor Temperature"] == "20 F")

-- 23. Cold shower without humidity: fan off 1 min after the light
sensorsBoot()
setSensor(6, "-5") advance(1)
setLight(101, 100) advance(1)
check("cold shower fan on at once", fanOn())
setLight(101, 0) advance(50)
check("cold run-on running", fanOn())
advance(15)
check("cold shower off after 1 min (no humidity reading)", not fanOn())

-- 24. Cold shower with humidity: runs until humidity <= 60, then stops
sensorsBoot()
setSensor(6, "-5") setSensor(5, "85") advance(1)
setLight(101, 100) advance(1)
setLight(101, 0) advance(2 * 60)
check("humidity holds fan on", fanOn() and S() == "Run-on until humidity drops")
setSensor(5, "70") advance(60)
check("still above target", fanOn())
setSensor(5, "58") advance(2)
check("off when humidity at target", not fanOn() and S() == "Idle")

-- 25. Humidity never drops: maximum run-on is the backstop
sensorsBoot()
setSensor(6, "-5") setSensor(5, "90") advance(1)
setLight(101, 100) advance(1)
setLight(101, 0) advance(14 * 60)
check("held at 14 min", fanOn())
advance(62)
check("off at 15 min maximum", not fanOn())

-- 26. Humidity sensor goes blank mid-run: fall back to the run-on time
sensorsBoot()
setSensor(6, "-5") setSensor(5, "90") advance(1)
setLight(101, 100) advance(1)
setLight(101, 0) advance(3 * 60)
check("held by humidity", fanOn())
setSensor(5, "") advance(2)
check("blank humidity ends the hold", not fanOn())

-- 27. Stale sensor (no change for the timeout) counts as unavailable
sensorsBoot({ ["Sensor Timeout (hours)"] = "1" })
setSensor(6, "-5") setSensor(5, "90") advance(1)
check("fresh reading used", PROPS_OUT["Humidity"] == "90%")
advance(3700)
check("stale after 1 h", PROPS_OUT["Humidity"]:find("stale") ~= nil)
MONTH = 7
check("stale outdoor falls back to month", PROPS_OUT["Season"]:find("by month") ~= nil)

-- 28. Cold clean air: 10 min delay, 3 min run-on
sensorsBoot()
setSensor(6, "-5") advance(1)
setLight(102, 100) advance(9 * 60)
check("cold clean air still waiting", not fanOn())
advance(61)
check("cold clean air on after 10 min", fanOn())
setLight(102, 0) advance(3 * 60 + 2)
check("cold clean air off after 3 min", not fanOn())

-- 29. Warm season with the dry preset keeps the long run-on
sensorsBoot()
setSensor(6, "25") advance(1)
setLight(101, 100) advance(1)
setLight(101, 0) advance(19 * 60)
check("warm shower still running at 19 min", fanOn())
advance(62)
check("warm shower off at 20 min", not fanOn())

-- 30. Pick a variable by hand
sensorsBoot()
setProperty("Outdoor Temperature Variable", "INDOOR_TEMP") advance(1)
check("manual variable used", PROPS_OUT["Outdoor Temperature"] == "21 C")

-- 31. Manual device ID (any device)
boot({ ["Humidity Device ID"] = "301", ["Warm: Shower Humidity Target (%)"] = "50" })
setSensor(5, "75") advance(1)
check("device id sensor works", PROPS_OUT["Humidity"] == "75%")
setLight(101, 100) advance(1)
setLight(101, 0) advance(21 * 60)
check("warm humidity target extends past 20 min", fanOn())
setSensor(5, "49") advance(2)
check("off when below warm target", not fanOn())

-- 32. Season Mode command
boot()
ExecuteCommand("Set Season Mode", { Mode = "Always cold" }) advance(1)
check("season command", VARS_OUT["SEASON"] == "Cold")

-- 33. Fresh install: defaults from driver.xml, nothing selected, no PersistData
local d = XML_DEFAULTS
check("xml has updater props", d["Current Version"] ~= nil and d["Automatic Updates"] == "Off")
check("xml has no Driver Version", d["Driver Version"] == nil)
local okBoot, errBoot = pcall(boot, nil, nil, true)
check("fresh install boots (" .. tostring(errBoot) .. ")", okBoot)
check("fresh install idle", S() == "Idle")
check("fresh install diagnostics", PROPS_OUT["Device Diagnostics"] == "No devices selected")
check("current version shown", PROPS_OUT["Current Version"] == DRIVER_VERSION)
check("fresh install humidity text", PROPS_OUT["Humidity"] == "Unavailable: no sensor selected")
advance(3600)
check("fresh install still idle after an hour", S() == "Idle" and #SENT == 0)
check("boots with empty PersistData", pcall(boot, nil, {}, true))
check("boots with partial PersistData", pcall(boot, nil, { ExhaustFanTimer = { shower = { endAt = "x" } } }, true))
check("boots with old PersistData", pcall(boot, nil, { ExhaustRunOn = { mode = "RUN_ON", countdownEnd = 5 } }, true))

-- 34. Updater reads releases.json for this repo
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

-- 35. Driver Hub: register, read-only diagnostics report, state
HUB_ID = 900
boot({ ["Humidity Sensor"] = "301" })
setSensor(5, "55")
setLight(101, 100) advance(1)
setLight(101, 0) advance(60)
local reg
for _, m in ipairs(HUB_SENT) do if m.cmd == "HUB_REGISTER" then reg = m end end
check("registers with hub", reg ~= nil)
local rep = DiagnosticsReport()
check("report has state", rep:find("State: Run%-on timer") ~= nil)
check("report has season and sensors", rep:find("Season: Warm") ~= nil and rep:find("Humidity: 55%%") ~= nil)
check("report has device diagnostics", rep:find("Shower: Shower Light %[101%]") ~= nil and rep:find("Exhaust: Exhaust Fan %[201%]") ~= nil
	and rep:find("Humidity sensor: Heat Pump %[301%] var=HUMIDITY") ~= nil)
check("report has recent activity", rep:find("run%-on 20:00") ~= nil)
check("report has settings", rep:find("Warm: Shower Run%-On %(minutes%): 20") ~= nil)
local found = false
for _, a in ipairs(HubReporter.cfg.actions) do if a.id == "diagnostics_report" and a.readonly then found = true end end
check("diagnostics_report action is read-only", found)
local st = HubReporter.cfg.state()
check("hub state", st.state == "Run-on timer" and st.exhaust_on == true and st.season == "Warm" and st.humidity == 55)
ExecuteCommand("LUA_ACTION", { ACTION = "TEST_OFF" }) advance(1)
check("normal actions still work with add-ons", not fanOn())
HUB_ID = nil

-- 36. Every property in driver.xml has a handler or is read-only / shared
local f2 = assert(io.open("src/timer/driver.xml")) local x = f2:read("*a") f2:close()
local missing = {}
local shared = { ["Current Version"] = 1, ["Server Version"] = 1, ["Available Versions"] = 1, ["Automatic Updates"] = 1, ["Stable Days"] = 1, ["Update Status"] = 1 }
local src = assert(io.open("src/timer/driver.lua")):read("*a")
for body in x:gmatch("<property>(.-)</property>") do
	local n = body:match("<name>(.-)</name>")
	local ty = body:match("<type>(.-)</type>")
	local ro = body:match("<readonly>true</readonly>")
	if ty ~= "LABEL" and not ro and not shared[n] then
		if not src:find('["' .. n .. '"]', 1, true) then missing[#missing + 1] = n end
	end
end
check("every writable property handled (" .. table.concat(missing, ", ") .. ")", #missing == 0)

-- 37. Settings the current choices leave unused are hidden (and come back)
boot({})
check("hide: auto-off time hidden while Manual Fan On Auto-Off is No", HIDDEN["Manual Fan On Auto-Off Time (minutes)"])
check("hide: no humidity sensor hides the humidity targets", HIDDEN["Warm: Shower Humidity Target (%)"] and HIDDEN["Cold: Shower Maximum Run-On (minutes)"] and HIDDEN["Humidity Variable"])
check("hide: auto season keeps outdoor limits and months", not HIDDEN["Cold Below (outdoor)"] and not HIDDEN["Cold Season Starts"])
check("hide: no sensors hides Sensor Timeout", HIDDEN["Sensor Timeout (hours)"])
setProperty("Manual Fan On Auto-Off", "Yes")
check("hide: auto-off time shown when turned on", not HIDDEN["Manual Fan On Auto-Off Time (minutes)"])
setProperty("Season Mode", "Always warm")
check("hide: always warm hides cold run times and outdoor settings", HIDDEN["Header Cold"] and HIDDEN["Cold: Shower Run-On (minutes)"]
	and HIDDEN["Cold Below (outdoor)"] and HIDDEN["Cold Season Ends"] and not HIDDEN["Warm: Shower Run-On (minutes)"])
setProperty("Season Mode", "By month")
check("hide: by month shows months and both seasons, hides outdoor limits", not HIDDEN["Cold Season Starts"]
	and not HIDDEN["Cold: Shower Run-On (minutes)"] and HIDDEN["Warm Above (outdoor)"] and HIDDEN["Outdoor Temperature Sensor"])
setProperty("Humidity Sensor", "301")
check("hide: humidity sensor shows targets, max run-on waits for a target", not HIDDEN["Warm: Shower Humidity Target (%)"]
	and HIDDEN["Warm: Shower Maximum Run-On (minutes)"] and not HIDDEN["Sensor Timeout (hours)"])
setProperty("Warm: Shower Humidity Target (%)", "60")
check("hide: target above 0 shows maximum run-on", not HIDDEN["Warm: Shower Maximum Run-On (minutes)"] and HIDDEN["Cold: Shower Maximum Run-On (minutes)"])
boot({ ["Season Mode"] = "Always cold", ["Manual Fan On Auto-Off"] = "Yes" })
check("hide: applied again after a restart or update", HIDDEN["Header Warm"] and not HIDDEN["Header Cold"]
	and not HIDDEN["Manual Fan On Auto-Off Time (minutes)"])
check("hide: Stable Days hidden while Automatic Updates is Off", HIDDEN["Stable Days"])
setProperty("Automatic Updates", "On")
check("hide: Stable Days shown with Automatic Updates On", not HIDDEN["Stable Days"])

summary()
