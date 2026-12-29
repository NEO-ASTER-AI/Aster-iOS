#!/usr/bin/env bash
# Check appearances before granting the private test CA to a fresh CI simulator.
set -euo pipefail
test "${GITHUB_ACTIONS:-}" = true
device=${1:?Expected the temporary simulator UUID}
[[ $device =~ ^[0-9A-Fa-f-]{36}$ ]]
bundle=io.github.neoasterai.aster
xcrun simctl install "$device" build/Build/Products/Debug-iphonesimulator/Aster.app
xcrun simctl ui "$device" appearance light
xcrun simctl launch "$device" "$bundle"
sleep 5
xcrun simctl io "$device" screenshot login.png
xcrun simctl ui "$device" appearance dark
sleep 2
xcrun simctl io "$device" screenshot dark.png
xcrun simctl spawn "$device" launchctl list | grep -F "$bundle"
xcrun simctl ui "$device" appearance light
xcrun simctl terminate "$device" "$bundle"
