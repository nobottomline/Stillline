#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="${1:-packages}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pkgid=$(awk '/^Package:/{print $2}' control)
version=$(awk '/^Version:/{print $2}' control)

for arch in iphoneos-arm64 iphoneos-arm; do
    pkg="$dir/${pkgid}_${version}_$arch.deb"
    test -f "$pkg" || { echo "Missing package: $pkg" >&2; exit 1; }
    root="$tmp/$arch"
    mkdir -p "$root"
    dpkg-deb -x "$pkg" "$root"
    test "$(dpkg-deb -f "$pkg" Package)" = "$pkgid"
    test "$(dpkg-deb -f "$pkg" Version)" = "$version"
    test "$(dpkg-deb -f "$pkg" Architecture)" = "$arch"
    if [[ $arch = iphoneos-arm64 ]]; then
        prefix="var/jb/"
        root="$root/var/jb"
        min=15.0
        loader=ellekit
    else
        prefix=""
        min=14.0
        loader=mobilesubstrate
    fi
    test "$(dpkg-deb -f "$pkg" Depends)" = "$loader, firmware (>= $min)"

    # Verify control archive contains only ./control (no maintainer scripts).
    ctrl_dir="$tmp/ctrl-$arch"
    mkdir -p "$ctrl_dir"
    dpkg-deb -e "$pkg" "$ctrl_dir"
    python3 - "$ctrl_dir" <<'PY'
import os, sys
entries = sorted(os.listdir(sys.argv[1]))
if entries != ["control"]:
    sys.exit(f"Unexpected control archive entries: {entries}")
PY

    # Verify exact data archive paths, file types, permissions, and ownership.
    dpkg-deb -c "$pkg" > "$tmp/contents"
    python3 - "$tmp/contents" "$prefix" <<'PY'
import sys
contents_path, prefix = sys.argv[1], sys.argv[2]
expected_dirs = {
    ".",
    *(["var", "var/jb"] if prefix else []),
    f"{prefix}Library",
    f"{prefix}Library/MobileSubstrate",
    f"{prefix}Library/MobileSubstrate/DynamicLibraries",
}
expected_files = {
    f"{prefix}Library/MobileSubstrate/DynamicLibraries/Stillline.dylib": "-rwxr-xr-x",
    f"{prefix}Library/MobileSubstrate/DynamicLibraries/Stillline.plist": "-rw-r--r--",
}
seen_dirs, seen_files = set(), {}
with open(contents_path, "r", encoding="utf-8") as f:
    for raw in f:
        line = raw.strip()
        if not line:
            continue
        parts = line.split(None, 5)
        if len(parts) < 6:
            sys.exit(f"Unparseable dpkg-deb -c line: {line}")
        mode, owner, path = parts[0], parts[1], parts[5]
        if " -> " in path:
            sys.exit(f"Unexpected symlink in package: {path}")
        if path.startswith("./"):
            path = path[2:]
        norm = path.rstrip("/") or "."
        if owner not in ("root/wheel", "root/admin", "0/0"):
            sys.exit(f"Unexpected owner {owner} for {norm}")
        if mode.startswith("d"):
            if mode != "drwxr-xr-x":
                sys.exit(f"Unexpected directory mode {mode} for {norm}")
            if norm in seen_dirs or norm in seen_files:
                sys.exit(f"Duplicate archive entry: {norm}")
            seen_dirs.add(norm)
        elif mode.startswith("-"):
            if norm in seen_dirs or norm in seen_files:
                sys.exit(f"Duplicate archive entry: {norm}")
            seen_files[norm] = mode
        else:
            sys.exit(f"Unexpected entry type {mode} for {norm}")
if seen_dirs != expected_dirs:
    sys.exit(f"Unexpected directories: got {sorted(seen_dirs)}, expected {sorted(expected_dirs)}")
if seen_files != expected_files:
    sys.exit(f"Unexpected files/modes: got {seen_files}, expected {expected_files}")
PY

    base="$root/Library/MobileSubstrate/DynamicLibraries/Stillline"
    plutil -convert json -o "$tmp/plist.json" "$base.plist"
    python3 - "$tmp/plist.json" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    if json.load(f) != {"Filter": {"Bundles": ["us.zoom.videomeetings"]}}:
        sys.exit("Stillline.plist filter mismatch")
PY

    codesign --verify --all-architectures --strict "$base.dylib"
    xcrun lipo -archs "$base.dylib" > "$tmp/archs"
    python3 - "$tmp/archs" <<'PY'
import sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    archs = set(f.read().split())
if archs != {"arm64", "arm64e"}:
    sys.exit(f"Unexpected architectures: {sorted(archs)}")
PY

    for slice in arm64 arm64e; do
        codesign -dv --arch="$slice" "$base.dylib" > "$tmp/sig" 2>&1
        python3 - "$tmp/sig" "$pkgid" <<'PY'
import sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    text = f.read()
if f"Identifier={sys.argv[2]}\n" not in text:
    sys.exit("codesign identifier mismatch")
if "Signature=adhoc\n" not in text:
    sys.exit("Expected adhoc signature")
PY
        otool -arch "$slice" -l "$base.dylib" > "$tmp/load"
        python3 - "$tmp/load" "$arch" "$min" <<'PY'
import sys
load_path, arch, minos = sys.argv[1], sys.argv[2], sys.argv[3]
with open(load_path, "r", encoding="utf-8") as f:
    lines = f.read().splitlines()
cmds = []
current = None
for line in lines:
    s = line.strip()
    if s.startswith("cmd "):
        current = {"cmd": s.split()[1], "lines": []}
        cmds.append(current)
    elif current is not None:
        current["lines"].append(s)

build = [c for c in cmds if c["cmd"] == "LC_BUILD_VERSION"]
if not any(
    any(l in ("platform 2", "platform IOS") for l in c["lines"]) and
    any(l == f"minos {minos}" for l in c["lines"])
    for c in build
):
    sys.exit(f"Missing LC_BUILD_VERSION platform iOS minos {minos}")

dylibs = [
    l.split()[1]
    for c in cmds if c["cmd"] == "LC_LOAD_DYLIB"
    for l in c["lines"] if l.startswith("name ")
]
rpaths = [
    l.split()[1]
    for c in cmds if c["cmd"] == "LC_RPATH"
    for l in c["lines"] if l.startswith("path ")
]
if arch == "iphoneos-arm64":
    if "@rpath/CydiaSubstrate.framework/CydiaSubstrate" not in dylibs:
        sys.exit("Rootless missing @rpath/CydiaSubstrate.framework/CydiaSubstrate")
    if "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate" in dylibs:
        sys.exit("Rootless unexpectedly links rootful CydiaSubstrate")
    if "/var/jb/Library/Frameworks" not in rpaths:
        sys.exit("Rootless missing /var/jb/Library/Frameworks rpath")
else:
    if "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate" not in dylibs:
        sys.exit("Rootful missing /Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate")
    if any("/var/jb" in p or ("CydiaSubstrate" in p and p.startswith("@rpath/")) for p in dylibs + rpaths):
        sys.exit("Rootful unexpectedly references rootless paths")
PY
    done
    shasum -a 256 "$pkg"
done
