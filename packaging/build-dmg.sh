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
mkdir -p "$stage/image"
/usr/bin/ditto "$app" "$stage/image/NightLock.app"
/usr/bin/codesign --verify --strict "$stage/image/NightLock.app"
app_version="$(/usr/bin/plutil -extract CFBundleVersion raw "$stage/image/NightLock.app/Contents/Info.plist")"
if [[ $app_version != "$version" ]]; then
    printf 'Built app version %s does not match image version %s.\n' "$app_version" "$version" >&2
    exit 1
fi
/bin/ln -s /Applications "$stage/image/Applications"
/usr/bin/install -m 644 "$packaging_dir/Read Me.txt" "$stage/image/Read Me.txt"
/usr/bin/hdiutil create -volname 'NightLock' -srcfolder "$stage/image" \
    -format UDZO -fs 'HFS+' "$stage/NightLock.dmg"
/usr/bin/hdiutil verify "$stage/NightLock.dmg"

image="$project_dir/build/NightLock-$version.dmg"
mv -f -- "$stage/NightLock.dmg" "$image"
/usr/bin/shasum -a 256 "$image"
