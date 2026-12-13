#!/usr/bin/env python3
"""把 out/abi.json 摘要成 GitHub Step Summary 用的 markdown。"""
import json
import sys


def main() -> int:
    d = json.load(open(sys.argv[1]))
    print(f"- 内核导出符号: {d.get('vmlinux_exports')}")
    print(f"- 官方模块: {d.get('modules')}")
    print(f"- vermagic 问题: {d.get('vermagic_problem') or '无'}")
    print(f"- 待处理符号: {len(d.get('problems', {}))}")
    for s, v in list(d.get("problems", {}).items())[:20]:
        have = "缺失" if v.get("have") is None else hex(v["have"])
        print(f"  - `{s}` 需要 `0x{v['need']:08x}` 我方 `{have}` 影响 {len(v.get('modules', []))} 个模块")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
