# 本地构建指南（mtsk / 红笺）

> 结论：这台 Mac 现在**不能**直接本地编译本项目，但有明确的一键解法。
> 先跑体检，再按提示走，两条命令就能从零到出包。

---

## 一、先体检（30 秒）

```bash
cd /Users/macbookair/WorkBuddy/2026-12-18-11-57-47/mtsk-work
./tools/setup_local_xcode.sh --check
```

当前机器的实际输出：

```
系统      : macOS 13.7.8 (22H730) / arm64
开发者目录: /Library/Developer/CommandLineTools
iOS SDK   : 无 iOS SDK（只有 CommandLineTools，无法编译 iOS App）
磁盘可用  : 84Gi
内存      : 8 GB

✗ 阻塞原因：系统版本过低（当前 13.7.8，需 15.6+）；未安装完整 Xcode
```

---

## 二、为什么不能直接装 Xcode

不是"缺个 Xcode"那么简单，有两个硬约束：

### 约束 1：项目用了 iOS 26 专属 API

| 文件 | API |
|---|---|
| `mtsk/Presentation/DesignSystem/AppGlass.swift:67,69` | `glassEffect(.regular.tint(…).interactive(…), in: shape)` |
| `mtsk/App/RootView.swift:3341` | `scrollEdgeEffectHidden(true, for: .top)` |
| `mtsk/Presentation/Shared/NavigationBackGesture.swift:433` | `navigation.interactiveContentPopGestureRecognizer` |

**关键验证（探针编译实测，不是推测）**：

> `#available(iOS 26.0, *)` **不能**让新 API 在旧 SDK 上编译通过。
> 在 macOS 13.3 SDK 上编译
> `if #available(iOS 26.0, *) { Text("x").glassEffect(.regular, in: .capsule) }`
> → `error: value of type 'Text' has no member 'glassEffect'`
>
> 原因：Swift 的 `if #available` 只在**符号已存在**时才有意义；符号不存在就是编译错误，不是运行时跳过。

### 约束 2：工程格式是 Xcode 16+

`mtsk.xcodeproj/project.pbxproj`：`objectVersion = 77`，用了 7 处
`PBXFileSystemSynchronizedRootGroup`（Xcode 16 引入的文件夹同步特性）。
这意味着**无法降级工程格式**去迁就老 Xcode，Xcode 15.4 连工程都打不开。

### 版本矩阵

| Xcode | 最低 macOS | 本机 13.7.8 能装吗 |
|---|---|---|
| 15.4 | Ventura 13.5 | 能，但无 iOS 26 SDK + 打不开工程 → 没用 |
| 16.x | Sonoma 14.5 | ✗ |
| 16.4 | Sequoia 15.3 | ✗ |
| 26.x | **Sequoia 15.6** | ✗ |
| 27.x | **Tahoe 26.6** | ✗ |

→ **必须先升级 macOS**。没有绕过办法：iOS SDK 只随 Xcode 分发，
swift.org 的独立工具链不含 iOS SDK（已实测下载不通），
`xcodebuild -downloadPlatform` 也必须先有 Xcode。

---

## 三、解法（按顺序执行）

### 第 1 步：升级 macOS → Tahoe 26.7.4

```bash
./tools/setup_local_xcode.sh --os
```

脚本会下载安装包（约 18GB）。**系统安装必须走图形界面**，脚本会提示你：

1. 打开「软件更新」
2. 选 macOS Tahoe 26.7.4 → 升级
3. 重启后继续下一步

> ⚠️ 不可逆动作。务必先确认 Time Machine 备份可用、插电、关掉其他 App。
> 回退路径：升级后仍可在「通用设置 → 储存空间」里回退到 Ventura。

本机可用安装包（`softwareupdate --list-full-installers` 已确认）：

```
macOS Tahoe, Version: 26.7.4, Size: 17960115KiB
macOS Sequoia, Version: 15.8.4, Size: 15287899KiB
```

### 第 2 步：装 Xcode 27.2

```bash
./tools/setup_local_xcode.sh --xcode
```

Xcode 27.2 需要 macOS 26.6+，Tahoe 26.7.4 满足。它与 CI（`runs-on: xcode-27`）
完全一致，SDK 相同，CI 过的包本地也能过。

下载方式二选一：

- **网页**：https://developer.apple.com/download/all/ → 搜 `Xcode 27.2` → 下载 `.xip` → 双击解压
- **命令行**（需先装 xcodes）：
  ```bash
  curl -fsSL https://raw.githubusercontent.com/xcodesorg/xcodes/main/install.sh | bash
  xcodes install 27.2
  xcodes select 27.2
  ```

脚本会自动做 `xcode-select` 切换和 `xcodebuild -runFirstLaunch` 初始化。

### 第 3 步：出包

```bash
./tools/local_build.sh          # 出 unsigned IPA
./tools/local_build.sh --sim    # 只做模拟器编译（快，验证能不能编过）
./tools/local_build.sh --test   # 跑单元测试
./tools/local_build.sh --device # 连真机调试
./tools/local_build.sh --clean  # 先清干净再构建
```

产物在 `./build/mtsk-unsigned.ipa`。
无签名包用 Sideloadly / AltStore 自己的 Apple ID 自签后装机。

---

## 四、磁盘预算

| 项 | 大小 |
|---|---|
| macOS 安装包（装完可删） | ~18 GB |
| Xcode 27.2 解压后 | ~45 GB |
| iOS Simulator runtime（跑测试才需要） | ~12 GB |
| SPM 依赖缓存（DTCoreText / SwiftSoup / sherpa-onnx） | ~5 GB |
| **合计** | **~62 GB**（当前可用 84 GB，装完删安装包可回收 18 GB） |

8GB 内存跑 Xcode 27 + 模拟器会比较吃力，建议一次只开一个任务。

---

## 五、不升级系统的替代：CI + 秒级静态检查

升级前也能高效干活。CI 出包照旧（run 50242714130 已验证 success），
本地用静态检查把"要等 15 分钟 Archive 才发现的错误"提前到 2 秒内暴露：

```bash
python3 tools/local_static_check.py
```

做两件事：

1. **全量语法检查**（661 个 Swift 文件，约 0.5 秒）
   `xcrun swiftc -frontend -parse`，按本机 Swift 版本过滤假阳性
   （本机 5.8 会对 `if let x {` 简写、`nonisolated(unsafe)`、`let x = if …` 报 36 条假错误，
   这些在 CI 的 Swift 6.4 下完全合法）。

2. **成员初始化参数顺序检查**（约 2 秒，扫 1735 处调用）
   Swift 的 memberwise init **严格按属性声明顺序**生成参数，顺序错位会报
   `incorrect argument labels in call`。本项目已因此让 CI 连挂三次
   （`HomeDockView` 的 `expandSignal` 位置）。
   已验证：能精确报出 `mtsk/App/RootView.swift:1178` 的错误，正确代码上零误报。

这个检查已接入 CI（Archive 之前），参数顺序写错**秒级失败**，不用等编译。

---

## 六、附：CI 现状备注

- `build-test-ipa.yml` 的 `ui-test` job 失败原因**不是编译错误**，是
  `Unable to find a device matching the provided destination specifier` ——
  `iPhone SE (3rd generation)` 模拟器在新版 Xcode 里已不存在。
  该 job 挂了不影响出包（`build` job 独立出 IPA）。
