# Exhaust Fan Timer for Control4

A Control4 driver that runs bathroom exhaust fans from the lights in the room. Shower lights
start the fan at once; other lights start it after they have been on for a while. When the
lights go off the fan runs on, then turns off. Run times can change between a warm and a cold
season, chosen by an outdoor temperature sensor or the calendar, and an optional humidity
sensor can end a shower run once the room has dried out. It works entirely inside the Control4
system, with no cloud service or extra hardware.

> This driver is unofficial. It is not made, endorsed or supported by Snap One / Control4.

## Driver in this repo

| Driver | File | Type | Version | Status | What it does |
|---|---|---|---|---|---|
| Exhaust Fan Timer | `exhaust_fan_timer.c4z` | Device (own proxy, no connections) | 2027.01.01.2 | beta | Watches shower and clean air lights (and optional sensors) and switches exhaust devices on and off |

Status is the release status the updater sees in `releases.json` (beta, release candidate or stable). `python3 tools/readme_status.py` checks this table against it, and `--fix` updates it.

## Features

- **Shower lights**: the fan starts as soon as one goes on (optional start delay).
- **Clean air lights**: the other lights in the room start the fan only after they have been on
  for a set time, so a quick visit doesn't run the fan.
- **Run-on times**: after the lights go off the fan keeps running, then turns off. Shower and
  clean air lights have their own run-on; when both were on, the longer one wins. A light coming
  back on cancels the countdown and the fan stays on.
- **Warm and cold seasons**: each season has its own run-on, start delay and humidity settings.
  The season comes from an outdoor temperature sensor (with a dead band so it doesn't flip back
  and forth), from the calendar, or is fixed.
- **Humidity target** (optional): after a shower the fan keeps running until the room is back down
  to a target humidity, with a maximum run time as a backstop.
- **Any device as a sensor**: pick any device with a humidity or temperature variable (for example
  a Midea Thermostat), or type a device ID. Missing or stale readings never keep the fan on.
- **Presets** for different kinds of home (see Choosing a preset).
- **Respects people at the switch**: turning the fan off by hand cancels the countdown, and the
  driver won't turn it back on until a trigger light comes on again.
- **Manual Fan On Auto-Off** (optional): a fan turned on by hand with no lights asking for it is
  turned off after a set time.
- **Survives reboots**: running countdowns end at their original time after a controller restart.
- **Safety poll**: every 30 seconds the driver re-reads all device and sensor states.
- **Programming**: events, commands and variables (see below).
- **Diagnostics**: Device Diagnostics shows each selected light, fan and sensor with its watched
  variables and result; Recent Activity shows the last 12 actions with times.
- Debug Mode (turns itself off after 10 minutes)
- Automatic updates from this repo (see Updates below)
- Read-only Diagnostics Report for the Driver Hub agent, when it is installed

## Choosing a preset

Homes differ in how much bathroom humidity they want to get rid of, so the driver starts from a
preset. A preset only fills in the run-time settings; changing any of them afterwards switches
**Preset** to **Custom**.

| Preset | Suits | What it does |
|---|---|---|
| Standard - clear humidity all year (default) | Most homes: homes with a humidifier, humid or mild climates, or anywhere moisture in the bathroom is the main worry | Same all year. Shower: fan on at once, 20 min after the light goes off. Clean air: fan on after 5 min, 10 min after the lights go off. |
| Dry winter - keep humidity when cold | Homes with no humidifier where winter air gets very dry (for example homes heated by heat pumps or forced air), and homes that want to keep heated air in during cold weather | Warm season as Standard. Cold season: the shower run ends 1 min after the light goes off, or once a humidity sensor reads 60% or less (15 min at most). Clean air starts after 10 min and runs 3 min. Less warm, moist air sent outside means less heat lost and some of the shower's humidity kept. |
| Simple timer | Anyone who wants one fixed behaviour and no seasons | Always warm. Shower lights start the fan after 60 s, 15 min run-on; clean air after 5 min, 15 min run-on. |

