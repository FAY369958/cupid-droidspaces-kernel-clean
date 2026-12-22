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

The workflow deliberately does **not** enable the documented ABI-breaking `CONFIG_CFS_BANDWIDTH` or `CONFIG_CGROUP_PIDS` options. It does not add wireless-monitor/injection features or KernelSU. It packages a kernel-only AnyKernel3 ZIP with a `cupid` device check and active-slot guards; it preserves the installed boot ramdisk, does not patch vbmeta, and does not install kernel modules. The installer streams a repacked boot image followed by zero padding to fill the 201326592-byte partition, verifies the full partition by readback, and attempts to restore the original image if verification fails. Packaging does not establish bootability.

## Build

Open **Actions → Build cupid Droidspaces kernel + AnyKernel3 ZIP → Run workflow**. This is the only kernel Build workflow; the source-patch Validator is a separate no-build check. The workflow is manual-only; pushing commits does not start a build. It uploads the kernel build outputs as an Actions artifact and does not flash any device.

The build uses the public source manifest maintained at [xiaomi-sm8450-kernel/manifest](https://github.com/xiaomi-sm8450-kernel/manifest), branch `zeus-s-oss`, and Droidspaces' published [GKI kernel configuration guide](https://www.droidspaces.org/docs/kernel-configuration.html).

## Important device caveat

The upstream manifest documents missing/proprietary Xiaomi and Qualcomm components, including differences in the public touchscreen driver. A successful compile is not proof of bootability or full MIUI hardware functionality. Preserve stock boot/vendor_boot and test any resulting image only with a recovery path available.

## License

This repository contains build automation and documentation. Kernel source components retain their respective upstream licenses.
