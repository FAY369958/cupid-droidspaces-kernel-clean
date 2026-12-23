#!/usr/bin/env bash
set -euo pipefail

ROOT="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
shopt -s nullglob
scripts=("$ROOT"/.github/scripts/*.sh)
[ "${#scripts[@]}" -gt 0 ] || { echo "ERROR: no build scripts found"; exit 1; }

for script in "${scripts[@]}"; do
  bash -n "$script"
  echo "SHELL_SYNTAX=PASS ${script#"$ROOT"/}"
done

python3 - "$ROOT/.github/scripts/06-package-anykernel3-flashable-kernel-zip.sh" <<'PY'
import ast
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text()
blocks = re.findall(
    r"(?m)^python3\b[^\n]*<<'PY'\s*\n(.*?)^PY\s*$",
    source,
    re.S,
)
if len(blocks) != 3:
    raise SystemExit(f"ERROR: expected 3 embedded Python blocks, found {len(blocks)}")

parsed = []
for index, block in enumerate(blocks, 1):
    try:
        parsed.append(ast.parse(block, filename=f"{path}:python-block-{index}"))
    except SyntaxError as exc:
        raise SystemExit(f"ERROR: embedded Python block {index}: {exc}")

# The second block builds the custom flash_boot() replacement. Ensure its
# final shell command retains the closing quote after Python string decoding.
assignments = [
    node for node in ast.walk(parsed[1])
    if isinstance(node, ast.Assign)
    and any(isinstance(target, ast.Name) and target.id == "new_write" for target in node.targets)
]
if len(assignments) != 1:
    raise SystemExit("ERROR: expected exactly one new_write assignment")
new_write = ast.literal_eval(assignments[0].value)
if not new_write.splitlines()[-1].endswith('could not be restored."'):
    raise SystemExit("ERROR: generated flash_boot shell command has a missing closing quote")

required_flash_contract = [
    'partsize=$(blockdev --getsize64 "$BLOCK"',
    '[ "$partsize" = "201326592" ]',
    'dd if=/dev/zero of="$AKHOME/boot-flash.img" bs=1048576 count=192',
    'dd if=boot-new.img of="$AKHOME/boot-flash.img" bs=1048576 conv=notrunc',
    'cmp -s "$AKHOME/boot-flash.img" "$BLOCK"',
    'dd if=boot.img of="$BLOCK" bs=1048576 count=192',
    'cmp -s boot.img "$BLOCK"',
    'blockdev --setro "$BLOCK"',
]
missing_flash = [item for item in required_flash_contract if item not in new_write]
if missing_flash:
    raise SystemExit("ERROR: generated flash_boot safety contract missing: " + ", ".join(missing_flash))
for forbidden in (
    "dd if=/dev/zero of=$BLOCK",
    "flash_erase $BLOCK",
    "nandwrite -p $BLOCK",
    "cat boot-new.img /dev/zero > $BLOCK",
):
    if forbidden in new_write:
        raise SystemExit("ERROR: unsafe upstream flash path remains in generated flash_boot: " + forbidden)

required_installer_contract = [
    '"(?m)^do.modules=.*$": "do.modules=0"',
    '"(?m)^BLOCK=.*$": "BLOCK=boot;"',
    '"(?m)^IS_SLOT_DEVICE=.*$": "IS_SLOT_DEVICE=1;"',
    '"(?m)^PATCH_VBMETA_FLAG=.*$": "PATCH_VBMETA_FLAG=0;"',
    'SLOT_SELECT=active; # select current active slot before core setup',
    'split_boot; # preserve the installed boot ramdisk',
    'flash_boot; # kernel-only update; keep current ramdisk',
    'Boot partition does not match active slot; refusing to flash.',
]
missing_installer = [item for item in required_installer_contract if item not in source]
if missing_installer:
    raise SystemExit("ERROR: generated AnyKernel installer contract missing: " + ", ".join(missing_installer))

# Guard the module stage-split audit script.
module_split_audit = pathlib.Path(sys.argv[1]).with_name("09-audit-module-stage-split.py").read_text()
for marker in (
    "vendor_dlkm.modules.load",
    "FIRST_STAGE_MISSING_COUNT=",
    "STAGE_LIST_OVERLAP_COUNT=",
    "DIST_UNCLASSIFIED_COUNT=",
    "FAIL_REVIEW_REQUIRED",\n    "VENDOR_LIST_COMPLEMENT_MISMATCH_COUNT=",\n    "COPIED_OUTPUT_STATUS=PASS_COPIED_FILES_MATCH",
    "PASS_LISTS_COVER_DIST",
    "WARN_FIRST_STAGE_FALLBACK",
    "WARN_VENDOR_LIST_MISSING",
    "SOURCE_MODULE_POLICY=FOUND",
    "SOURCE_POLICY_FIRST_STAGE_MISMATCH_COUNT=",
):
    if marker not in module_split_audit:
        raise SystemExit("ERROR: module stage-split audit contract missing: " + marker)

# Guard the evidence collector against ambiguous labels and false PASS states.
collector = pathlib.Path(sys.argv[1]).with_name("07-collect-build-outputs.sh").read_text()
required_collector_markers = [
    "abi_symbollist.raw",
    'cp "$OUT/$f" "$GITHUB_WORKSPACE/artifact-summary/gki-common-$f"',
    'cp "$DEVICE_OUT/$f" "$GITHUB_WORKSPACE/artifact-summary/device-$f"',
    "abi_gki_aarch64_qcom",
    "modules.dep.bin",
    "MODULE_DEPENDENCY_METADATA=COLLECTED_NOT_VALIDATED",
    "MODULE_DEPENDENCY_METADATA=NOT_FOUND",
    "MODULE_DEPENDENCY_GRAPH=NOT_VALIDATED",
    "09-audit-module-stage-split.py",
    "MODULE-STAGE-SPLIT-STATUS.txt",
    ' "$SRCROOT/device/qcom/cupid-kernel"',
    "COPIED_OUTPUT_AUDIT=RUN",
    "COPIED_OUTPUT_STATUS=FAIL_REVIEW_REQUIRED",
    "COPIED_OUTPUT_STATUS=PASS_COPIED_FILES_MATCH",
    'rm -rf "$MODULE_AUDIT"',
    'unexpected module audit output path',
    "modules.alias.bin",
    "initramfs_staging",
    "vendor_dlkm_staging",
    "DEPMOD_UNKNOWN_SYMBOL_DIAGNOSTIC=NOT_REPORTED",
    "MODPOST_STATUS=NO_WARNINGS_SEEN_IN_LOG",
    "STOCK_VENDOR_MODULE_ABI=NOT_VERIFIED",
    "GKI-ABI-CRC-CHECK.txt",
    "GKI_ABI_CRC_CHECK=PASS",
]
missing = [item for item in required_collector_markers if item not in collector]
if missing:
    raise SystemExit("ERROR: collector evidence contract missing: " + ", ".join(missing))
if "MODPOST_STATUS=PASS_NO_WARNINGS" in collector:
    raise SystemExit("ERROR: collector must not report PASS when the build log is absent")
if "abi_symbollist-source" in collector:
    raise SystemExit("ERROR: generated abi_symbollist must not be mislabeled as a source baseline")

# Verify the workflow passes real step outcomes into the always-run collector.
workflow = path.parents[1] / "workflows" / "build-cupid.yml"
workflow_text = workflow.read_text()
required_workflow_markers = [
    "id: build_kernel",
    "id: package_kernel",
    "KERNEL_BUILD_OUTCOME: ${{ steps.build_kernel.outcome }}",
    "KERNEL_PACKAGE_OUTCOME: ${{ steps.package_kernel.outcome }}",
    "if: always()",
]
missing_workflow = [item for item in required_workflow_markers if item not in workflow_text]
if missing_workflow:
    raise SystemExit("ERROR: workflow outcome reporting missing: " + ", ".join(missing_workflow))
if re.search(r"(?m)^\s*push\s*:", workflow_text):
    raise SystemExit("ERROR: kernel build workflow must remain manual-dispatch only")

# The Cupid mixed build skips the upstream build_abi-only strict-mode branch.
# Assert that the outer msm-kernel config explicitly enables trimming + strict
# symbol-name comparison, and that build verification checks the outer outputs.
config_script = path.with_name("04-apply-droidspaces-5-10-kabi-patches-and-config.sh").read_text()
build_script = path.with_name("05-build-xiaomi-12-cupid-kernel.sh").read_text()
for marker in ("TRIM_NONLISTED_KMI=1", "KMI_SYMBOL_LIST_STRICT_MODE=1"):
    if marker not in config_script:
        raise SystemExit("ERROR: outer Cupid KMI strict configuration missing: " + marker)
for marker in (
    'DEVICE_OUT="$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/msm-kernel"',
    '"$DEVICE_OUT/Module.symvers"',
    '"$DEVICE_OUT/abi_symbollist.raw"',
    'KMI_STRICT_CHECK_SCOPE=VMLINUX_ONLY',
):
    if marker not in build_script:
        raise SystemExit("ERROR: Cupid device KMI evidence check missing: " + marker)
if 'grep -qw "$sym" "$OUT/Module.symvers"' in build_script:
    raise SystemExit("ERROR: KMI symbols must be checked against the outer device Module.symvers")
if 'grep -w "$sym" "$DEVICE_OUT/Module.symvers"' not in collector:
    raise SystemExit("ERROR: collector KMI evidence must use outer Cupid device Module.symvers")
if 'grep -w "$sym" "$DEVICE_OUT/abi_symbollist.raw"' not in collector:
    raise SystemExit("ERROR: collector KMI evidence must use outer Cupid device abi_symbollist.raw")
# The flashable ZIP must use only the final device Image, cross-checked
# against the parent DIST_DIR output; no GKI-child or recursive fallback.
package_script = path.with_name("06-package-anykernel3-flashable-kernel-zip.sh").read_text()
build_script = path.with_name("05-build-xiaomi-12-cupid-kernel.sh").read_text()
for marker in (
    'IMAGE="$GITHUB_WORKSPACE/src/device/qcom/cupid-kernel/Image"',
    'FINAL_DIST_IMAGE="$GITHUB_WORKSPACE/src/out/msm-kernel-cupid/dist/Image"',
    'cmp -s "$IMAGE" "$FINAL_DIST_IMAGE"',
):
    if marker not in package_script:
        raise SystemExit("ERROR: AnyKernel package source contract missing: " + marker)
if "gki_kernel/common/arch/arm64/boot/Image" in package_script or 'find "$GITHUB_WORKSPACE/src/device/qcom/cupid-kernel"' in package_script:
    raise SystemExit("ERROR: AnyKernel package must not fall back to a GKI child or recursive Image search")
for marker in (
    'cmp -s "$COMMON_IMAGE" "$FINAL_DIST_IMAGE"',
    'cmp -s "$FINAL_DIST_IMAGE" "$DEVICE_IMAGE"',
):
    if marker not in build_script:
        raise SystemExit("ERROR: final kernel Image chain verification missing: " + marker)
if 'KERNEL-ABI-CONFIG.txt' in collector and ' "$DEVICE_OUT/.config"' not in collector:
    raise SystemExit("ERROR: KERNEL-ABI-CONFIG evidence must be read from Cupid device .config")
package_script = path.with_name("06-package-anykernel3-flashable-kernel-zip.sh").read_text()
for marker in (
    'unzip -Z1 "$ZIP" > "$ZIP_LIST"',
    "grep -qx",
    "unverified kernel module found inside flashable ZIP",
    'unzip -p "$ZIP" Image | sha256sum',
    'release/Image.sha256',
    'release/SHA256SUMS.txt',
):
    if marker not in package_script:
        raise SystemExit("ERROR: package content/hash verification missing: " + marker)
if "ZIP_MODULE_SCAN=PASS" not in package_script:
    raise SystemExit("ERROR: ZIP module scan result missing")
for marker in (
    'rm -rf "$RELEASE" "$PKG"',
    "grep -qx 'do.devicecheck=1' \"$PKG/anykernel.sh\"",
    "grep -qx 'device.name1=cupid' \"$PKG/anykernel.sh\"",
    "grep -qx 'BLOCK=boot;' \"$PKG/anykernel.sh\"",
):
    if marker not in package_script:
        raise SystemExit("ERROR: clean-release/device-identity preflight missing: " + marker)
# Pin the external source revisions used by this build. A moved ref must never
# silently change the source tree that produces the flashable kernel.
sync_script = path.with_name("03-sync-xiaomi-sm8450-kernel-source.sh").read_text()
required_source_pins = [
    "repo init -u https://github.com/xiaomi-sm8450-kernel/manifest.git -b 7d9349bab4a9ab8b6a4e1eb226a60a46968c6cb7",
    'test "$(git -C kernel_platform/common rev-parse HEAD)" = "061410a787bbe35cea1e70c63daf597323f8cd2c"',
    "git -C kernel_platform/msm-kernel checkout 21035f5aafbbfd2f59b596e008d78b3f3c767709",
    "git -C kernel_platform/build checkout 8488cc7b670607aa652310cf8eac6a92047b77f1",
    "git -C kernel_platform/script checkout 0e02eb51742f88a14153c1193f47b3ec1f8172fa",
]
missing_pins = [item for item in required_source_pins if item not in sync_script]
if missing_pins:
    raise SystemExit("ERROR: pinned source revision contract missing: " + ", ".join(missing_pins))

patch_script = path.with_name("04-apply-droidspaces-5-10-kabi-patches-and-config.sh").read_text()
if "0595f961392fe755ef0da6dacc592064d41cc3a7" not in patch_script:
    raise SystemExit("ERROR: Droidspaces patch source revision is not pinned")
if 'git -C /tmp/Droidspaces-OSS checkout 0595f961392fe755ef0da6dacc592064d41cc3a7' not in patch_script:
    raise SystemExit("ERROR: Droidspaces checkout does not enforce the pinned revision")

# Keep the build explicitly manual and constrained to main; no automatic
# source-push or scheduled invocation may start an expensive kernel build.
if "workflow_dispatch:" not in workflow_text:
    raise SystemExit("ERROR: manual workflow_dispatch trigger missing")
if "if: github.ref == 'refs/heads/main'" not in workflow_text:
    raise SystemExit("ERROR: build job is not restricted to main")
for forbidden_trigger in ("push:", "pull_request:", "schedule:"):
    if re.search(r"(?m)^\s*" + re.escape(forbidden_trigger), workflow_text):
        raise SystemExit("ERROR: automatic workflow trigger is forbidden: " + forbidden_trigger)


# Verify stable de-duplication of the pinned Cupid first-stage module list.
for marker in (
    'MODULES_LIST_FILE="$MSM_KERNEL_DIR/modules.list.msm.cupid"',
    'MODULES_LIST_DUPLICATES_REMOVED=',
    'MODULES_LIST_NORMALIZATION=PASS',
    'if name in seen:',
    'source.write_text',
):
    if marker not in patch_script:
        raise SystemExit("ERROR: Cupid modules.list normalization contract missing: " + marker)

# Verify post-defconfig ordering and the dual-tree ABI patch contract.
for marker in (
    "POST_DEFCONFIG_CMDS",
    "append_cmd POST_DEFCONFIG_CMDS",
    "apply_cupid_droidspaces_config",
    "olddefconfig",
    "CONFIG_KASAN_HW_TAGS",
    'git -C "$target" apply --check',
    'apply_cupid_subpage_dma_hook "$KERNEL_DIR"',
    'apply_cupid_subpage_dma_hook "$MSM_KERNEL_DIR"',
    'cmp -s "$MSM_KERNEL_DIR/android/abi_gki_aarch64.xml" "$KERNEL_DIR/android/abi_gki_aarch64.xml"',
):
    if marker not in patch_script:
        raise SystemExit("ERROR: Cupid post-defconfig / dual-tree ABI contract missing: " + marker)

print("CUPID_FINAL_IMAGE_AND_CONFIG_PREFLIGHT=PASS")

print("CUPID_OUTER_KMI_STRICT_PREFLIGHT=PASS")

print("WORKFLOW_OUTCOME_PREFLIGHT=PASS")
print("COLLECTOR_EVIDENCE_PREFLIGHT=PASS")
print("EMBEDDED_PYTHON_SYNTAX=PASS")
crc_checker = path.with_name("08-check-gki-abi-crcs.py")
try:
    ast.parse(crc_checker.read_text(), filename=str(crc_checker))
except SyntaxError as exc:
    raise SystemExit(f"ERROR: ABI CRC checker syntax: {exc}")

print("GENERATED_FLASH_BOOT_QUOTE=PASS")
print("ABI_CRC_CHECKER_SYNTAX=PASS")
PY

echo "BUILD_SCRIPT_PREFLIGHT=PASS"
