#!/usr/bin/env python3
"""把 overlay 的 configs/*.bzl 字典转成内核 fragment 配置。

用途：设备 /proc/config.gz 拿不到、且出厂 Image 没有 IKCONFIG 时的备选路径 ——
用 gki_defconfig + 该 fragment 重建配置（精度低于出厂 .config，只作兜底）。

用法: python3 tools/bzl2frag.py src/oneplus-sm8850/configs/canoe_perf.bzl > out/canoe.fragment
"""
import re
import sys

PAT = re.compile(r'^\s*"(CONFIG_[A-Z0-9_]+)"\s*:\s*"([^"]*)"\s*,?\s*$')


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    skipped = 0
    for path in sys.argv[1:]:
        with open(path) as f:
            for line in f:
                m = PAT.match(line)
                if not m:
                    if line.strip().startswith('"CONFIG_'):
                        skipped += 1
                    continue
                k, v = m.group(1), m.group(2)
                v = v.strip('"')
                if v == "n":
                    print(f"# {k} is not set")
                elif v in ("y", "m"):
                    print(f"{k}={v}")
                else:
                    print(f'{k}="{v}"')
    if skipped:
        print(f"# 另有 {skipped} 行不是简单键值，需人工确认", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
