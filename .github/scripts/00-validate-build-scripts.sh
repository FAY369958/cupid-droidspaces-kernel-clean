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

# Guard the evidence collector against ambiguous labels and false PASS states.
collector = pathlib.Path(sys.argv[1]).with_name("07-collect-build-outputs.sh").read_text()
required_collector_markers = [
    "abi_symbollist.raw",
    "abi_gki_aarch64_qcom",
    "modules.dep.bin",
    "modules.alias.bin",
    "initramfs_staging",
    "vendor_dlkm_staging",
    "DEPMOD_UNKNOWN_SYMBOL_DIAGNOSTIC=NOT_REPORTED",
    "MODPOST_STATUS=NO_WARNINGS_SEEN_IN_LOG",
    "STOCK_VENDOR_MODULE_ABI=NOT_VERIFIED",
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
if re.search(r"(?m)^\\s*push\\s*:", workflow_text):
    raise SystemExit("ERROR: kernel build workflow must remain manual-dispatch only")

print("WORKFLOW_OUTCOME_PREFLIGHT=PASS")
print("COLLECTOR_EVIDENCE_PREFLIGHT=PASS")
print("EMBEDDED_PYTHON_SYNTAX=PASS")
print("GENERATED_FLASH_BOOT_QUOTE=PASS")
PY

echo "BUILD_SCRIPT_PREFLIGHT=PASS"
