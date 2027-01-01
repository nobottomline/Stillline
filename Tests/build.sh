#!/bin/bash
# Verify both packages cleanly without installing or uploading them.
set -euo pipefail
umask 022
shopt -s nullglob
cd "$(dirname "$0")/.."
: "${THEOS:?Set THEOS to your Theos directory}"

for tool in gmake dpkg-deb python3 codesign otool lipo plutil shasum dyld_info; do
    command -v "$tool" >/dev/null || { echo "Missing required tool: $tool" >&2; exit 1; }
done
for sdk in iPhoneOS15.6.sdk iPhoneOS14.5.sdk; do
    test -d "$THEOS/sdks/$sdk" || { echo "Missing required SDK: $THEOS/sdks/$sdk" >&2; exit 1; }
done

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

for scheme in rootless ""; do
    {
        gmake clean THEOS_PACKAGE_SCHEME="$scheme" FINALPACKAGE=1 &&
        gmake package THEOS_PACKAGE_SCHEME="$scheme" FINALPACKAGE=1 THEOS_PACKAGE_DIR="$stage"
    } 2>&1 | tee "$stage/build.log"
    if grep -Eiq 'warning:' "$stage/build.log"; then
        echo "Warnings in ${scheme:-rootful} build" >&2
        exit 1
    fi
done

built=("$stage"/*.deb)
if [[ ${#built[@]} -ne 2 ]]; then
    echo "Expected 2 freshly built packages in $stage, found ${#built[@]}" >&2
    exit 1
fi

Tests/packages.sh "$stage"
mkdir -p packages
for package in "${built[@]}"; do
    cp -f "$package" packages/
    cmp "$package" "packages/${package##*/}"
done
