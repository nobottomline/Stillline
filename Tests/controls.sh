#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/Controls"
xcodegen generate
if [[ -z "${SIMULATOR_UDID:-}" ]]; then
    selection=$(xcrun simctl list runtimes -j | python3 -c '
import json, os, sys
runtimes = [r for r in json.load(sys.stdin)["runtimes"]
            if r["isAvailable"] and r["identifier"].split(".")[-1].startswith("iOS-")
            and int(r["version"].split(".")[0]) >= 17]
if not runtimes:
    sys.exit("Install an iOS simulator runtime (17 or later).")
requested = os.environ.get("SIMULATOR_DEVICE", "").strip()
preferred = [requested] if requested else [
    "com.apple.CoreSimulator.SimDeviceType.iPhone-16",
    "com.apple.CoreSimulator.SimDeviceType.iPad-10th-generation",
]
candidates = []
for r in runtimes:
    ver = tuple(map(int, r["version"].split(".")))
    devices = [d["identifier"] for d in r["supportedDeviceTypes"]
               if ".iPhone" in d["identifier"] or ".iPad" in d["identifier"]]
    if not devices:
        continue
    chosen = next((p for p in preferred if p in devices), None)
    if requested and not chosen:
        continue
    rank = 0 if chosen else 1
    device = chosen or sorted(devices)[-1]
    candidates.append(((rank == 0, ver[0] == 18, ver), r["identifier"], device))
if not candidates:
    if requested:
        sys.exit(f"Requested simulator device type not available on iOS 17+ runtimes: {requested}")
    sys.exit("Available iOS 17+ simulator runtimes have no supported iPhone or iPad device types.")
_, runtime, device = max(candidates, key=lambda c: c[0])
print(runtime)
print(device)')
    runtime=$(printf '%s\n' "$selection" | sed -n '1p')
    device=$(printf '%s\n' "$selection" | sed -n '2p')
    echo "Using simulator runtime $runtime ($device)"
    SIMULATOR_UDID=$(xcrun simctl create StilllineTests "$device" "$runtime")
    trap 'xcrun simctl delete "$SIMULATOR_UDID" || echo "Warning: failed to delete simulator $SIMULATOR_UDID" >&2' EXIT
fi
xcodebuild -project StilllineTests.xcodeproj -scheme Controls \
    -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
    -derivedDataPath ../../.build/Controls -parallel-testing-enabled NO test
