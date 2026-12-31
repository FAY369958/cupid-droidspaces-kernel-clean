#!/usr/bin/env bash
set -euo pipefail

ROOT="${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is required}"
SRC="$ROOT/src"
OUT="$SRC/out/msm-kernel-cupid/gki_kernel/common"
COMMON="$SRC/kernel_platform/common"
DEST="$ROOT/artifact-summary/kernel-environment"
EXPECTED="5.10.43-android12-9-gb8e472053352-ab8059253"
KERNEL_STATUS="${KERNEL_BUILD_STATUS:-unknown}"
PACKAGE_STATUS="${PACKAGE_BUILD_STATUS:-unknown}"

rm -rf "$DEST"
mkdir -p "$DEST/files/source" "$DEST/files/generated"

copy_dir() {
  local from="$1" to="$2"
  if [ -d "$from" ]; then mkdir -p "$to"; cp -a "$from/." "$to/"; fi
}
copy_file() {
  local from="$1" to="$2"
  if [ -s "$from" ]; then mkdir -p "$(dirname "$to")"; cp -a "$from" "$to"; fi
}

copy_dir "$COMMON/include" "$DEST/files/source/include"
copy_dir "$COMMON/arch/arm64/include" "$DEST/files/source/arch/arm64/include"
copy_dir "$OUT/include/generated" "$DEST/files/generated/include/generated"
copy_dir "$OUT/include/config" "$DEST/files/generated/include/config"
copy_dir "$OUT/arch/arm64/include/generated" "$DEST/files/generated/arch/arm64/include/generated"
copy_dir "$OUT/usr/include" "$DEST/files/generated/usr/include"
copy_file "$OUT/.config" "$DEST/files/.config"
copy_file "$OUT/Module.symvers" "$DEST/files/Module.symvers"
copy_file "$OUT/abi_symbollist.raw" "$DEST/files/abi_symbollist.raw"
copy_file "$OUT/include/config/kernel.release" "$DEST/files/kernel.release"

python3 - "$ROOT" "$DEST" "$EXPECTED" "$KERNEL_STATUS" "$PACKAGE_STATUS" <<'PY'
import hashlib, json, os, pathlib, subprocess, sys
root, dest, expected, kernel_status, package_status = map(str, sys.argv[1:])
root, dest = pathlib.Path(root), pathlib.Path(dest)

PINS = {
    "manifest_commit": "7d9349bab4a9ab8b6a4e1eb226a60a46968c6cb7",
    "common_commit": "061410a787bbe35cea1e70c63daf597323f8cd2c",
    "msm_kernel_commit": "21035f5aafbbfd2f59b596e008d78b3f3c767709",
    "build_commit": "8488cc7b670607aa652310cf8eac6a92047b77f1",
    "script_commit": "0e02eb51742f88a14153c1193f47b3ec1f8172fa",
    "droidspaces_commit": "0595f961392fe755ef0da6dacc592064d41cc3a7",
}
REPO_PATHS = {
    "manifest_commit": root / "src/.repo/manifests",
    "common_commit": root / "src/kernel_platform/common",
    "msm_kernel_commit": root / "src/kernel_platform/msm-kernel",
    "build_commit": root / "src/kernel_platform/build",
    "script_commit": root / "src/kernel_platform/script",
    "droidspaces_commit": pathlib.Path("/tmp/Droidspaces-OSS"),
}
def git_head(path):
    try:
        return subprocess.check_output(["git", "-C", str(path), "rev-parse", "HEAD"],
                                       text=True, stderr=subprocess.DEVNULL).strip()
    except Exception:
        return None
def sha256(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""): h.update(chunk)
    return h.hexdigest()

entries = {}
for p in sorted((dest / "files").rglob("*")):
    if p.is_file():
        entries[p.relative_to(dest).as_posix()] = {
            "size_bytes": p.stat().st_size, "sha256": sha256(p)
        }

release_file = dest / "files/kernel.release"
built = release_file.read_text().strip() if release_file.is_file() else None
required = ["files/.config", "files/Module.symvers", "files/abi_symbollist.raw", "files/kernel.release"]
missing = [x for x in required if not (dest / x).is_file() or (dest / x).stat().st_size == 0]
source_count = sum(1 for base in (dest / "files/source/include",
                                  dest / "files/source/arch/arm64/include")
                   if base.is_dir() for p in base.rglob("*") if p.is_file())
generated_count = sum(1 for p in (dest / "files/generated").rglob("*") if p.is_file())
if source_count == 0: missing.append("source headers (empty or missing)")
if generated_count == 0: missing.append("generated headers (empty or missing)")

actual = {key: git_head(path) for key, path in REPO_PATHS.items()}
pin_mismatches = {key: {"expected": PINS[key], "actual": actual.get(key)}
                  for key in PINS if actual.get(key) != PINS[key]}
if pin_mismatches: missing.append("source revision pin mismatch")

patch = root / "patches/0001-cupid-restore-subpage-dma-trace-hook.patch"
patch_record = {"path": "patches/0001-cupid-restore-subpage-dma-trace-hook.patch",
                "sha256": sha256(patch) if patch.is_file() else None}
if not patch_record["sha256"]: missing.append("Cupid subpage-DMA patch missing")

ready = kernel_status == "success" and built == expected and not missing
status = "READY" if ready else ("FAILED" if kernel_status == "failure" else "INCOMPLETE")
clang_dir = root / "src/kernel_platform/prebuilts-master/clang/host/linux-x86/clang-r416183b/bin"
compiler = clang_dir / ("clang.ccache-real" if (clang_dir / "clang.ccache-real").exists() else "clang")
try:
    clang_version = subprocess.check_output([str(compiler), "--version"], text=True,
                                            stderr=subprocess.STDOUT).splitlines()[0]
except Exception:
    clang_version = None

manifest = {
  "schema_version": 2, "status": status, "project": "cupid-droidspaces-kernel",
  "device": {"name": "Xiaomi 12", "codename": "cupid", "soc": "SM8450", "arch": "arm64"},
  "kernel": {"expected_release": expected, "built_release": built,
             "android_baseline": "12", "linux_baseline": "5.10"},
  "source": {"revisions": actual, "expected_revisions": PINS},
  "patches": [patch_record],
  "toolchain": {"clang_prebuilt": "clang-r416183b", "clang_version": clang_version,
                "runner_os": os.environ.get("RUNNER_OS"),
                "runner_arch": os.environ.get("RUNNER_ARCH")},
  "build": {"kernel_build_status": kernel_status, "package_status": package_status,
            "run_id": os.environ.get("GITHUB_RUN_ID"),
            "run_attempt": os.environ.get("GITHUB_RUN_ATTEMPT"),
            "repository_commit": os.environ.get("GITHUB_SHA")},
  "missing_required": missing,
  "header_counts": {"source_headers": source_count, "generated_files": generated_count},
  "files": entries
}
(dest / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
PY

tar -C "$DEST" -czf "$DEST/kernel-environment.tar.gz" files manifest.json
sha256sum "$DEST/kernel-environment.tar.gz" > "$DEST/kernel-environment.tar.gz.sha256"
echo "KERNEL_ENVIRONMENT_STATUS=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["status"])' "$DEST/manifest.json")"
