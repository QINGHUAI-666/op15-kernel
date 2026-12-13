#!/usr/bin/env bash
# 第三步：把「ACK + 一加官方 overlay」组装成一个能 make 的源码树，并保留可 rebase 的 git 历史。
#
# 事实背景（已核实）：
#   * OnePlusOSS 上 sm8850（SM8850=canoe，就是一加15）仓库是「overlay / soc-repo」形态，
#     不是完整内核树：2082 个文件，其中 7127 条记录在 files_gki_aarch64.txt 里说明
#     要 overlay 到 ACK 的哪些路径上。
#   * overlay 自己锁定 ACK 基线 = android/ACK_SHA (f1bdb135…, tag android16-6.12-2025-06_r8)。
#   * 设备内核 version string 里的 -g5fd39602326e 指向 ACK 里真实存在的提交，即
#     出厂内核的 GKI 基线。KMI 6 保证同一 KMI 分支内导出符号 ABI/CRC 不变，
#     所以基线换成 5fd3960 不会破坏官方 .ko 的 CRC 校验。
set -euo pipefail
source "$(dirname "$0")/env.sh"
mkdir -p "$SRC"

# ---------- 0. 模式探测 ----------
# manifest 模式：10-sync-manifest.sh 已按官方 kernel_manifest 拉好完整工作区
#   ws/kernel_platform/common    真正的内核树（含 OnePlus 补丁）
#   ws/kernel_platform/soc-repo  overlay
#   ws/vendor/oplus/kernel       被 overlay 符号链接引用的 vendor 源码
WS="${WS:-$SRC/ws}"
MANIFEST_MODE=0
if [ -d "$WS/kernel_platform/common/.git" ]; then
  MANIFEST_MODE=1
  TREE="$WS/kernel_platform/common"
  OVERLAY_DIR="$WS/kernel_platform/soc-repo"
  say "manifest 模式：TREE=$TREE"
fi

mkdir -p "$TREE"
cd "$TREE"

# ---------- 1. overlay ----------
if [ ! -d "$OVERLAY_DIR/.git" ]; then
  say "clone overlay: $OVERLAY_REPO ($OVERLAY_BRANCH)"
  git clone --depth=1 --single-branch -b "$OVERLAY_BRANCH" "$OVERLAY_REPO" "$OVERLAY_DIR"
else
  say "overlay 已存在：$OVERLAY_DIR"
fi
OVERLAY_SHA=$(git -C "$OVERLAY_DIR" rev-parse --short HEAD)
OVERLAY_DESC=$(git -C "$OVERLAY_DIR" log -1 --format=%s)

# ---------- 2. ACK ----------
if [ "$MANIFEST_MODE" = "0" ] && [ ! -d "$TREE/.git" ]; then
  say "clone ACK: $ACK_REPO ($KMI_BRANCH, partial clone)"
  git clone --filter=blob:none --no-checkout --single-branch -b "$KMI_BRANCH" \
      "$ACK_REPO" "$TREE"
else
  say "ACK 树已存在：$TREE"
fi

if [ "$MANIFEST_MODE" = "1" ]; then
  say "manifest 模式：跳过 ACK 基线切换（common 自带 OnePlus 完整树）"
else
git cat-file -e "$ACK_PIN^{commit}" 2>/dev/null || git fetch --filter=blob:none origin "$KMI_BRANCH"
git cat-file -e "$ACK_PIN^{commit}" 2>/dev/null || die "ACK 里找不到 overlay 锚点 $ACK_PIN"
if [ -n "$ACK_TARGET" ] && [ "$ACK_TARGET" != "$ACK_PIN" ]; then
  git cat-file -e "$ACK_TARGET^{commit}" 2>/dev/null || die "ACK 里找不到目标提交 $ACK_TARGET（换成该分支真实存在的提交，或留空）"
fi

fi
if [ "$MANIFEST_MODE" = "0" ]; then
say "checkout 到 overlay 锚点 $ACK_PIN 并提交为基线"
git checkout -q -B base "$ACK_PIN"
git add -A
git -c user.email=op15@local -c user.name=op15 commit -q -m "ACK $KMI_BRANCH @ ${ACK_PIN:0:12} (OnePlus overlay 锚点)" || true
fi

