#!/usr/bin/env bash
# 第二步：从官方全量 OTA 里取出 boot.img / vendor_boot.img / vendor_dlkm.img。
# 用途：① 官方 Image -> extract-ikconfig 拿“出厂 .config”；② 全部官方 .ko 做 ABI 基线；
#      ③ 原版 boot.img 作为变砖回滚备份。
set -euo pipefail
source "$(dirname "$0")/env.sh"

ZIP="${1:-}"
[ -n "$ZIP" ] || die "用法: $0 <PLK110_17.0.2.301_全量OTA.zip>"
[ -f "$ZIP" ] || die "找不到 $ZIP"

OTA="$DUMP/ota"; mkdir -p "$OTA"
say "解出 payload.bin"
unzip -o -q "$ZIP" payload.bin payload_properties.txt -d "$OTA" || die "这个 zip 里没有 payload.bin（可能是增量包，去下全量）"

say "取 payload_dumper"
if ! python3 -c 'import payload_dumper' 2>/dev/null; then
  python3 -m pip install --quiet --user payload_dumper || die "pip 装 payload_dumper 失败"
fi

say "解分区（只要 boot / vendor_boot / vendor_dlkm / dtbo / vbmeta / init_boot）"
python3 - "$OTA/payload.bin" "$OTA/parts" <<'PY2'
import sys, os
from payload_dumper.dumper import Dumper
bin_path, outdir = sys.argv[1], sys.argv[2]
os.makedirs(outdir, exist_ok=True)
want = "boot,vendor_boot,vendor_dlkm,dtbo,vbmeta,init_boot"
d = Dumper(bin_path, outdir, images=want)
print("manifest 内分区:", ", ".join(p.partition_name for p in d.dam.partitions))
d.run()
PY2
ls -lh "$OTA/parts" 2>/dev/null

say "从 boot.img 里抠出官方 Image 与 .config"
BOOT="$OTA/parts/boot.img"
if [ -f "$BOOT" ]; then
  if command -v magiskboot >/dev/null; then
    ( cd "$OTA" && magiskboot unpack -h "$BOOT" >/dev/null 2>&1 || true )
    [ -f "$OTA/kernel" ] && cp "$OTA/kernel" "$DUMP/stock-Image" && say "  -> $DUMP/stock-Image"
  else
    say "  没有 magiskboot，装一下：https://github.com/topjohnwu/Magisk/releases (magiskboot)"
  fi
fi

say "生成的产物"
ls -l "$OTA/parts" 2>/dev/null || true
say "下一步：03-assemble-tree.sh"
