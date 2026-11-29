#!/bin/bash
set -euo pipefail
if (( $# != 1 )); then
    printf 'Usage: %s MAJOR.MINOR.PATCH\n' "$0" >&2
    exit 2
fi

umask 022
export COPYFILE_DISABLE=1
packaging_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
project_dir="$(dirname -- "$packaging_dir")"
version=$1
"$project_dir/build.sh" --release "$version"

release_dir="$project_dir/build/release"
app="$release_dir/NightLock.app"
stage="$(/usr/bin/mktemp -d "$release_dir/.nightlock-dmg.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/payload" "$stage/scripts/build" "$stage/image"
/usr/bin/ditto "$app" "$stage/payload/NightLock.app"
# Root-owned script resources provide a trusted copy for the internal helper.
/usr/bin/ditto "$stage/payload/NightLock.app" "$stage/scripts/build/NightLock.app"
/bin/bash "$packaging_dir/prepare-python.sh" "$stage/scripts/build/python"
"$stage/scripts/build/python/bin/python3" -BI -c 'import ctypes, hashlib, plistlib, zoneinfo'
payload_version="$(/usr/bin/plutil -extract CFBundleVersion raw "$stage/payload/NightLock.app/Contents/Info.plist")"
if [[ $payload_version != "$version" ]]; then
    printf 'Built app version %s does not match package version %s.\n' "$payload_version" "$version" >&2
    exit 1
fi
for helper in core.py runtime.py daemon.py manage.py schedule_plan.py; do
    /usr/bin/install -m 644 "$project_dir/$helper" "$stage/scripts/$helper"
done
for hook in preinstall postinstall; do
    /usr/bin/install -m 755 "$packaging_dir/scripts/$hook" "$stage/scripts/$hook"
done
/usr/bin/install -m 644 "$packaging_dir/scripts/package_install.py" "$stage/scripts/package_install.py"

/usr/bin/pkgbuild --root "$stage/payload" --component-plist "$packaging_dir/components.plist" \
    --scripts "$stage/scripts" --identifier local.nightlock.pkg --version "$version" \
    --install-location /Applications "$stage/NightLock-component.pkg"
/usr/bin/productbuild --distribution "$packaging_dir/Distribution.xml" --package-path "$stage" \
    --identifier local.nightlock.installer --version "$version" "$stage/image/NightLock.pkg"
/usr/bin/install -m 644 "$packaging_dir/Read Me.txt" "$stage/image/Read Me.txt"
/usr/bin/hdiutil create -volname 'NightLock' -srcfolder "$stage/image" \
    -format UDZO -fs 'HFS+' "$stage/NightLock.dmg"
/usr/bin/hdiutil verify "$stage/NightLock.dmg"

image="$project_dir/build/NightLock-$version.dmg"
mv -f -- "$stage/NightLock.dmg" "$image"
/usr/bin/shasum -a 256 "$image"
