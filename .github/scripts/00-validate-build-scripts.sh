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
    r"(?m)^python3\\b[^\\n]*<<'PY'\\s*\\n(.*?)^PY\\s*$",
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

print("EMBEDDED_PYTHON_SYNTAX=PASS")
print("GENERATED_FLASH_BOOT_QUOTE=PASS")
PY

echo "BUILD_SCRIPT_PREFLIGHT=PASS"
