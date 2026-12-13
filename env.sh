#!/usr/bin/env bash
# 一加15 (PLK110 / SM8850 "canoe") 自定义内核工程 — 公共环境
# 所有脚本都 source 这个文件。按需改这三行即可。

# 设备报告的内核版本（决定 ABI 锚点，不要随便改）
export DEV_KVER="6.12.69"
export KMI_BRANCH="android16-6.12"        # KMI 代次 6，即 version string 里的 -android16-6
# 可选：要把 overlay rebase 到某个具体 ACK 提交时才填（留空 = 不 rebase）
export ACK_TARGET="${ACK_TARGET:-}"
# OnePlusOSS 已发布 overlay 的 ACK 锚点（android/ACK_SHA）
export ACK_PIN="${ACK_PIN:-f1bdb13583da85a47fcf1632a78ef52d6e6da651}"

export WORK="${WORK:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
export SRC="$WORK/src"
export OUT="$WORK/out"
export DUMP="$WORK/dump"
export BASELINE="$WORK/abi/stock-required.tsv"
export VENDOR_SRC="${VENDOR_SRC:-$SRC/vendorsrc}"
export SKIP_REBASE="${SKIP_REBASE:-0}"
export OVERLAY_REPO="${OVERLAY_REPO:-https://github.com/OnePlusOSS/android_kernel_oneplus_sm8850.git}"
export OVERLAY_BRANCH="${OVERLAY_BRANCH:-oneplus/sm8850_b_16.0.0_oneplus_15}"
export OVERLAY_DIR="$SRC/oneplus-sm8850"
export TREE="$SRC/tree"                    # 组装出来的内核源码树（ACK + overlay）
export MANIFEST_MODE=0
WS="${WS:-$SRC/ws}"
export WS
# manifest 模式（由 10-sync-manifest.sh 准备）：直接用官方工作区布局
if [ -d "$WS/kernel_platform/common/.git" ]; then
  export MANIFEST_MODE=1
  export TREE="$WS/kernel_platform/common"
  export OVERLAY_DIR="$WS/kernel_platform/soc-repo"
fi
export ACK_REPO="${ACK_REPO:-https://android.googlesource.com/kernel/common}"
export BUILD_BRANCH="${BUILD_BRANCH:-op15/stock-16.0.10.601}"
export ANDROID_SERIAL="${ANDROID_SERIAL:-}"
export JOBS="${JOBS:-$(nproc)}"

export PREBUILTS="${PREBUILTS:-/opt/android-kernel-prebuilts}"
# AOSP prebuilt clang：目录名随版本变化，按你实际拉下来的 rXXXXXX 改这一行
export CLANG_BIN="$PREBUILTS/clang/host/linux-x86/clang-r547379/bin"
export TOOLS_BIN="$PREBUILTS/kernel/prebuilts/build-tools/linux-x86/bin"

adb_() { if [ -n "$ANDROID_SERIAL" ]; then adb -s "$ANDROID_SERIAL" "$@"; else adb "$@"; fi }
say() { printf '\033[1;36m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { printf '\033[1;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }
