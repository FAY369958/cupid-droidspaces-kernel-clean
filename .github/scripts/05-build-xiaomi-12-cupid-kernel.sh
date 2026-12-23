#!/usr/bin/env bash
set -euo pipefail
bash ./build.sh cupid 2>&1 | tee "$GITHUB_WORKSPACE/build-cupid.log"

OUT="$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/gki_kernel/common"
DEVICE_OUT="$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/msm-kernel"
COMMON_IMAGE="$OUT/arch/arm64/boot/Image"
FINAL_DIST_IMAGE="$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/dist/Image"
DEVICE_IMAGE="$GITHUB_WORKSPACE/src/device/qcom/cupid-kernel/Image"
test -s "$OUT/.config" || { echo "ERROR: final GKI .config missing"; exit 1; }
for key in CONFIG_KASAN_HW_TAGS CONFIG_LTO_CLANG_THIN CONFIG_CFI_CLANG CONFIG_ANDROID_VENDOR_HOOKS; do
  grep -qx "$key=y" "$OUT/.config" || { echo "ERROR: final GKI config missing $key=y"; exit 1; }
done

# KMI trimming and strict symbol comparison belong to the OUTER Cupid
# msm-kernel build, not the separately built GKI common output.
test -s "$DEVICE_OUT/.config" || { echo "ERROR: final Cupid device-kernel .config missing"; exit 1; }
for key in CONFIG_MODULES CONFIG_MODVERSIONS CONFIG_TRIM_UNUSED_KSYMS; do
  grep -qx "$key=y" "$DEVICE_OUT/.config" || { echo "ERROR: Cupid device config missing $key=y"; exit 1; }
done
grep -Eq '^CONFIG_UNUSED_KSYMS_WHITELIST="[^"]*abi_symbollist\.raw"' "$DEVICE_OUT/.config" || {
  echo "ERROR: Cupid device config is not using the generated KMI whitelist" >&2
  exit 1
}
test -s "$DEVICE_OUT/Module.symvers" || { echo "ERROR: Cupid device Module.symvers missing"; exit 1; }
test -s "$DEVICE_OUT/abi_symbollist.raw" || { echo "ERROR: Cupid device flattened KMI symbol list missing"; exit 1; }

# The pinned comparator is a symbol-name set check (default scope: vmlinux).
# Require evidence that the strict comparison actually ran in this build.
KMI_COMPARATOR="$GITHUB_WORKSPACE/src/kernel_platform/build/abi/compare_to_symbol_list"
test -s "$KMI_COMPARATOR" || { echo "ERROR: pinned KMI comparator missing"; exit 1; }
grep -Fq 'objects="${KMI_STRICT_MODE_OBJECTS:-vmlinux}"' "$KMI_COMPARATOR" || {
  echo "ERROR: pinned KMI comparator scope changed; review before accepting the build" >&2
  exit 1
}
if ! grep -Fq "Comparing the KMI and the symbol lists:" "$GITHUB_WORKSPACE/build-cupid.log" ||
   ! grep -Fq "/build/abi/compare_to_symbol_list" "$GITHUB_WORKSPACE/build-cupid.log"; then
  echo "ERROR: strict KMI symbol-list comparison was not executed" >&2
  exit 1
fi

KMI_SYMBOLS="$GITHUB_WORKSPACE/src/kernel_platform/msm-kernel/android/abi_gki_aarch64_qcom"
test -s "$KMI_SYMBOLS" || { echo "ERROR: pinned Qualcomm GKI KMI symbol list missing"; exit 1; }
for sym in __cfi_slowpath kasan_flag_enabled __tracepoint_android_vh_subpage_dma_contig_alloc; do
  grep -qw "$sym" "$DEVICE_OUT/Module.symvers" || { echo "ERROR: $sym missing from Cupid device Module.symvers"; exit 1; }
  grep -qw "$sym" "$KMI_SYMBOLS" || { echo "ERROR: $sym missing from pinned Qualcomm KMI symbol list"; exit 1; }
  grep -qw "$sym" "$DEVICE_OUT/abi_symbollist.raw" || { echo "ERROR: $sym missing from Cupid device ABI symbol list"; exit 1; }
done

# Compare every vmlinux export CRC with the pinned ABI XML. This is a
# lightweight post-build ABI check; it does not require another kernel build.
ABI_XML="$GITHUB_WORKSPACE/src/kernel_platform/common/android/abi_gki_aarch64.xml"
ABI_CRC_REPORT="$GITHUB_WORKSPACE/artifact-summary/GKI-ABI-CRC-CHECK.txt"
python3 "$GITHUB_WORKSPACE/.github/scripts/08-check-gki-abi-crcs.py" --abi-xml "$ABI_XML" --module-symvers "$OUT/Module.symvers" --report "$ABI_CRC_REPORT"

test -s "$COMMON_IMAGE" || { echo "ERROR: final GKI Image missing"; exit 1; }
test -s "$FINAL_DIST_IMAGE" || { echo "ERROR: final Cupid DIST_DIR Image missing"; exit 1; }
test -s "$DEVICE_IMAGE" || { echo "ERROR: Cupid device Image missing"; exit 1; }
cmp -s "$COMMON_IMAGE" "$FINAL_DIST_IMAGE" || { echo "ERROR: final Cupid DIST_DIR Image differs from verified GKI Image"; exit 1; }
cmp -s "$FINAL_DIST_IMAGE" "$DEVICE_IMAGE" || { echo "ERROR: Cupid device Image differs from final DIST_DIR Image"; exit 1; }
mkdir -p "$GITHUB_WORKSPACE/artifact-summary"
{
  echo "KMI_STRICT_SYMBOL_LIST_CHECK=PASS"
  echo "KMI_STRICT_CHECK_SCOPE=VMLINUX_ONLY"
  echo "KMI_STRICT_CHECK_TYPE=EXPORTED_SYMBOL_NAME_SET_ONLY"
  echo "KMI_CRC_OR_TYPE_LAYOUT_COMPARISON=NOT_PERFORMED_BY_SYMBOL_LIST_CHECK"
} > "$GITHUB_WORKSPACE/artifact-summary/KMI-STRICT-CHECK.txt"

echo "FINAL_CONFIG_ABI_AND_IMAGE_CHECK=PASS"
echo "KMI_STRICT_SYMBOL_LIST_CHECK=PASS"
sha256sum "$COMMON_IMAGE" "$DEVICE_IMAGE"
