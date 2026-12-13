#!/usr/bin/env bash
# 第八步：把「游戏模式自动切换」的链路定位出来。
#
# 原理：所谓“风驰游戏内核自动切换”，开关一定在用户态（游戏助手/框架服务检测到前台是游戏），
#       内核侧只提供被写的接口。换内核后要保证自动切换，不是“把内核改得更快”，
#       而是“别把这条链路弄丢”。先把它抓出来，再谈保它。
#
# 用法:
#   ./08-game-trace.sh                 # 一次性快照
#   ./08-game-trace.sh --watch 90      # 抓基线 -> 你开游戏 -> 再抓 -> diff
set -euo pipefail
source "$(dirname "$0")/env.sh"
OUTD="$DUMP/game"; mkdir -p "$OUTD"

sh_() { adb_ shell "$@" 2>/dev/null | tr -d '\r'; }

snapshot() {
  local tag="$1"
  {
    echo "### uname";            sh_ 'uname -r'
    echo "### lsmod";            sh_ 'lsmod'
    echo "### /sys/module";      sh_ 'ls /sys/module'
    echo "### 疑似游戏/调度节点"
    sh_ 'find /sys -maxdepth 5 \( -iname "*game*" -o -iname "*gaming*" -o -iname "*boost*" \
        -o -iname "*fps*" -o -iname "*sched_ext*" -o -iname "*ux*opt*" -o -iname "*oplus*" \) 2>/dev/null'
    echo "### sched_ext 状态"
    sh_ 'cat /sys/kernel/sched_ext/state /sys/kernel/sched_ext/root/ops 2>/dev/null'
    echo "### cpu 频率与调速器"
    sh_ 'for p in /sys/devices/system/cpu/cpu*/cpufreq; do
          echo "$p $(cat $p/scaling_governor 2>/dev/null) $(cat $p/scaling_min_freq 2>/dev/null) $(cat $p/scaling_max_freq 2>/dev/null)"; done'
    echo "### 进程/线程优先级关键项"
    sh_ 'cat /proc/sys/kernel/sched_* 2>/dev/null | head -40'
    echo "### 游戏相关属性"
    sh_ 'getprop | grep -iE "game|fengchi|boost|sched" '
    echo "### userspace 线索"
    sh_ 'ps -A | grep -iE "game|assist|oplus"' 
    echo "### 日志线索"
    sh_ 'logcat -b all -d -t 400 2>/dev/null | grep -iE "fengchi|game.?opt|gamekernel|sched_ext|boost" | tail -60'
  } > "$OUTD/snap-$tag.txt"
  say "  -> $OUTD/snap-$tag.txt"
}

say "抓基线（当前非游戏状态）"
snapshot before

if [ "${1:-}" = "--watch" ]; then
  SECS="${2:-90}"
  say "现在去启动游戏并玩 ${SECS} 秒，我在旁边等"
  sleep "$SECS"
  snapshot after
  say "差异（这些就是自动切换真正动的东西）"
  diff -u "$OUTD/snap-before.txt" "$OUTD/snap-after.txt" > "$OUTD/diff.txt" || true
  sed -n '1,120p' "$OUTD/diff.txt"
  say "完整差异: $OUTD/diff.txt"
  cat <<'EOF'

怎么读这个 diff：
  * 只有 /sys/.../scaling_*、sched_* 变 -> 纯参数型切换，内核只要不改这些 sysfs 就一定还能用
  * 出现 /sys/kernel/sched_ext/... 变化 -> sched_ext(BPF 调度器) 型切换，风险最高，见下
  * 出现 /sys/kernel/<某个 oplus 节点> 变化 -> 模块型切换，看那个模块是不是官方 .ko
  * 什么都没变 -> 开关在 GPU/显示侧（kgsl/dpu）或根本没触发，先确认游戏空间/游戏助手设置
EOF
else
  say "看完快照后，用 --watch 90 再跑一次，对比开游戏前后的差异"
fi

say "下一步：把 diff 里出现的节点/模块名，回填到 README「游戏模式」一节逐项确认"
