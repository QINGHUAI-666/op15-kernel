#!/usr/bin/env bash
# 第四步：把「出厂真实 .config」变成能复现出同一个 vermagic 的构建配置。
#
# 四个必须锁死的量：
#   ① vermagic 字符串（MODULE_UNLOAD / SMP / PREEMPT / MODVERSIONS 全在里面）
#   ② CONFIG_MODVERSIONS=y  -> 官方 .ko 的 __versions CRC 要跟我们的 vmlinux 对上
#   ③ CONFIG_MODULE_SIG_FORCE 必须为 n（否则官方 .ko 的签名过不了我们新生成的密钥）
#   ④ CONFIG_TRIM_UNUSED_KSYMS 的符号白名单要覆盖官方 .ko 需要的全部符号
set -euo pipefail
source "$(dirname "$0")/env.sh"
mkdir -p "$OUT"

CFG_SRC="$DUMP/device.config"
if [ ! -s "$CFG_SRC" ]; then
  say "没有 /proc/config.gz 副本，改用 extract-ikconfig 从出厂 Image 提"
  [ -f "$DUMP/stock-Image" ] || die "缺 $DUMP/stock-Image（先跑 02）"
  bash "$TREE/scripts/extract-ikconfig" "$DUMP/stock-Image" > "$CFG_SRC" \
    || die "extract-ikconfig 失败：出厂内核可能没开 IKCONFIG"
fi
say "配置来源：$CFG_SRC（$(wc -l < "$CFG_SRC") 行）"

# ---------- 1. 拿到官方 vermagic，算出要钉的 LOCALVERSION 后缀 ----------
# 优先从官方 .ko 读（最权威）；CI 里没有 .ko 时用 abi/stock-vermagic.txt（文本基线）
STOCK_KO=$(find "$DUMP/vendor_ko" -name '*.ko' 2>/dev/null | head -1 || true)
if [ -n "$STOCK_KO" ]; then
  FULL=$(cd "$WORK" && python3 -c "
import sys; sys.path.insert(0,'tools')
import kelft; print(kelft.vermagic('$STOCK_KO').split()[0])")
else
  VMF="${VMF:-$WORK/abi/stock-vermagic.txt}"
  [ -s "$VMF" ] || die "既没有 $DUMP/vendor_ko/*.ko，也没有 $VMF（先跑 01/02 或 tools/abi-baseline.py）"
  FULL=$(awk 'NR==1{print $1}' "$VMF")
  say "vermagic 来自文本基线：$VMF"
fi
[ -n "$FULL" ] || die "读不出官方 vermagic"
SUFFIX="${FULL#$DEV_KVER}"
say "官方 vermagic : $FULL"
say "LOCALVERSION  : $SUFFIX"

# ---------- 2. 生成符号白名单（防止 trim 掉官方模块要用的导出符号） ----------
say "从官方 .ko 汇总所需导出符号"
(cd "$WORK" && python3 - <<'PY'
import sys, glob, os
sys.path.insert(0, 'tools')
import kelft
syms = set()
kos = glob.glob(os.environ["DUMP"] + "/vendor_ko/**/*.ko", recursive=True)
for ko in kos:
    try:
        syms.update(kelft.versions(ko).keys())
    except Exception as e:
        print("  skip", ko, e)
if not kos:                      # CI 路径：用文本基线
    tsv = os.environ.get("BASELINE", "")
    if tsv and os.path.exists(tsv):
        for line in open(tsv):
            if line.startswith("#") or not line.strip():
                continue
            parts = line.split("\t")
            if len(parts) >= 2:
                syms.add(parts[1])
        print(f"  改用基线 {tsv}")
out = os.environ["TREE"] + "/android/abi_gki_aarch64_op15.required"
os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, "w") as f:
    f.write("# 由 01/06 从官方 .ko 的 __versions 汇总，勿手工改\n")
    for s in sorted(syms):
        f.write(s + "\n")
print(f"  {len(kos)} 个 .ko，{len(syms)} 个符号 -> {out}")
PY
)

# ---------- 3. 落到 .config ----------
cp "$CFG_SRC" "$OUT/.config"
: > "$TREE/.scmversion"          # 让 setlocalversion 不再追加 -g/-dirty