If your home has a humidifier, or you never want humidity left behind, Standard is the one to use.
The cold-season settings are only for homes that would rather keep some moisture in winter.

## Sensors

Both sensors are optional.

- **Humidity**: used only for the shower humidity target. Pick the device in **Humidity Sensor**,
  or type any device's ID in **Humidity Device ID**. The driver picks a variable named HUMIDITY
  (or similar); choose another one in **Humidity Variable** if needed.
- **Outdoor temperature**: used by Season Mode Auto. The driver picks OUTDOOR_TEMP_C or
  OUTDOOR_TEMP_F to match **Temperature Scale**, then OUTDOOR_TEMP. Set Temperature Scale to the
  scale the sensor reports in; the Cold Below / Warm Above limits use the same scale.
- A reading is **unavailable** when the variable is empty or not a number, when humidity is outside
  0-100, or when it hasn't changed for **Sensor Timeout** hours (default 12). Then humidity falls
  back to the run-on time and the season falls back to the months.
- Midea Thermostat drivers from 2026.12.31.3 provide HUMIDITY (only on heads with a humidity
  sensor), OUTDOOR_TEMP_C and OUTDOOR_TEMP_F, and blank them when the unit is offline or its
  reading is old. A sensor in a nearby room only partly reflects the bathroom, which is why the
  humidity target always has a maximum run-on.

## Graphics

### Icons

![Composer icons used by this driver](docs/icons.png)

The driver has its own Composer icons (an exhaust fan with a timer badge, 16 and 32 px). It has no Navigator tile or page, so there are no tile icons or page previews.

Built from the published `.c4z` files with `python3 tools/icon_sheet.py`. Run it again after changing any icon.

## Tested equipment

Nothing has been confirmed on real hardware yet. This table will list
light and fan devices (model numbers) once they are confirmed.

| Trigger / exhaust device | Type | Driver version | Verified | Notes |
|---|---|---|---|---|
| (none confirmed yet) | | | | |

## Untested or partly tested

| Device / feature | Status | Notes |
|---|---|---|
| Control4 dimmers and switches (`light_v2` proxy) as triggers and exhaust devices | Untested | Passes the simulated tests |
| Older `light` proxy devices and outlet lights | Untested | Same variables (LIGHT_LEVEL 1001, LIGHT_STATE 1000) |
| Shower and clean air lights, run-ons, manual auto-off | Untested on hardware | Covered by the simulated tests |
| Seasons from an outdoor temperature sensor, humidity target | Untested on hardware | Covered by the simulated tests |
| Midea Thermostat as humidity / outdoor temperature sensor | Untested | Its HUMIDITY and OUTDOOR_TEMP_C / _F variables; most heads have no humidity sensor |
| Countdown resume after controller restart | Untested on hardware | Covered by the simulated tests |
| Updates from GitHub | Untested for this driver | Same updater as the other THEORY drivers |

## Known limitations

- Exhaust devices are sent plain `ON` / `OFF`, so they must be light-type devices (a fan on a
  Control4 switch, dimmer or outlet). Fan proxy devices with speeds are not supported.
- Light state is read from the light proxy's LIGHT_LEVEL and LIGHT_STATE variables. A third-party
  light driver that doesn't provide either shows UNKNOWN in Device Diagnostics and is ignored.
- A humidity sensor only ends a shower run early; humidity alone never starts the fan.
- 2026.12.31.3 replaced Trigger Lights, Fan Start Delay and Run-On Time with new settings. Composer
  may keep showing the old properties after an update until the driver is deleted and added again;
  they no longer do anything.

## Requirements

- A Control4 controller on OS 3.x or later (OS 4.2 or later for the Driver Hub version tool)
- The trigger lights and the fan on Control4 light-type devices (switch, dimmer, outlet light)

## Installation

