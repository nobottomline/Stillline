#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun clang -Wall -Werror -fobjc-arc -DSL_TEST_HELPER Helper/main.m Sources/Config.m \
    -framework Foundation -o "$tmp/stillline-filter"

python3 - "$tmp" <<'PY'
import plistlib
import stat
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
helper = root / "stillline-filter"
output = root / "Stillline.plist"

def run(*args, path=output, reject=False):
    result = subprocess.run([helper, "--output", path, *args], capture_output=True)
    if reject:
        if result.returncode <= 0 or not result.stderr:
            sys.exit(f"Expected a clean refusal for {args}")
    elif result.returncode:
        sys.exit(result.stderr.decode())
    if list(root.glob("Stillline.plist.*")):
        sys.exit("Temporary file left behind")

def check(mode, apps):
    expected = {"Filter": {"Bundles": apps}, "StilllineBarMode": mode}
    if plistlib.loads(output.read_bytes()) != expected or stat.S_IMODE(output.stat().st_mode) != 0o644:
        sys.exit("Unexpected filter contents or permissions")

zoom = "us.zoom.videomeetings"
app = "org.example.chat"
run("--bar-mode", "smart", "--", app, zoom, app)
check(0, [app, zoom])
with output.open("rb") as previous:
    original = previous.read()
    run("--bar-mode", "always")
    check(1, [])
    previous.seek(0)
    if previous.read() != original:
        sys.exit("Rewrote the previous file in place")
run("--bar-mode", "auto", zoom)
check(2, [zoom])
for invalid in ("com.apple.Preferences", "COM.Apple.Test", "org.example.appex", "org.example.daemon",
                "a..b", "foo", "../org.test", "a.b c", "", "a." + "b" * 254):
    run("--bar-mode", "smart", "--", app, invalid, reject=True)
for args in ([], ["--bar-mode"], ["--bar-mode", "0"], ["--bar-mode", "other"], ["--bar-mode", "auto", "--output", "a.b"]):
    run(*args, reject=True)
check(2, [zoom])
link = root / "link"
link.symlink_to(output)
run("--bar-mode", "smart", path=link, reject=True)
if not link.is_symlink():
    sys.exit("Replaced a symlink")
alias = root / "alias"
alias.symlink_to(root)
run("--bar-mode", "smart", path=alias / output.name, reject=True)
check(2, [zoom])

# Reject oversized bundle list (> 1024 entries).
too_many = [f"org.example.app{i}" for i in range(1025)]
run("--bar-mode", "smart", "--", *too_many, reject=True)

# Accept ElleKit/libhooker DynamicLibraries symlinks to usr/lib/TweakInject and Library/TweakInject.
for rel_target, jb_name in (("usr/lib/TweakInject", "ellekit"), ("Library/TweakInject", "libhooker")):
    jb = root / jb_name
    target_dir = jb / rel_target
    target_dir.mkdir(parents=True)
    ms_dir = jb / "Library/MobileSubstrate"
    ms_dir.mkdir(parents=True)
    dyn = ms_dir / "DynamicLibraries"
    rel_link = "../../" + rel_target
    dyn.symlink_to(rel_link)
    plist = dyn / "Stillline.plist"
    run("--bar-mode", "smart", "--", zoom, app, path=plist)
    if plistlib.loads((target_dir / "Stillline.plist").read_bytes()) != {
        "Filter": {"Bundles": [app, zoom]},
        "StilllineBarMode": 0,
    }:
        sys.exit(f"Failed to write filter through {jb_name} symlink")

# Reject DynamicLibraries symlink pointing outside TweakInject.
bad_jb = root / "bad_jb"
(bad_jb / "tmp_target").mkdir(parents=True)
(bad_jb / "Library/MobileSubstrate").mkdir(parents=True)
(bad_jb / "Library/MobileSubstrate/DynamicLibraries").symlink_to("../../tmp_target")
run("--bar-mode", "smart", "--", zoom, path=bad_jb / "Library/MobileSubstrate/DynamicLibraries/Stillline.plist", reject=True)

# Verify postinst and postrm scripts against both real DynamicLibraries and ElleKit symlink layout.
postinst_src = Path("layout/DEBIAN/postinst").read_text()
postrm_src = Path("layout/DEBIAN/postrm").read_text()
stub_bin = root / "stub_bin"
stub_bin.mkdir()
chown_stub = stub_bin / "chown"
chown_stub.write_text("#!/bin/sh\nexit 0\n")
chown_stub.chmod(0o755)
env = {"PATH": f"{stub_bin}:/usr/bin:/bin"}

