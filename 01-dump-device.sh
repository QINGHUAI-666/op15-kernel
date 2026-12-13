#!/usr/bin/env bash
# 第一步：把设备上的“ABI 事实”全部抓下来。后面所有验证都以这里为准。
# 需要 adb 可用；部分项需要 root（没有 root 也能拿到最关键的三样）。
set -euo pipefail
source "$(dirname "$0")/env.sh"
mkdir -p "$DUMP/vendor_ko" "$DUMP/dlkm_ko"

say "设备连接检查"
adb_ get-state >/dev/null || die "adb 没连上设备"

adb_ shell 'uname -a'                     > "$DUMP/uname.txt"
adb_ shell 'cat /proc/version'            > "$DUMP/proc_version.txt"
adb_ shell 'cat /proc/cmdline'            > "$DUMP/cmdline.txt"
adb_ shell 'getprop' | sort               > "$DUMP/props.txt"
adb_ shell 'cat /proc/sys/kernel/modules_disabled' > "$DUMP/modules_disabled.txt" || true

say "抓 /proc/config.gz（GKI 开了 IKCONFIG_PROC，一般直接可读）"
if adb_ shell 'test -r /proc/config.gz' ; then
  adb_ exec-out 'cat /proc/config.gz' | gzip -dc > "$DUMP/device.config"
  say "  -> $DUMP/device.config ($(wc -l < "$DUMP/device.config") 行)"
else
  say "  /proc/config.gz 不可读，稍后用 02/03 从 boot.img 里 extract-ikconfig"
fi

say "模块目录与加载清单"
for d in /vendor/lib/modules /vendor_dlkm/lib/modules /system/lib/modules /odm/lib/modules; do
  adb_ shell "ls -l $d 2>/dev/null" > "$DUMP/$(echo "$d" | tr / _).ls" || true
done
adb_ shell 'cat /vendor/lib/modules/modules.load 2>/dev/null' > "$DUMP/modules.load" || true
adb_ shell 'cat /vendor/lib/modules/modules.dep 2>/dev/null'  > "$DUMP/modules.dep"  || true
adb_ shell 'cat /vendor/lib/modules/modules.alias 2>/dev/null' > "$DUMP/modules.alias" || true
adb_ shell 'lsmod' > "$DUMP/lsmod.txt" || true

say "抓关键 .ko（vermagic / __versions CRC / 签名都要靠它们）"
# 全量拉太慢，先拉这几个高价值的；需要全量时用 --all
PICK="oplus_bsp_tp_common.ko oplus_bsp_tp_notify.ko qcom_smem.ko msm_drm.ko phy_qcom_ufs.ko zram.ko binder_linux.ko"
if [ "${1:-}" = "--all" ]; then
  adb_ shell 'ls /vendor/lib/modules/*.ko 2>/dev/null; ls /vendor_dlkm/lib/modules/*.ko 2>/dev/null' \
    | tr -d '\r' | while read -r f; do
        [ -n "$f" ] || continue
        tgt="$DUMP/vendor_ko/$(basename "$f")"
        [ -e "$tgt" ] || adb_ pull "$f" "$tgt" >/dev/null 2>&1 || true
      done
else
  for f in $PICK; do
    for d in /vendor/lib/modules /vendor_dlkm/lib/modules; do
      if adb_ shell "test -f $d/$f" 2>/dev/null; then
        adb_ pull "$d/$f" "$DUMP/vendor_ko/$f" >/dev/null 2>&1 && say "  pulled $d/$f"
      fi
    done
  done
fi

say "内核日志里跟模块/签名/CRC 相关的行（需 root，拿不到就算了）"
adb_ shell 'su -c "dmesg"' 2>/dev/null | grep -iE 'module|vermagic|disagrees|taint|signature' \
  > "$DUMP/dmesg_modules.txt" || say "  跳过（无 root）"

say "校验和快照"
sha256sum "$DUMP"/*.txt "$DUMP"/*.config 2>/dev/null > "$DUMP/SHA256SUMS" || true
say "完成。下一步：02-extract-ota.sh <官方全量OTA.zip>"
