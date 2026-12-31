#!/usr/bin/env bash
set -euo pipefail

# Keep the pinned Android Clang launcher untouched.
# Its launcher validates the compiler executable name, so do not rename it
# or insert a ccache wrapper around it.
export CCACHE_DIR="${CCACHE_DIR:-$HOME/.cache/ccache}"
export CCACHE_COMPILERCHECK=content
export CCACHE_MAXSIZE=5G
mkdir -p "$CCACHE_DIR"

# The hosted Ubuntu runner provides 4 vCPUs. Propagate parallelism to every
# recursive make invocation in the Android kernel build scripts.
BUILD_JOBS="$(nproc)"
[ "$BUILD_JOBS" -ge 1 ] || BUILD_JOBS=1
export MAKEFLAGS="-j$BUILD_JOBS"
echo "BUILD_PARALLEL_JOBS=$BUILD_JOBS"

EXPECTED_KERNELRELEASE="5.10.43-android12-9-gb8e472053352-ab8059253"
export LOCALVERSION="-android12-9-gb8e472053352-ab8059253"
# build.sh runs the GKI build in a clean environment; GKI_ variables are
# forwarded by the pinned Android build driver with the prefix removed.
export GKI_LOCALVERSION="$LOCALVERSION"
export GKI_BRANCH="android12-5.10"
export GKI_KMI_GENERATION="9"
echo "GKI_BRANCH=$GKI_BRANCH"
echo "GKI_KMI_GENERATION=$GKI_KMI_GENERATION"
echo "EXPECTED_KERNELRELEASE=$EXPECTED_KERNELRELEASE"

bash ./build.sh cupid 2>&1 | tee "$GITHUB_WORKSPACE/build-cupid.log"

OUT="$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/gki_kernel/common"
COMMON_KERNEL="$GITHUB_WORKSPACE/src/kernel_platform/common"
ACTUAL_KERNELRELEASE="$(make -s -C "$COMMON_KERNEL" O="$OUT" kernelrelease)"
BUILT_KERNELRELEASE_FILE="$OUT/include/config/kernel.release"
test -s "$BUILT_KERNELRELEASE_FILE" || {
  echo "ERROR: built kernel.release record is missing: $BUILT_KERNELRELEASE_FILE" >&2
  exit 1
}
BUILT_KERNELRELEASE="$(cat "$BUILT_KERNELRELEASE_FILE")"
echo "ACTUAL_KERNELRELEASE=$ACTUAL_KERNELRELEASE"
echo "BUILT_KERNELRELEASE=$BUILT_KERNELRELEASE"
if [ "$ACTUAL_KERNELRELEASE" != "$EXPECTED_KERNELRELEASE" ] || [ "$BUILT_KERNELRELEASE" != "$EXPECTED_KERNELRELEASE" ]; then
  echo "ERROR: generated or built kernelrelease mismatch; refusing to package a kernel with the wrong release string." >&2
  exit 1
fi
echo "KERNELRELEASE_EXACT_MATCH=PASS"
ccache --show-stats || true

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
if command -v ccache >/dev/null 2>&1; then
  echo "===== CCACHE STATISTICS ====="
  ccache -s || true
fi
