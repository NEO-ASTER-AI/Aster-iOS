#!/usr/bin/env bash
# Select an available simulator from this runner's Xcode installation.
set -euo pipefail
device=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
phones = [device for runtime, devices in json.load(sys.stdin)["devices"].items()
          if ".iOS-" in runtime for device in devices if device["name"].startswith("iPhone")]
print(phones[0]["udid"])')
xcrun simctl bootstatus "$device" -b
trap 'xcrun simctl shutdown "$device" || true' EXIT
xcrun simctl install "$device" build/Build/Products/Debug-iphonesimulator/Aster.app
xcrun simctl launch "$device" io.github.neoasterai.aster
sleep 5
xcrun simctl io "$device" screenshot login.png
xcrun simctl ui "$device" appearance dark
sleep 2
xcrun simctl io "$device" screenshot dark.png
xcrun simctl spawn "$device" launchctl list | grep io.github.neoasterai.aster