# ---------- 3. 把 overlay 覆盖上去 ----------
say "覆盖 overlay 文件（排除 bazel/kleaf 脚手架与旧 Makefile）"
EXCLUDES=(
  .git .github
  BUILD.bazel BUILD.dtc Android.bp BUILD
  '*.bzl' '*.bazelrc' '*.bazel' bazel.WORKSPACE
  kleaf-scripts configs modules-lists kmi android
  Makefile build.config build.targets build_with_bazel.py flatten_kconfig.sh
  common_sources.bzl qcom_modules.bzl modules.bzl target_variants.bzl files_gki_aarch64.txt
  device.bazelrc
)
# rsync 遇到「ACK 是目录、overlay 是同名符号链接」会报 cannot delete non-empty directory，
# 先按 overlay 的符号链接清单把冲突目录清掉，再覆盖。
say "预处理：overlay 用符号链接替换同名目录"
n=0
while IFS= read -r l; do
  rel="${l#"$OVERLAY_DIR"/}"
  if [ -d "$TREE/$rel" ] && [ ! -L "$TREE/$rel" ]; then rm -rf "$TREE/$rel"; n=$((n+1)); fi
done < <(find "$OVERLAY_DIR" -type l)
say "  清掉冲突目录 $n 个"

RS=(rsync -a --force --no-perms --no-owner --no-group)
for e in "${EXCLUDES[@]}"; do RS+=(--exclude "$e"); done
"${RS[@]}" "$OVERLAY_DIR"/ "$TREE"/

# overlay 的 Makefile 是 6.11.0 的陈旧副本，务必回滚成 ACK 的 6.12.69 版本
git checkout -q -- Makefile

# ---------- 3b. P2：合并完整源码包里的 vendor/oplus 与 qcom/opensource ----------
if [ "$MANIFEST_MODE" = "1" ]; then
  say "manifest 模式：vendor 已在 $WS/vendor，overlay 的符号链接可直接解析，无需合并/实体化"
  left=$(find "$TREE" -type l ! -exec test -e {} \; -print 2>/dev/null | wc -l)
  say "  悬空链接: $left（应为 0）"
elif [ -d "$VENDOR_SRC" ]; then
  # 有些包会多套一层（如 vendorpkg/vendor/oplus），自动上溯到包含 vendor/oplus 的那层
  if [ ! -d "$VENDOR_SRC/vendor/oplus" ]; then
    hit=$(find "$VENDOR_SRC" -maxdepth 4 -type d -path '*/vendor/oplus' | head -1)
    if [ -n "$hit" ]; then VENDOR_SRC="${hit%/vendor/oplus}"; fi
  fi
  say "合并完整源码包：$VENDOR_SRC"
  for d in vendor/oplus qcom/opensource; do
    if [ -d "$VENDOR_SRC/$d" ]; then
      mkdir -p "$TREE/$(dirname "$d")"
      rsync -a "$VENDOR_SRC/$d" "$TREE/$(dirname "$d")"/
      say "  + $d"
    else
      say "  ! 源码包里没有 $d"
    fi
  done
  # overlay 里的符号链接是按它内部工作区的相对深度写的，合并后把能解析的链接实体化，
  # 避免 include 路径踩空（否则编译直接死在 #include）
  n=0
  while IFS= read -r l; do
    tgt=$(readlink -f "$l" 2>/dev/null || true)
    if [ -n "$tgt" ] && [ -e "$tgt" ]; then rm -f "$l"; cp "$tgt" "$l"; n=$((n+1)); fi
  done < <(find "$TREE" -type l)
  say "  实体化符号链接 $n 个"
  left=$(find "$TREE" -type l ! -exec test -e {} \; -print 2>/dev/null | wc -l)
  say "  仍悬空 $left 个（09-vendor-gap.sh 会列明细）"
else
  say "没有 $VENDOR_SRC：本次是 overlay-only 装配（P1 形态，预计 30 个悬空 include，编不过）"
fi

# ---------- 4. 把 OEM Kconfig 接进主树 ----------
# overlay 的 Kconfig.msm 用 $(KCONFIG_EXT_PREFIX) 引路径，kleaf 里会先 flatten 成 Kconfig.ext。
# 我们直接让前缀为空、把 Kconfig.msm 挂到根 Kconfig 上，make 路径下等价。
if grep -q 'Kconfig.ext' Kconfig && [ "${WIRE_OEM_KCONFIG:-0}" = "1" ]; then
  # 注意：把 overlay 合并进 common 后，Kconfig.msm 里的 source 会和树自身的 Kconfig 链重复，
  # 出现 "choice value has a prompt outside its choice group"。默认不接线，交给 ABI 门禁报缺哪些符号。
  say "根 Kconfig 已接 Kconfig.ext；用 flatten_kconfig.sh 把 Kconfig.msm 拍平进去"
  ( cd "$TREE" && KCONFIG_EXT_PREFIX= bash "$OVERLAY_DIR/flatten_kconfig.sh" "$TREE/Kconfig.msm" \
      > "$TREE/Kconfig.ext" ) || die "flatten Kconfig.msm 失败"
  say "  Kconfig.ext 行数: $(wc -l < "$TREE/Kconfig.ext")"
