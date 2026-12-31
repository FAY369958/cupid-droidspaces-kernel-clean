#!/usr/bin/env bash
set -euo pipefail
IMAGE=""
for candidate in \
  "$GITHUB_WORKSPACE/src/device/qcom/cupid-kernel/Image" \
  "$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/gki_kernel/common/arch/arm64/boot/Image" \
  "$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/arch/arm64/boot/Image"; do
  if [ -s "$candidate" ]; then IMAGE="$candidate"; break; fi
done
if [ -z "$IMAGE" ]; then
  IMAGE="$(find "$GITHUB_WORKSPACE/src/device/qcom/cupid-kernel" "$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/arch/arm64/boot" -type f \
    -name 'Image' -size +10M -print -quit 2>/dev/null)"
fi
test -n "$IMAGE" && test -s "$IMAGE" || { echo "ERROR: uncompressed cupid kernel Image not found; refusing to package a compressed or unrelated kernel file"; exit 1; }
case "$IMAGE" in
  "$GITHUB_WORKSPACE/src/device/qcom/cupid-kernel/Image"|"$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/gki_kernel/common/arch/arm64/boot/Image"|"$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/arch/arm64/boot/Image") ;;
  *) echo "ERROR: kernel image path is outside the approved cupid output locations"; exit 1 ;;
esac
echo "Verified target output: $IMAGE"
file "$IMAGE"
sha256sum "$IMAGE"
test "$(stat -c %s "$IMAGE")" -ge 10000000 || { echo "ERROR: kernel Image unexpectedly small"; exit 1; }

PKG="$GITHUB_WORKSPACE/AnyKernel3-cupid"
git clone https://github.com/osm0sis/AnyKernel3.git "$PKG"
git -C "$PKG" checkout 41f04bdb4ee30a44e429c2c1131d5e8bb32b15f1
cp "$IMAGE" "$PKG/Image"

python3 - "$PKG/anykernel.sh" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
replacements = {
    r"(?m)^kernel.string=.*$": "kernel.string=Droidspaces Xiaomi 12 cupid Android 12 Linux 5.10",
    r"(?m)^do.devicecheck=.*$": "do.devicecheck=1",
    r"(?m)^device.name1=.*$": "device.name1=cupid",
    r"(?m)^device.name2=.*$": "device.name2=",
    r"(?m)^device.name3=.*$": "device.name3=",
    r"(?m)^device.name4=.*$": "device.name4=",
    r"(?m)^device.name5=.*$": "device.name5=",
    r"(?m)^do.modules=.*$": "do.modules=0",
    r"(?m)^do.systemless=.*$": "do.systemless=0",
    r"(?m)^BLOCK=.*$": "BLOCK=boot;",
    r"(?m)^IS_SLOT_DEVICE=.*$": "IS_SLOT_DEVICE=1;",
    r"(?m)^PATCH_VBMETA_FLAG=.*$": "PATCH_VBMETA_FLAG=0;",
}
for pat, val in replacements.items():
    if re.search(pat, s):
        s = re.sub(pat, val, s, count=1)
    else:
        s += "\n" + val + "\n"
dump_line = "dump_boot; # use split_boot to skip ramdisk unpack, e.g. for devices with init_boot ramdisk"
if dump_line not in s:
    raise SystemExit("ERROR: pinned AnyKernel3 dump_boot anchor changed")
guarded = """split_boot; # preserve the installed boot ramdisk
case "$SLOT" in
  _a|_b) ;;
  *) abort "Invalid active slot; refusing to flash." ;;
esac
case "$BLOCK" in
  */boot_a|*/boot_b) ;;
  *) abort "Resolved target is not a boot slot partition; refusing to flash." ;;
esac
case "$BLOCK:$SLOT" in
  */boot_a:_a|*/boot_b:_b) ;;
  *) abort "Boot partition does not match active slot; refusing to flash." ;;
esac
[ -e "$BLOCK" ] || abort "Resolved active boot partition does not exist."
"""
s = s.replace(dump_line, guarded, 1)
write_line = "write_boot; # use flash_boot to skip ramdisk repack, e.g. for devices with init_boot ramdisk"
if write_line not in s:
    raise SystemExit("ERROR: pinned AnyKernel3 write_boot anchor changed")
