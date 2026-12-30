<div align="center">

<img src="docs/logo.png" alt="FolderPainter 标志" width="100" />

# FolderPainter Studio

现代化的 Windows 文件夹图标编辑器，支持高度自定义。

[下载 Windows x64 安装包](https://github.com/ElectroJam-Lab/FolderPainter/releases/tag/v0.2.4-studio-zh.2) · [上游项目](https://github.com/sizwinz/FolderPainter) · [MIT 许可证](LICENSE)

</div>

![FolderPainter 介绍图，展示 Windows 图标选择器和 FolderPainter 的文件夹照片封面与徽标设计界面](介绍图/Frame%201.png)

![FolderPainter 介绍图，展示照片封面、游戏手柄徽标、Emoji 和中文字形四种图标设计示例](介绍图/Frame%202.png)

FolderPainter Studio 是基于 FolderPainter 0.2.4 的中文分支。你可以从图标库挑选图标，或设计自己的文件夹图标，并一键应用。

## 下载与安装

从 [GitHub Releases](https://github.com/ElectroJam-Lab/FolderPainter/releases) 下载最新版。

当前版本提供 Windows x64 安装包，适用于装有 WebView2 Runtime 的 Windows 10（19041 或更新版本）和 Windows 11。

### 苹果 SF Symbols 图标

`v0.2.4-studio-zh.2` 安装包内置苹果 SF Symbols 资源包。在 **图标设计 → 贴纸 → 徽标** 中切换到 **SF Symbols**，即可离线浏览分类和搜索图标，并调整支持的字重。

`v0.2.4-studio-zh.1` 仅提供内置徽标。

从源码构建时，可使用 [`scripts/build_sf_symbols.py`](scripts/build_sf_symbols.py) 生成本地资源包并放入 `public/sf-symbols.local`。脚本参数可通过 `py -3 scripts/build_sf_symbols.py --help` 查看。

## 从源码运行

准备 Windows、WebView2 Runtime、Node.js 22.12 或更新的 LTS 版本、稳定版 Rust MSVC 工具链以及 Visual Studio Build Tools 的 **使用 C++ 的桌面开发** 工作负载。

```powershell
git clone --branch codex/studio-zh-release https://github.com/ElectroJam-Lab/FolderPainter.git
cd FolderPainter
.\Start-Dev.cmd
```

也可以双击根目录下的 [`Start-Dev.cmd`](Start-Dev.cmd)。它会安装缺少的前端依赖并以热重载方式启动应用。开发环境的配置与图标历史放在 `src-tauri/target/dev-data`。

### 构建 Windows 安装包

以下命令构建未签名的 NSIS 安装包，更新由用户在发布页手动下载。

```powershell
npm ci
$config = Join-Path $env:TEMP 'folderpainter-studio-build.json'
'{"bundle":{"createUpdaterArtifacts":false},"plugins":{"updater":{"endpoints":[]}}}' | Set-Content -LiteralPath $config -Encoding ascii
npm run tauri -- build --bundles nsis --no-sign --config $config
```

默认输出目录为 `src-tauri/target/release/bundle/nsis/`。

### 测试

```powershell
npm run build
cargo test --manifest-path src-tauri/Cargo.toml --locked
cargo build --manifest-path src-tauri/Cargo.toml --locked
npm run test:e2e
```

桌面端到端测试在 Windows 上启动真实的 Tauri/WebView2 窗口，验证拖放、设计预览、ICO 写入和图标应用。若要额外验证资源管理器实际绘制的图标，请在 Visual Studio Developer PowerShell 中编译桌面像素探针。

```powershell
cl /nologo /EHsc e2e\windows-desktop-pixels.cpp /Fo"$env:TEMP\folderpainter-desktop-pixels.obj" /Fe"$env:TEMP\folderpainter-desktop-pixels.exe" /link Ole32.lib OleAut32.lib Shell32.lib Shlwapi.lib User32.lib Gdi32.lib Uuid.lib
$env:FOLDERPAINTER_DESKTOP_PIXEL_PROBE = "$env:TEMP\folderpainter-desktop-pixels.exe"
npm run test:e2e -- --grep 'real desktop pixels'
```

## 项目结构与贡献

- `src/` 是 React、TypeScript 和 Tailwind CSS 前端。
- `src-tauri/` 是 Tauri 和 Rust 后端，负责 Windows Shell 集成、ICO 生成和安装包配置。
- `e2e/` 包含 Windows 桌面端到端测试。

欢迎为本分支提交 Pull Request。反馈问题时，请附上 Windows 版本、应用版本和复现步骤。

本项目基于 [sizwinz/FolderPainter](https://github.com/sizwinz/FolderPainter)，沿用 [MIT 许可证](LICENSE)。