set_cfg() { "$TREE/scripts/config" --file "$OUT/.config" "$@"; }
set_cfg --set-str LOCALVERSION "$SUFFIX"
set_cfg --disable LOCALVERSION_AUTO
set_cfg --enable  MODVERSIONS
set_cfg --enable  MODULE_UNLOAD
# 出厂 .config 里 MODULE_SIG_PROTECT=y + MODULE_SIG_PROTECT_LIST="protected_module_names_list"，
# 但实测官方 .ko 全部未签名（无 "Module signature appended"），所以关掉签名强制不会损失任何东西，
# 反而去掉两个构建期生成文件的依赖（protected_module_names_list / 签名私钥）。
set_cfg --disable MODULE_SIG_FORCE
set_cfg --disable MODULE_SIG_PROTECT 2>/dev/null || true
: > "$TREE/protected_module_names_list"
if grep -q '^CONFIG_TRIM_UNUSED_KSYMS=y' "$OUT/.config"; then
  set_cfg --set-str UNUSED_KSYMS_WHITELIST "android/abi_gki_aarch64_op15.required"
  say "TRIM_UNUSED_KSYMS 开着，白名单已指向生成文件"
fi

say "make olddefconfig（会让 Kconfig 补齐/丢弃一些项）"
make --no-print-directory -C "$TREE" O="$OUT" ARCH=arm64 olddefconfig >/dev/null
# olddefconfig 之后重新钉一次，防止默认值覆盖
set_cfg --set-str LOCALVERSION "$SUFFIX"
set_cfg --disable LOCALVERSION_AUTO
make --no-print-directory -C "$TREE" O="$OUT" ARCH=arm64 olddefconfig >/dev/null

# ---------- 4. 报告 Kconfig 差异（这是 17 版 overlay 缺失项的直接证据） ----------
declare -A NEW
while IFS='=' read -r k v; do NEW["$k"]="$v"; done < <(grep -E '^CONFIG_' "$OUT/.config")
: > "$OUT/config-dropped.txt"; : > "$OUT/config-added.txt"
while IFS= read -r line; do
  case "$line" in
    CONFIG_*=*)
      k="${line%%=*}"
      [ -n "${NEW[$k]:-}" ] || echo "$line" >> "$OUT/config-dropped.txt" ;;
    '# CONFIG_'*' is not set')
      k="${line#\# }"; k="${k% is not set}"
      [ -n "${NEW[$k]:-}" ] || echo "$line" >> "$OUT/config-dropped.txt" ;;
  esac
done < "$CFG_SRC"
grep -E '^CONFIG_' "$OUT/.config" | while IFS= read -r l; do
  grep -qxF "$l" "$CFG_SRC" || echo "$l" >> "$OUT/config-added.txt"
done
say "被丢弃的配置项：$(wc -l < "$OUT/config-dropped.txt") 个  -> $OUT/config-dropped.txt"
say "新增/翻转的配置：$(wc -l < "$OUT/config-added.txt") 个 -> $OUT/config-added.txt"
say "（丢弃项多说明 17 版 overlay 里有我们这份 16 版树没有的驱动/Kconfig；"
say "  只要不影响结构体布局，就不影响官方 .ko 加载，06 会告诉你到底有没有影响）"

# ---------- 4b. 版本号对齐 + 直接改 .config ----------
# ① overlay 锁定的 ACK 提交是 6.12.23，而官方 vermagic 是 6.12.69。
#    KMI 6 保证导出符号 ABI 稳定，但 version string 必须逐字一致，所以把 Makefile 的
#    SUBLEVEL 对齐到 6.12.69（代码基线仍是 $ACK_PIN）。等你换到真正的 6.12.69 提交，这段自动 no-op。
if ! grep -qE "^SUBLEVEL = ${DEV_KVER##*.}$" "$TREE/Makefile"; then
  say "对齐 Makefile 版本号 -> $DEV_KVER（基线仍是 ${ACK_PIN:0:12}）"
  sed -i -E "s/^VERSION = .*/VERSION = ${DEV_KVER%%.*}/; \
             s/^PATCHLEVEL = .*/PATCHLEVEL = $(echo "$DEV_KVER" | cut -d. -f2)/; \
             s/^SUBLEVEL = .*/SUBLEVEL = ${DEV_KVER##*.}/" "$TREE/Makefile"
fi

# ①b 兜底：6.12 的 Makefile 里有 `-falign-functions=$(CONFIG_FUNCTION_ALIGNMENT)`，
#     只要该符号在 auto.conf 里缺席就会变成 `-falign-functions=`（clang 直接报
#     invalid integral value ''）。用 make 的 or 函数给个 8 的兜底，不影响正常取值。
if grep -q 'falign-functions=$(CONFIG_FUNCTION_ALIGNMENT)' "$TREE/Makefile"; then
  sed -i 's|-falign-functions=$(CONFIG_FUNCTION_ALIGNMENT)|-falign-functions=$(or $(CONFIG_FUNCTION_ALIGNMENT),8)|' "$TREE/Makefile"
  say "已给 -falign-functions 加空值兜底"
fi