s = s.replace(write_line, "flash_boot; # kernel-only update; keep current ramdisk", 1)
# AnyKernel3 resolves SLOT during ak3-core initialization. Set the
# selector immediately before sourcing the core, not after the
# IS_SLOT_DEVICE config line (which is below the source anchor).
slot_select_lines = list(re.finditer(r"(?m)^SLOT_SELECT=.*$", s))
if len(slot_select_lines) > 1:
    raise SystemExit("ERROR: multiple active SLOT_SELECT settings")
core_anchor = ". tools/ak3-core.sh;"
if s.count(core_anchor) != 1:
    raise SystemExit("ERROR: pinned AnyKernel3 core-source anchor changed")
s = re.sub(r"(?m)^SLOT_SELECT=.*\n", "", s)
core_pos = s.index(core_anchor)
s = s[:core_pos] + "SLOT_SELECT=active; # select current active slot before core setup\n" + s[core_pos:]
if s.index("SLOT_SELECT=active;") > s.index(core_anchor):
    raise SystemExit("ERROR: active-slot selection must precede AnyKernel3 setup")
if "split_boot;" not in s or "flash_boot;" not in s:
    raise SystemExit("ERROR: kernel-only AnyKernel3 flow verification failed")
if "active slot; refusing to flash" not in s or "does not match active slot" not in s:
    raise SystemExit("ERROR: active-slot guard missing")
p.write_text(s)
PY

# Harden the pinned AnyKernel3 flash_boot path for cupid's full-size UFS boot partition.
# Keep upstream repack/signing logic, but replace destructive zero-first flashing
# with exact-size write, readback verification, rollback-on-failure, and RO restoration.
python3 - "$PKG/tools/ak3-core.sh" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old_decl = "  local varlist i kernel ramdisk fdt cmdline comp part0 part1 vndrname needskernelpatch nocompflag signfail pk8 cert avbtype;"
new_decl = "  local varlist i kernel ramdisk fdt cmdline comp part0 part1 vndrname needskernelpatch nocompflag signfail pk8 cert avbtype isro partsize imagesize originalsize flashsize writefail restorefail rofail currentro;"
if s.count(old_decl) != 1:
    raise SystemExit("ERROR: pinned AnyKernel3 flash_boot local declaration changed")
s = s.replace(old_decl, new_decl, 1)
old_write = """  blockdev --setrw $BLOCK 2>/dev/null;
  if [ -f "$BIN/flash_erase" -a -f "$BIN/nandwrite" ]; then
    flash_erase $BLOCK 0 0;
    nandwrite -p $BLOCK boot-new.img;
  elif [ "$CUSTOMDD" ]; then
    dd if=/dev/zero of=$BLOCK $CUSTOMDD 2>/dev/null;
    dd if=boot-new.img of=$BLOCK $CUSTOMDD;
  else
    cat boot-new.img /dev/zero > $BLOCK 2>/dev/null || true;
  fi;
  if [ $? != 0 ]; then
    abort "Flashing image failed. Aborting...";
  fi;"""
