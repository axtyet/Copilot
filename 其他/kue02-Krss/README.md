# Krss

[![License: GPL v2](https://img.shields.io/badge/License-GPL_v2-blue.svg)](https://www.gnu.org/licenses/old-licenses/gpl-2.0.en.html)
[![Build Docker Image](https://github.com/kue02/Krss/actions/workflows/docker-build.yml/badge.svg)](https://github.com/kue02/Krss/actions/workflows/docker-build.yml)
[![Latest Release](https://img.shields.io/github/v/release/kue02/Krss)](https://github.com/kue02/Krss/releases)
[![Official Plugins](https://img.shields.io/badge/plugins-kue02%2Fkrss--plugins-blue)](https://github.com/kue02/krss-plugins)

一个跑在自己服务器上的 RSS 阅读器：单个二进制 + SQLite，一条命令即可启动。订阅、已读、星标、规则和凭证都留在自己手里。界面参照 Folo 的文章 / 社交媒体 / 通知 / 图片 / 视频 / 播客形态，另有推荐与收藏两个聚合视图；内置插件市场、自动化规则、AI 摘要与翻译、统一站点凭证库和双向 MCP 集成。

**官方插件仓库：<https://github.com/kue02/krss-plugins>** —— Bark 推送、RSSHub 适配、B 站 / YouTube / 知乎评论、GitHub 头像、微信公众号正文、Miniflux 适配、DeepL 翻译、只读分享链接、纸感屏幕、Cloudflare 隧道、Tailscale、VS Code 主题商店、Google Reader API / Fever API 适配等官方插件都在这里，在「设置 → 插件 → 发现」里一键安装与更新。

> 截图均取自全新实例，订阅公开示例源（少数派、Cloudflare Blog、GitHub Blog、阮一峰的网络日志、Smashing Magazine、Hacker News、GitHub Status、Universe Today、xkcd、Saturday Morning Breakfast Cereal、The Daily 播客，以及 B 站公开视频）仅作演示；R18 保护一张用本地示例订阅演示。

## 它和别的阅读器不一样的地方

- **插件市场**：官方插件仓一键安装，也能发现 GitHub topic `krss-plugin` 下的社区插件；插件可提供菜单、工具栏、独立视图、评论区数据、原文抽取与渲染、同步源、后台任务、AI Provider、处理流水线、自动化动作和整页显示效果层；索引与安装包带 Ed25519 签名与 sha256 校验，启用前逐项授权。
- **自动化规则**：条件 + 动作三段式，也能用一句话生成规则；可预览命中、回溯历史、撤销影响、查看命中日志；静音与折叠的条目会标出命中的规则名。
- **智能文件夹**：一套条件存成侧栏入口，只筛不改数据，可展开看到命中的订阅与未读数；与自动化规则共用同一套编辑体验。
- **双向 MCP**：能把外部 MCP 服务当订阅源；Krss 自己也是 MCP 服务器（`/mcp`，streamable-http，长期 token），Claude 等客户端可直接读写条目。
- **AI 摘要与翻译**：列表卡片直接显示一句话摘要与译文；4 条免费翻译通道轮换，不配 AI 模型也能用（免费通道 / 本地规则）；TypeSafe 质量打分（0–100）、阅读画像与推荐理由。
- **六种内容形态 + 两个聚合视图**：文章 / 社交媒体 / 通知 / 图片 / 视频 / 播客，加上混排全部类型的「推荐」与同步 B 站 / 知乎 / X 收藏的「收藏」；每个订阅可单独指定属于哪种视图。
- **统一站点凭证库**：B 站、知乎、X 等站点的 Cookie / API Key / token 统一存放，多字段、多账号、扫码登录，收藏来源、评论插件与播放器共用同一份登录态。
- **智能代理**：直连不通自动走代理，按域名记住结论；订阅 / 文件夹可单独覆盖，还有域名级代理规则。
- **RSSHub**：填地址 + Access Key；装上「RSSHub 适配」插件后，添加订阅时自动改写 RSSHub 地址。
- **R18 保护**：订阅可标记 R18 内容，列表整卡模糊、点进才清晰，滚动划过也不会误标已读。
- **离线阅读**：正文离线缓存，断网也能读；离线时的已读 / 星标进入本地队列，恢复联网自动补推。
- **容器内自更新**：稳定版 / 开发版双通道，点「立即更新」自动下载、校验 sha256、备份数据库、切换版本并重启；新版本起不来由容器引导器自动回滚。
- **移动端**：悬浮胶囊底栏、滑动切篇、下拉刷新进度条、长按操作、正文目录、PWA；另附 iOS 壳源码。

## 截图

![桌面端 · 文章视图：三栏布局，卡片列表 + 正文阅读](docs/images/desktop-01-article.png)

**文章视图**：左订阅、中列表、右正文。列表卡片带一句话摘要（✨）、阅读时长和缩略图；正文工具栏可一键 AI 摘要、翻译、打开原文与分享；侧栏里「技术博客」文件夹汇总了三个订阅的未读数。

| 图片视图 | 社交媒体视图 |
| :---: | :---: |
| ![图片视图：原比例瀑布流，多图叠层与张数角标](docs/images/desktop-02-picture.png) | ![社交媒体视图：Folo 式时间线](docs/images/desktop-03-social.png) |
| 图片视图：原比例瀑布流，多图条目叠层 + 张数角标，点开是带缩略图画廊的灯箱 | 社交媒体视图：Folo 式时间线，每条带一句话摘要，可展开成完整阅读器 |

| 通知视图 | 播客视图 |
| :---: | :---: |
| ![通知视图：按日期分组的时间轴](docs/images/desktop-04-notification.png) | ![播客视图：封面、时长与单集播放](docs/images/desktop-10-podcast.png) |
| 通知视图：按日期分组的时间轴，展开即完整正文 | 播客视图：封面、时长与单集播放；详情页可切简介 / 字幕 |

| 视频视图 · 列表 | 视频视图 · 详情 |
| :---: | :---: |
| ![视频视图：2–6 列封面网格](docs/images/desktop-07-video-list.png) | ![视频视图详情：播放器、简介与评论](docs/images/desktop-08-video-detail.png) |
| 视频视图：2–6 列或自动的封面网格，可切横向列表；直链视频悬停静音起播 | 视频视图详情：播放器 + 简介，正文下方是插件化的评论区 |

| 推荐视图 | 外观设置 |
| :---: | :---: |
| ![推荐视图：混排全部内容类型并给出推荐理由](docs/images/desktop-12-recommend.png) | ![外观设置：主题、配色、圆角与字体字号](docs/images/desktop-05-appearance.png) |
| 推荐视图：混排全部内容类型，每条带推荐理由，可直接「推荐 / 不推荐」 | 外观设置：5 套主题并支持跟随系统，主题色、圆角 0–24px、正文字体字号 |

| 自动化 · 规则与智能文件夹 | 自动化 · 编辑规则 |
| :---: | :---: |
| ![自动化设置：规则与智能文件夹两张卡片](docs/images/desktop-11-automation.png) | ![编辑规则：基本、范围、条件、动作](docs/images/desktop-06-automation-rule.png) |
| 自动化：「规则」与「智能文件夹」两张卡，显示命中次数与最近命中时间 | 编辑规则：基本信息 → 范围 → 条件 → 动作，右下角先「预览效果」再保存 |

![R18 保护：R18 条目整卡模糊，点进才清晰](docs/images/desktop-09-r18.png)

**R18 保护**：R18 订阅的条目在列表里整卡模糊，点进正文照常清晰；滚动划过不会误标已读。

移动端（悬浮胶囊底栏 · 正文阅读 · 侧边栏）：

| 文章列表 | 正文阅读 | 侧边栏 |
| :---: | :---: | :---: |
| ![移动端文章列表](docs/images/mobile-01-list.png) | ![移动端正文阅读](docs/images/mobile-02-article.png) | ![移动端侧边栏](docs/images/mobile-03-sidebar.png) |
| 悬浮胶囊底栏 + 未读角标 | 正文排版，滑动切篇、下拉刷新 | 文件夹、订阅与未读计数 |

## 功能特性

### 订阅与阅读

- 支持 RSS 2.0 / Atom / JSON Feed；OPML 导入与导出（导入带进度、可取消）
- 文件夹分层管理，分类可拖拽排序或隐藏；文件夹 / 订阅支持批量设置（AI、阅读与网络、来自插件），保存前列出每个字段的旧值 → 新值确认
- 编辑订阅弹窗：最新帖子、日均文章数、未读数与过去 4 周柱状统计；常规 / 规则 / AI / 阅读 / 网络 / 来自插件分区，改动即时保存
- 未读 / 星标：星标是叠加在当前列表上的筛选态，可叠在全部 / 订阅源 / 文件夹 / 智能文件夹上；未读角标样式可自定义；全文搜索（可检索正文并高亮片段）
- 阅读模式（自动提取正文）、图集灯箱、图片代理（解决防盗链）、站点反爬（Anubis 类）Cookie
- 离线阅读：正文离线缓存 + 离线写队列（已读、星标在恢复联网后自动补推）
- 定时刷新、手动刷新与刷新报告；正文目录可拖动固定，左右位置与固定状态跨设备同步
- 分享：复制链接 / Markdown、分享到 X / 微博 / Telegram、邮件、App 深链

### 多视图

- **文章**：三栏（订阅 / 列表 / 正文），浮层阅读面板，长文带目录大纲
- **社交媒体**：Folo 式时间线，单条可展开成完整阅读器
- **通知**：按日期分组的时间轴，展开即完整正文
- **图片**：原比例瀑布流，多图条目叠层 + 张数角标（叠层可在设置里关闭）；灯箱带缩略图画廊与查看原图
- **视频**：网格（2–6 列或自动）与横向列表两种布局，悬停预览；详情页播放器 + 简介，下方是插件化评论；播放中切走会自动升起悬浮小窗续播，小窗可拖动、缩放、轻点回到详情
- **播客**：订阅音频 RSS，应用内播放（进度、倍速、队列、自动续播、单集下载、全局迷你播放条）；详情页可切简介 / 字幕；支持源自带字幕、云端（豆包 / DeepSeek / 硅基流动 / Groq / OpenAI 等预设）或本地语音识别生成字幕、字幕翻译与精翻；播完自动标已读
- **推荐**：混排所有内容类型，按阅读记录（星标、点开、读完、推荐 / 不推荐）生成阅读画像并排序，每条给出推荐理由
- **收藏**：集中同步 B 站、知乎、X 的收藏（登录账号与公开主页、同站点多账号），按内容类型复用各视图
- 每个订阅可指定内容类型；推荐、播客、收藏等视图可在侧栏排序与隐藏

### AI 摘要与翻译（自备 API Key，不配也能用）

- 一句话摘要（是什么 + 重点）显示在列表卡片；没有 AI 模型时用本地规则生成，右键可重写，设置 → AI 可开关
- 摘要可选「只用免费（免费翻译 + 本地规则）」或「只用本地规则」，翻译可选「只用免费翻译通道」；免费通道不可用时不会回退到付费模型
- 4 条内置免费翻译通道（Google / 有道 / 微软 / B 站），可拖动排序轮换
- 支持 OpenAI、Anthropic 及兼容接口，可拉取模型列表并测试连通；推荐画像与阅读判定可分别选模型
- TypeSafe 质量打分：0–100 质量分，并判定内容分类、疑似推广、疑似标题党；可对订阅开启「入库自动质量打分」，设置页有打分明细
- 阅读画像与阅读判定：写下想看 / 不想看什么，入库后自动判定，供自动化「意图」条件使用
- 朗读：浏览器自带朗读或云端 TTS（OpenAI Realtime API），段落高亮、可调倍速

### 自动化规则

- 条件：标题 / 正文 / 作者 / 链接 / 发布时间 / 订阅名称 / 订阅地址 / 内容类型 / 文件夹 / 有缩略图 / 已读 / 星标，加上 AI 相关性、质量分、分类、疑似推广、疑似标题党、意图
- 动作：静音 / 已读 / 星标三态（可改回）、只保留匹配、折叠、自动翻译、自动摘要、Webhook，以及插件提供的动作（如 Bark 推送）
- 支持用自然语言描述需求，自动生成规则；可预览命中（含真实 AI 判定）、作用于历史条目、撤销影响、查看命中记录
- 静音与折叠的条目会显示命中的规则名；折叠条目在列表底部点「查看折叠」回看

### 插件系统

- 官方插件仓库：<https://github.com/kue02/krss-plugins>；「设置 → 插件 → 发现」直接读它的 `registry.json`，一键安装 / 更新
- 插件包（bundle）：官方 `starter`「开箱即用」（评论 + RSSHub + GitHub 头像）与 `yyds`「YYDS！必装」（再加纸感屏幕）把常用插件组合一次装好；社区作者可用 GitHub topic `krss-plugin` 发布独立插件仓
- 插件能力：菜单 / 工具栏 / 独立视图、评论区数据、原文抽取与渲染、同步源（`sync.source`）、后台任务与生命周期钩子、AI Provider、处理流水线、自动化动作、整页显示效果层
- 启用前逐项展示并授权权限；声明替换宿主核心能力（如公众号正文抽取、原文渲染）时给出冲突提示；索引与安装包带 Ed25519 签名 + sha256 校验
- 停用插件保留设置与数据；同步源托管订阅在停用后转为只读，重新启用即恢复；可把托管订阅一键转为本地 RSS
- 官方插件一览：Bark 推送、RSSHub 适配、B 站评论、YouTube 评论、知乎评论、GitHub 头像、微信公众号正文、Miniflux 适配、DeepL 翻译、Google Reader API、Fever API 适配、只读分享链接、纸感屏幕、Cloudflare 隧道、Tailscale、VS Code 主题商店

### 站点凭证库

- 「设置 → 凭证库」统一保存同一站点的多组 Cookie / API Key / token 等字段，支持多账号、默认账号、掩码查看、替换与清除
- 收藏来源、评论与其它插件、播放器共用同一份凭证；插件内嵌登录验证在弹窗内完成同源代理与验证码，完成后自动续扫
- B 站 / 知乎扫码登录由对应评论插件提供，插件不可用时自动回退到 Cookie 粘贴

### R18 保护

- 订阅可标记「R18 内容」；全局「R18 保护」开关在「设置 → 通用」，默认开启
- 开启后，文章 / 通知 / 社交 / 搜索等列表里的 R18 条目整卡模糊，点进详情才清晰；视频与图片视图同样整卡模糊或不加载悬停预览；列表不显示任何 R18 文字标识
- 滚动划过不会把 R18 条目误标已读，只有点进去才标记

### 集成

- 内置 MCP 服务器（streamable-http，`/mcp`，长期 token）：Claude 等外部 AI 客户端可直接读取条目；打开写工具开关后还能加订阅、刷新、全部标已读、摘要 / 翻译条目、查看与创建规则
- 可把外部 MCP 服务器作为订阅源接入
- RSSHub：填地址 + Access Key，装「RSSHub 适配」插件后自动改写订阅地址
- 域名级代理规则 + 智能代理：直连失败自动走代理并按域名记住结论；订阅 / 文件夹可单独覆盖
- 只读分享链接（插件）：把当前视图、文件夹、智能文件夹或多订阅组合生成匿名只读网页、JSON 与 Atom 链接
- Miniflux 适配（插件）：与 Miniflux 2.3 双向同步订阅、文件夹、条目与已读 / 星标；在 Krss 里改订阅会先写回 Miniflux

### 版本更新

- 稳定版 / 开发版双通道：在「设置 → 关于与数据」切换，稳定版跟正式 Release，开发版跟 `main` 最新构建
- Docker 部署支持容器内自更新：点「立即更新」自动下载、校验 sha256、备份数据库、切换版本并重启；新版本起不来时由容器引导器自动回滚并恢复数据库备份
- 支持用代理下载与「取消下载」；静态更新源可用 `KRSS_UPDATE_FEED_URL` 指到自建镜像，避开 GitHub API 匿名限流
- Watchtower / `docker compose pull` 换镜像仍兼容：没用过软件内更新时始终以镜像内置版本为准

### 界面与体验

- 5 套主题（3 套浅色、2 套深色）并支持跟随系统；主题色、圆角 0–24px、列表密度、正文字体 / 字号 / 行高可调
- 正文外观按角色精调（标题、正文、引用、代码、表格、图片、链接等），也能在正文里就地编辑；可上传自己的正文字体（放 `data/fonts` 或在外观里拖入）
- 从 VS Code 主题商店导入配色：由「VS Code 主题商店」插件提供，入口在设置 → 外观；「纸感屏幕」插件可给整页加灰度、纸纹、染色与压暗
- 键盘快捷键：`j` `k` 上下条、`m` 已读 / 未读、`s` 星标、`v` 原文、`r` 刷新、`f` 搜索、`?` 帮助（以「设置 → 快捷键」中的完整列表为准）
- PWA，可安装到桌面与移动设备；移动端悬浮胶囊底栏、滑动切篇、下拉刷新进度条、长按操作、正文目录
- 全部设置服务端持久化，换设备登录依然一致
- 界面语言：简体中文 / English

## 快速开始

### Docker Compose（推荐）

```bash
curl -O https://raw.githubusercontent.com/kue02/Krss/main/docker-compose.yml
docker compose up -d
```

或手动创建 `docker-compose.yml`：

```yaml
services:
  krss:
    image: ghcr.io/kue02/krss:latest
    container_name: krss
    ports:
      - "8090:8090"
    volumes:
      - ./data:/app/data
    environment:
      - KRSS_LOG_LEVEL=info
    restart: always
```

访问 `http://localhost:8090`，首次打开会引导创建账号；数据持久化在 `./data` 目录。

### Docker Run

```bash
docker run -d \
  --name krss \
  --restart unless-stopped \
  -p 8090:8090 \
  -v ./data:/app/data \
  ghcr.io/kue02/krss:latest
```

> 需要「应用内更新」时请保留 `--restart unless-stopped`（compose 的 `restart: always` 同理）：更新后进程会退出，由重启策略拉起新版本。

### 本地开发

前置依赖：Go 1.25+、[Bun](https://bun.sh/)

后端：

```bash
cd backend
go mod download
KRSS_ADDR=:8090 go run ./cmd/server   # http://localhost:8090，数据落在 ./data
```

前端：

```bash
cd frontend
bun install
bun run dev                            # http://localhost:5173，默认代理到 :8090
```

后端不在默认端口时用 `KRSS_DEV_BACKEND` 指定：

```bash
KRSS_DEV_BACKEND=http://localhost:8090 bun run dev
```

### 测试与质量门

```bash
# 后端
cd backend
make test                  # go test ./... -race
make lint                  # golangci-lint run

# 前端
cd frontend
bun run test               # vitest run
bunx tsc -b                # 类型检查
bun run build              # 产物输出到 dist/
```

## 配置

除下列环境变量外，绝大部分选项都可以在应用内的「设置」中调整并服务端持久化。

| 变量                  | 默认值           | 说明                                              |
| --------------------- | ---------------- | ------------------------------------------------- |
| `KRSS_ADDR`           | `:8090`          | 监听地址                                          |
| `KRSS_DATA_DIR`       | `./data`         | 数据目录（容器内为 `/app/data`）                  |
| `KRSS_DB_PATH`        | `data/krss.db`   | SQLite 数据库文件路径                             |
| `KRSS_STATIC_DIR`     | 自动探测         | 前端静态文件目录（`frontend/dist`）               |
| `KRSS_LOG_LEVEL`      | `info`           | 日志级别：`debug` / `info` / `warn` / `error`     |
| `KRSS_MEDIA_CACHE_MB` | `512`            | 代理媒体缓存上限（MB），缓存在数据目录下          |
| `KRSS_CORS_ORIGINS`   | 见下             | 追加允许的跨域来源，逗号分隔                      |
| `KRSS_SWAGGER`        | `false`          | 设为 `true` 开启 `/swagger/index.html`            |
| `KRSS_ENABLE_PPROF`   | `false`          | 开启 pprof 性能分析                               |
| `KRSS_PPROF_ADDR`     | `127.0.0.1:6060` | pprof 监听地址（开启后生效）                      |
| `KRSS_UPDATE_MODE`    | 空（容器内 `managed`） | 设为 `managed` 才启用容器内自更新；容器 entrypoint 会自动设置，本地运行保持空即禁用 |
| `KRSS_UPDATE_BASE_URL`| 空               | 静态更新源根地址（`{base}/{channel}/manifest.json` 与同目录资产，仅 http/https）；空则走 GitHub Releases / `develop` prerelease |
| `KRSS_UPDATE_FEED_URL`| 空               | 静态更新 feed 根地址（可含 `{channel}` 占位符；空则按仓库派生 jsDelivr / raw.githubusercontent.com 候选）；仅 `KRSS_UPDATE_BASE_URL` 为空时生效 |

`KRSS_CORS_ORIGINS` 会在内置的默认来源（桌面 / 移动客户端的 `mygo://localhost`、`https://mygo.localhost`、`null`）之外追加来源，方便换域名时无需改代码。

## 数据与备份

- 所有数据（SQLite 数据库、缓存、日志、站点凭证、插件数据）都在数据目录（默认 `./data`，容器内 `/app/data`），备份该目录即可完整迁移。
- 升级：`docker compose pull && docker compose up -d`。升级后服务启动时可能自动回填订阅图标等缓存，属正常现象。
- 在「设置 → 关于与数据」切换稳定 / 开发通道并在应用内更新时：更新前会用 `VACUUM INTO` 把数据库备份到 `data/backups/`（保留最近 3 份），旧版本目录保留在 `data/versions/`（当前版本 + 最近 2 个）；新版本启动失败时容器引导器会自动回滚到旧版本并恢复这份备份（会丢弃失败版本启动前那一小段写入）。
- 只要点过一次「立即更新」，数据目录就会出现 `.selfmanaged` 标记，之后运行版本以 `data/versions/` 与 `data/current` 为准，换镜像不会覆盖软件内安装的版本。想改回跟随镜像：停容器 → 删除 `data/.selfmanaged` → 启动（建议先备份 `data/`；需镜像种子的数据库结构版本不低于当前库，否则会被 schema 守卫拒绝）。
- 版本说明见 [docs/releases/](docs/releases/)，完整变更记录见 [CHANGELOG.md](CHANGELOG.md)。
- 自己写插件：从 [docs/plugins/](docs/plugins/) 开始（清单、Go API、外部进程协议、沙箱 bridge）；官方插件源码在 [kue02/krss-plugins](https://github.com/kue02/krss-plugins)，插件 SDK 在 [sdk/](sdk/)。

## 目录结构

```
backend/            Go 后端：API、SQLite、抓取与解析、规则引擎、插件宿主、MCP
frontend/           React + Vite 前端
sdk/                插件 SDK（Go）
docker/             Dockerfile 与 entrypoint
docs/plugins/       插件开发文档（清单、Go API、外部进程协议、沙箱 bridge）
app/                iOS 壳（MyGo）源码
.github/workflows/  CI：后端测试、前端测试、镜像构建、发布
docker-compose.yml  一键部署
```

## 致谢

- 本项目基于 [Gist](https://github.com/9bingyin/Gist) 改造
- 界面与交互参照 [Nextflux](https://github.com/electh/nextflux) 与 [Folo](https://github.com/RSSNext/Folo)

## 许可证

[GPL-2.0](./LICENSE)
