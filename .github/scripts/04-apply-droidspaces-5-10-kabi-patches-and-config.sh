#!/usr/bin/env bash
set -euo pipefail
git clone https://github.com/ravindu644/Droidspaces-OSS.git /tmp/Droidspaces-OSS
git -C /tmp/Droidspaces-OSS checkout 0595f961392fe755ef0da6dacc592064d41cc3a7
KERNEL_DIR="$GITHUB_WORKSPACE/src/kernel_platform/common"
PATCH_DIR="/tmp/Droidspaces-OSS/Documentation/resources/kernel-patches/GKI/below-kernel-6.12"

test -f "$KERNEL_DIR/include/linux/sched.h"
test -f "$KERNEL_DIR/include/linux/sched/user.h"
test -f "$KERNEL_DIR/arch/arm64/configs/gki_defconfig"

# Apply each patch only after a zero-fuzz dry run against the exact
# source state produced by all preceding patches.
patch --dry-run --batch --fuzz=0 -p1 -d "$KERNEL_DIR" < "$PATCH_DIR/001.GKI-below-6.12-fix_sysvipc_kabi_6_7_8.patch"
patch --batch --fuzz=0 -p1 -d "$KERNEL_DIR" < "$PATCH_DIR/001.GKI-below-6.12-fix_sysvipc_kabi_6_7_8.patch"
patch --dry-run --batch --fuzz=0 -p1 -d "$KERNEL_DIR" < "$PATCH_DIR/002.5.10_or_lower_use_android_abi_padding_for_posix_mqueue.patch"
patch --batch --fuzz=0 -p1 -d "$KERNEL_DIR" < "$PATCH_DIR/002.5.10_or_lower_use_android_abi_padding_for_posix_mqueue.patch"

# Restore the Android 5.10 subpage-DMA vendor hook in BOTH kernel trees.
# The GKI build first prepares common, then builds the cupid msm-kernel tree.
# sanity_check_abi() requires the two ABI XML files to be byte-identical.
CUPID_FIX_PATCH="$GITHUB_WORKSPACE/patches/0001-cupid-restore-subpage-dma-trace-hook.patch"
MSM_KERNEL_DIR="$GITHUB_WORKSPACE/src/kernel_platform/msm-kernel"
test -s "$CUPID_FIX_PATCH"
test -d "$MSM_KERNEL_DIR"

apply_cupid_subpage_dma_hook() {
  local target="$1"
  if grep -q 'DECLARE_HOOK(android_vh_subpage_dma_contig_alloc' "$target/include/trace/hooks/mm.h"; then
    echo "ERROR: subpage DMA hook already exists before patching in $target" >&2
    return 1
  fi
  git -C "$target" apply --check --whitespace=error "$CUPID_FIX_PATCH"
  git -C "$target" apply --whitespace=error "$CUPID_FIX_PATCH"
  grep -q 'DECLARE_HOOK(android_vh_subpage_dma_contig_alloc' "$target/include/trace/hooks/mm.h"
  grep -q 'trace_android_vh_subpage_dma_contig_alloc' "$target/kernel/dma/contiguous.c"
  grep -q 'EXPORT_TRACEPOINT_SYMBOL_GPL(android_vh_subpage_dma_contig_alloc)' "$target/drivers/android/vendor_hooks.c"
  grep -qw '__tracepoint_android_vh_subpage_dma_contig_alloc' "$target/android/abi_gki_aarch64_qcom"
  grep -q "__tracepoint_android_vh_subpage_dma_contig_alloc.*crc='0x63c884a5'" "$target/android/abi_gki_aarch64.xml"
  grep -q "filepath='include/trace/hooks/mm.h' line='130'.*elf-symbol-id='__tracepoint_android_vh_subpage_dma_contig_alloc'" "$target/android/abi_gki_aarch64.xml"
}

apply_cupid_subpage_dma_hook "$KERNEL_DIR"
apply_cupid_subpage_dma_hook "$MSM_KERNEL_DIR"

# The msm-kernel tree's Android setlocalversion appends a Git SCM suffix.
# The hook patch makes this pinned source tree dirty; the extra "-dirty"
# pushes its release string past UTS_LEN=64. Record the exact, already
# ABI-verified local patch as a local commit so the SCM suffix is only
# "-g<short-hash>" and stays within the kernel's 64-character limit.
git -C "$MSM_KERNEL_DIR" -c user.name="Cupid Kernel Build" \
  -c user.email="cupid-kernel-build@localhost" add -- \
  drivers/android/vendor_hooks.c \
  include/trace/hooks/mm.h \
  kernel/dma/contiguous.c \
  android/abi_gki_aarch64_qcom \
  android/abi_gki_aarch64.xml
git -C "$MSM_KERNEL_DIR" -c user.name="Cupid Kernel Build" \
  -c user.email="cupid-kernel-build@localhost" commit -m \
  "cupid: restore Android subpage DMA vendor hook"
if [ -n "$(git -C "$MSM_KERNEL_DIR" status --porcelain)" ]; then
  echo "ERROR: msm-kernel source tree is still dirty after recording the Cupid hook patch." >&2
  git -C "$MSM_KERNEL_DIR" status --short >&2
  exit 1
fi
echo "CUPID_MSM_KERNEL_SCM_CLEAN=PASS"
MSM_LOCALVERSION_SUFFIX="$(git -C "$MSM_KERNEL_DIR" describe --always --dirty)"
echo "CUPID_MSM_KERNEL_SCM_SUFFIX=$MSM_LOCALVERSION_SUFFIX"

