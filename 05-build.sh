#!/usr/bin/env bash
# 第五步：真正编译。用 make 而不是 bazel/kleaf —— kleaf 要整套 Android 构建环境
# (repo manifest / prebuilts / build/kernel)，这里只想要 Image + 模块，make 更直接。
set -euo pipefail
source "$(dirname "$0")/env.sh"
[ -f "$OUT/.config" ] || die "缺 $OUT/.config，先跑 04-config.sh"

if [ -d "$CLANG_BIN" ]; then
  export PATH="$CLANG_BIN:$PATH"
elif ! command -v clang >/dev/null; then
  die "没有 clang。装 AOSP prebuilt：
  mkdir -p $PREBUILTS/clang/host/linux-x86
  git clone --depth=1 https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86 \\
    $PREBUILTS/clang/host/linux-x86
  git clone --depth=1 https://android.googlesource.com/kernel/prebuilts/build-tools \\
    $PREBUILTS/kernel/prebuilts/build-tools
  （clang 版本目录名可能有变化，改 env.sh 的 CLANG_BIN）"
fi

export KCFLAGS="-D__ANDROID_COMMON_KERNEL__ ${KCFLAGS:-}"

# 版本串：LOCALVERSION 必须是 make 命令行变量（见 04 的说明），否则官方 .ko 的 vermagic 对不上
FULL_VM=$(awk 'NR==1{print $1}' "$WORK/abi/stock-vermagic.txt" 2>/dev/null || true)
export LOCALVERSION="${FULL_VM#$DEV_KVER}"
say "LOCALVERSION=$LOCALVERSION"
MAKE=(make -C "$TREE" O="$OUT" ARCH=arm64 LLVM=1 LOCALVERSION="$LOCALVERSION"
      LLVM_IAS=1
      CC=clang LD=ld.lld AR=llvm-ar NM=llvm-nm OBJCOPY=llvm-objcopy
      OBJDUMP=llvm-objdump READELF=llvm-readelf STRIP=llvm-strip
      HOSTCC=gcc HOSTCXX=g++)

say "源码树: $(git -C "$TREE" rev-parse --abbrev-ref HEAD) @ $(git -C "$TREE" rev-parse --short HEAD)"
say "CC = $(command -v clang)  JOBS=$JOBS"
say "开始编译 Image + modules（首次约 20-40 分钟，8 核）"
TARGETS="${TARGETS:-Image}"     # ABI 校验只需要 Image（会产出 Module.symvers）；发布再 Image modules
say "目标: $TARGETS（要编模块就设 TARGETS='Image modules'）"
set +e
"${MAKE[@]}" -j"$JOBS" $TARGETS > "$OUT/build.log" 2>&1
rc=$?
set -e
grep -E 'error:|Error [0-9]+|No rule to make' "$OUT/build.log" | head -15 || true
tail -12 "$OUT/build.log"
[ "$rc" -eq 0 ] || die "编译失败 rc=$rc，完整日志 out/build.log"

say "产物"
ls -lh "$OUT/arch/arm64/boot/Image" "$OUT/vmlinux" "$OUT/Module.symvers" 2>/dev/null || die "构建失败，看 $OUT/build.log"

say "抽查我们自己编出来的 .ko 的 vermagic 和官方是否一致"
MINE=$(find "$OUT" -name '*.ko' | head -1)
STOCK=$(find "$DUMP/vendor_ko" -name '*.ko' 2>/dev/null | head -1)
cd "$WORK" && MINE="$MINE" STOCK="$STOCK" VMF="$WORK/abi/stock-vermagic.txt" python3 -c "
import sys, os; sys.path.insert(0,'tools'); import kelft
m = kelft.vermagic(os.environ['MINE']) if os.environ.get('MINE') else ''
s = kelft.vermagic(os.environ['STOCK']) if os.environ.get('STOCK') else ''
if not s and os.path.exists(os.environ['VMF']):
    s = open(os.environ['VMF']).read().strip()
print('  我方 :', m or '(本树没编出 .ko)')
print('  官方 :', s)
ok = m and s and m.split()[0] == s.split()[0]
print('  ' + ('✅ 一致' if ok else '❌ 不一致，别刷机' if m and s else '⚠ 缺比对对象'))
"
say "下一步：06-abi-verify.py 做全量 CRC 对比"
