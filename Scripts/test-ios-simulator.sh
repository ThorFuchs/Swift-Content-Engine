#!/usr/bin/env bash
# Runs all tests on an iPhone simulator whose iOS version matches the SDK of the selected Xcode.
#
# The choice of the simulator and the serial run come from Scripts/test_ios_simulator.py of Swift-SQLite (Apache-2.0).
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

sdk="$(xcrun --sdk iphonesimulator --show-sdk-version)"
udid="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
version = "-".join(sys.argv[1].split(".")[:2])
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for device in devices:
        if runtime.endswith(".iOS-" + version) and device["name"].startswith("iPhone"):
            sys.exit(print(device["udid"]))
sys.exit("error: no iPhone simulator for iOS " + sys.argv[1])
' "$sdk")"
# Booting takes most of the machine, so the tests start once it is over.
xcrun simctl bootstatus "$udid" -b > /dev/null

# xcodebuild hands TEST_RUNNER_* to the tests without the prefix. A fresh simulator stalls when many tests start at once.
if ! TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1 xcodebuild test \
    -scheme Swift-Content-Engine-Package -destination "platform=iOS Simulator,id=$udid" -derivedDataPath "$work/derived" \
    -resultBundlePath "$work/tests.xcresult" -onlyUsePackageVersionsFromResolvedFile \
    -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO > "$work/log" 2>&1; then
  grep -E 'error:|✘|recorded an issue|Fatal' "$work/log" | head -40 || true
  tail -40 "$work/log"
  exit 1
fi
# A run without tests would succeed as well.
xcrun xcresulttool get test-results summary --path "$work/tests.xcresult" | python3 -c '
import json, sys
tests = json.load(sys.stdin)
print("iOS", sys.argv[1], "simulator:", tests["passedTests"], "of", tests["totalTestCount"], "tests passed")
sys.exit(not tests["passedTests"] or tests["passedTests"] != tests["totalTestCount"])
' "$sdk"
