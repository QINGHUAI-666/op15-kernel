#!/usr/bin/env bash
# 第十步（正路）：按 OnePlusOSS 的 kernel_manifest 把官方工作区原样拉下来。
#
# 结论：一加根本没有“源码 tar 包”——他们用 repo manifest 组织，三份公开仓库拼成完整工作区：
#   kernel_platform/common    android_kernel_common_oneplus_sm8850          (真正的内核树)
#   kernel_platform/soc-repo  android_kernel_oneplus_sm8850                 (overlay/qualcomm 侧)
#   ./                        android_kernel_modules_and_devicetree_oneplus_sm8850
#                             └─ vendor/oplus/kernel（GEAS/sched_assist/touchpanel…）
#                                kernel_platform/qcom/opensource/devicetree（DTS）
#
# 这三个目录的层级正好让 overlay 里的相对符号链接能解析，所以不用我们手工“实体化”。
set -euo pipefail
source "$(dirname "$0")/env.sh"

WS="${WS:-$SRC/ws}"
MANIFEST="${MANIFEST:-$WORK/tools/oneplus_15.xml}"
mkdir -p "$WS"

say "工作区: $WS"
say "manifest: $MANIFEST"
python3 "$WORK/tools/manifest-projects.py" "$MANIFEST" origin | while IFS=$'\t' read -r path repo rev fetch; do
  tgt="$WS/$path"
  mkdir -p "$tgt"
  if [ -d "$tgt/.git" ]; then
    say "已存在：$path ($repo)"
    continue
  fi
  if [ "$path" = "./" ] || [ "$path" = "." ]; then
    # 这份仓库摊在工作区根（vendor/ + kernel_platform/qcom），不能直接 git clone 到非空目录
    src="$WS/.mods-src"
    if [ ! -d "$src/.git" ]; then
      say "clone $repo -> $src @ $rev（随后摊到工作区根）"
      git clone --depth=1 --single-branch -b "$rev" "$fetch/$repo.git" "$src" 2>&1 | tail -1
    fi
    say "摊开 $repo 到工作区根"
    rsync -a --exclude .git "$src"/ "$WS"/
  else
    say "clone $repo -> $path @ $rev"
    git clone --depth=1 --single-branch -b "$rev" "$fetch/$repo.git" "$tgt" 2>&1 | tail -1
  fi
done

# 把 manifest 里的 linkfile 建出来（soc-repo 里的 bazel.WORKSPACE 等要落到 kernel_platform/）
python3 - "$MANIFEST" "$WS" <<'PY'
import os, sys, xml.etree.ElementTree as ET
xml_path, ws = sys.argv[1], sys.argv[2]
root = ET.parse(xml_path).getroot()
n = 0
for p in root.findall("project"):
    base = os.path.normpath(os.path.join(ws, p.get("path", "")))
    for lf in p.findall("linkfile"):
        src = os.path.normpath(os.path.join(base, lf.get("src", ".")))
        dst = os.path.normpath(os.path.join(ws, lf.get("dest")))
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        if os.path.islink(dst) or os.path.exists(dst):
            continue
        os.symlink(os.path.relpath(src, os.path.dirname(dst)), dst)
        n += 1
print(f"  建了 {n} 个 manifest linkfile")
PY

say "布局核对"
for d in kernel_platform/common kernel_platform/soc-repo vendor/oplus/kernel \
         kernel_platform/qcom/opensource/devicetree; do
  if [ -d "$WS/$d" ]; then say "  ✅ $d"; else say "  ❌ $d 缺失"; fi
done
say "符号链接自检（应当全部能解析）"
res=$(find "$WS/kernel_platform/soc-repo" -type l 2>/dev/null | while read -r l; do
        [ -e "$l" ] || echo "$l"; done | wc -l)
say "  soc-repo 内悬空链接: $res"
say "下一步：03-assemble-tree.sh（会自动识别 manifest 模式）"