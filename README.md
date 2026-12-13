# op15-kernel — 一加15 (PLK110 / SM8850 "canoe") 自定义内核工作区

目标：在官方 Android 17 内核源码未发布的前提下，用现成的一加/高通开源件 + 你的 OTA 里取出的**真实 ABI 基线**，组出一个可编译、可定制、**能加载全部官方 .ko** 的内核，并用 GitHub Actions 自动跑通与门禁。

---

## 0. 先说三件实测结论（都是从这个仓库里的数据得出的）

### 0.1 你给的 zip 不是源码包，是 OTA

`my_manifest_PLK110_11.C.86_1860_202611250553.97.382e543d_all.zip`（9.0 GB）里只有 5 个文件：

```
payload.bin (9.0G)  payload_properties.txt  care_map.pb  META-INF/...
```

它是**全量 OTA**，不是内核源码。但它的价值更大：从中解出了

| 产物 | 说明 |
|---|---|
| `dump/stock-Image` (41 MB) | 官方内核 Image，`extract-ikconfig` 直接提出 **出厂 .config（8152 行）** → `dump/device.config` |
| `dump/vendor_ko/*.ko` (460 个, 149 MB) | 官方 vendor_dlkm 全套模块 → 生成 ABI 基线 |
| `boot / vendor_boot / vendor_dlkm / system_dlkm / dtbo / vbmeta / init_boot.img` | 打包与回滚素材 |

所以 `abi/` 和 `dump/device.config` 是**真数据**，不是猜的。

### 0.2 真正的 vermagic（据此钉版本串）

```
6.12.69-android16-6-o-ge45e65e309c0-4k SMP preempt mod_unload modversions aarch64
```

注意 `-o-ge45e65e309c0`：这个提交**不在 AOSP ACK 里**（已查证），是一加自己的提交。也就是说 17 版内核 = ACK `android16-6.12` + 一加补丁，树 HEAD 是一加提交。
你机器上那版（17.0.2.301）报的是 `-g5fd39602326e`，那个**是** ACK 提交。两版 KMI 都是 6，导出符号 CRC 按 KMI 约定应一致——CI 第一件事就是验这个。

### 0.3 官方 .ko 全部未签名，且 OEM 模块不在内核 .config 里

- 460 个 `.ko` 里都搜不到 `Module signature appended` → **未签名**。所以 `MODULE_SIG_PROTECT` / `MODULE_SIG_FORCE` 关掉不损失任何东西，反而去掉构建期生成文件的依赖（`04-config.sh` 已这么做）。
- 出厂 `.config` 里 `=m` 只有 102 项，全是高通模块；**没有任何 `OPLUS_*` / `GEAS` 符号**，但 vendor_dlkm 里有 **158 个 `oplus_*` 模块**。结论：ColorOS 17 的 OEM 模块是 DDK/out-of-tree 编的，不进内核 Kconfig。⇒ 风驰（GEAS）这类模块**只能拿现成 .ko**，本来就编不了，**也完全不需要编** —— 你只要内核导出符号对得上。

---

## 1. ABI 基线（本仓库的核心资产）

```
abi/stock-required.tsv   460 个模块 / 29476 条 (module, symbol, crc)
abi/stock-vermagic.txt   官方 vermagic 整串
abi/modules.txt          460 个模块名
dump/device.config       出厂 .config
```

所有模块的 `module_layout` CRC 都是 `0x797f2b3e` —— 这是第一道红线，它变了就是结构体/关键 CONFIG 变了，全部模块拒载。CI 的 `abi.json` 里 `problems` 必须为空才算通过。

---

## 2. 四道门（为什么这四样决定“官方驱动能不能全加载”）

| 门 | 官方值（实测） | 破了的表现 | 锁法 |
|---|---|---|---|
| vermagic | 见 §0.2 | `version magic … should be …`，全部拒载 | `CONFIG_LOCALVERSION` 钉整串 + 关 `LOCALVERSION_AUTO` + 空 `.scmversion`；`make kernelrelease` 秒验 |
| 符号 CRC | 29476 条 | `disagrees about version of symbol X` | `06-abi-verify.py` |
| 导出符号集合 | `TRIM_UNUSED_KSYMS=y`，白名单 `abi_symbollist.raw` | `Unknown symbol X` | 用官方 .ko 需求反推白名单（`04` 自动生成并改指 `android/abi_gki_aarch64_op15.required`） |
| 布局相关 CONFIG | 出厂 `.config` | 静默改 CRC | 直接吃 `dump/device.config`，不手搓 defconfig |

---

## 3. 仓库结构与脚本