for mode_name, symlinked in (("real", False), ("ellekit", True)):
    prefix = root / f"pkg_{mode_name}"
    (prefix / "usr/libexec").mkdir(parents=True)
    helper_stub = prefix / "usr/libexec/stillline-filter"
    helper_stub.write_text(f'#!/bin/sh\nexec "{helper}" --output "{prefix}/Library/MobileSubstrate/DynamicLibraries/Stillline.plist" "$@"\n')
    helper_stub.chmod(0o755)
    (prefix / "Library/MobileSubstrate").mkdir(parents=True)
    dyn = prefix / "Library/MobileSubstrate/DynamicLibraries"
    if symlinked:
        tweak_inject = prefix / "usr/lib/TweakInject"
        tweak_inject.mkdir(parents=True)
        dyn.symlink_to("../../usr/lib/TweakInject")
        actual_dir = tweak_inject
    else:
        dyn.mkdir()
        actual_dir = dyn
    postinst = prefix / "postinst"
    postrm = prefix / "postrm"
    postinst.write_text(postinst_src.replace("__PREFIX__", str(prefix)))
    postrm.write_text(postrm_src.replace("__PREFIX__", str(prefix)))
    postinst.chmod(0o755)
    postrm.chmod(0o755)
    subprocess.run([postinst, "configure"], check=True, env=env)
    seeded = actual_dir / "Stillline.plist"
    if plistlib.loads(seeded.read_bytes()) != {"Filter": {"Bundles": [zoom]}, "StilllineBarMode": 0}:
        sys.exit(f"postinst failed to seed filter for {mode_name}")
    # Upgrade must preserve existing user selection.
    custom_plist = plistlib.dumps({"Filter": {"Bundles": [app, zoom]}, "StilllineBarMode": 2})
    seeded.write_bytes(custom_plist)
    subprocess.run([postinst, "configure"], check=True, env=env)
    if seeded.read_bytes() != custom_plist:
        sys.exit(f"postinst overwrote existing filter on upgrade for {mode_name}")
    # postrm upgrade keeps filter; remove deletes it.
    subprocess.run([postrm, "upgrade"], check=True, env=env)
    if not seeded.exists():
        sys.exit(f"postrm removed filter during upgrade for {mode_name}")
    subprocess.run([postrm, "remove"], check=True, env=env)
    if seeded.exists():
        sys.exit(f"postrm failed to remove filter for {mode_name}")

# postinst and postrm must reject a DynamicLibraries symlink pointing elsewhere.
bad_prefix = root / "pkg_bad"
(bad_prefix / "usr/libexec").mkdir(parents=True)
(bad_prefix / "usr/libexec/stillline-filter").write_text("#!/bin/sh\nexit 0\n")
(bad_prefix / "usr/libexec/stillline-filter").chmod(0o755)
(bad_prefix / "elsewhere").mkdir(parents=True)
(bad_prefix / "Library/MobileSubstrate").mkdir(parents=True)
(bad_prefix / "Library/MobileSubstrate/DynamicLibraries").symlink_to("../../elsewhere")
bad_postinst = bad_prefix / "postinst"
bad_postrm = bad_prefix / "postrm"
bad_postinst.write_text(postinst_src.replace("__PREFIX__", str(bad_prefix)))
bad_postrm.write_text(postrm_src.replace("__PREFIX__", str(bad_prefix)))
bad_postinst.chmod(0o755)
bad_postrm.chmod(0o755)
if subprocess.run([bad_postinst, "configure"], env=env, capture_output=True).returncode == 0:
    sys.exit("postinst accepted an unexpected DynamicLibraries symlink")
if subprocess.run([bad_postrm, "remove"], env=env, capture_output=True).returncode == 0:
    sys.exit("postrm accepted an unexpected DynamicLibraries symlink")

# postrm must succeed cleanly if DynamicLibraries is a dangling symlink (removed tweak loader).
dangling_prefix = root / "pkg_dangling"
(dangling_prefix / "Library/MobileSubstrate").mkdir(parents=True)
(dangling_prefix / "Library/MobileSubstrate/DynamicLibraries").symlink_to("../../usr/lib/TweakInject")
dangling_postrm = dangling_prefix / "postrm"
dangling_postrm.write_text(postrm_src.replace("__PREFIX__", str(dangling_prefix)))
dangling_postrm.chmod(0o755)
subprocess.run([dangling_postrm, "remove"], check=True, env=env)

print("stillline-filter: modes, selection, invalid input, symlinks, ElleKit layout, postinst/postrm, atomic replacement and 0644 passed")
PY