new_write = """  # Repacked boot images may be shorter than cupid boot_a/boot_b (201326592 bytes).
  # Build a full-size zero-padded image before touching the active partition.
  partsize=$(blockdev --getsize64 "$BLOCK" 2>/dev/null) || abort "Cannot read boot partition size."
  imagesize=$(wc -c < boot-new.img 2>/dev/null) || abort "Cannot read new boot image size."
  originalsize=$(wc -c < boot.img 2>/dev/null) || abort "Cannot read original boot image size."
  [ "$partsize" = "201326592" ] || abort "Unexpected cupid boot partition size; refusing to flash."
  [ "$originalsize" = "$partsize" ] || abort "Original boot backup does not match the partition size."
  [ "$imagesize" -gt 0 ] && [ "$imagesize" -le "$partsize" ] || abort "New boot image is empty or larger than the partition."
  dd if=/dev/zero of="$AKHOME/boot-flash.img" bs=1048576 count=192 2>/dev/null || abort "Cannot prepare full-size boot image."
  dd if=boot-new.img of="$AKHOME/boot-flash.img" bs=1048576 conv=notrunc 2>/dev/null || abort "Cannot copy repacked boot image."
  flashsize=$(wc -c < "$AKHOME/boot-flash.img" 2>/dev/null) || abort "Cannot verify padded boot image size."
  [ "$flashsize" = "$partsize" ] || abort "Padded boot image does not match the partition size."
  isro=$(blockdev --getro "$BLOCK" 2>/dev/null) || abort "Cannot read boot partition read-only state."
  case "$isro" in
    0|1) ;;
    *) abort "Invalid boot partition read-only state." ;;
  esac
  if [ "$isro" = "1" ]; then
    blockdev --setrw "$BLOCK" 2>/dev/null || abort "Cannot make active boot partition writable."
    currentro=$(blockdev --getro "$BLOCK" 2>/dev/null) || {
      blockdev --setro "$BLOCK" 2>/dev/null
      abort "Cannot verify writable state."
    }
    [ "$currentro" = "0" ] || {
      blockdev --setro "$BLOCK" 2>/dev/null
      abort "Boot partition did not become writable."
    }
  fi

  # Write and verify the exact full-size image; do not erase the target first.
  writefail=0
  dd if="$AKHOME/boot-flash.img" of="$BLOCK" bs=1048576 count=192 2>/dev/null || writefail=1
  sync || writefail=1
  if [ "$writefail" = "0" ]; then
    cmp -s "$AKHOME/boot-flash.img" "$BLOCK" || writefail=1
  fi

  # If writing or readback fails, restore and verify the original active-slot image.
  restorefail=0
  if [ "$writefail" != "0" ]; then
    ui_print " " "New boot verification failed; restoring original boot..."
    dd if=boot.img of="$BLOCK" bs=1048576 count=192 2>/dev/null || restorefail=1
    sync || restorefail=1
    if [ "$restorefail" = "0" ]; then
      cmp -s boot.img "$BLOCK" || restorefail=1
    fi
  fi

  # Restore the original read-only state even after a failed write/rollback.
  rofail=0
  if [ "$isro" = "1" ]; then
    blockdev --setro "$BLOCK" 2>/dev/null || rofail=1
  fi
  currentro=$(blockdev --getro "$BLOCK" 2>/dev/null) || rofail=1
  [ "$currentro" = "$isro" ] || rofail=1
  rm -f "$AKHOME/boot-flash.img"

  if [ "$writefail" != "0" ]; then
    [ "$restorefail" = "0" ] && abort "New boot write/readback failed; original boot was restored." || abort "New boot write/readback and automatic restore both failed."
  fi
  [ "$rofail" = "0" ] || abort "Boot image verified, but original read-only state could not be restored.\""""
if s.count(old_write) != 1:
    raise SystemExit("ERROR: pinned AnyKernel3 destructive flash block changed")
s = s.replace(old_write, new_write, 1)
start = s.index("flash_boot() {")
end = s.index("\n}\n\n# flash_generic", start)
fn = s[start:end]
for required in ("blockdev --getsize64", "blockdev --getro", "blockdev --setro",
                 'dd if=/dev/zero of="$AKHOME/boot-flash.img" bs=1048576 count=192',
                 'dd if=boot-new.img of="$AKHOME/boot-flash.img" bs=1048576 conv=notrunc',
                 'cmp -s "$AKHOME/boot-flash.img" "$BLOCK"', "cmp -s boot.img", "201326592"):
    if required not in fn:
        raise SystemExit("ERROR: hardened flash_boot missing " + required)
if "dd if=/dev/zero of=$BLOCK" in fn or "flash_erase" in fn or "nandwrite" in fn or "cat boot-new.img /dev/zero > $BLOCK" in fn:
    raise SystemExit("ERROR: destructive zero/erase write path remains in flash_boot")
p.write_text(s)
PY

# Verify PATCH_VBMETA_FLAG=0 is mapped to the literal false value Magisk expects.
python3 - "$PKG/anykernel.sh" "$PKG/tools/ak3-core.sh" <<'PY'
import pathlib, sys
ak, core = map(lambda x: pathlib.Path(x).read_text(), sys.argv[1:])
assert "PATCH_VBMETA_FLAG=0;" in ak, "PATCH_VBMETA_FLAG must remain 0"
marker = '''case $PATCH_VBMETA_FLAG in
      auto|"") [ "$PATCHVBMETAFLAG" ] || export PATCHVBMETAFLAG=false;;
      1) export PATCHVBMETAFLAG=true;;
      *) export PATCHVBMETAFLAG=false;;
    esac;'''
assert marker in core, "Pinned AnyKernel3 no longer maps PATCH_VBMETA_FLAG=0 to false"
print("PATCH_VBMETA_FLAG_ZERO_MEANS_FALSE=PASS")
PY

sh -n "$PKG/anykernel.sh"
sh -n "$PKG/tools/ak3-core.sh"
echo "ANYKERNEL_SHELL_SYNTAX=PASS"

