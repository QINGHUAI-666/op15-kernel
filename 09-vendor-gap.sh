#!/usr/bin/env bash
# 第九步：清点「开源件缺口」。
#
# 实测事实：OnePlusOSS 的 sm8850(一加15) overlay 里嵌了 30 个指向 vendor/oplus/kernel 的
# 符号链接，目标全部不在仓库里（悬空），其中包括 sched_assist 全家桶、geas_ctrl.h、
# bwmon_geas.h。也就是说：这份开源件**开箱编不过**，OEM 自研代码（含风驰游戏内核 GEAS）
# 在 vendor/oplus/kernel 下，没有随这份 drop 发布。
#
# 本脚本把这些缺口列成清单，用于三条路的取舍：补包 / 重建 stub / 砍功能。
set -euo pipefail
source "$(dirname "$0")/env.sh"
TREE="${1:-$TREE}"
OUTF="$OUT/vendor-gap.md"
mkdir -p "$OUT"

say "扫描 $TREE 的悬空符号链接"
TMP=$(mktemp); trap 'rm -f "$TMP"' EXIT
while IFS= read -r f; do
  [ -e "$f" ] || printf '%s\t%s\n' "${f#$TREE/}" "$(readlink -f "$f" 2>/dev/null || readlink "$f")" >> "$TMP"
done < <(find "$TREE" -type l)

COUNT=$(wc -l < "$TMP" || echo 0)
say "悬空链接 $COUNT 个"

{
  echo "# 开源件缺口清单（自动生成）"
  echo
  echo "生成时间: $(date '+%F %T')"
  echo "源码树  : $TREE"
  echo "悬空链接: **$COUNT**"
  echo
  echo "## 按缺失目录归组"
  echo
  awk -F'\t' '{print $2}' "$TMP" | sed 's|/[^/]*$||' | sort | uniq -c | sort -rn | while read -r n d; do
    echo "- \`$d\`  (${n} 个)"
  done
  echo
  echo "## 明细"
  echo
  echo '| 树内路径 | 指向（缺失） |'
  echo '|---|---|'
  sort "$TMP" | while IFS=$'\t' read -r a b; do echo "| \`$a\` | \`$b\` |"; done
  echo
  echo "## 与游戏模式（GEAS/风驰）直接相关的项"
  echo
  grep -E 'geas|sched_assist|sa_|sched_assist|frame_boost' "$TMP" | while IFS=$'\t' read -r a b; do
    echo "- \`$a\` → \`$b\`"
  done || true
  echo
  echo "## 处置建议"
  echo
  echo '| 缺失目标 | 处置 | 原因 |'
  echo '|---|---|---|'
  echo '| `vendor/oplus/kernel/cpu/geas/**` | **必须补包** | 官方 `oplus_bsp_geas_system.ko` 的源；砍掉=风驰失效 |'
  echo '| `vendor/oplus/kernel/cpu/game_opt/**` | **必须补包** | 游戏模式入口/ioctl 定义 |'
  echo '| `vendor/oplus/kernel/cpu/sched_assist/**` | **必须补包** | `kernel/sched/walt` 直接 include，缺了编不过 |'
  echo '| 其余（healthinfo / pogo / task_overload 等） | 可 stub | 只被少量调用点 include，空实现即可编过，ABI 不受影响（原型不变则 CRC 不变） |'
} > "$OUTF"

say "报告: $OUTF"
sed -n '1,40p' "$OUTF"
say "结论：若「必须补包」那几项目标拿不到，就只能二选一——"
say "  ① 走纯 ACK（可编、可刷，但 GEAS/sched_assist/frame_boost 全部加载失败，风驰没了）"
say "  ② 从 OPPO/一加开源代码发布页下 PLK110 完整包，确认包含 vendor/oplus/kernel 后再装配"
