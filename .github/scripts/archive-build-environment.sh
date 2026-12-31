#!/usr/bin/env bash
set -euo pipefail

ROOT="${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is required}"
SRC="$ROOT/src"
OUT="$SRC/out/msm-kernel-cupid/gki_kernel/common"
COMMON="$SRC/kernel_platform/common"
DEST="$ROOT/artifact-summary/kernel-environment"
EXPECTED="5.10.43-android12-9-gb8e472053352-ab8059253"

rm -rf "$DEST"
mkdir -p "$DEST/files/source" "$DEST/files/generated"

copy_dir() {
  local from="$1" to="$2"
  if [ -d "$from" ]; then
    mkdir -p "$to"
    cp -a "$from/." "$to/"
  fi
}

copy_file() {
  local from="$1" to="$2"
  if [ -s "$from" ]; then
    mkdir -p "$(dirname "$to")"
    cp -a "$from" "$to"
  fi
}

# Source headers are tied to the exact source revision recorded below.
copy_dir "$COMMON/include" "$DEST/files/source/include"
copy_dir "$COMMON/arch/arm64/include" "$DEST/files/source/arch/arm64/include"

# Generated headers and ABI inputs come from this exact build output.
copy_dir "$OUT/include/generated" "$DEST/files/generated/include/generated"
copy_dir "$OUT/include/config" "$DEST/files/generated/include/config"
copy_dir "$OUT/arch/arm64/include/generated" "$DEST/files/generated/arch/arm64/include/generated"
copy_dir "$OUT/usr/include" "$DEST/files/generated/usr/include"
copy_file "$OUT/.config" "$DEST/files/.config"
copy_file "$OUT/Module.symvers" "$DEST/files/Module.symvers"
copy_file "$OUT/abi_symbollist.raw" "$DEST/files/abi_symbollist.raw"
copy_file "$OUT/include/config/kernel.release" "$DEST/files/kernel.release"

python3 - "$ROOT" "$DEST" "$EXPECTED" "${BUILD_JOB_STATUS:-unknown}" <<'PY'
import hashlib, json, os, pathlib, subprocess, sys
root, dest, expected, job_status = map(str, sys.argv[1:])
root, dest = pathlib.Path(root), pathlib.Path(dest)
files = {}
for p in sorted((dest / "files").rglob("*")):
    if p.is_file():
        h = hashlib.sha256()
        with p.open("rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                h.update(chunk)
        files[p.relative_to(dest).as_posix()] = {
            "size_bytes": p.stat().st_size, "sha256": h.hexdigest()
        }

def git_head(path):
    try:
        return subprocess.check_output(
            ["git", "-C", str(path), "rev-parse", "HEAD"],
            text=True, stderr=subprocess.DEVNULL).strip()
    except Exception:
        return None

release_file = dest / "files/kernel.release"
built = release_file.read_text().strip() if release_file.is_file() else None
required_files = ["files/.config", "files/Module.symvers",
                  "files/abi_symbollist.raw", "files/kernel.release"]
missing = [
    x for x in required_files
    if not (dest / x).is_file() or (dest / x).stat().st_size == 0
]
source_header_count = sum(
    1 for base in (dest / "files/source/include",
                   dest / "files/source/arch/arm64/include")
    if base.is_dir() for p in base.rglob("*") if p.is_file()
)
generated_header_count = sum(
    1 for p in (dest / "files/generated").rglob("*") if p.is_file()
)
if source_header_count == 0:
    missing.append("source headers (empty or missing)")
if generated_header_count == 0:
    missing.append("generated headers (empty or missing)")
ready = job_status == "success" and built == expected and not missing
status = "READY" if ready else ("FAILED" if job_status not in ("success", "unknown") else "INCOMPLETE")
manifest = {
  "schema_version": 1,
  "status": status,
  "project": "cupid-droidspaces-kernel",
  "device": {"name": "Xiaomi 12", "codename": "cupid", "soc": "SM8450", "arch": "arm64"},
  "kernel": {"expected_release": expected, "built_release": built, "android_baseline": "12", "linux_baseline": "5.10"},
  "source": {
    "common_commit": git_head(root / "src/kernel_platform/common"),
    "msm_kernel_commit": git_head(root / "src/kernel_platform/msm-kernel"),
    "build_commit": git_head(root / "src/kernel_platform/build"),
    "repository_commit": os.environ.get("GITHUB_SHA")
  },
  "toolchain": {"clang_prebuilt": "clang-r416183b", "runner_os": os.environ.get("RUNNER_OS")},
  "build": {"status_at_collection": job_status, "run_id": os.environ.get("GITHUB_RUN_ID"),
            "run_attempt": os.environ.get("GITHUB_RUN_ATTEMPT")},
  "missing_required": missing,
  "header_counts": {
    "source_headers": source_header_count,
    "generated_files": generated_header_count
  },
  "files": files
}
(dest / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
PY

tar -C "$DEST" -czf "$DEST/kernel-environment.tar.gz" files manifest.json
sha256sum "$DEST/kernel-environment.tar.gz" > "$DEST/kernel-environment.tar.gz.sha256"
echo "KERNEL_ENVIRONMENT_STATUS=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["status"])' "$DEST/manifest.json")"
