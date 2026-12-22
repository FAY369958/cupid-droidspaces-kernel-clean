# Xiaomi 12 (cupid) — Droidspaces kernel

Build automation for the **standard Xiaomi 12 (cupid)** using Xiaomi's SM8450 Android 12 / Linux 5.10 source manifest, with the GKI kABI-safe configuration required by Droidspaces.

## Target

- Device: Xiaomi 12, codename `cupid` (not Xiaomi 12 Pro / `zeus`)
- Platform: Qualcomm SM8450
- Kernel baseline: Xiaomi `zeus-s-oss` manifest, Linux 5.10
- Build entry point: `./build.sh cupid`

## Droidspaces changes

The build workflow applies the two required Droidspaces GKI ABI patches for Linux 5.10 before enabling the documented GKI options in `kernel_platform/common/arch/arm64/configs/gki_defconfig`:

- `CONFIG_SYSVIPC=y`
- `CONFIG_POSIX_MQUEUE=y`
- `CONFIG_IPC_NS=y`
- `CONFIG_PID_NS=y`
- `CONFIG_DEVTMPFS=y`
- `CONFIG_NETFILTER_XT_MATCH_ADDRTYPE=y`

The build also restores the Android 5.10 `android_vh_subpage_dma_contig_alloc` trace hook and keeps its declaration, call site, GPL export, Qualcomm GKI symbol allowlist, and ABI XML entry synchronized. This is needed by the existing cupid mem-hooks module; the build does not install that module.

The workflow deliberately does **not** enable the documented ABI-breaking `CONFIG_CFS_BANDWIDTH` or `CONFIG_CGROUP_PIDS` options. It does not add wireless-monitor/injection features or KernelSU. It packages a kernel-only AnyKernel3 ZIP with a `cupid` device check and active-slot guards; it preserves the installed boot ramdisk, does not patch vbmeta, and does not install kernel modules. The installer prepares a full-size zero-padded image for the 201326592-byte partition, verifies the written partition by direct readback comparison, and attempts to restore the original image if verification fails. Packaging does not establish bootability.

## Build

Open **Actions → Build cupid kernel - manual dispatch → Run workflow**. This is the only kernel Build workflow and uses the previously working manual-dispatch workflow path; the source-patch Validator is a separate no-build check, also restricted to `main`. The workflow is manual-only and its job is restricted to `main`; selecting a backup or repair branch will not build. Pushing commits does not start a build. It uploads the kernel build outputs as an Actions artifact and does not flash any device.

The build uses the public source manifest maintained at [xiaomi-sm8450-kernel/manifest](https://github.com/xiaomi-sm8450-kernel/manifest), branch `zeus-s-oss`, and Droidspaces' published [GKI kernel configuration guide](https://www.droidspaces.org/docs/kernel-configuration.html).

## Important device caveat

The upstream manifest documents missing/proprietary Xiaomi and Qualcomm components, including differences in the public touchscreen driver. A successful compile is not proof of bootability or full MIUI hardware functionality. Preserve stock boot/vendor_boot and test any resulting image only with a recovery path available.

## Pinned inputs

- Xiaomi SM8450 manifest: `7d9349bab4a9ab8b6a4e1eb226a60a46968c6cb7`
- `kernel_platform/common`: `061410a787bbe35cea1e70c63daf597323f8cd2c`
- `kernel_platform/msm-kernel`: `21035f5aafbbfd2f59b596e008d78b3f3c767709`
- `kernel_platform/build`: `8488cc7b670607aa652310cf8eac6a92047b77f1`
- `kernel_platform/script`: `0e02eb51742f88a14153c1193f47b3ec1f8172fa`
- Droidspaces-OSS: `0595f961392fe755ef0da6dacc592064d41cc3a7`
- AnyKernel3: `41f04bdb4ee30a44e429c2c1131d5e8bb32b15f1`
## License

This repository contains build automation and documentation. Kernel source components retain their respective upstream licenses.
