#!/usr/bin/env python3
"""从官方 .ko 生成 ABI 基线（纯文本，可入库、可进 CI）。

产出：
  abi/stock-required.tsv   module <TAB> symbol <TAB> crc
  abi/stock-vermagic.txt   官方 vermagic 整串

这样 CI 不需要拿到几百 MB 的官方 .ko，也能做全量 CRC 门禁 —— 二进制不出设备。

用法:
  python3 tools/abi-baseline.py --ko dump/vendor_ko --out abi
"""
from __future__ import annotations

import argparse
import glob
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kelft  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--ko", default="dump/vendor_ko")
    ap.add_argument("--out", default="abi")
    a = ap.parse_args()

    kos = sorted(glob.glob(os.path.join(a.ko, "**", "*.ko"), recursive=True))
    if not kos:
        print(f"{a.ko} 下没有 .ko", file=sys.stderr)
        return 2
    os.makedirs(a.out, exist_ok=True)
    tsv = os.path.join(a.out, "stock-required.tsv")
    vm_path = os.path.join(a.out, "stock-vermagic.txt")

    rows = 0
    vermagic = ""
    with open(tsv, "w") as out:
        out.write("# module\tsymbol\tcrc   （由官方 .ko 的 __versions 生成，勿手改）\n")
        for ko in kos:
            name = os.path.basename(ko)
            try:
                vm = kelft.vermagic(ko)
                req = kelft.versions(ko)
            except Exception as e:  # noqa: BLE001
                print(f"skip {name}: {e}", file=sys.stderr)
                continue
            vermagic = vermagic or vm
            for sym, crc in sorted(req.items()):
                out.write(f"{name}\t{sym}\t0x{crc:08x}\n")
                rows += 1
    if not vermagic:
        print("读不出 vermagic", file=sys.stderr)
        return 2
    with open(vm_path, "w") as f:
        f.write(vermagic + "\n")
    print(f"{len(kos)} 个模块 / {rows} 条符号要求 -> {tsv}")
    print(f"vermagic -> {vm_path}: {vermagic.split()[0]}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