# Fail early with a precise message instead of reaching the late build hook.
if ! cmp -s "$MSM_KERNEL_DIR/android/abi_gki_aarch64.xml" "$KERNEL_DIR/android/abi_gki_aarch64.xml"; then
  echo "ERROR: common and msm-kernel ABI XML files still differ after applying the identical Cupid hook patch." >&2
  diff -u "$MSM_KERNEL_DIR/android/abi_gki_aarch64.xml" "$KERNEL_DIR/android/abi_gki_aarch64.xml" | head -n 80 || true
  exit 1
fi
echo "CUPID_SUBPAGE_DMA_HOOK_BOTH_TREES=PASS"
echo "CUPID_GKI_ABI_XML_SYNC=PASS"

# Keep upstream gki_defconfig byte-for-byte intact: Xiaomi's
# check_defconfig compares savedefconfig against this source file.
# Apply Droidspaces-required options only after that check passes.
GKI_BUILD_CONFIG="$KERNEL_DIR/build.config.gki"
test -f "$GKI_BUILD_CONFIG"
python3 - "$GKI_BUILD_CONFIG" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
source = path.read_text()
anchor = 'POST_DEFCONFIG_CMDS="check_defconfig"'
if source.count(anchor) != 1:
    raise SystemExit("ERROR: unexpected build.config.gki POST_DEFCONFIG_CMDS anchor")
addition = r"""
function apply_cupid_droidspaces_config() {
  "${ROOT_DIR}/${KERNEL_DIR}/scripts/config" --file "${OUT_DIR}/.config" \
    --enable NAMESPACES \
    --enable SYSVIPC \
    --enable POSIX_MQUEUE \
    --enable IPC_NS \
    --enable PID_NS \
    --enable DEVTMPFS \
    --enable NETFILTER_XT_MATCH_ADDRTYPE \
    --enable KASAN_HW_TAGS \
    --enable MACVLAN \
    --enable IP6_NF_NAT \
    --enable IP6_NF_TARGET_MASQUERADE \
    --enable USER_NS \
    --enable IP_NF_TARGET_REJECT \
    --enable IP6_NF_TARGET_REJECT \
    --enable NETFILTER_XT_TARGET_LOG \
    --enable NETFILTER_XT_MATCH_RECENT \
    --enable IP_SET \
    --enable IP_SET_HASH_IP \
    --enable IP_SET_HASH_NET \
    --enable NETFILTER_XT_SET \
    --enable TMPFS_POSIX_ACL \
    --enable TMPFS_XATTR \
    --disable LOCALVERSION_AUTO \
    --set-str LOCALVERSION ""
  (
    cd "${ROOT_DIR}/${KERNEL_DIR}"
    make "${TOOL_ARGS[@]}" O="${OUT_DIR}" "${MAKE_ARGS[@]}" olddefconfig
  )
  # Core requirements are mandatory; optional extras must never block a valid build.
  for key in CONFIG_NAMESPACES CONFIG_SYSVIPC CONFIG_POSIX_MQUEUE CONFIG_IPC_NS CONFIG_PID_NS CONFIG_DEVTMPFS CONFIG_NETFILTER_XT_MATCH_ADDRTYPE CONFIG_KASAN_HW_TAGS; do
    grep -qx "${key}=y" "${OUT_DIR}/.config" || {
      echo "ERROR: Kconfig did not retain required ${key}=y" >&2
      return 1
    }
  done
  for key in CONFIG_MACVLAN CONFIG_IP6_NF_NAT CONFIG_IP6_NF_TARGET_MASQUERADE CONFIG_USER_NS CONFIG_IP_NF_TARGET_REJECT CONFIG_IP6_NF_TARGET_REJECT CONFIG_NETFILTER_XT_TARGET_LOG CONFIG_NETFILTER_XT_MATCH_RECENT CONFIG_IP_SET CONFIG_IP_SET_HASH_IP CONFIG_IP_SET_HASH_NET CONFIG_NETFILTER_XT_SET CONFIG_TMPFS_POSIX_ACL CONFIG_TMPFS_XATTR; do
    if grep -qx "${key}=y" "${OUT_DIR}/.config"; then
      echo "DROIDSPACES_OPTIONAL_${key#CONFIG_}=ENABLED"
    else
      echo "DROIDSPACES_OPTIONAL_${key#CONFIG_}=SKIPPED (unsupported or dependency unavailable)"
    fi
  done
  grep -qx '# CONFIG_LOCALVERSION_AUTO is not set' "${OUT_DIR}/.config" || {
    echo "ERROR: CONFIG_LOCALVERSION_AUTO must be disabled for the pinned Cupid release string" >&2
    return 1
  }
  grep -qx 'CONFIG_LOCALVERSION=""' "${OUT_DIR}/.config" || {
    echo "ERROR: CONFIG_LOCALVERSION must be empty for the pinned Cupid release string" >&2
    return 1
  }
  echo "DROIDSPACES_POST_DEFCONFIG_CONFIG=PASS"
}
append_cmd POST_DEFCONFIG_CMDS 'apply_cupid_droidspaces_config'
"""
path.write_text(source.replace(anchor, anchor + "\n" + addition, 1))
PY

mkdir -p "$GITHUB_WORKSPACE/src/out/target/product/cupid"
