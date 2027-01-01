#!/bin/bash
# Verify both packages cleanly without installing or uploading them.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${THEOS:?Set THEOS to your Theos directory}"

for tool in gmake dpkg-deb python3 codesign otool lipo plutil shasum ar tar; do
    command -v "$tool" >/dev/null || { echo "Missing required tool: $tool" >&2; exit 1; }
done
for sdk in iPhoneOS15.6.sdk iPhoneOS14.5.sdk; do
    test -d "$THEOS/sdks/$sdk" || { echo "Missing required SDK: $THEOS/sdks/$sdk" >&2; exit 1; }
done

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

gmake clean THEOS_PACKAGE_SCHEME=rootless
gmake package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless THEOS_PACKAGE_DIR="$stage"
gmake clean THEOS_PACKAGE_SCHEME=
gmake package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME= THEOS_PACKAGE_DIR="$stage"

built=("$stage"/*.deb)
if [[ ${#built[@]} -ne 2 ]]; then
    echo "Expected 2 freshly built packages in $stage, found ${#built[@]}" >&2
    exit 1
fi

Tests/packages.sh "$stage" >/dev/null
mkdir -p packages
cp -f "$stage"/*.deb packages/
Tests/packages.sh packages
