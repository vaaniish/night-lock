#!/bin/bash
set -euo pipefail

export COPYFILE_DISABLE=1
umask 022
project_dir="$(cd -- "$(dirname -- "$0")/.." && pwd)"
build_dir="$project_dir/build"
archive_name='cpython-3.13.18+20261124-aarch64-apple-darwin-install_only_stripped.tar.gz'
sha256='296f0903cccda15a5c9d3d8393cd2204718aeffd9b095a00f812d75c7b1c0967'
archive="$build_dir/vendor/$archive_name"
source_url="https://github.com/astral-sh/python-build-standalone/releases/download/20261124/${archive_name/+/%2B}"

if [[ $(/usr/bin/uname -m) != arm64 ]]; then
    printf 'Building NightLock requires an Apple Silicon Mac.\n' >&2
    exit 1
fi
mkdir -p "$build_dir/vendor"
stage="$(/usr/bin/mktemp -d "$build_dir/.nightlock-python.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

verify_archive() {
    local digest
    digest="$(/usr/bin/shasum -a 256 "$1")"
    [[ ${digest%% *} == "$sha256" ]]
}

if [[ ! -f $archive ]]; then
    /usr/bin/curl --fail --location --silent --show-error --retry 3 \
        --proto '=https' --proto-redir '=https' --output "$stage/runtime.tar.gz" "$source_url"
    if ! verify_archive "$stage/runtime.tar.gz"; then
        printf 'NightLock Python download checksum mismatch.\n' >&2
        exit 1
    fi
    /bin/mv -f -- "$stage/runtime.tar.gz" "$archive"
fi
if ! verify_archive "$archive"; then
    printf 'NightLock Python cache checksum mismatch. Remove %s and rebuild.\n' "$archive" >&2
    exit 1
fi

extract_runtime() {
    /usr/bin/tar -xzf "$archive" -C "$stage"
    printf 'NightLock uses an unmodified Python Build Standalone distribution.\nSource: %s\nSHA-256: %s\n' \
        "$source_url" "$sha256" > "$stage/python/NightLock-Python-Source.txt"
}

# A release always stages a fresh copy from the verified archive.
if (( $# == 1 )); then
    extract_runtime
    /bin/mv -- "$stage/python" "$1"
    exit 0
fi

# The release-specific directory allows updates without another build replacing a live source.
runtime_dir="$build_dir/vendor/${archive_name%.tar.gz}"
if [[ ! -x $runtime_dir/bin/python3 ]]; then
    extract_runtime
    "$stage/python/bin/python3" -BI -c '
import errno
from pathlib import Path
import sys

source, destination = map(Path, sys.argv[1:])
try:
    source.rename(destination)
except OSError as error:
    already_published = error.errno in (errno.EEXIST, errno.ENOTEMPTY)
    if not (already_published and (destination / "bin/python3").is_file()):
        raise
' "$stage/python" "$runtime_dir"
fi

# Atomic replacement keeps this stable path valid for developers and Installer resources.
/bin/ln -s "vendor/${archive_name%.tar.gz}" "$stage/python-link"
/bin/mv -fh -- "$stage/python-link" "$build_dir/python"
