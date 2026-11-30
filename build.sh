#!/bin/bash
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
cd "$project_dir"
output_dir="$project_dir/build"
short_version=2.0
bundle_version=2
minimum_system_version=13.0
release_build=0
swift_flags=()
diagnostics=("$project_dir/Sources/UIDiagnostics.swift")
if [[ $# -eq 2 && $1 == --release && $2 =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
    output_dir="$output_dir/release"
    short_version=$2
    bundle_version=$2
    minimum_system_version=26.0
    release_build=1
    swift_flags=(-D NIGHTLOCK_RELEASE -target arm64-apple-macosx26.0)
    diagnostics=()
elif (( $# != 0 )); then
    printf 'Usage: %s [--release MAJOR.MINOR.PATCH]\n' "$0" >&2
    exit 2
fi
if (( ! release_build )); then
    /bin/bash "$project_dir/packaging/prepare-python.sh"
fi
mkdir -p "$output_dir"
staging_dir="$(/usr/bin/mktemp -d "$output_dir/.nightlock-app.XXXXXXXX")"
trap 'rm -rf -- "$staging_dir"' EXIT
app_dir="$staging_dir/NightLock.app"
mkdir -p "$app_dir/Contents/MacOS"
/usr/bin/xcrun swiftc -swift-version 5 -O ${swift_flags[@]+"${swift_flags[@]}"} \
    "$project_dir/Sources/Schedule.swift" "$project_dir/Sources/ShieldLifecycle.swift" \
    "$project_dir/Sources/KeyboardGate.swift" \
    "$project_dir/Sources/Dashboard.swift" \
    "$project_dir/Sources/CircularTime.swift" "$project_dir/Sources/ScheduleDial.swift" \
    "$project_dir/Sources/Preferences.swift" \
    "$project_dir/Sources/PermissionRepair.swift" \
    "$project_dir/Sources/Pairing.swift" "$project_dir/Sources/ServiceBootstrap.swift" \
    "$project_dir/Sources/ShieldDesign.swift" \
    "$project_dir/Sources/ASCIIAnimations.swift" "$project_dir/Sources/ASCIICosmicMotion.swift" \
    "$project_dir/Sources/ASCIIOrganicMotion.swift" "$project_dir/Sources/ASCIIPlanetaryMotion.swift" \
    "$project_dir/Sources/ShieldAnimationPicker.swift" \
    ${diagnostics[@]+"${diagnostics[@]}"} \
    "$project_dir/Sources/NightLock.swift" -o "$app_dir/Contents/MacOS/NightLock"
/usr/bin/python3 - "$app_dir/Contents/Info.plist" "$short_version" "$bundle_version" \
    "$minimum_system_version" "$release_build" <<'PY'
import hashlib,plistlib,sys
from pathlib import Path
build_id=hashlib.sha256((Path(sys.argv[1]).parent/'MacOS/NightLock').read_bytes()).hexdigest()
with open(sys.argv[1],'wb') as f:
    plistlib.dump(dict(CFBundleIdentifier='local.nightlock.app', CFBundleName='NightLock',
        CFBundleDisplayName='NightLock', CFBundleExecutable='NightLock', CFBundlePackageType='APPL',
        CFBundleIconFile='NightLock.icns',
        CFBundleShortVersionString=sys.argv[2], CFBundleVersion=sys.argv[3], LSUIElement=True,
        NSHighResolutionCapable=True, LSMinimumSystemVersion=sys.argv[4],
        NSAccessibilityUsageDescription='NightLock temporarily filters keys only during the nightly shield.',
        NightLockBuildID=build_id, NightLockServiceBootstrap=sys.argv[5] == '1'),f)
PY
mkdir -p "$app_dir/Contents/Resources"
cp "$project_dir/Resources/Localizations.json" "$app_dir/Contents/Resources/Localizations.json"
cp "$project_dir/Resources/NightLock.icns" "$app_dir/Contents/Resources/NightLock.icns"
if (( release_build )); then
    service_dir="$app_dir/Contents/Resources/Service"
    mkdir -p "$service_dir"
    /bin/bash "$project_dir/packaging/prepare-python.sh" "$service_dir/python"
    "$service_dir/python/bin/python3" -BI -c 'import ctypes, hashlib, plistlib, zoneinfo'
    for helper in core.py runtime.py daemon.py manage.py schedule_plan.py; do
        /usr/bin/install -m 644 "$project_dir/$helper" "$service_dir/$helper"
    done
    /usr/bin/install -m 644 "$project_dir/packaging/bootstrap.py" "$service_dir/bootstrap.py"
fi
/usr/bin/codesign --force --sign - --options runtime "$app_dir"
/usr/bin/codesign --verify --strict "$app_dir"
rm -rf -- "$output_dir/NightLock.app"
mv -- "$app_dir" "$output_dir/NightLock.app"
app_dir="$output_dir/NightLock.app"
if (( release_build )); then
    exit 0
fi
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
