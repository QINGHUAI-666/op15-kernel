#!/usr/bin/env python3
"""解析 OnePlusOSS kernel_manifest 的 repo XML，打印指定 remote 的 project 列表。

输出: path <TAB> repo_name <TAB> revision
用法: python3 tools/manifest-projects.py oneplus_15.xml origin
"""
import sys
import xml.etree.ElementTree as ET


def main() -> int:
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    xml_path, want_remote = sys.argv[1], sys.argv[2]
    root = ET.parse(xml_path).getroot()
    default_remote = root.find("default").get("remote", "")

    remotes = {}
    for r in root.findall("remote"):
        remotes[r.get("name")] = r.get("fetch")

    for p in root.findall("project"):
        remote = p.get("remote", default_remote)
        if remote != want_remote:
            continue
        path = p.get("path", p.get("name"))
        rev = p.get("revision", "")
        print(f"{path}\t{p.get('name')}\t{rev}\t{remotes.get(remote, '')}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