# ② 版本串用 make 命令行变量 LOCALVERSION 传（读 scripts/setlocalversion 源码确认：
#    LOCALVERSION 只要「被设置」（哪怕是空串）就不会追加脏树 "+"，且会拼在
#    KERNELVERSION 之后；走 CONFIG_LOCALVERSION 反而会被 auto.conf 吃掉）。
#    同时清空 EXTRAVERSION，避免双份后缀。
sed -i -E "s|^EXTRAVERSION =.*|EXTRAVERSION =|" "$TREE/Makefile"
export LOCALVERSION="$SUFFIX"
sed -i "s|^CONFIG_LOCALVERSION=.*|CONFIG_LOCALVERSION=\"\"|" "$OUT/.config"
sed -i "s|^CONFIG_LOCALVERSION_AUTO=.*|# CONFIG_LOCALVERSION_AUTO is not set|" "$OUT/.config"
: > "$TREE/.scmversion"
# setlocalversion 会因为「工作树脏（含未跟踪文件）」给版本串追加 "+"，
# 所以把我们生成的白名单/标记文件也一并提交，保持 clean。
git -C "$TREE" add -A >>/dev/null 2>&1 || true
git -C "$TREE" -c user.email=op15@local -c user.name=op15 commit -q \
  -m "build: pin version string via EXTRAVERSION" >>/dev/null 2>&1 || true
git -C "$TREE" status --porcelain | head -3 || true
printf '%s\n' .scmversion protected_module_names_list \
  android/abi_gki_a641_op15.required android/abi_gki_aarch64_op15.required \
  >> "$TREE/.git/info/exclude" 2>/dev/null || true
make --no-print-directory -C "$TREE" O="$OUT" ARCH=arm64 LOCALVERSION="$SUFFIX" syncconfig >/dev/null 2>&1 || true

# ---------- 5. 版本串自检（不用全量编译，秒出） ----------
GOT=$(make --no-print-directory -C "$TREE" O="$OUT" ARCH=arm64 LOCALVERSION="$SUFFIX" kernelrelease 2>/dev/null \
        | grep -vE '^(make|\s*$)' | tail -1)
say "make kernelrelease => $GOT"
if [ "$GOT" = "$FULL" ]; then
  say "✅ vermagic 前缀与官方完全一致"
else
  say "❌ 版本串不一致，官方=$FULL 我们=$GOT"
  say "   处理：确认 .config 里 CONFIG_LOCALVERSION=\"$SUFFIX\"，且 $TREE/.scmversion 为空文件"
  exit 3
fi

# ---------- 4c. 瘦身：出厂 config 是「调试味」的，4 核 runner 上直接编要 5 小时 ----------
# KASAN(+HW_TAGS) / DEBUG_INFO(+DWARF5+zstd) / BTF / PAGE_OWNER / SLUB_DEBUG 全都只影响
# 代码生成与调试信息，不改 genksyms 计算 CRC 用的「导出符号原型 + 结构体」。
# 先关掉换编译速度，再用 06 的 460 模块 CRC 比对验证有没有副作用（有就回退单项）。
if [ "${FAST_BUILD:-1}" = "1" ]; then
  say "FAST_BUILD=1：关闭调试/插桩类配置以缩短编译时间"
  for opt in KASAN KASAN_HW_TAGS KASAN_VMALLOC KASAN_INLINE KCOV KCOV_INSTRUMENT_ALL              KCSAN KMSAN DEBUG_INFO DEBUG_INFO_DWARF5 DEBUG_INFO_COMPRESSED_ZSTD              DEBUG_INFO_BTF DEBUG_INFO_BTF_MODULES PAGE_OWNER SLUB_DEBUG DEBUG_VM              DEBUG_PAGEALLOC DEBUG_OBJECTS DEBUG_LIST DEBUG_SG PROVE_LOCKING; do
    set_cfg --disable "$opt" 2>/dev/null || true
  done
  make --no-print-directory -C "$TREE" O="$OUT" ARCH=arm64 LOCALVERSION="$SUFFIX" olddefconfig >/dev/null 2>&1 || true
  # olddefconfig 之后再钉一次版本串相关项
  sed -i "s|^CONFIG_LOCALVERSION=.*|CONFIG_LOCALVERSION=\"\"|" "$OUT/.config"
  sed -i "s|^CONFIG_LOCALVERSION_AUTO=.*|# CONFIG_LOCALVERSION_AUTO is not set|" "$OUT/.config"
  make --no-print-directory -C "$TREE" O="$OUT" ARCH=arm64 LOCALVERSION="$SUFFIX" syncconfig >/dev/null 2>&1 || true
fi

say "关键配置抽查"
grep -E '^CONFIG_(FUNCTION_ALIGNMENT|FUNCTION_ALIGNMENT_4B|CC_HAS_SANE_FUNCTION_ALIGNMENT|MODVERSIONS|TRIM_UNUSED_KSYMS|CFI_CLANG|LTO)' "$OUT/.config" | sed 's/^/    /' || true
say "配置完成：$OUT/.config"
say "下一步：05-build.sh"
