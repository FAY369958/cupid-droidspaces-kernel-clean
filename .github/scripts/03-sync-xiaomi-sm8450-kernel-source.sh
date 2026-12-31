#!/usr/bin/env bash
mkdir -p "$GITHUB_WORKSPACE/src"
cd "$GITHUB_WORKSPACE/src"
repo init -u https://github.com/xiaomi-sm8450-kernel/manifest.git -b 7d9349bab4a9ab8b6a4e1eb226a60a46968c6cb7
SYNC_JOBS="${REPO_SYNC_JOBS:-$(nproc)}"
if [ "$SYNC_JOBS" -gt 8 ]; then SYNC_JOBS=8; fi
if [ "$SYNC_JOBS" -lt 1 ]; then SYNC_JOBS=1; fi
echo "Repo sync parallel jobs: $SYNC_JOBS"
repo sync -c --no-clone-bundle --no-tags -j"$SYNC_JOBS"
test "$(git -C kernel_platform/common rev-parse HEAD)" = "061410a787bbe35cea1e70c63daf597323f8cd2c"
git -C kernel_platform/msm-kernel checkout 21035f5aafbbfd2f59b596e008d78b3f3c767709
test "$(git -C kernel_platform/msm-kernel rev-parse HEAD)" = "21035f5aafbbfd2f59b596e008d78b3f3c767709"
git -C kernel_platform/build checkout 8488cc7b670607aa652310cf8eac6a92047b77f1
test "$(git -C kernel_platform/build rev-parse HEAD)" = "8488cc7b670607aa652310cf8eac6a92047b77f1"
git -C kernel_platform/script checkout 0e02eb51742f88a14153c1193f47b3ec1f8172fa
test "$(git -C kernel_platform/script rev-parse HEAD)" = "0e02eb51742f88a14153c1193f47b3ec1f8172fa"
echo "PINNED_COMMON_MSM_BUILD_AND_SCRIPT_REVISIONS=PASS"
