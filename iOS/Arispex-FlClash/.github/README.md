<div align="center">

<img src="assets/hero.svg" alt="SwiftFlClash：iPhone 上的 FlClash" width="100%">

<h3>你熟悉的 FlClash，现在有了 iOS 版</h3>

界面和内核沿用 [FlClash](https://github.com/concord-net/FlClash)，VPN 和标签栏使用 iOS 原生实现。<br>
由个人维护，随上游持续更新。

[![TestFlight](https://img.shields.io/badge/TestFlight-加入测试-0D96F6?style=for-the-badge&logo=apple&logoColor=white)](https://testflight.apple.com/join/4yP8Jyw5)
[![Telegram](https://img.shields.io/badge/Telegram-交流群-26A5E4?style=for-the-badge&logo=telegram&logoColor=white)](https://t.me/SwiftFlClashCommunity)

**简体中文** · [English](README_en.md)

[安装](#安装) · [特点](#特点) · [限制](#目前的限制) · [反馈](#反馈) · [开发](#开发)

</div>

## 安装

需要 iOS 16 或更高版本。

1. 从 App Store 安装 [TestFlight](https://apps.apple.com/app/testflight/id899247664)。
2. 在 iPhone 上打开 **[测试邀请链接](https://testflight.apple.com/join/4yP8Jyw5)**，点“接受”，再点“安装”。

每个测试版本有效期 90 天，过期前更新即可。

<details>
<summary><b>不用 TestFlight，自己签名安装</b></summary>

<br>

需要**付费的 Apple 开发者账号**。VPN 所需的 Network Extension 权限不对免费 Apple ID 开放，免费账号签名后无法使用代理。

1. 登录 GitHub，打开[最近成功的构建](https://github.com/Arispex/FlClash/actions/workflows/ios.yaml?query=branch%3Aios+is%3Asuccess)，点进最新一次，在页面底部的 Artifacts 下载未签名的 IPA 并解压。
2. 按[签名要求](ios_signing.md)签名并安装。

</details>

> [!NOTE]
> SwiftFlClash 是个人维护的非官方版本，与 FlClash 团队无关。
> Android 和桌面版请到[上游下载](https://github.com/concord-net/FlClash/releases/latest)。

## 特点

| | |
| --- | --- |
| **系统级 VPN** | Concord 内核运行在 iOS 的 Packet Tunnel 扩展里。退出 App，代理照常工作。 |
| **原生标签栏** | 用的是系统自己的标签栏，位置由 iOS 决定，在 iPhone Duo 上也合适。 |
| **MITM 与脚本** | 支持 HTTPS 解密、改写、抓包和脚本，可以导入 Surge、Loon、Quantumult X 和 Stash 的模块。 |
| **熟悉的 FlClash** | 配置、代理组、规则、连接、日志，都是上游的那一套，并随上游更新。 |
| **开源无广告** | 与上游一样，以 GPL-3.0 协议发布。 |

### 为 iPhone Duo 准备好了

合上、展开、横握、竖握，标签栏都会移到系统安排的位置：

<p align="center">
  <img src="assets/duo-tab-bar.svg" alt="iPhone Duo 合上或横向展开时，标签栏在侧边；竖向展开时，标签栏在底部" width="92%">
</p>

## 目前的限制

- iPad 还没有测试过。
- 暂不支持用 `clash://` 等链接导入配置，请在 App 内添加。
- 暂不支持按需连接。
- iOS 只给 VPN 扩展 50 MB 内存，特别大的规则集，或开启 MITM 后处理较大的内容，可能导致连接中断。

## 反馈

| 遇到什么 | 去哪里 |
| --- | --- |
| 只在 iOS 上出现的问题、iOS 特有的功能建议 | [提 Issue](https://github.com/Arispex/FlClash/issues/new/choose) |
| 用法、订阅和节点的疑问 | [Telegram 交流群](https://t.me/SwiftFlClashCommunity) |
| 官方的 Android 或桌面版也有的问题 | [上游 Issues](https://github.com/concord-net/FlClash/issues) |

发截图或日志前，请先遮住订阅链接和节点信息。

## 开发

这个仓库只维护 iOS，其余都从上游同步。`main` 是上游的镜像，一个字不改；iOS 的工作都在 `ios` 分支上：

```mermaid
gitGraph
   commit id: "上游"
   branch ios
   commit id: "VPN 扩展"
   commit id: "系统标签栏"
   checkout main
   commit id: "上游更新"
   checkout ios
   merge main id: "同步"
   commit id: "继续适配"
```

自己构建需要一台装有 Xcode 27 的 Mac，以及 Flutter、Go 和 Rust，版本见[上游说明](../README_zh_CN.md#从源码构建)：

```bash
git clone --recursive https://github.com/Arispex/FlClash.git
cd FlClash
flutter pub get
make package-ios METHOD=unsigned
```

产物在 `dist/`。想参与维护，或者让 AI 帮忙合并上游，先读[维护文档](../.agents/ios-fork.md)。

## 致谢

SwiftFlClash 的绝大部分来自 [FlClash](https://github.com/concord-net/FlClash) 和 [Concord](https://github.com/concord-net/concord) 的作者们。觉得好用，请先给上游点一颗 Star。

以 [GPL-3.0](../LICENSE) 协议发布。
