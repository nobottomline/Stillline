#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - "${1:-packages}" <<'PY'
import io
import plistlib
import struct
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

def require(condition, message):
    if not condition:
        sys.exit(f"{pkg.name}: {message}")

def command(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT).strip()

def check_archive(option, expected):
    # Read numeric ownership directly. A tar header can say root/wheel while
    # actually carrying the build user's uid and gid.
    directories = {str(parent) for name in expected for parent in Path(name).parents}
    files = {}
    archive = subprocess.check_output(["dpkg-deb", option, pkg])
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        for entry in tar:
            name = entry.name[2:] if entry.name.startswith("./") else entry.name
            require((entry.uid, entry.gid) == (0, 0), f"unexpected owner for {name}")
            if entry.isdir():
                require(name in directories and entry.mode == 0o755, f"unexpected directory or mode: {name}")
                directories.remove(name)
            else:
                require(entry.isfile() and name in expected and name not in files, f"unexpected entry: {name}")
                require(entry.mode == expected[name], f"{name}: unexpected mode {entry.mode:o}")
                files[name] = tar.extractfile(entry).read()
    require(not directories and expected.keys() == files.keys(),
            f"missing directories {directories} or files {expected.keys() - files.keys()}")
    return files

def check_binary(binary, identifier, minimum, rootless):
    subprocess.run(["codesign", "--verify", "--all-architectures", "--strict", binary], check=True)
    require(sorted(command("lipo", "-archs", binary).split()) == ["arm64", "arm64e"],
            f"wrong architectures: {binary.name}")
    for arch in ("arm64", "arm64e"):
        label = f"{binary.name} ({arch})"
        sig = command("codesign", "-dv", "--arch=" + arch, binary).splitlines()
        require(f"Identifier={identifier}" in sig and "Signature=adhoc" in sig, f"signature mismatch: {label}")
        commands = []
        for line in command("otool", "-arch", arch, "-l", binary).splitlines():
            fields = line.split()
            if len(fields) >= 2 and fields[0] == "cmd":
                commands.append({"cmd": fields[1]})
            elif commands and len(fields) >= 2 and fields[0] in ("platform", "minos", "name", "path"):
                commands[-1][fields[0]] = fields[1]
        builds = [c for c in commands if c["cmd"] == "LC_BUILD_VERSION"]
        require(len(builds) == 1 and builds[0]["platform"] in ("2", "IOS") and builds[0]["minos"] == minimum,
                f"expected iOS {minimum}: {label}")
        libraries = [c["name"] for c in commands if "name" in c and c["cmd"] != "LC_ID_DYLIB"]
        rpaths = [c["path"] for c in commands if c["cmd"] == "LC_RPATH"]
        substrate = ("@rpath" if rootless else "/Library/Frameworks") + "/CydiaSubstrate.framework/CydiaSubstrate"
        require([lib for lib in libraries if "CydiaSubstrate" in lib] == ([substrate] if identifier == pkgid else []),
                f"wrong Substrate linkage: {label}")
        require(not any("AltList" in lib for lib in libraries), f"hard-linked AltList: {label}")
        if rootless:
            require("/var/jb/Library/Frameworks" in rpaths, f"missing rootless rpath: {label}")
        else:
            require(not any("/var/jb" in p or ".jbroot" in p for p in libraries + rpaths),
                    f"unexpected rootless reference: {label}")
            if arch == "arm64e":
                fixups = command("dyld_info", "-arch", "arm64e", "-fixups", binary)
                require("div=0x61F8" not in fixups, f"signed class_ro_t breaks iOS 14.0-14.4: {label}")

metadata = dict(line.split(": ", 1) for line in Path("control").read_text().splitlines() if line)
pkgid, version = metadata["Package"], metadata["Version"]
for arch, prefix, minimum, loader in (("iphoneos-arm64", "/var/jb", "15.0", "ellekit"),
                                      ("iphoneos-arm", "", "14.0", "mobilesubstrate")):
    pkg = Path(sys.argv[1]) / f"{pkgid}_{version}_{arch}.deb"
    require(pkg.is_file(), "missing package")
    depends = f"{loader}, firmware (>= {minimum}), preferenceloader, com.opa334.altlist (>= 1.0.11)"
    for field, value in (("Package", pkgid), ("Version", version), ("Architecture", arch), ("Depends", depends)):
        require(command("dpkg-deb", "-f", pkg, field) == value, f"wrong {field}")

    control = check_archive("--ctrl-tarfile", {"control": 0o644, "postinst": 0o755, "postrm": 0o755})
    for script in ("postinst", "postrm"):
        source = (Path("layout/DEBIAN") / script).read_bytes()
        require(b"__PREFIX__" not in control[script] and control[script] == source.replace(b"__PREFIX__", prefix.encode()),
                f"incorrect {script} or installation prefix")
        subprocess.run(["sh", "-n"], input=control[script], check=True)

    base = prefix.lstrip("/") + "/" if prefix else ""
    bundle = base + "Library/PreferenceBundles/StilllinePrefs.bundle/"
    binaries = {
        base + "Library/MobileSubstrate/DynamicLibraries/Stillline.dylib": pkgid,
        bundle + "StilllinePrefs": pkgid + ".prefs",
        base + "usr/libexec/stillline-filter": pkgid + ".filter",
    }
    resources = {
        bundle + "Info.plist": "Prefs/Resources/Info.plist",
        bundle + "Root.plist": "Prefs/Resources/Root.plist",
        base + "Library/PreferenceLoader/Preferences/Stillline.plist": "Prefs/entry.plist",
    }
    images = {
        "StilllineIcon.png": 29,
        "StilllineIcon@2x.png": 58,
        "StilllineIcon@3x.png": 87,
        "StilllineHeader@2x.png": 128,
        "StilllineHeader@3x.png": 192,
    }
    # Only the PreferenceLoader entry may be named Stillline.plist. The
    # injection filter is generated on install and must survive upgrades.
    expected = {name: 0o644 for name in resources}
    expected.update({bundle + name: 0o644 for name in images})
    expected[bundle + "_CodeSignature/CodeResources"] = 0o644
    for name in binaries:
        expected[name] = 0o4755 if name.endswith("/stillline-filter") else 0o755
    data = check_archive("--fsys-tarfile", expected)
    for name, source in resources.items():
        require(plistlib.loads(data[name]) == plistlib.loads(Path(source).read_bytes()), f"wrong resource: {name}")
    entry = plistlib.loads(data[base + "Library/PreferenceLoader/Preferences/Stillline.plist"])["entry"]
    require(entry.get("icon") == "StilllineIcon.png", "wrong PreferenceLoader icon")
    for name, side in images.items():
        png = data[bundle + name]
        require(png == (Path("Prefs/Resources") / name).read_bytes(), f"wrong resource: {name}")
        require(png.startswith(b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR"), f"invalid PNG: {name}")
        require(png[16:26] == struct.pack(">IIBB", side, side, 8, 6), f"expected {side}x{side} 8-bit RGBA: {name}")
    require(b"--output" not in data[base + "usr/libexec/stillline-filter"], "test helper in release package")
    with tempfile.TemporaryDirectory() as tmp:
        for name, content in data.items():
            path = Path(tmp) / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content)
            path.chmod(expected[name] & 0o755)
        for name, identifier in binaries.items():
            check_binary(Path(tmp) / name, identifier, minimum, bool(prefix))
    print(f"{arch}: archives, scripts, resources and all three signed arm64/arm64e binaries passed (iOS {minimum})", flush=True)
    subprocess.run(["shasum", "-a", "256", pkg], check=True)
PY
