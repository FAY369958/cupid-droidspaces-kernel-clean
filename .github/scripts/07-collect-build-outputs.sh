#!/usr/bin/env bash
mkdir -p "$GITHUB_WORKSPACE/artifact-summary"
{
  OUT="$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/gki_kernel/common"
  if [ -s "$OUT/arch/arm64/boot/Image" ]; then
    cp "$OUT/arch/arm64/boot/Image" "$GITHUB_WORKSPACE/artifact-summary/Image-gki-common-NOT-FLASHABLE"
    sha256sum "$OUT/arch/arm64/boot/Image" > "$GITHUB_WORKSPACE/artifact-summary/Image-gki-common.sha256"
  fi
  for f in .config abi_symbollist.raw Module.symvers; do
    if [ -s "$OUT/$f" ]; then cp "$OUT/$f" "$GITHUB_WORKSPACE/artifact-summary/$f"; fi
  done
  if [ -s "$OUT/.config" ]; then
    cp "$OUT/.config" "$GITHUB_WORKSPACE/artifact-summary/kernel.config.txt"
    grep -E '^(CONFIG_(CFI|CFI_CLANG|CFI_PERMISSIVE|LTO_CLANG|LTO_CLANG_THIN|KASAN|KASAN_GENERIC|KASAN_HW_TAGS|KASAN_INLINE|KASAN_OUTLINE|KASAN_SW_TAGS|MODULES|TRIM_UNUSED_KSYMS|UNUSED_KSYMS_WHITELIST|DEBUG_INFO|NAMESPACES|SYSVIPC|POSIX_MQUEUE|IPC_NS|PID_NS|DEVTMPFS|NETFILTER_XT_MATCH_ADDRTYPE|ANDROID_VENDOR_HOOKS)=|# CONFIG_(CFI|CFI_CLANG|CFI_PERMISSIVE|LTO_CLANG|LTO_CLANG_THIN|KASAN|KASAN_GENERIC|KASAN_HW_TAGS|KASAN_INLINE|KASAN_OUTLINE|KASAN_SW_TAGS|TRIM_UNUSED_KSYMS|DEBUG_INFO) is not set)' "$OUT/.config" > "$GITHUB_WORKSPACE/artifact-summary/KERNEL-ABI-CONFIG.txt" || true
  fi
  {
    for sym in __cfi_slowpath kasan_flag_enabled; do
      echo "===== $sym ====="
      grep -w "$sym" "$OUT/Module.symvers" || echo "NOT PRESENT IN Module.symvers"
      grep -w "$sym" "$OUT/abi_symbollist.raw" || echo "NOT PRESENT IN abi_symbollist.raw"
    done
  } > "$GITHUB_WORKSPACE/artifact-summary/KERNEL-ABI-SYMBOL-CHECK.txt"
  if [ -s "$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/gki_kernel/dist/abi_symbollist" ]; then
    cp "$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/gki_kernel/dist/abi_symbollist" "$GITHUB_WORKSPACE/artifact-summary/abi_symbollist-source"
  fi
  echo "Manifest: xiaomi-sm8450-kernel/manifest @ 7d9349bab4a9ab8b6a4e1eb226a60a46968c6cb7"
  echo "Droidspaces-OSS: 0595f961392fe755ef0da6dacc592064d41cc3a7"
  echo "AnyKernel3: 41f04bdb4ee30a44e429c2c1131d5e8bb32b15f1"
  echo "Target: cupid"
  echo "Kernel baseline: Android 12 / Linux 5.10"
  echo "Build command: bash ./build.sh cupid"
  echo "AnyKernel3 package is only created if a non-empty compiled Image exists."
  echo
  find "$GITHUB_WORKSPACE/src" -type f \
    \( -name 'Image' -o -name 'Image.gz' -o -name '*.dtb' -o -name '*.dtbo' \
       -o -name '*.ko' -o -name 'boot.img' -o -name 'vendor_boot.img' \) \
    -printf '%p %s bytes\n' 2>/dev/null | head -500 || true
} > "$GITHUB_WORKSPACE/artifact-summary/BUILD-OUTPUTS.txt"
if [ -f "$GITHUB_WORKSPACE/build-cupid.log" ]; then cp "$GITHUB_WORKSPACE/build-cupid.log" "$GITHUB_WORKSPACE/artifact-summary/"; fi