elif grep -q 'Kconfig.ext' Kconfig; then
  say "OEM Kconfig 未接线（WIRE_OEM_KCONFIG=0）：保留空 Kconfig.ext 占位"
  say "  影响：仅 Kconfig.msm 里才有的 OEM 驱动不会被编进来 → 06 会精确列出缺哪些导出符号"
else
# 旧路径：没有 Kconfig.ext 时把 Kconfig.msm 直接挂到根 Kconfig
# Kconfig.msm 里的 source 路径有一部分落在 vendor/oplus。缺文件时 kconfig 会直接报
# "can't open file" 并中断，所以先探测，缺就整体跳过 OEM Kconfig。
MISSING=$(grep -o '\$(KCONFIG_EXT_PREFIX)[^"]*' Kconfig.msm 2>/dev/null \
          | sed 's/\$(KCONFIG_EXT_PREFIX)//' | sort -u \
          | while read -r p; do [ -e "$p" ] || echo "$p"; done | head -5)
if [ -n "$MISSING" ]; then
  say "OEM Kconfig 依赖缺失，跳过挂载（overlay-only 冒烟模式）："
  echo "$MISSING" | sed 's/^/    - /'
else
  if ! grep -q 'source "Kconfig.msm"' Kconfig; then
    say "把 Kconfig.msm 挂到根 Kconfig"
    printf '\n# OnePlus/Qualcomm overlay (soc-repo)\nsource "Kconfig.msm"\n' >> Kconfig
  fi
fi
fi

git add -A
git -c user.email=op15@local -c user.name=op15 commit -q \
  -m "overlay: OnePlus sm8850 ${OVERLAY_SHA} — ${OVERLAY_DESC}" || true
git branch -f "$BUILD_BRANCH" HEAD

# ---------- 5. 可选：把基线顶到设备真实 ACK 提交 ----------
if [ "$SKIP_REBASE" = "1" ] || [ -z "$ACK_TARGET" ] || [ "$ACK_TARGET" = "$ACK_PIN" ]; then
  say "跳过 rebase（SKIP_REBASE=$SKIP_REBASE, ACK_TARGET=${ACK_TARGET:-<空>}）"
  git checkout -q "$BUILD_BRANCH"
else
say "尝试生成 rebase 分支 op15/ack-${ACK_TARGET:0:12}（冲突留给你人工裁决）"
git checkout -q -B "op15/ack-${ACK_TARGET:0:12}" HEAD
if git rebase --onto "$ACK_TARGET" "$ACK_PIN" "op15/ack-${ACK_TARGET:0:12}" >/tmp/op15-rebase.log 2>&1; then
  say "rebase 干净完成"
else
  say "rebase 有冲突，冲突文件："
  git diff --name-only --diff-filter=U | sed 's/^/    /' || true
  say "处理建议：GKI 公共文件（include/ kernel/ mm/ net/）优先取上游（git checkout --ours -- <file>），"
  say "          drivers/ 下 OEM 自有代码保留 overlay 版本。裁决完 git rebase --continue。"
  say "          先不处理也行：默认用 $BUILD_BRANCH 分支构建。"
  git rebase --abort || true
  git checkout -q "$BUILD_BRANCH"
fi
fi

say "组装完成：$TREE"
say "  基线分支 : base  ($ACK_PIN)"
say "  16 基线  : $BUILD_BRANCH"
if [ -n "$ACK_TARGET" ] && [ "$ACK_TARGET" != "$ACK_PIN" ]; then say "  17 ABI 向: op15/ack-${ACK_TARGET:0:12}"; fi
say "  当前工作树 HEAD = $(git rev-parse --short HEAD) @ $(git rev-parse --abbrev-ref HEAD)"
say "  （05-build.sh 编译的就是当前 checkout，切分支即切构建目标）"
git log --oneline -3
say "下一步：04-config.sh"