mkdir -p "$GITHUB_WORKSPACE/release" "$PKG/kernelsu"

# Bundle the exact official KernelSU-Next v3.4.2 LKM for arm64 / Android 12 / 5.10.
# Keep it as a separate payload: AnyKernel3 remains kernel-only and does not
# install or load the module (do.modules=0 above).
KSU_VERSION="v3.4.2"
KSU_ASSET="aarch64_android12-5.10_kernelsu.ko"
KSU_URL="https://github.com/KernelSU-Next/KernelSU-Next/releases/download/${KSU_VERSION}/${KSU_ASSET}"
KSU_SHA256="9978f9f6b791d9cae8ccab204b4084bb5f5cda5e7641c01809429a93f046a970"
KSU_MODULE="$GITHUB_WORKSPACE/release/kernelsu-aarch64-android12-5.10-v3.4.2.ko"
curl --fail --location --retry 3 --retry-delay 2 --output "$KSU_MODULE" "$KSU_URL"
printf '%s  %s\\n' "$KSU_SHA256" "$KSU_MODULE" | sha256sum --check --status || {
  echo "ERROR: official KernelSU v3.4.2 LKM SHA-256 mismatch" >&2
  exit 1
}
cp "$KSU_MODULE" "$PKG/kernelsu/$KSU_ASSET"
cat > "$PKG/kernelsu/README.txt" <<'EOF'
KernelSU-Next v3.4.2 (LKM / GKI 2.0)
Target asset: aarch64_android12-5.10_kernelsu.ko
This file is bundled for separate/manual KernelSU LKM installation.
The AnyKernel3 installer does NOT install or load this module.
Kernel module compatibility must be confirmed against the exact target kernel
release and exported KMI before attempting to load it.
Official release: https://github.com/KernelSU-Next/KernelSU-Next/releases/tag/v3.4.2
EOF

cd "$PKG"
zip -qr9 "$GITHUB_WORKSPACE/release/cupid-droidspaces-android12-5.10-AnyKernel3.zip" . -x '.git/*' 'README.md' '*placeholder*'
unzip -t "$GITHUB_WORKSPACE/release/cupid-droidspaces-android12-5.10-AnyKernel3.zip"
unzip -l "$GITHUB_WORKSPACE/release/cupid-droidspaces-android12-5.10-AnyKernel3.zip" | grep -q 'anykernel.sh' || { echo "ERROR: AnyKernel3 installer missing from ZIP"; exit 1; }
unzip -l "$GITHUB_WORKSPACE/release/cupid-droidspaces-android12-5.10-AnyKernel3.zip" | grep -q 'tools/ak3-core.sh' || { echo "ERROR: AnyKernel3 core missing from ZIP"; exit 1; }
unzip -l "$GITHUB_WORKSPACE/release/cupid-droidspaces-android12-5.10-AnyKernel3.zip" | grep -q "kernelsu/$KSU_ASSET" || { echo "ERROR: KernelSU LKM missing from ZIP"; exit 1; }
(
  cd "$GITHUB_WORKSPACE/release"
  sha256sum "cupid-droidspaces-android12-5.10-AnyKernel3.zip" "$(basename "$KSU_MODULE")" > SHA256SUMS.txt
)
echo "Packaged kernel Image: $IMAGE"
echo "Bundled KernelSU LKM: $KSU_VERSION ($KSU_ASSET)"
ls -lh "$GITHUB_WORKSPACE/release/"
unzip -t "$GITHUB_WORKSPACE/release/cupid-droidspaces-android12-5.10-AnyKernel3.zip"
unzip -l "$GITHUB_WORKSPACE/release/cupid-droidspaces-android12-5.10-AnyKernel3.zip" | grep -q 'anykernel.sh' || { echo "ERROR: AnyKernel3 installer missing from ZIP"; exit 1; }
unzip -l "$GITHUB_WORKSPACE/release/cupid-droidspaces-android12-5.10-AnyKernel3.zip" | grep -q 'tools/ak3-core.sh' || { echo "ERROR: AnyKernel3 core missing from ZIP"; exit 1; }
sha256sum "$GITHUB_WORKSPACE/release/cupid-droidspaces-android12-5.10-AnyKernel3.zip" > "$GITHUB_WORKSPACE/release/SHA256SUMS.txt"
echo "Packaged kernel Image: $IMAGE"
ls -lh "$GITHUB_WORKSPACE/release/"
