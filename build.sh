#!/bin/bash
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
cd "$project_dir"
app_dir="$project_dir/build/NightLock.app"
mkdir -p "$app_dir/Contents/MacOS"
/usr/bin/xcrun swiftc -swift-version 5 -O \
    "$project_dir/Sources/Schedule.swift" "$project_dir/Sources/ShieldLifecycle.swift" \
    "$project_dir/Sources/KeyboardGate.swift" \
    "$project_dir/Sources/Dashboard.swift" \
    "$project_dir/Sources/CircularTime.swift" "$project_dir/Sources/ScheduleDial.swift" \
    "$project_dir/Sources/Preferences.swift" \
    "$project_dir/Sources/PermissionRepair.swift" \
    "$project_dir/Sources/Pairing.swift" \
    "$project_dir/Sources/ShieldDesign.swift" \
    "$project_dir/Sources/ASCIIAnimations.swift" "$project_dir/Sources/ASCIICosmicMotion.swift" \
    "$project_dir/Sources/ASCIIOrganicMotion.swift" "$project_dir/Sources/ASCIIPlanetaryMotion.swift" \
    "$project_dir/Sources/ShieldAnimationPicker.swift" \
    "$project_dir/Sources/UIDiagnostics.swift" \
    "$project_dir/Sources/NightLock.swift" -o "$app_dir/Contents/MacOS/NightLock"
/usr/bin/python3 - "$app_dir/Contents/Info.plist" <<'PY'
import hashlib,plistlib,sys
from pathlib import Path
build_id=hashlib.sha256((Path(sys.argv[1]).parent/'MacOS/NightLock').read_bytes()).hexdigest()
with open(sys.argv[1],'wb') as f:
    plistlib.dump(dict(CFBundleIdentifier='local.nightlock.app', CFBundleName='NightLock',
        CFBundleDisplayName='NightLock', CFBundleExecutable='NightLock', CFBundlePackageType='APPL',
        CFBundleShortVersionString='2.0', CFBundleVersion='2', LSUIElement=True,
        NSHighResolutionCapable=True, LSMinimumSystemVersion='13.0',
        NSAccessibilityUsageDescription='NightLock temporarily filters keys only during the nightly shield.',
        NightLockBuildID=build_id),f)
PY
mkdir -p "$app_dir/Contents/Resources"
cp "$project_dir/Resources/Localizations.json" "$app_dir/Contents/Resources/Localizations.json"
/usr/bin/codesign --force --sign - --options runtime "$app_dir"
/usr/bin/codesign --verify --strict "$app_dir"
/usr/bin/xcrun swiftc -swift-version 5 "$project_dir/Sources/Schedule.swift" \
    "$project_dir/Tests/ScheduleTests.swift" -o "$project_dir/build/schedule-tests"
"$project_dir/build/schedule-tests"
/usr/bin/xcrun swiftc -swift-version 5 "$project_dir/Sources/ShieldLifecycle.swift" \
    "$project_dir/Tests/ShieldLifecycleTests.swift" -o "$project_dir/build/shield-lifecycle-tests"
"$project_dir/build/shield-lifecycle-tests"
/usr/bin/xcrun swiftc -swift-version 5 "$project_dir/Sources/CircularTime.swift" \
    "$project_dir/Tests/CircularTimeTests.swift" -o "$project_dir/build/circular-time-tests"
"$project_dir/build/circular-time-tests"
/usr/bin/python3 -m unittest discover -s "$project_dir/Tests" -p 'test_*.py' -v
"$app_dir/Contents/MacOS/NightLock" --check
"$app_dir/Contents/MacOS/NightLock" --self-test-ui
