#!/usr/bin/env bash
# The CA and XCTest bundle are scoped to this freshly-created CI simulator.
set -euo pipefail
test "${GITHUB_ACTIONS:-}" = true
test ! -e UITests/LocalFixture.plist
read -r model runtime < <(xcrun simctl list devices available --json | python3 -c '
import json, sys
options = [(d["deviceTypeIdentifier"], runtime)
    for runtime, devices in json.load(sys.stdin)["devices"].items() if ".iOS-" in runtime
    for d in devices if d["name"].startswith("iPhone")]
print(*options[0])')
device=$(xcrun simctl create "Aster-UITests-$GITHUB_RUN_ID" "$model" "$runtime")
out="$PWD/build/remote.xcresult"
screens="$PWD/build/remote-attachments"
mkdir -p "$PWD/build"
printf '%s\n' "$device" > "$PWD/build/simulator-udid"
cleanup() {
  rm -f UITests/LocalFixture.plist "$PWD/build/simulator-udid"
  if [[ -d $out ]]; then
    xcrun xcresulttool get test-results summary --path "$out" | python3 -c '
import json, sys
result = json.load(sys.stdin)
for failure in result.get("testFailures", []):
    print("Failed XCTest:", failure.get("testName"),str(failure.get("failureText",""))[:300])' || true
    xcrun xcresulttool export attachments --path "$out" --output-path "$screens" || true
    python3 - "$screens" <<'PY'
import json, sys, shutil
from pathlib import Path
root = Path(sys.argv[1])
manifest = root / "manifest.json"
if manifest.exists():
    for case in json.loads(manifest.read_text()):
        for item in case.get("attachments", []):
            name = item.get("suggestedHumanReadableName","")
            for label in ("board","library","thread","approval","terminal","opened","inbox","question","usage","agents","steering","agent-question","progress-plan","progress-done","failure","activity-failure"):
                if name.startswith("aster-"+label):
                    file = root / item["exportedFileName"]
                    if file.is_file() and file.read_bytes().startswith(b"\x89PNG"):
                        shutil.copyfile(file, label + ".png")
PY
  fi
  xcrun simctl shutdown "$device" || true
  xcrun simctl delete "$device" || true
}
trap cleanup EXIT
xcrun simctl bootstatus "$device" -b
bash smoke.sh "$device"
openssl x509 -in "$ASTER_TEST_CA" -outform der -out "$RUNNER_TEMP/aster-ca.der"
xcrun simctl keychain "$device" add-root-cert "$RUNNER_TEMP/aster-ca.der"
python3 - <<'PY'
import os, plistlib
with open("UITests/LocalFixture.plist", "xb") as dest:
    plistlib.dump({"origin": "https://localhost:" + os.environ["ASTER_TEST_PORT"],
                   "proof": os.environ["ASTER_PAIR_PROOF"]}, dest)
PY
xcodegen generate
xcode_timeouts=()
# Intel runners need ~400s for these long multi-screen flows; default 180s fails them.
if xcodebuild -help 2>&1 | grep -q -- '-default-test-execution-time-allowance'; then
  xcode_timeouts=(-test-timeouts-enabled YES -default-test-execution-time-allowance 540
    -maximum-test-execution-time-allowance 720)
elif xcodebuild -help 2>&1 | grep -q -- '-defaultTestExecutionTimeAllowance'; then
  xcode_timeouts=(-defaultTestExecutionTimeAllowance 540 -maximumTestExecutionTimeAllowance 720)
fi
xcodebuild test -project Aster.xcodeproj -scheme Aster -destination "platform=iOS Simulator,id=$device" \
  -parallel-testing-enabled NO -only-testing:AsterUITests -derivedDataPath build \
  "${xcode_timeouts[@]}" -resultBundlePath "$out"