```
env.sh                    公共变量（版本锚点、路径）
01-dump-device.sh         从真机抓 /proc/config.gz、官方 .ko、dmesg（可选，OTA 已覆盖）
02-extract-ota.sh         OTA → boot/vendor_boot/vendor_dlkm/system_dlkm/dtbo/vbmeta
03-assemble-tree.sh       ACK + 一加 overlay (+ vendor/oplus + qcom/opensource) 装配，留可 rebase 的 git 历史
04-config.sh              出厂 .config → 钉 vermagic / 白名单 / 关签名强制 / 差异报告
05-build.sh               make Image + modules（LLVM=1）
06-abi-verify.py          ABI 门禁（支持 .ko 目录或文本基线）
07-pack-flash.sh          只回填 boot.img 的 Image + 刷机回滚
08-game-trace.sh          定位“游戏模式自动切换”链路（开游戏前后 diff）
09-vendor-gap.sh          清点开源件缺口（悬空 include）
tools/kelft.py            零依赖 ELF 解析（__versions / .modinfo）
tools/abi-baseline.py     从 .ko 生成文本基线（二进制不出设备）
tools/bzl2frag.py         configs/*.bzl → 内核 fragment（兜底配置路径）
.github/workflows/build.yml  CI
```

`03` 的 git 历史：`base(ACK 锚点) → overlay → [可选] rebase 到设备 ACK 提交`，后续跟版就是 `git rebase --onto`。

---

## 4. 走 CI（GitHub Actions）

`.github/workflows/build.yml`，`workflow_dispatch` 触发，输入：

| 输入 | 说明 |
|---|---|
| `vendor_url` | **完整源码包直链**（含 `vendor/oplus/kernel` 与 `qcom/opensource/devicetree`）。留空 = 只做 ACK+overlay 冒烟（会在 03 阶段留下 ~30 个悬空 include，编不过，属于预期） |
| `vendor_sha256` | 校验和，可空 |
| `ack_sha` | 默认 `f1bdb135…`（overlay 锚点）。KMI 6 保证导出符号 CRC 稳定，换 ACK 提交不改 ABI |
| `variant` | 仅在没有 `dump/device.config` 时才用得到 |
| `jobs` | 并行度，默认 4 |

流程：腾磁盘到 `/mnt` → clang-18/lld-18 → 拉 ACK(partial clone) → 拉 overlay → （可选）拉源码包 → `03` 装配 → `04` 出配置 → `05` 编译 → `06` ABI 门禁 → 上传 `Image`/`Module.symvers`/`.config`/`abi.json`/`build.log`。

**通过判据只有一条**：`out/abi.json` 里 `problems` 为空、`vermagic_problem` 为空。

### 源码包还没到手

`vendor/oplus/kernel` 与 `qcom/opensource/devicetree` 不在 GitHub 的 OnePlusOSS 仓库里（实测：overlay 里有 30 个符号链接指向它们，目标全部悬空）。要拿它们，去一加/OPPO 官方开源代码发布页按 **PLK110 / CPH2745** 找源码包，下完先验：

```bash
tar tzf <源码包> | grep -E 'vendor/oplus/kernel/(cpu/geas|cpu/sched_assist|cpu/game_opt)/'
tar tzf <源码包> | grep -E 'qcom/opensource/devicetree'
```

两条都有输出才是对的包，然后把直链填进 `vendor_url`。

---

## 5. 本地跑（等价路径）

```bash
./02-extract-ota.sh <你的全量OTA.zip>          # 出 Image / .ko / 分区
python3 tools/abi-baseline.py --ko dump/vendor_ko --out abi
./03-assemble-tree.sh                          # VENDOR_SRC=src/vendorsrc 存在时会自动并入
./04-config.sh
./05-build.sh
python3 06-abi-verify.py --symvers out/Module.symvers \
        --baseline abi/stock-required.tsv --vermagic-file abi/stock-vermagic.txt
./07-pack-flash.sh                             # 06 全绿再刷
```

---

## 6. 刷机铁律

1. **只刷 `boot`**：`vendor_boot`（早期模块+ramdisk）、`vendor_dlkm`（158 个 oplus 模块 + 302 个高通模块）、`dtbo`（硬件 DTB）一个字节都别动 —— 它们就是你要“照常加载”的东西。
2. 双槽都刷，避免切槽踩空。
3. 回滚镜像 = `02` 解出来的原版 `boot.img`。

---

## 7. 17 版内核和 16 版 overlay 的关系

- overlay 自锁 ACK 基线 `android/ACK_SHA = f1bdb135…`（tag `android16-6.12-2025-06_r8`），对应 `CPH2745_16.0.10.601`。
- 你这份 OTA 是 `PLK110_11.C.86_1860_20261125`，内核 HEAD 是一加提交 `e45e65e309c0`（ACK 里没有）。
- 二者 KMI 相同 ⇒ **CRC 相同**（CI 会用 460 个真实 .ko 证明这一点），所以可以直接在 overlay 树上构建，版本串按 §0.2 钉死即可。
- 等 17 版 overlay 发布后：`git rebase --onto <新ACK> f1bdb135` 换基线，冲突按“公共代码取上游、drivers 与 DTS 保留 overlay”裁。

---

## 8. 待办

- [ ] 拿到 PLK110 完整源码包（`vendor/oplus/kernel` + `qcom/opensource/devicetree`）→ 填 `vendor_url` 跑 CI
- [ ] 首次全绿后，本地 `07` 刷入并跑 `08-game-trace.sh --watch 90` 确认游戏模式自动切换链路还在
- [ ] 可选：把 `system_dlkm`(EROFS) 与 `vendor_boot` ramdisk 里的模块也并入基线（当前基线覆盖 vendor_dlkm 的 460 个）
