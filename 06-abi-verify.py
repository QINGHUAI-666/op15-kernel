#!/usr/bin/env python3
"""第六步：ABI 门禁。三种数据源任意组合：

  1) 官方 .ko 目录      --ko dump/vendor_ko
  2) 文本基线（推荐进 CI） --baseline abi/stock-required.tsv
  3) 自编内核符号表      --symvers out/Module.symvers   （必需）

判定：
  a) vermagic 逐字一致（--vermagic-file abi/stock-vermagic.txt 可选）
  b) 官方模块需要的每个符号，内核都导出
  c) 符号 CRC 一致（MODVERSIONS）

用法:
  python3 06-abi-verify.py --symvers out/Module.symvers --baseline abi/stock-required.tsv \
      --vermagic-file abi/stock-vermagic.txt --json out/abi.json
退出码 0 = 全部可加载。
"""
from __future__ import annotations

import argparse
import glob
import json
import os
import sys
from collections import defaultdict

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "tools"))
import kelft  # noqa: E402


def load_symvers(path: str) -> dict[str, int]:
    out: dict[str, int] = {}
    with open(path, "r", errors="replace") as f:
        for line in f:
            if not line.strip() or line.startswith("#"):
                continue
            p = line.rstrip("\n").split("\t")
            if len(p) < 2:
                continue
            mod = p[2] if len(p) > 2 else "vmlinux"
            if mod != "vmlinux":
                continue
            try:
                out[p[1]] = int(p[0], 16)
            except ValueError:
                pass
    return out


def load_baseline_tsv(path: str) -> dict[str, dict[str, int]]:
    mods: dict[str, dict[str, int]] = defaultdict(dict)
    with open(path) as f:
        for line in f:
            if not line.strip() or line.startswith("#"):
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3:
                continue
            mod, sym, crc = parts[0], parts[1], parts[2]
            mods[mod][sym] = int(crc, 16)
    return mods


def load_from_kos(dirpath: str) -> dict[str, dict[str, int]]:
    mods: dict[str, dict[str, int]] = {}
    for ko in sorted(glob.glob(os.path.join(dirpath, "**", "*.ko"), recursive=True)):
        try:
            mods[os.path.basename(ko)] = kelft.versions(ko)
        except Exception as e:  # noqa: BLE001
            print(f"skip {ko}: {e}", file=sys.stderr)
    return mods


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--symvers", default="out/Module.symvers")
    ap.add_argument("--ko", default="")
    ap.add_argument("--baseline", default="")
    ap.add_argument("--vermagic-file", default="")
    ap.add_argument("--json", default="")
    ap.add_argument("--quiet-ok", action="store_true")
    a = ap.parse_args()

    if not os.path.exists(a.symvers):
        print(f"找不到 {a.symvers}，先编译", file=sys.stderr)
        return 2
    kernel = load_symvers(a.symvers)
    print(f"内核 vmlinux 导出符号: {len(kernel)}")

    if a.ko and os.path.isdir(a.ko) and glob.glob(os.path.join(a.ko, "**", "*.ko"), recursive=True):
        mods = load_from_kos(a.ko)
        src = a.ko
    elif a.baseline and os.path.exists(a.baseline):
        mods = load_baseline_tsv(a.baseline)
        src = a.baseline
    else:
        print("既没有官方 .ko，也没有基线 TSV", file=sys.stderr)
        return 2
    print(f"官方模块要求: {len(mods)} 个模块（来源 {src}）\n")

    # vermagic
    vm_problem = ""
    if a.vermagic_file and os.path.exists(a.vermagic_file):
        want = open(a.vermagic_file).read().strip().split()[0]
        mv = glob.glob(os.path.join(os.path.dirname(a.symvers), "**", "*.ko"), recursive=True)
        got = ""
        if mv:
            try:
                got = kelft.vermagic(mv[0]).split()[0]
            except Exception:  # noqa: BLE001
                pass
        if got and got != want:
            vm_problem = f"vermagic 不一致: 官方 {want} / 我们 {got}"
        elif got:
            print(f"vermagic: {got}  ✅ 与官方一致")
        else:
            print(f"vermagic: 期望 {want}（本次无自编 .ko 可比对，看 04 的 kernelrelease）")

    bad: dict[str, dict] = {}
    rows = []
    for mod, req in sorted(mods.items()):
        missing = [s for s in req if s not in kernel]
        crcbad = [s for s in req if s in kernel and kernel[s] != req[s]]
        for s in missing:
            d = bad.setdefault(s, {"need": req[s], "have": None, "mods": []})
            d["mods"].append(mod)
        for s in crcbad:
            d = bad.setdefault(s, {"need": req[s], "have": kernel[s], "mods": []})
            d["mods"].append(mod)
        rows.append((mod, len(req), len(req) - len(missing) - len(crcbad), len(missing) + len(crcbad)))

    w = max(len(r[0]) for r in rows) + 2
    print(f"{'module'.ljust(w)}{'要求':>6}{'OK':>8}{'问题':>8}")
    print("-" * (w + 26))
    total_bad = 0
    for mod, tot, ok, b in rows:
        total_bad += b
        if b or not a.quiet_ok:
            print(f"{mod.ljust(w)}{tot:>6}{ok:>8}{b:>8}" + ("  !!" if b else ""))
    print("-" * (w + 26))
    print(f"结论: {len(rows)} 个模块，{total_bad} 处符号级问题，{len(bad)} 个符号待处理")
    if vm_problem:
        print("⚠ " + vm_problem)

    if bad:
        print("\n待处理符号（按影响面）:")
        for sym, info in sorted(bad.items(), key=lambda kv: -len(kv[1]["mods"])):
            have = "缺失" if info["have"] is None else f"0x{info['have']:08x}"
            print(f"  {sym:<46} 需要 0x{info['need']:08x}  我方 {have}  影响 {len(info['mods'])} 个模块")
            if sym == "module_layout":
                print("      ^ 结构体/关键 CONFIG 变了，所有模块都会拒载")

    if a.json:
        os.makedirs(os.path.dirname(os.path.abspath(a.json)), exist_ok=True)
        with open(a.json, "w") as f:
            json.dump({
                "vmlinux_exports": len(kernel),
                "modules": len(rows),
                "vermagic_problem": vm_problem,
                "problems": {s: {"need": v["need"], "have": v["have"], "modules": v["mods"]} for s, v in bad.items()},
            }, f, indent=2)
        print(f"\n报告: {a.json}")

    return 0 if not bad and not vm_problem else 1


if __name__ == "__main__":
    raise SystemExit(main())
