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


# Emit a machine-readable record tying this build's outputs to its exact inputs.
python3 - <<'PY'
import hashlib
import json
import os
import pathlib
import subprocess

root = pathlib.Path(os.environ["GITHUB_WORKSPACE"])
src = root / "src"
out = src / "out/msm-kernel-cupid/gki_kernel/common"
summary = root / "artifact-summary"
summary.mkdir(parents=True, exist_ok=True)

def sha256_file(path):
    path = pathlib.Path(path)
    if not path.is_file() or path.stat().st_size == 0:
        return None
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return {"path": str(path.relative_to(root)), "size_bytes": path.stat().st_size,
            "sha256": digest.hexdigest()}

def git_head(path):
    try:
        return subprocess.check_output(
            ["git", "-C", str(path), "rev-parse", "HEAD"],
            text=True, stderr=subprocess.DEVNULL).strip()
    except (subprocess.CalledProcessError, FileNotFoundError):
        return None

clang_dir = src / "kernel_platform/prebuilts-master/clang/host/linux-x86/clang-r416183b/bin"
compiler = clang_dir / ("clang.ccache-real" if (clang_dir / "clang.ccache-real").exists() else "clang")
try:
    clang_version = subprocess.check_output(
        [str(compiler), "--version"], text=True, stderr=subprocess.STDOUT
    ).splitlines()[0]
except (subprocess.CalledProcessError, FileNotFoundError, IndexError):
    clang_version = None

files = {
    "final_config": sha256_file(out / ".config"),
    "module_symvers": sha256_file(out / "Module.symvers"),
    "abi_symbol_list_raw": sha256_file(out / "abi_symbollist.raw"),
    "kernel_image": sha256_file(out / "arch/arm64/boot/Image"),
}
zip_files = sorted((root / "release").glob("*.zip")) if (root / "release").exists() else []
files["flashable_zip"] = sha256_file(zip_files[0]) if zip_files else None

kernel_release_file = out / "include/config/kernel.release"
kernel_release = kernel_release_file.read_text().strip() if kernel_release_file.is_file() else None

metadata = {
    "schema_version": 1,
    "target": {
        "device": "Xiaomi 12",
        "codename": "cupid",
        "soc": "Qualcomm SM8450",
        "architecture": "arm64",
        "android_baseline": "Android 12",
        "linux_baseline": "5.10",
        "expected_kernel_release": "5.10.43-android12-9-gb8e472053352-ab8059253",
        "built_kernel_release": kernel_release,
    },
    "source_revisions": {
        "manifest_repository": "https://github.com/xiaomi-sm8450-kernel/manifest",
        "manifest_commit": "7d9349bab4a9ab8b6a4e1eb226a60a46968c6cb7",
        "kernel_platform_common": git_head(src / "kernel_platform/common"),
        "kernel_platform_msm_kernel": git_head(src / "kernel_platform/msm-kernel"),
        "kernel_platform_build": git_head(src / "kernel_platform/build"),
        "kernel_platform_script": git_head(src / "kernel_platform/script"),
        "droidspaces_oss_pinned_commit": "0595f961392fe755ef0da6dacc592064d41cc3a7",
        "anykernel3_pinned_commit": "41f04bdb4ee30a44e429c2c1131d5e8bb32b15f1",
    },
    "toolchain": {
        "compiler": "Clang",
        "pinned_prebuilt": "clang-r416183b",
        "version": clang_version,
        "host_runner": os.environ.get("RUNNER_OS"),
        "host_architecture": os.environ.get("RUNNER_ARCH"),
    },
    "build": {
        "repository_commit": os.environ.get("GITHUB_SHA"),
        "ref": os.environ.get("GITHUB_REF"),
        "run_id": os.environ.get("GITHUB_RUN_ID"),
        "run_attempt": os.environ.get("GITHUB_RUN_ATTEMPT"),
        "job_status_at_collection": os.environ.get("BUILD_JOB_STATUS"),
        "workflow": os.environ.get("GITHUB_WORKFLOW"),
    },
    "artifacts": files,
}
path = summary / "CUPID-KERNEL-BUILD-METADATA.json"
path.write_text(json.dumps(metadata, indent=2, sort_keys=True) + "\n")
print(f"BUILD_METADATA_WRITTEN={path}")
print(f"BUILD_METADATA_KERNEL_RELEASE={kernel_release or 'UNAVAILABLE'}")
PY