1. Download `exhaust_fan_timer.c4z` from the [`c4z/`](c4z/) folder (newest date).
2. In Composer Pro, add it to the room like any other driver. It needs no connections or bindings.
3. Pick a **Preset** (see Choosing a preset).
4. In **Shower Lights**, pick the shower or tub light(s); in **Clean Air Lights**, the other lights (optional).
5. In **Exhaust Devices**, pick the fan switch(es).
6. Optional: pick the humidity and outdoor temperature sensors and set **Temperature Scale**.
7. Check **Device Diagnostics**: every device should show ON or OFF (not UNKNOWN), and each sensor a reading.

## Properties

| Group | Property | Notes |
|---|---|---|
| General | Automation Enabled | Yes / No. Commands still work when No. |
| | Preset | Standard / Dry winter / Simple timer / Custom. |
| | Minimum Level Counted As On (%) | Default 1. Ignore a dim night light by raising it. |
| Shower Lights | Shower Lights, Shower Start Delay (seconds) | Default delay 0. |
| Clean Air Lights | Clean Air Lights | Multi-select. |
| Exhaust Devices | Exhaust Devices | Multi-select. |
| | Manual Fan On Auto-Off / Time (minutes) | Default No / 30. |
| Season | Season Mode | Auto (outdoor temperature) / By month / Always warm / Always cold. |
| | Temperature Scale, Cold Below, Warm Above | Default Celsius, 10, 15. |
| | Cold Season Starts / Ends | Default November / March (used by By month and as the fallback). |
| | Season | Read-only: current season and why. |
| Warm / Cold Season Run Times | Shower Run-On, Shower Humidity Target (%), Shower Maximum Run-On, Clean Air Start Delay, Clean Air Run-On | One set per season. Humidity target 0 = not used. |
| Sensors | Humidity Sensor / Device ID / Variable, Outdoor Temperature Sensor / Device ID / Variable, Sensor Timeout (hours) | All optional. |
| Status | State, Time Remaining, Lights Currently On, Humidity, Outdoor Temperature | Read-only. |
| Diagnostics | Device Diagnostics, Recent Activity, Debug Mode | Debug Mode turns itself off after 10 minutes. |
| Updates | Current Version, Server Version, Available Versions, Automatic Updates, Stable Days, Update Status | See Updates. |

The Documentation tab in Composer explains every property in full.

## Programming

