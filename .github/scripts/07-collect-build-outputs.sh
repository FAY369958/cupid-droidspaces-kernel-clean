#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$GITHUB_WORKSPACE/artifact-summary"
{
  OUT="$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/gki_kernel/common"
  DEVICE_OUT="$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/msm-kernel"
  SRCROOT="$GITHUB_WORKSPACE/src"
  ARTIFACT_SUMMARY="$GITHUB_WORKSPACE/artifact-summary"
  BUILD_LOG="$GITHUB_WORKSPACE/build-cupid.log"
  if [ -s "$OUT/arch/arm64/boot/Image" ]; then
    cp "$OUT/arch/arm64/boot/Image" "$GITHUB_WORKSPACE/artifact-summary/Image-gki-common-NOT-FLASHABLE"
    sha256sum "$OUT/arch/arm64/boot/Image" > "$GITHUB_WORKSPACE/artifact-summary/Image-gki-common.sha256"
  fi
  # Keep GKI-common evidence distinct from the outer Cupid device-kernel KMI.
  for f in .config abi_symbollist.raw Module.symvers; do
    if [ -s "$OUT/$f" ]; then cp "$OUT/$f" "$GITHUB_WORKSPACE/artifact-summary/gki-common-$f"; fi
  done
  for f in .config abi_symbollist.raw Module.symvers; do
    if [ -s "$DEVICE_OUT/$f" ]; then cp "$DEVICE_OUT/$f" "$GITHUB_WORKSPACE/artifact-summary/device-$f"; fi
  done
  if [ -s "$DEVICE_OUT/.config" ]; then
    cp "$DEVICE_OUT/.config" "$GITHUB_WORKSPACE/artifact-summary/kernel.config.txt"
    grep -E '^(CONFIG_(CFI|CFI_CLANG|CFI_PERMISSIVE|LTO_CLANG|LTO_CLANG_THIN|KASAN|KASAN_GENERIC|KASAN_HW_TAGS|KASAN_INLINE|KASAN_OUTLINE|KASAN_SW_TAGS|MODULES|MODVERSIONS|TRIM_UNUSED_KSYMS|UNUSED_KSYMS_WHITELIST|DEBUG_INFO|NAMESPACES|SYSVIPC|POSIX_MQUEUE|IPC_NS|PID_NS|DEVTMPFS|NETFILTER_XT_MATCH_ADDRTYPE|ANDROID_VENDOR_HOOKS)=|# CONFIG_(CFI|CFI_CLANG|CFI_PERMISSIVE|LTO_CLANG|LTO_CLANG_THIN|KASAN|KASAN_GENERIC|KASAN_HW_TAGS|KASAN_INLINE|KASAN_OUTLINE|KASAN_SW_TAGS|TRIM_UNUSED_KSYMS|DEBUG_INFO) is not set)' "$DEVICE_OUT/.config" > "$GITHUB_WORKSPACE/artifact-summary/KERNEL-ABI-CONFIG.txt" || true
  fi
  {
    for sym in __cfi_slowpath kasan_flag_enabled __tracepoint_android_vh_subpage_dma_contig_alloc; do
      echo "===== $sym ====="
      grep -w "$sym" "$DEVICE_OUT/Module.symvers" || echo "NOT PRESENT IN Cupid device Module.symvers"
      grep -w "$sym" "$DEVICE_OUT/abi_symbollist.raw" || echo "NOT PRESENT IN Cupid device abi_symbollist.raw"
    done
  } > "$GITHUB_WORKSPACE/artifact-summary/KERNEL-ABI-SYMBOL-CHECK.txt"
  # Preserve ABI inputs and build outputs as separate evidence; abi.xml copied
  # by build.sh is a baseline, not a newly generated ABI dump.
  ABI_AUDIT="$ARTIFACT_SUMMARY/abi-evidence"
  mkdir -p "$ABI_AUDIT"
  for entry in \
    "gki:$SRCROOT/out/msm-kernel-cupid/gki_kernel/dist" \
    "device:$SRCROOT/out/msm-kernel-cupid/dist"; do
    label="${entry%%:*}"
    dist="${entry#*:}"
    [ -d "$dist" ] || continue
    for f in abi.xml abi.prop abi_symbollist abi_symbollist.raw abi.report abi.report.short; do
      if [ -s "$dist/$f" ]; then
        cp -p "$dist/$f" "$ABI_AUDIT/${label}-${f}"
      fi
    done
    for f in "$dist"/abi-*.xml; do
      [ -s "$f" ] || continue
      cp -p "$f" "$ABI_AUDIT/${label}-$(basename "$f")"
    done
  done
  # Keep the actual pinned ABI definition and KMI allowlist distinct from
  # generated dist files. The source-sync report above records the XML hashes.
  for tree in common msm-kernel; do
    source_dir="$SRCROOT/kernel_platform/$tree/android"
    [ -d "$source_dir" ] || continue
    for f in abi_gki_aarch64.xml abi_gki_aarch64_qcom; do
      if [ -s "$source_dir/$f" ]; then
        cp -p "$source_dir/$f" "$ABI_AUDIT/source-${tree}-$(basename "$f")"
      fi
    done
  done

  # Record module post-processing warnings without hiding them in the full log.
  MODPOST_WARNINGS="$ARTIFACT_SUMMARY/MODPOST-WARNINGS.txt"
  if [ -s "$BUILD_LOG" ]; then
    grep -F "WARNING: modpost:" "$BUILD_LOG" | sort -u > "$MODPOST_WARNINGS" || true
    modpost_warning_occurrences=$(grep -Fc "WARNING: modpost:" "$BUILD_LOG" || true)
  else
    : > "$MODPOST_WARNINGS"
    modpost_warning_occurrences=0
  fi
  modpost_warning_unique=$(wc -l < "$MODPOST_WARNINGS" | tr -d ' ')

  {
    if [ -s "$ARTIFACT_SUMMARY/KMI-STRICT-CHECK.txt" ]; then
      cat "$ARTIFACT_SUMMARY/KMI-STRICT-CHECK.txt"
    elif [ -s "$BUILD_LOG" ] && grep -Fq "/build/abi/compare_to_symbol_list" "$BUILD_LOG"; then
      echo "KMI_STRICT_SYMBOL_LIST_CHECK=EXECUTED"
      echo "KMI_STRICT_CHECK_SCOPE=VMLINUX_DEFAULT_SCOPE"
      echo "KMI_STRICT_CHECK_TYPE=EXPORTED_SYMBOL_NAME_SET_ONLY"
    else
      echo "KMI_STRICT_SYMBOL_LIST_CHECK=WARN_NOT_CONFIRMED"
    fi
    if [ -s "$ARTIFACT_SUMMARY/GKI-ABI-CRC-CHECK.txt" ] && grep -qx 'STATUS=PASS' "$ARTIFACT_SUMMARY/GKI-ABI-CRC-CHECK.txt"; then
      echo "GKI_ABI_CRC_CHECK=PASS"
    elif [ -s "$ARTIFACT_SUMMARY/GKI-ABI-CRC-CHECK.txt" ] && grep -qx 'STATUS=FAIL' "$ARTIFACT_SUMMARY/GKI-ABI-CRC-CHECK.txt"; then
      echo "GKI_ABI_CRC_CHECK=FAIL"
    elif [ -s "$ARTIFACT_SUMMARY/GKI-ABI-CRC-CHECK.txt" ] && grep -qx 'STATUS=ERROR' "$ARTIFACT_SUMMARY/GKI-ABI-CRC-CHECK.txt"; then
      echo "GKI_ABI_CRC_CHECK=ERROR"
    else
      echo "GKI_ABI_CRC_CHECK=NOT_VERIFIED"
    fi
    if [ ! -s "$BUILD_LOG" ]; then
      echo "FULL_ABI_DUMP_DIFF=BUILD_LOG_MISSING"
    elif grep -Eq '(^|[[:space:]/])build_abi\.sh([[:space:]]|$)' "$BUILD_LOG"; then
      echo "FULL_ABI_DUMP_DIFF=BUILD_ABI_SCRIPT_SEEN"
    else
      echo "FULL_ABI_DUMP_DIFF=NOT_RUN_BY_CURRENT_WORKFLOW"
    fi
    if [ -s "$ARTIFACT_SUMMARY/ABI-XML-SOURCE-SYNC.txt" ]; then
      echo "SOURCE_ABI_XML_SYNC=PASS"
    else
      echo "SOURCE_ABI_XML_SYNC=WARN_NO_SYNC_RECORD"
    fi
    echo "MODPOST_WARNING_OCCURRENCES=$modpost_warning_occurrences"
    echo "MODPOST_WARNING_UNIQUE_LINES=$modpost_warning_unique"
    if [ ! -s "$BUILD_LOG" ]; then
      echo "MODPOST_STATUS=NOT_CHECKED_BUILD_LOG_MISSING"
    elif [ "$modpost_warning_occurrences" -gt 0 ]; then
      echo "MODPOST_STATUS=WARN"
    else
      echo "MODPOST_STATUS=NO_WARNINGS_SEEN_IN_LOG"
    fi
    if [ ! -s "$BUILD_LOG" ]; then
      echo "MODPOST_NO_CRC_STATUS=BUILD_LOG_MISSING"
    elif grep -Fq "has no CRC!" "$BUILD_LOG"; then
      echo "MODPOST_NO_CRC_STATUS=WARN"
    else
      echo "MODPOST_NO_CRC_STATUS=NO_NO_CRC_WARNING_SEEN"
    fi
    if [ -s "$BUILD_LOG" ]; then
      if grep -Fq "needs unknown symbol" "$BUILD_LOG"; then
        echo "DEPMOD_UNKNOWN_SYMBOL_DIAGNOSTIC=FOUND"
      else
        echo "DEPMOD_UNKNOWN_SYMBOL_DIAGNOSTIC=NOT_REPORTED"
      fi
      grep -n -C 2 -E 'depmod|needs unknown symbol|Creating initramfs|Creating vendor_dlkm image|ERROR: kernel module' "$BUILD_LOG" \
        > "$ARTIFACT_SUMMARY/DEPMOD-LOG-EXCERPT.txt" || true
    else
      echo "DEPMOD_UNKNOWN_SYMBOL_DIAGNOSTIC=BUILD_LOG_MISSING"
    fi
    echo "STOCK_VENDOR_MODULE_ABI=NOT_VERIFIED"
    echo "NOTE=KMI strict mode checks vmlinux exported names; the separate CRC check verifies vmlinux export CRCs; full ABI type-layout diff remains unrun."
  } > "$ARTIFACT_SUMMARY/ABI-VERIFICATION-STATUS.txt"
  # Preserve device-side module build evidence for review. This is audit-only:
  # it does not install modules or alter the flashable AnyKernel package.
  SRCROOT="$GITHUB_WORKSPACE/src"
  MODULE_AUDIT="$GITHUB_WORKSPACE/artifact-summary/device-modules"
  [ "$MODULE_AUDIT" = "$GITHUB_WORKSPACE/artifact-summary/device-modules" ] || {
    echo "ERROR: unexpected module audit output path" >&2
    exit 1
  }
  # The collector is safe to rerun: discard only its own previous evidence tree.
  rm -rf "$MODULE_AUDIT"
  mkdir -p "$MODULE_AUDIT"
  for root in \
    "$SRCROOT/out/msm-kernel-cupid" \
    "$SRCROOT/out/target/product/cupid/obj/DLKM_OBJ/kernel_platform" \
    "$SRCROOT/device/qcom/cupid-kernel"; do
    [ -d "$root" ] || continue
    find "$root" -type f \
      \( -name '*.ko' -o -name '.config' -o -name 'Module.symvers' \
         -o -name 'modules.order' -o -name 'modules.load' \
         -o -name 'modules.dep' -o -name 'modules.dep.bin' \
         -o -name 'modules.alias' -o -name 'modules.alias.bin' \
         -o -name 'modules.softdep' -o -name 'modules.builtin' \
         -o -name 'modules.builtin.modinfo' -o -name 'modules.builtin.ranges' \
         -o -name 'modules.symbols.bin' -o -name 'System.map' -o -name 'vmlinux.symvers' \
         -o -name 'vendor_boot.modules.load' -o -name 'vendor_dlkm.modules.load' \
         -o -name 'modules.blocklist' -o -name 'modules.options' \
         -o -name 'modules.symbols' -o -name 'modules.symbols.bin' -o -name 'modules.devname' \
         -o -name 'modules.builtin.alias' -o -name 'vendor_dlkm.modules.blocklist' \) -print0
  done | while IFS= read -r -d '' f; do
    rel=$(printf '%s' "$f" | sed "s#^$SRCROOT/##")
    dest="$MODULE_AUDIT/$rel"
    mkdir -p "$(dirname "$dest")"
    cp -p "$f" "$dest"
  done
  # Preserve the pinned Cupid first-stage/vendor-DLKM source lists separately.
  MODULE_CONFIG_ROOT="$SRCROOT/kernel_platform/msm-kernel"
  if [ -d "$MODULE_CONFIG_ROOT" ]; then
    find "$MODULE_CONFIG_ROOT" -type f \
      \( -name 'modules.list.*' -o -name 'modules.blocklist.*' \
         -o -name 'modules.vendor_blocklist.*' \) -print0 |
    while IFS= read -r -d '' f; do
      rel=$(printf '%s' "$f" | sed "s#^$SRCROOT/##")
      dest="$MODULE_AUDIT/$rel"
      mkdir -p "$(dirname "$dest")"
      cp -p "$f" "$dest"
    done
  fi
  {
    echo "Device module evidence collection (audit only; no installation)."
    echo "Source roots: out/msm-kernel-cupid, out/target/product/cupid/obj/DLKM_OBJ/kernel_platform, device/qcom/cupid-kernel"
    ko_count=$(find "$MODULE_AUDIT" -type f -name '*.ko' | wc -l)
    meta_count=$(find "$MODULE_AUDIT" -type f \
      \( -name '.config' -o -name 'Module.symvers' -o -name 'modules.order' \
         -o -name 'modules.load' -o -name 'vendor_boot.modules.load' \
         -o -name 'modules.dep' -o -name 'modules.dep.bin' \
         -o -name 'modules.alias' -o -name 'modules.alias.bin' \
         -o -name 'modules.list.*' -o -name 'modules.blocklist.*' \
         -o -name 'modules.vendor_blocklist.*' \
         -o -name 'vendor_dlkm.modules.load' -o -name 'vendor_dlkm.modules.blocklist' \) | wc -l)
    echo "KO_COUNT=$ko_count"
    dist_ko_count=$(find "$SRCROOT/out/msm-kernel-cupid" -type f -name '*.ko' 2>/dev/null | wc -l || true)
    dlkm_stage_ko_count=$(find "$SRCROOT/out/target/product/cupid/obj/DLKM_OBJ/kernel_platform" -type f -name '*.ko' 2>/dev/null | wc -l || true)
    first_stage_ko_count=$(find "$SRCROOT/device/qcom/cupid-kernel" -maxdepth 1 -type f -name '*.ko' 2>/dev/null | wc -l || true)
    vendor_dlkm_ko_count=$(find "$SRCROOT/device/qcom/cupid-kernel/vendor_dlkm" -type f -name '*.ko' 2>/dev/null | wc -l || true)
    echo "BUILD_TREE_KO_COUNT=$dist_ko_count"
    echo "DLKM_COMPILE_OUTPUT_KO_COUNT=$dlkm_stage_ko_count"
    for stage in initramfs_staging vendor_dlkm_staging; do
      stage_root="$SRCROOT/out/msm-kernel-cupid/staging/$stage"
      if [ -d "$stage_root" ]; then
        stage_ko_count=$(find "$stage_root" -type f -name '*.ko' | wc -l)
        stage_meta_count=$(find "$stage_root" -type f \
          \( -name 'modules.order' -o -name 'modules.load' -o -name 'modules.dep' -o -name 'modules.dep.bin' \
             -o -name 'modules.alias' -o -name 'modules.alias.bin' -o -name 'modules.softdep' -o -name 'modules.blocklist' \) | wc -l)
        echo "${stage}_STATUS=PRESENT"
        echo "${stage}_KO_COUNT=$stage_ko_count"
        echo "${stage}_METADATA_COUNT=$stage_meta_count"
      else
        echo "${stage}_STATUS=NOT_FOUND"
      fi
    done
    echo "DEVICE_FIRST_STAGE_KO_COUNT=$first_stage_ko_count"
    echo "DEVICE_VENDOR_DLKM_KO_COUNT=$vendor_dlkm_ko_count"
    echo "CORE_METADATA_COUNT=$meta_count"
    dep_metadata_count=$(find "$MODULE_AUDIT" -type f \
      \( -name 'modules.dep' -o -name 'modules.dep.bin' \) | wc -l)
    if [ "$dep_metadata_count" -gt 0 ]; then
      echo "MODULE_DEPENDENCY_METADATA=COLLECTED_NOT_VALIDATED"
    else
      echo "MODULE_DEPENDENCY_METADATA=NOT_FOUND"
    fi
    echo "MODULE_DEPENDENCY_GRAPH=NOT_VALIDATED"
    if [ "$ko_count" -eq 0 ]; then
      echo "STATUS=WARN_NO_DEVICE_MODULES_FOUND"
    else
      echo "STATUS=MODULE_FILES_COLLECTED_NOT_ABI_VERIFIED"
    fi
    if [ "$meta_count" -eq 0 ]; then
      echo "METADATA_STATUS=WARN_NO_MODULE_METADATA_FOUND"
    else
      echo "METADATA_STATUS=COLLECTED_REQUIRES_REVIEW"
    fi
  } > "$GITHUB_WORKSPACE/artifact-summary/DEVICE-MODULES-STATUS.txt"
  if [ -d "$MODULE_AUDIT" ]; then
    find "$MODULE_AUDIT" -type f -print0 | sort -z | xargs -0 -r sha256sum \
      > "$GITHUB_WORKSPACE/artifact-summary/DEVICE-MODULES-SHA256SUMS.txt"
  fi
  python3 "$GITHUB_WORKSPACE/.github/scripts/09-audit-module-stage-split.py" \
    "$SRCROOT/out/msm-kernel-cupid/dist" \
    "$GITHUB_WORKSPACE/artifact-summary/MODULE-STAGE-SPLIT-STATUS.txt" \
    "$SRCROOT/device/qcom/cupid-kernel" \
    "$SRCROOT/kernel_platform/msm-kernel/modules.list.msm.cupid"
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
{
  echo "KERNEL_BUILD_STEP_OUTCOME=${KERNEL_BUILD_OUTCOME:-UNKNOWN}"
  echo "KERNEL_PACKAGE_STEP_OUTCOME=${KERNEL_PACKAGE_OUTCOME:-UNKNOWN}"
  case "${KERNEL_BUILD_OUTCOME:-unknown}" in
    success)
      echo "UPSTREAM_DEPMOD_RESULT=PASS_BUILD_STEP_COMPLETED"
      ;;
    failure)
      if [ -s "$GITHUB_WORKSPACE/build-cupid.log" ] && grep -Fq "needs unknown symbol" "$GITHUB_WORKSPACE/build-cupid.log"; then
        echo "UPSTREAM_DEPMOD_RESULT=UNKNOWN_SYMBOL_FAILURE_REPORTED"
      else
        echo "UPSTREAM_DEPMOD_RESULT=BUILD_FAILED_DEPMOD_RESULT_NOT_IDENTIFIED"
      fi
      ;;
    cancelled)
      echo "UPSTREAM_DEPMOD_RESULT=BUILD_CANCELLED"
      ;;
    skipped)
      echo "UPSTREAM_DEPMOD_RESULT=BUILD_SKIPPED"
      ;;
    *)
      echo "UPSTREAM_DEPMOD_RESULT=UNKNOWN_OUTCOME_NOT_EXPOSED"
      ;;
  esac
} > "$GITHUB_WORKSPACE/artifact-summary/BUILD-STEP-OUTCOMES.txt"
