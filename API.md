# Exhaust Fan Timer API reference

Endpoint notes for the Exhaust Fan Timer driver. Last updated 2027-01-01.
This driver has no cloud or network connection. Everything it reads and sends stays inside the Control4 controller. This file lists those interfaces.

**Used**: the driver uses it today. **Confirmed**: seen working on real equipment. Nothing is confirmed on real equipment yet (see the README); all of the below is covered by the test suite only.

## Transport

- Control4 Director calls only: device variables (read and watched), `SendToDevice` commands, and the driver's own variables and events. No HTTP, no sockets, no bindings (`<connections>` is empty).

## What it reads

### Light and fan state (the lights picked in Shower Lights, Clean Air Lights and Exhaust Devices)
- `C4:GetDeviceVariables(id)` to find the variable named `LIGHT_LEVEL` / `LEVEL` (0 to 100) or `LIGHT_STATE` / `STATE` (on/off). Falls back to the standard light proxy ids **1001** (level) and **1000** (state).
- `C4:RegisterVariableListener(id, varId)` so changes arrive in `OnWatchedVariableChanged`; a level at or above **Minimum Level Counted As On (%)** counts as on.
- Used: yes. Simulated.

### Sensors (Humidity Sensor and Outdoor Temperature device properties)
- The driver lists the chosen device's variables and picks one by name, unless a variable is chosen by hand:
  - Humidity: `HUMIDITY`, `RELATIVE_HUMIDITY`, `INDOOR_HUMIDITY`, `HUMIDITY_LEVEL`, then any name containing HUMIDITY.
  - Outdoor temperature (Celsius scale): `OUTDOOR_TEMP_C`, `OUTDOOR_TEMPERATURE_C`, `OUTDOOR_TEMP`, `OUTDOOR_TEMPERATURE`, `TEMPERATURE_C`, `TEMPERATURE`, `TEMP`. Fahrenheit scale prefers the `_F` names.
- It watches the variable (and reads it again on a timer). The Midea Thermostat publishes `OUTDOOR_TEMP_C`, `OUTDOOR_TEMP_F` and `HUMIDITY` for this use; empty means missing or stale.
- Used: yes. Simulated.

## What it sends

| Call | Target | Meaning | Used |
|---|---|---|---|
| `C4:SendToDevice(id, "ON", {})` | each Exhaust Device | Turn the fan on | yes |
| `C4:SendToDevice(id, "OFF", {})` | each Exhaust Device | Turn the fan off when the run-on ends | yes |

## What it publishes

Variables: `STATE` (Idle, Waiting (start delay), Exhaust on (lights on), Run-on timer, Run-on until humidity drops, Manual auto-off timer, Fan turned off by hand), `TIME_REMAINING` (seconds), `LIGHTS_ON`, `EXHAUST_ON`, `AUTOMATION_ENABLED`, `SEASON` (Warm/Cold), `HUMIDITY` (the reading in use, empty when none).

Events: `Exhaust Turned On`, `Exhaust Turned Off`, `Run-On Timer Started`, `Run-On Timer Cancelled`, `Season Changed`.

## Driver Hub and updates

- hub_reporter add-on: `HUB_*` messages to the Driver Hub (see the Driver Hub repo's API.md).
- theory_updater add-on: reads `releases.json` and the `.c4z` from this repo on raw.githubusercontent.com, checked by sha256.
