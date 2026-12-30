#!/bin/sh
# Build the driver into c4z/<version>/ (version = DRIVER_VERSION in src/timer/driver.lua).
# Usage, from the repo root: sh tools/build.sh
set -e
V=$(sed -n 's/^DRIVER_VERSION = "\(.*\)"/\1/p' src/timer/driver.lua)
mkdir -p "c4z/$V"
OUT="c4z/$V/exhaust_fan_timer.c4z"
rm -f "$OUT"
(cd src/timer && zip -q -r -X "../../$OUT" driver.xml driver.lua hub_reporter.lua theory_updater.lua www -x '*.DS_Store')
echo "$OUT"
