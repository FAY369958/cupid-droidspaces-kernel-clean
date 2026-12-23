#!/usr/bin/env bash
set -euo pipefail
bash ./build.sh cupid 2>&1 | tee "$GITHUB_WORKSPACE/build-cupid.log"

OUT="$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/gki_kernel/common"
COMMON_IMAGE="$OUT/arch/arm64/boot/Image"
DEVICE_IMAGE="$GITHUB_WORKSPACE/src/device/qcom/cupid-kernel/Image"
test -s "$OUT/.config" || { echo "ERROR: final GKI .config missing"; exit 1; }
for key in CONFIG_KASAN_HW_TAGS CONFIG_LTO_CLANG_THIN CONFIG_CFI_CLANG CONFIG_ANDROID_VENDOR_HOOKS; do
  grep -qx "$key=y" "$OUT/.config" || { echo "ERROR: final config missing $key=y"; exit 1; }
done
KMI_SYMBOLS="$GITHUB_WORKSPACE/src/kernel_platform/msm-kernel/android/abi_gki_aarch64_qcom"
test -s "$KMI_SYMBOLS" || { echo "ERROR: pinned Qualcomm GKI KMI symbol list missing"; exit 1; }
for sym in __cfi_slowpath kasan_flag_enabled __tracepoint_android_vh_subpage_dma_contig_alloc; do
  grep -qw "$sym" "$OUT/Module.symvers" || { echo "ERROR: $sym missing from Module.symvers"; exit 1; }
  grep -qw "$sym" "$KMI_SYMBOLS" || { echo "ERROR: $sym missing from pinned Qualcomm KMI symbol list"; exit 1; }
  grep -qw "$sym" "$OUT/abi_symbollist.raw" || { echo "ERROR: $sym missing from ABI symbol list"; exit 1; }
done
test -s "$COMMON_IMAGE" || { echo "ERROR: final GKI Image missing"; exit 1; }
test -s "$DEVICE_IMAGE" || { echo "ERROR: Cupid device Image missing"; exit 1; }
cmp -s "$COMMON_IMAGE" "$DEVICE_IMAGE" || { echo "ERROR: Cupid Image differs from verified GKI Image"; exit 1; }
echo "FINAL_CONFIG_ABI_AND_IMAGE_CHECK=PASS"
sha256sum "$COMMON_IMAGE" "$DEVICE_IMAGE"
