# Cupid kernel environment archive and restore

This archive is a **build checkpoint**, not a complete source or toolchain backup.

## Target

- Device: Xiaomi 12 (`cupid`), Qualcomm SM8450, arm64
- Android baseline: 12
- Linux baseline: 5.10
- Expected release: `5.10.43-android12-9-gb8e472053352-ab8059253`
- Toolchain: pinned Clang prebuilt `clang-r416183b`

## What is included

- Final `.config`, `Module.symvers`, `abi_symbollist.raw`, and kernel release
- Source headers from `kernel_platform/common`
- Generated headers from the matching build output
- Exact source revision pins, patch digest, build run metadata, and SHA-256 inventory

The archive does not contain the full source checkout, complete compiler toolchain, vendor_boot, dtbo, vbmeta, vendor modules, or a flashable ZIP.

## Commands

List available artifacts:

```sh
python3 kernel-env-manager/kernel_env.py list
```

Download the newest valid READY artifact:

```sh
python3 kernel-env-manager/kernel_env.py download
```

Verify a downloaded package:

```sh
python3 kernel-env-manager/kernel_env.py verify ~/.kernel-env-manager/cupid/ARTIFACT_ID
```

Restore into an existing source root (the directory containing `kernel_platform/`):

```sh
python3 kernel-env-manager/kernel_env.py restore ~/.kernel-env-manager/cupid/ARTIFACT_ID /path/to/src
```

Restore refuses to overwrite any existing destination file. Use a clean, matching source checkout and a fresh output directory. The tool does not download source code or install Clang.

## Acceptance checks

A package is accepted only when its schema is supported, device and kernel release match, all source pins match the manager's fixed pins, every staged file matches its size and SHA-256, the GitHub artifact ZIP digest matches, and the tar archive has the same file inventory as the staged package.

A successful restore means files were copied without overwriting. It does not mean the kernel has been rebuilt or boot-tested.
