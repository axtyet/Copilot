<p align="center">
  <img src="mtsk/Assets.xcassets/AppIcon.appiconset/icon-60@3x.png" alt="红笺墨语应用图标" width="88">
</p>

<h1 align="center">红笺墨语</h1>

<p align="center">在 iPhone 和 iPad 上读小说、看漫画、听故事。</p>

<p align="center">
  <a href="docs/images/iphone/reader.png"><img src="docs/images/iphone/reader.png" width="31%" alt="iPhone 上的羊皮纸阅读主题，《旧书店的灯》正文"></a>
  <a href="docs/images/iphone/comic.png"><img src="docs/images/iphone/comic.png" width="31%" alt="在 iPhone 上阅读内置漫画《红笺小日记》"></a>
  <a href="docs/images/iphone/read-aloud.png"><img src="docs/images/iphone/read-aloud.png" width="31%" alt="在 iPhone 上听《山海旧信》，当前朗读句子随进度高亮"></a>
</p>

## 从书架开始

从「文件」导入 EPUB、TXT 或 PDF，就能离线阅读。也可以导入自己的书源规则，把在线书籍放进同一个书架。第一次打开时，可以先读内置的原创小说和漫画。

<p align="center">
  <a href="docs/images/iphone/bookshelf.png"><img src="docs/images/iphone/bookshelf.png" width="31%" alt="书架中的本地书籍和阅读进度"></a>
  <a href="docs/images/iphone/typesetting-themes.png"><img src="docs/images/iphone/typesetting-themes.png" width="31%" alt="阅读设置中的字号、字重和纸张主题"></a>
  <a href="docs/images/iphone/night-mode.png"><img src="docs/images/iphone/night-mode.png" width="31%" alt="《旧书店的灯》的深色夜间阅读界面"></a>
</p>

- **阅读** · 调整字体、行距、页边距和翻页方式。白天用喜欢的纸张底色，晚上切换深色主题。
- **听书** · 用系统语音朗读，跟着高亮文字逐句听。调整语速、设置定时停止，锁屏后也能继续播放。
- **Pro 终身版** · 导入自己的字体和阅读背景，给对白着色，或为旁白和不同角色分别选择音色。

<details>
<summary><strong>查看 iPad 阅读和听书界面</strong></summary>

<p align="center">
  <a href="docs/images/ipad/reader.png"><img src="docs/images/ipad/reader.png" width="48%" alt="iPad 上的护眼绿阅读主题"></a>
  <a href="docs/images/ipad/read-aloud.png"><img src="docs/images/ipad/read-aloud.png" width="48%" alt="iPad 上的听书界面与逐句高亮"></a>
</p>

</details>

## 开发与交流

**协作开发** 请先阅读[贡献指南](CONTRIBUTING.md)，按[应用架构与开发规范](docs/App整体架构与开发规范.md)定位模块，查阅[公共组件与服务复用清单](docs/公共组件与服务复用清单.md)。使用 AI 辅助开发时请先读 [AGENTS.md](AGENTS.md)，提交变更时按 [PR 模板](.github/pull_request_template.md)记录影响范围和验证结果。

[GitHub 源码仓库](https://github.com/cloudmantou/mtsk-open-source) · [加入红笺墨语交流群（QQ）](https://qm.qq.com/q/jjXsObH9du) · [开发者 X](https://x.com/cloud8813942671) · [墨点无痕的个人空间 · 哔哩哔哩](https://bili2233.cn/EQjJDx3)

### 本地构建

```sh
git clone https://github.com/cloudmantou/mtsk-open-source.git
cd mtsk-open-source
open mtsk.xcodeproj
```

在 Xcode 中选择 `mtsk` scheme 和 iOS 模拟器，等 Swift Package 依赖解析完成后按 ⌘R 运行。按 ⌘U 可运行单元测试。

公开源码可直接构建。官方模型需要维护者的本机服务配置，省略时该功能会提示服务不可用。贡献代码请提交 Pull Request，由 `cloudmantou` 或 `entyr233` 合并到 `main`，本地审计为可选。详见[仓库维护说明](docs/REPOSITORY_MAINTENANCE.md)。

## 开源许可

项目自有代码采用 [GPL-3.0-only](LICENSE)。你可以修改和再分发，分发衍生版本时须按同一许可证提供对应源代码。

再分发时须保留[署名声明](NOTICE.md)，包括[原项目 GitHub 仓库](https://github.com/cloudmantou/mtsk-open-source)和[开发者 X 主页](https://x.com/cloud8813942671)。第三方组件继续适用各自的许可证，请一并保留相应声明。
