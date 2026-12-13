#!/usr/bin/env bash
# 第七步：只替换 boot.img 里的 Image，原样回填 header / ramdisk，然后刷机。
#
# 铁律：
#   * 不碰 vendor_boot.img / vendor_dlkm.img / dtbo.img —— 官方 .ko、DTB 覆盖层都在里面，
#     它们正是你要“全部照常加载”的东西。
#   * 保留原版 boot.img 作为回滚（02 已经从 OTA 里解出来了）。
set -euo pipefail
source "$(dirname "$0")/env.sh"
MAGISKBOOT="${MAGISKBOOT:-magiskboot}"
IMG="$OUT/arch/arm64/boot/Image"
STOCK_BOOT="$DUMP/ota/parts/boot.img"
[ -f "$IMG" ] || die "缺 $IMG"
[ -f "$STOCK_BOOT" ] || die "缺官方 boot.img（先跑 02）"
command -v "$MAGISKBOOT" >/dev/null || die "需要 magiskboot"

WORKD="$OUT/pack"; rm -rf "$WORKD"; mkdir -p "$WORKD"
cp "$STOCK_BOOT" "$WORKD/boot.img"

say "拆包官方 boot.img"
( cd "$WORKD" && "$MAGISKBOOT" unpack boot.img >/dev/null ) || die "解包失败"
ls -l "$WORKD" | sed 's/^/    /'

[ -f "$WORKD/kernel" ] || die "拆出来没有 kernel 段"
say "回填新 Image ($(stat -c%s "$IMG") bytes，官方 $(stat -c%s "$WORKD/kernel") bytes)"
cp "$IMG" "$WORKD/kernel"

say "重新打包"
( cd "$WORKD" && "$MAGISKBOOT" repack boot.img new-boot.img >/dev/null ) || die "重打包失败"
NEW="$WORKD/new-boot.img"
say "产物: $NEW ($(stat -c%s "$NEW") bytes)"

say "自检：新 boot 里的内核版本串"
( cd "$WORKD" && mkdir -p chk && cd chk && "$MAGISKBOOT" unpack ../new-boot.img >/dev/null )
bash "$TREE/scripts/extract-ikconfig" "$WORKD/chk/kernel" 2>/dev/null \
  | grep -E 'CONFIG_LOCALVERSION=' || say "  取不到 config（正常，说明我们没开 IKCONFIG），改用 .ko vermagic 校验"

cat <<EOF

下一步（确认 06 全绿后再执行）：
  adb reboot bootloader
  fastboot getvar current-slot
  fastboot flash boot_a $NEW
  fastboot flash boot_b $NEW          # 双槽都刷，避免切槽踩空
  # 仅当 AVB 校验导致无法启动时才需要（多数解锁 BL 的机器已经关过）：
  # fastboot --disable-verity --disable-verification flash vbmeta_a $DUMP/ota/parts/vbmeta.img
  fastboot reboot

回滚：
  fastboot flash boot_a $STOCK_BOOT && fastboot flash boot_b $STOCK_BOOT && fastboot reboot

起来后验证：
  adb shell 'lsmod | wc -l'                              # 官方模块应大量加载
  adb shell 'su -c dmesg | grep -ci "disagrees about version"'   # 必须为 0
  adb shell 'logcat -b all -d | grep -i "failed to load module"' # 应为空
  adb shell 'getprop ro.boot.verifiedbootstate'          # unlocked 即可
EOF
