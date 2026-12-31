# Exhaust Fan Timer for Control4

A Control4 driver that runs exhaust fans (for example a bathroom fan) from the lights in the
same room. When a chosen light has been on for a short delay, the fan turns on. When all the
chosen lights are off, the fan keeps running for a run-on time and then turns off. It works
entirely inside the Control4 system, with no cloud service or extra hardware.

> This driver is unofficial. It is not made, endorsed or supported by Snap One / Control4.

## Driver in this repo

| Driver | File | Type | Version | What it does |
|---|---|---|---|---|
| Exhaust Fan Timer | `exhaust_fan_timer.c4z` | Device (own proxy, no connections) | 2026.12.31.2 | Watches trigger lights and switches exhaust devices on and off |

## Features

- **Trigger lights**: pick any number of dimmers, switches or outlet lights. Any one of them on
  (at or above a minimum level) counts as "in use".
- **Fan start delay** (default 60 seconds): a quick trip into the room doesn't start the fan.
  If the lights go off before the delay ends, the fan never starts.
- **Run-on time** (default 15 minutes): after the last trigger light goes off, the fan keeps
  running, then turns off. A trigger light coming back on cancels the countdown and the fan
  stays on.
- **Respects people at the switch**: turning the fan off by hand cancels the countdown, and the
  driver won't turn it back on until a trigger light comes on again. A fan turned off by hand
  while the lights are on is left off.
- **Manual Fan On Auto-Off** (optional): a fan turned on by hand with no trigger lights on is
  turned off after a set time.
- **Survives reboots**: a running countdown ends at its original time after a controller restart.
- **Safety poll**: every 30 seconds the driver re-reads all device states in case a change was
  missed.
- **Programming**: events, commands and variables (see below).
- **Diagnostics**: Device Diagnostics shows each selected device, the variables being watched and
  the ON/OFF result; Recent Activity shows the last 12 actions with times.
- Debug Mode (turns itself off after 10 minutes)
- Automatic updates from this repo (see Updates below)
- Read-only Diagnostics Report for the Driver Hub agent, when it is installed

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
| Fan start delay, run-on, manual auto-off | Untested on hardware | Covered by the simulated tests |
| Countdown resume after controller restart | Untested on hardware | Covered by the simulated tests |
| Updates from GitHub | Untested for this driver | Same updater as the other THEORY drivers |

## Known limitations

- Exhaust devices are sent plain `ON` / `OFF`, so they must be light-type devices (a fan on a
  Control4 switch, dimmer or outlet). Fan proxy devices with speeds are not supported.
- Light state is read from the light proxy's LIGHT_LEVEL and LIGHT_STATE variables. A third-party
  light driver that doesn't provide either shows UNKNOWN in Device Diagnostics and is ignored.
- Removing or renaming properties in a future version may need the driver to be deleted and added
  again in Composer.

## Requirements

- A Control4 controller on OS 3.x or later (OS 4.2 or later for the Driver Hub version tool)
- The trigger lights and the fan on Control4 light-type devices (switch, dimmer, outlet light)

## Installation

1. Download `exhaust_fan_timer.c4z` from the [`c4z/`](c4z/) folder (newest date).
2. In Composer Pro, add it to the room like any other driver. It needs no connections or bindings.
3. In **Trigger Lights**, pick the lights to watch.
4. In **Exhaust Devices**, pick the fan switch(es).
5. Set **Fan Start Delay** and **Run-On Time**, then check **Device Diagnostics**: every device
   should show ON or OFF, not UNKNOWN.

## Properties

| Group | Property | Notes |
|---|---|---|
| General | Automation Enabled | Yes / No. Commands still work when No. |
| Trigger Lights | Trigger Lights | Multi-select. |
| | Minimum Level Counted As On (%) | Default 1. Ignore a dim night light by raising it. |
| | Fan Start Delay (seconds) | Default 60. 0 = start at once. |
| Exhaust Devices | Exhaust Devices | Multi-select. |
| | Run-On Time (minutes) | Default 15. 0 = off as soon as the lights are off. |
| | Manual Fan On Auto-Off / Time (minutes) | Default No / 30. |
| Status | State, Time Remaining, Lights Currently On | Read-only. |
| Diagnostics | Device Diagnostics, Recent Activity, Debug Mode | Debug Mode turns itself off after 10 minutes. |
| Updates | Current Version, Server Version, Available Versions, Automatic Updates, Stable Days, Update Status | See Updates. |

## Programming

- **Events**: Exhaust Turned On, Run-On Timer Started, Exhaust Turned Off, Run-On Timer Cancelled
- **Commands**: Enable Automation, Disable Automation, Turn Exhaust On, Start Run-On Timer,
  Turn Exhaust Off Now, Cancel Run-On Timer, Set Run-On Time (minutes)
- **Variables**: STATE (string), TIME_REMAINING (seconds), LIGHTS_ON, EXHAUST_ON, AUTOMATION_ENABLED (bool)
- **Actions tab**: Refresh Devices, Test: Turn Exhaust On, Test: Turn Exhaust Off, Check for Updates,
  Install Selected Version, Update to Latest Stable

## Updates

The driver checks this repo for new releases. **Server Version** shows the newest stable release;
**Available Versions** lists every newer release (beta, release candidate or stable) and installs
the one you pick with **Install Selected Version**. **Automatic Updates** (off by default) installs
stable releases between 2 and 5 AM once they have been stable for **Stable Days**; releases marked
critical install right away. Release notes and statuses are in [`releases.json`](releases.json).

Versions are dates: `2026.12.31.1` is the first build of 31 December 2026 (driver.xml
`<version>` 2026123101).

## Driver Hub

If the THEORY Driver Hub agent is installed, the driver registers with it, sends its activity and
debug lines while the hub is listening, and offers one read-only action:

- **Diagnostics Report** (`diagnostics_report`): state, time remaining, settings, Device Diagnostics
  and Recent Activity.

## Adding support for another device

- `src/timer/driver.lua`, `discoverVars()`: how a device's level and state variables are found
  (by name, then the standard ids 1001 and 1000).
- `isOn()`: how a level or state value becomes ON or OFF.
- `exhaustOn()` / `exhaustOff()`: the commands sent to the fan.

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
| 2026.12.31.2 | 2026-12-31 | Documentation tab rewritten in the shared layout, with every property, action, command, event and variable explained. No changes to how the driver works. |
| 2026.12.31.1 | 2026-12-31 | Own Composer icons. No changes to how the driver works. |
| 2026.12.30.2 | 2026-12-30 | File renamed to `exhaust_fan_timer.c4z` (display name unchanged). |
| 2026.12.30.1 | 2026-12-30 | Withdrawn (published as `Exhaust Fan Timer.c4z`). Date-based versions, updates from GitHub, Driver Hub Diagnostics Report. Driver Version property replaced by Current Version. |
| 4 | 2026-12-30 | Debug Mode turns itself off after 10 minutes. |
| 3 | 2026-10-21 | Fan Start Delay (default 60 s) replaces Turn-On Delay; the fan always runs on for the Run-On Time after the lights go off. |
| 2 | 2026-10-21 | Renamed to Exhaust Fan Timer. |
| 1 | 2026-10-21 | First version. |

## Licence

Copyright 2026 THEORY. All rights reserved.