- **Events**: Exhaust Turned On, Run-On Timer Started, Exhaust Turned Off, Run-On Timer Cancelled, Season Changed
- **Commands**: Enable Automation, Disable Automation, Turn Exhaust On, Start Run-On Timer,
  Turn Exhaust Off Now, Cancel Run-On Timer, Set Run-On Time (current season's shower run-on), Set Season Mode
- **Variables**: STATE, SEASON, HUMIDITY (string), TIME_REMAINING (seconds), LIGHTS_ON, EXHAUST_ON, AUTOMATION_ENABLED (bool)
- **Actions tab**: Refresh Devices, Test: Turn Exhaust On, Test: Turn Exhaust Off, Check for Updates,
  Install Selected Version, Update to Latest Stable

## Updates

The driver checks this repo for new releases. **Server Version** shows the newest stable release;
**Available Versions** lists every newer release (beta, release candidate or stable) and installs
the one you pick with **Install Selected Version**. **Automatic Updates** (off by default) installs
stable releases between 2 and 5 AM once they have been stable for **Stable Days**; releases marked
critical install right away. Release notes and statuses are in [`releases.json`](releases.json).

Versions are dates: `2026.12.31.3` is the third build of 31 December 2026 (driver.xml
`<version>` 2026123103).

## Driver Hub

If the THEORY Driver Hub agent is installed, the driver registers with it, sends its activity and
debug lines while the hub is listening, and offers one read-only action:

- **Diagnostics Report** (`diagnostics_report`): state, time remaining, season, sensor readings,
  settings, Device Diagnostics and Recent Activity.

## Adding support for another device

- `src/timer/driver.lua`, `discoverVars()`: how a device's level and state variables are found
  (by name, then the standard ids 1001 and 1000).
- `isOn()`: how a level or state value becomes ON or OFF.
- `exhaustOn()` / `exhaustOff()`: the commands sent to the fan.
- `PREFER` in `driver.lua`: the variable names the sensor pickers look for first. Add a sensor
  driver's variable name there so it is picked automatically.
- `PRESETS`: the preset values (in the order of `PRESET_PROPS`).

To report a device that doesn't work:

1. Turn on Debug Mode and press **Refresh Devices**.
2. Copy the **Device Diagnostics** text and the Lua output.
3. Open an issue with the device's model number and driver, what you expected, and that text.

## Reporting problems

Open an issue with: driver version, Control4 OS version, the trigger and fan device models, what
you expected, what happened, Device Diagnostics, Recent Activity, and the Lua output with Debug
Mode on. Remove anything personal (names, IP addresses) before posting.

## Building from source

```
sh tools/build.sh          # writes c4z/<version>/exhaust_fan_timer.c4z
```

Simulated tests (Lua 5.1, run from the repo root): `lua5.1 src/test/tests.lua`

New release: bump `DRIVER_VERSION` in `src/timer/driver.lua`, `<version>` and `<modified>` in
`src/timer/driver.xml`, build, then
`python3 tools/releases.py add --manifest releases.json --release <version> --status beta --url-base https://raw.githubusercontent.com/theoryav/control4-exhaust-fan-timer/main/c4z/<version> c4z/<version>/exhaust_fan_timer.c4z`.

Documentation: each driver's Documentation tab (`src/<driver>/www/documentation.html`) is made by `python3 tools/docgen.py` from `src/<driver>/doc.yaml`, driver.xml and driver.lua. Edit doc.yaml, not the HTML. Run `python3 tools/docgen.py --check` before every build: it fails if any property, action, command, event, variable or connection is not documented, or if the version history doesn't match the driver's version.

## Version history

| Version | Date | Notes |
|---|---|---|
| 2027.01.01.1 | 2027-01-01 | Settings the current choices leave unused are hidden in Composer (auto-off time, outdoor limits, months, the unused season's run times, humidity settings without a sensor) and come back when they matter. Stable Days hidden while Automatic Updates is Off. |
| 2026.12.31.3 | 2026-12-31 | Shower and clean air lights as separate triggers; warm and cold season run times (season from an outdoor temperature sensor, the months, or fixed); optional humidity target with a maximum run-on; presets; any device as the humidity or outdoor temperature sensor. Replaces Trigger Lights, Fan Start Delay and Run-On Time. |
| 2026.12.31.2 | 2026-12-31 | Documentation tab rewritten in the shared layout, with every property, action, command, event and variable explained. No changes to how the driver works. |
| 2026.12.31.1 | 2026-12-31 | Own Composer icons. No changes to how the driver works. |
| 2027.01.01.2 | 2026-12-30 | File renamed to `exhaust_fan_timer.c4z` (display name unchanged). |
| 2026.12.30.1 | 2026-12-30 | Withdrawn (published as `Exhaust Fan Timer.c4z`). Date-based versions, updates from GitHub, Driver Hub Diagnostics Report. Driver Version property replaced by Current Version. |
| 4 | 2026-12-30 | Debug Mode turns itself off after 10 minutes. |
| 3 | 2026-10-21 | Fan Start Delay (default 60 s) replaces Turn-On Delay; the fan always runs on for the Run-On Time after the lights go off. |
| 2 | 2026-10-21 | Renamed to Exhaust Fan Timer. |
| 1 | 2026-10-21 | First version. |

## Licence

Copyright (c) 2026-2027 Steven Stogrin and THEORY. Released under the MIT licence, see [LICENSE](LICENSE): anyone may use, change, share or sell this code, as long as the copyright and licence notice stay with it. It comes with no warranty.
