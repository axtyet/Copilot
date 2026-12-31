# plugin.json —— 外部插件清单

每个外部插件是一个目录，目录名必须等于 `id`，目录里必须有 `plugin.json`。宿主**只信这份磁盘清单**来定身份、启动方式和界面声明，不信插件进程自报的 `/meta`（`/meta` 只用来核对协议版本和它实现了哪些扩展点）。

```json
{
  "id": "my-plugin",
  "name": "我的插件",
  "version": "0.0.1",
  "sdkVersion": "0.1.7",
  "minHostVersion": "1.4.9",
  "transport": "http",
  "entrypoint": "./my-plugin",
  "autostart": false,
  "capabilities": ["decorator", "ui"],
  "permissions": ["entries:read", "data", "ui:custom"],
  "dependencies": [{ "id": "krss.core", "minVersion": "1.0.0" }],
  "replaces": ["core.readability"],
  "network": { "proxy": "inherit" },
  "publicRoutes": [{ "prefix": "/share" }],
  "apiRoutes": [{ "prefix": "/reader" }],
  "contributions": [],
  "views": []
}
```

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `id` | 是 | 全局唯一，规则/设置/数据都用它。只允许 `[A-Za-z0-9][A-Za-z0-9._-]*`，不能包含 `.removed-`。必须与目录名一致。 |
| `name` | 是 | 设置页显示名。 |
| `description` | 否 | 插件市场条目与插件卡片上的一行简介。 |
| `version` | 是 | 插件版本，建议语义化版本。 |
| `icon` | 否 | 插件图标，两种来源二选一：包内相对路径文件（如 `"icon.svg"`），或外部 `https://` 网址（详见下文 [icon](#icon)）。未声明 / 来源非法时前端统一显示默认图标。 |
| `sdkVersion` | 否 | 插件构建所用 SDK 的语义版本（如 `0.1.7`）。宿主在安装/更新时校验内嵌 SDK 是否兼容；缺省 = 声明该字段之前的旧插件，按现状放行。规则见下文 [兼容声明](#兼容声明)。 |
| `minHostVersion` | 否 | 插件要求的最低宿主应用版本（如 `1.4.9`）。宿主版本低于它时安装/更新被拒绝并提示升级宿主；缺省 = 不限制。 |
| `transport` | 否 | 空值按 `http` 处理；外部插件固定 `http`。 |
| `entrypoint` | 是 | 可执行文件相对路径（相对插件目录），必须是存在的普通文件。 |
| `autostart` | 否 | 仅作为首次登记时的默认启用建议；当前安全策略下**所有新发现外部插件一律先停用**，需要在界面手动打开。 |
| `badges` | 否 | 订阅图标角标声明 `[{"id","label","description","icon?","lifecycle?"}]`：`label`（≤64）与 `description`（≤280）必填；`lifecycle` 取 `persistent`（默认）或 `oneshot`；动态文案与「有没有新变化」由 `FeedBadgeProvider` 按订阅返回（见 [protocol.md](protocol.md) 的 `/feed-badges`）。 |
| `capabilities` | 否 | 能力标签，供展示/排障用。宿主不读它——`feed-icon` / `readability` / `original-site` 这几类 RPC 发不发，由插件进程 `/meta` 自报的 `capabilities` 决定（见 [protocol.md](protocol.md)）。 |
| `permissions` | 否 | 向宿主申请的数据能力，见下表。 |
| `dependencies` | 否 | 插件依赖的其他插件：`[{"id":"core","minVersion":"1.2.0","optional":false}]`。必选依赖必须已安装、已启用、版本 ≥ `minVersion` 才能启用本插件；被其他已启用插件必选依赖时禁止停用/卸载（409）。`minVersion` 必须为空或严格 SemVer；不能依赖自己或重复。见下文 [dependencies](#dependencies)。 |
| `replaces` | 否 | 声明本插件要接管（替换）的宿主核心设施，见下文 [replaces](#replaces)。 |
| `network` | 否 | 出网策略，见下文 [network](#network)。缺省等价于 `{"proxy":"inherit"}`。 |
| `publicRoutes` | 否 | 匿名公开只读路由前缀列表 `[{"prefix":"/share"}]`，见下文 [publicRoutes](#publicroutes)。声明后仍需用户授予 `public:http` 才对外生效；宿主在 JWT 与静态兜底之前按最长前缀转发 GET/HEAD。 |
| `apiRoutes` | 否 | 需鉴权的对外 API 路由前缀列表 `[{"prefix":"/reader"}]`，见下文 [apiRoutes](#apiroutes)。声明后仍需用户授予 `api:http` 才对外生效；宿主转发读写请求，鉴权与业务限流由插件自行处理。 |
| `credentialSites` | 否 | 显式指定本插件的凭证站点 key 列表（如 `["cloudflare.com"]`）。声明后**只使用这里列出的站点**，不再从 `network.hosts` 自动推导——适合真实出网域名多于用户凭证站点的插件（如 Cloudflare Tunnel 访问 `cloudflare.com`/`trycloudflare.com`/`argotunnel.com`，但共享凭证只属于 `cloudflare.com`）。未声明时才自动推导，详见下文 [站点凭证与 credentialSites](#credentials)。 |
| `credentialSiteFrom` | 否 | 自托管插件填写站点地址的设置字段 key（如 Miniflux 的 `"serverUrl"`、RSSHub 的 `"base_url"`、Bark 的 `"url"`）。宿主从该字段的用户输入 URL 推导站点键 `主机[:非默认端口]`（如 `reader.example.org`、`127.0.0.1:8080`），保留子域名与端口以区分不同实例；设置尚未落盘时回退读取该字段在 schema 中的 `default`。仅在未显式声明 `credentialSites`、且 `network.hosts` 无法推导固定站点（如 `*`）时使用。 |
| `contributions` | 否 | 界面贡献声明，见 [ui.md](ui.md)。其中 `feed.edit` 仅接受富面板（`page`，需要 `ui:custom`），宿主在 `host:init` 里附带当前订阅身份 `feed: {id, title?, url?, type?}`；非 `page` 的 `feed.edit` 贡献会被丢弃并留 warn。 |
| `views` | 否 | 视图声明，见 [ui.md](ui.md)。 |
| `sync` | 否 | 同步源通用订阅能力声明（写操作、额外字段、文件夹约束、新增订阅路由），见下文 [sync](#sync)。 |
| `settings` | 否 | 设置 schema（`settings.schema`，契约 v2 §3.2）。有它时设置页走通用表单渲染；缺省退回 `sections`。 |
| `sections` | 否 | 旧版设置段 `SettingsSection[]`（`settings` 缺省时使用）。 |
| `areas` | 否 | 统一形状的界面贡献（按宿主定义的 area 声明，宿主原生渲染），见 [通用化-契约-v2.md](通用化-契约-v2.md) 与 [ui.md](ui.md)。 |
| `events` | 否 | 订阅的宿主事件名列表，见下文 [events](#events)。 |
| `i18n` | 否 | 插件自带多语言字典 `{ "zh": {"key": "文案"}, "en": {...} }`；贡献里用 `{"$t":"key"}` 引用，中英键集合须一致。 |
| `title` | 否 | 插件卡片标题的文本引用（`{"$t":"key"}` 或普通字符串），缺省回落 `name`。 |

## icon

`icon` 是插件图标，作者可以把图标打包进插件目录，也可以挂一个外部 `https://` 网址：

- **包内相对路径**：如 `"icon.svg"` / `"assets/logo.png"`。只接受插件目录内的相对路径；越界（`..`）、绝对路径、符号链接、非图片扩展名、文件不存在或超过 2MB 都按没提供图标处理。允许的扩展名：`.svg` `.png` `.jpg` `.jpeg` `.webp` `.gif` `.ico` `.avif`。
- **外部 https 网址**：如 `"https://example.com/icons/logo.svg"`。仅接受 `https://`；拒绝 `http` / `data` / `file` / `javascript` 等 scheme、含 userinfo（`user:pass@`）、空白或非法 host 的地址。图标由宿主代理拉取并按 URL 内存缓存，不 302 把用户 IP 暴露给第三方；拉取时会做 SSRF 防护（拒绝私网 / 回环 / 链路本地地址与非 https 重定向），超时 10 秒、上限 2MB、仅接受图片内容。

两种来源对外都解析成宿主公开地址 `/api/plugin-icons/<id>`；拉取失败 / 未声明时前端回落统一默认 Puzzle 图标。

## permissions

词表唯一出处是 SDK `sdk/plugin/permissions.go`（`PermissionWords()`），插件级 `permissions` 只能从下表取值：

| 值 | 含义 |
| --- | --- |
| `data` | 读写插件自己的数据（bridge `data.*` 与插件专属 KV 存储 `plugin_data`）。 |
| `credentials` | 使用宿主站点凭证库：插件凭证接口（`credentialSites`）与 bridge `credentials.get/set`、`loginVerify.createSession/resume`（内嵌登录安全验证）的能力门；跨插件共享按站点一对多的账号。 |
| `entries:read` | 读取条目（标题与摘要）；界面直调可拿到标题、链接、摘要，不含正文。 |
| `entries:full` | 读取条目全文；在 `entries:read` 基础上包含正文，蕴含 `entries:read`。 |
| `entries:write` | 写入条目状态：标记已读 / 未读 / 星标。 |
| `feeds:read` | 读取订阅列表。 |
| `feeds:write` | 写入订阅：新建 / 修改（标题、地址、文件夹）/ 移动文件夹 / 删除；不隐含 `feeds:read`，读也要显式声明。 |
| `folders:write` | 写入文件夹：新建 / 重命名 / 移动 / 删除。 |
| `filters:read` | 读取过滤规则信息。 |
| `filters:write` | 写入过滤规则：新建 / 修改 / 删除 / 启停。 |
| `export` | 可通过 `InvokeResult.Files` 产出导出文件。 |
| `network` | 访问网络（由宿主代抓，只限 `network.hosts` 声明的域名）；bridge `net.get` 与后端 `/api/plugins/:id/net` 都以此为门。 |
| `sync.source` | 充当同步源（如自托管 Miniflux）：注册并处理 `sync.source` 能力，供宿主拉取（`op=pull`）与回写（`op=push`）订阅和条目状态；用户需在授权面板显式授权后宿主才会调用，详见 [sync-source.md](sync-source.md)。 |
| `public:http` | 提供匿名公开只读路由：允许宿主把 `publicRoutes` 匹配的匿名请求（仅 GET/HEAD）转给插件 `PublicHTTPProvider`（协议 `POST /public`）。宿主统一做限流、安全头、超时与响应体上限；未授权 / 停用插件时公开路由返回 403 / 404，不落进 SPA。 |
| `api:http` | 提供需鉴权的对外 API 路由：允许宿主把 `apiRoutes` 匹配的读写请求转给插件 `APIHTTPProvider`（协议 `POST /api`）。鉴权（Basic / Bearer / Cookie / 登录接口等）与业务限流由插件负责；宿主统一做来源限流、安全头、超时、请求/响应体上限与响应头白名单；未授权 403、停用 404。 |
| `translate.text` | 充当翻译通道：接收待翻译文本并返回译文（`translate` Provider 类别，按能力 key 派发）。 |
| `remote.access` | 提供远程访问（把 Krss 通过隧道 / 组网开放到外网或 Tailnet；按能力 key 派发 `/remote-access`，见 [protocol.md](protocol.md)）。 |
| `theme.write` | 写入主题（应用 VS Code 配色，按能力 key 派发）；删除主题库条目也以此为门。 |
| `summary.generate` | 充当摘要生成通道：宿主把标题 / 正文交给插件取回一段摘要（`summary` Provider 类别）。 |
| `quality.judge` | 充当质量打分通道：宿主把标题 / 正文交给插件取回分值判定（`quality` Provider 类别）。 |
| `classify.tag` | 充当条目分类通道：宿主把条目交给插件取回标签 / 分类（`classify` Provider 类别）。 |
| `asr.transcribe` | 充当音频转写通道：宿主把音频地址交给插件取回转写文本（`asr` Provider 类别）。 |
| `notify.send` | 充当通知推送通道：宿主把通知内容交给插件发出（`notify` Provider 类别）。 |
| `theme:read` | 读取宿主主题库（列出 / 读取导入主题）。 |
| `screen.write` | 设置整页显示效果（染色 / 纸纹 / 压暗 / 灰度）；经宿主效果 `screen.write` 通道下发中性参数，宿主不认识具体色调 / 面板语义。 |
| `favorites.sync` | 提供收藏来源并分页拉取收藏（只读）；按 `favorites.sync` 能力派发。 |
| `favorites.write` | 取消其收藏来源下的收藏；按 `favorites.write` 能力派发。 |
| `mcp.tool` | 提供 MCP 出站工具：声明工具并响应 `call`；按 `mcp.tool` 能力派发。 |
| `search.provider` | 提供条目搜索之外的补充结果 / 建议；按 `search.provider` 能力派发。 |
| `comments.provider` | 提供评论数据（声明评论来源并响应顶层评论 / 楼中楼回复拉取）；按 `comments.provider` 能力派发，契约见 [go-api.md](go-api.md)「评论区来源」。 |
| `ui:custom` | 自绘界面面板：允许注册 `kind: "custom"` 视图、声明 `feed.edit` 等 `page` 富面板并访问 `/api/plugins/<id>/ui/*` 沙箱资源（`host:init` 会携带当前 `entry` / `feed` 上下文）。 |
| `settings` | **宿主内部词**，不是可向用户授予的能力：不出现在授权面板 / 安装确认清单里。它是 bridge `settings.get/set` 的读写门（凭证读写改由 `credentials` 门禁）；写进 manifest 时上传校验与契约自检都放行。 |

两级权限的区别：

- **插件级 `permissions`**：manifest 顶层声明，用户在授权面板显式同意后才生效；bridge 各消息按这套词放行（矩阵见 [ui.md](ui.md) 的「权限矩阵」）。
- **动作级 `permissions`**：`settings.schema.groups[].actions[].permissions`（归一为贡献的 `requirePermissions`）。它声明「这个动作执行需要哪些插件级权限」，必须逐条是上表内的合法词，且 ⊆ 插件级 `permissions`；未满足的贡献不渲染，Invoke 时也被动作级门拒绝。动作级门只在直调该动作时施加，不放大插件整体能力。

`permissions` 不是沙箱：外部插件终究是本机进程。它只决定宿主在直调、bridge 和视图资源上**给不给数据/入口**。

## events

`events` 声明插件订阅的宿主事件名（缺省 = 不订阅，向后兼容）。宿主只向已启用且在本清单声明了对应事件的插件异步投递；事件名非法时忽略。

| 值 | 触发点 |
| --- | --- |
| `entry.created` | 新条目入库后（RSS 刷新与新建订阅两条路径）。 |
| `entry.updated` | 已有条目刷新后标题 / 链接 / 正文 / 缩略图 / 作者内容发生变化。 |
| `entry.read` / `entry.unread` | 条目被标为已读 / 未读（单条 `MarkAsRead`、批量 `MarkManyAsRead`）。 |
| `entry.starred` / `entry.unstarred` | 条目被星标 / 取消星标。 |
| `feed.created` / `feed.updated` / `feed.deleted` | 订阅新增 / 修改（改名、移动文件夹、代理、MCP 配置、AI 覆盖、URL、类型、合并补分类）/ 删除（含文件夹级联与合并删除）。 |
| `folder.created` / `folder.updated` / `folder.deleted` | 文件夹新增 / 修改（改名、移动、类型、代理覆盖）/ 删除。 |
| `filter.created` / `filter.updated` / `filter.deleted` | 过滤规则新增 / 修改 / 删除。 |
| `refresh.done` | 一轮刷新结束（携带新 / 更新 / 失败摘要）。 |
| `filter.matched` | 过滤规则命中一条条目并记账后。 |

「全部已读」这类按范围操作会发 `entry.read`，载荷 `all=true` 且 `entryIds` 为空，范围由 `feedId` / `folderId` 表示（0 = 不限定）；`entryIds` 自动去重。单条星标事件若未查订阅则 `feedId` 可能为 0。宿主不提供单条 `entry.deleted` 事件（没有单条删除入口，删除订阅/文件夹带来的级联删除见 `feed.deleted` / `folder.deleted`）。

**覆盖边界**：事件覆盖用户/服务层 API 触发的变更（含新建订阅首抓失败分支，且 `feed.created` 先于首批 `entry.created`）；OPML 导入、备份恢复、规则引擎派生动作、MCP/同步源拉取回写等批量/派生路径不逐条发事件；文件夹批量改类型只发 `folder.updated`，不逐个子订阅发 `feed.updated`。事件载荷统一脱敏：不含代理用户名/密码、MCP 配置、同步字段、抓取错误详情、webhook 地址、插件动作私有配置与规则 lastError。

事件载荷结构与 `EventHandler` 接口见 [go-api.md](go-api.md) 的「宿主事件订阅」。

## dependencies

```json
"dependencies": [
  { "id": "krss.core", "minVersion": "1.2.0" },
  { "id": "optional-helper", "optional": true }
]
```

- 依赖只来自磁盘 manifest（宿主信任边界），在安装包校验与读取清单时校验并归一化：`id` 必须匹配插件 id 字符集、不能指向自己、不能重复；`minVersion` 为空或严格 SemVer（`1.2.0`，不带 `v`）。
- 状态解析（`GET /api/plugins` 每项的 `dependencies[]`）：`code` 为 `ok` / `missing`（未安装）/ `disabled`（已安装未启用）/ `version`（版本低于 `minVersion`）；`name` / `version` 来自已安装目标。
- 启用门禁：必选依赖必须全部 `ok`，且必选依赖链不能成环（409 `ErrPluginDependencyUnsatisfied` / `ErrPluginDependencyCycle`）。可选依赖不会阻塞启用（`satisfied=true` 但 `code` 保留真实原因）。
- 停用 / 卸载门禁：仍被其他已启用插件必选依赖时返回 409 `ErrPluginRequiredByDependents`；可选依赖不阻塞。
- 宿主启动（`syncLocked`）按必选依赖拓扑序拉起启用插件；依赖未启用 / 成环时按 id 兜底启动，不阻断其他插件。
- 生命周期钩子（`plugin.LifecycleHandler`）与依赖共同构成插件的安装 / 升级 / 停用通知：见 [go-api.md](go-api.md#生命周期钩子-lifecyclehandler)。

## replaces

`replaces` 声明本插件要接管（替换）的宿主核心设施。取值：

| 值 | 含义 |
| --- | --- |
| `core.readability` | 接管阅读链路：正文抽取（`ReadabilityExtractor`：`MatchReadability` / `ExtractReadable`）与查看原文站点接管（`OriginalSiteRenderer`：`MatchOriginalSite` / `RenderOriginalSite`）。两条链路共用这一条替换声明，宿主按注册表顺序询问。 |

规则：

- **磁盘 manifest 是信任边界**：`replaces` 只以这份清单为准，不信插件进程 `/meta` 自报。
- **声明 ≠ 授权**：写进 `replaces` 只是申请；必须用户在授权面板显式同意（后端 grant kind=`replace`）后才生效。未授权的声明不会接管任何设施；授权清单里出现未知词 / 未声明词会被后端 400 拒绝。
- **未声明 `replaces` 的既有插件沿用旧行为**：不做该声明的插件不经过替换门禁，行为与之前完全一致。
- **门禁覆盖范围**：`core.readability` 门禁同时接正文抽取链路与「查看原文」（original-site / `OriginalSiteRenderer`）链路：声明了该目标但未获授权的插件在两条链路都不被询问、也不会命中。宿主侧的接管发现已通用化：前端不再按微信域名硬编码，而是经 `GET /api/plugins/original-site?url=` 询问已启用插件的 `MatchOriginalSite`，命中即交该插件同源渲染；第三方插件对任意站点 1:1 走同一入口。
- 未知词（不在上表内）不会被剔除，只在授权面板标为「未知」、开关禁用，不可授权。
- 多个插件声明同一目标时，后端在授权对照里下发冲突列表（`replacesConflicts`），面板标注；当前宿主按注册表顺序询问，命中即交该插件，冲突由用户在授权层取舍。

## publicRoutes

`publicRoutes` 声明插件希望宿主匿名转发的只读路由前缀。宿主**只信磁盘 manifest**（不信 `/meta`），并在安装、扫描与注册时校验：

```json
"permissions": ["data", "entries:full", "public:http"],
"publicRoutes": [{ "prefix": "/share" }]
```

- 每个 `prefix` 必须以 `/` 开头、不能是根 `/`、不能带尾斜杠、不能含 `//`、`.` / `..`、空白或 `?#` 等非法字符；前后空白会裁剪后再校验。
- 保留顶层段禁止用作公开前缀：`api`、`swagger`、`mcp`、`health`、`ws`、`pprof`、`icons`、`fonts`、`static`、`assets`（如 `/api`、`/api/anything` 均拒绝；`/share/api` 合法）。
- 前缀按**路径段边界**匹配：`/share` 匹配 `/share`、`/share/` 与 `/share/t/abc`，不匹配 `/shares`。多个插件前缀相等或互为嵌套时直接拒绝（安装校验 + 注册表校验），错误信息带冲突插件 id。
- 声明 `publicRoutes` 必须同时声明 `public:http` 权限；是否真的对外开放还要看插件**已启用**且用户在授权面板**已授予** `public:http`。插件停用 / 崩溃时宿主仍保留一个壳 manifest 参与前缀匹配，公开路径会返回 404 而不是回落到 SPA 200。
- 插件需实现 SDK 可选接口 `plugin.PublicHTTPProvider`（`ServePublic(ctx, PublicHTTPRequest) (PublicHTTPResponse, error)`），`/meta.capabilities` 会自报 `"public-http"`；宿主先看自报能力再调用。协议细节与宿主限额见 [protocol.md](protocol.md) 的「公开只读路由」与 [security.md](security.md)。

## apiRoutes

`apiRoutes` 声明插件希望宿主转发的需鉴权对外 API 路由前缀（例如 Google Reader API / Fever API 服务端）。宿主**只信磁盘 manifest**（不信 `/meta`），并在安装、扫描与注册时校验：

```json
"permissions": ["entries:read", "api:http"],
"apiRoutes": [
  { "prefix": "/api/greader.php" },
  { "prefix": "/reader" }
]
```

- 每个 `prefix` 必须以 `/` 开头、不能是根 `/`、不能带尾斜杠、不能含 `//`、`.` / `..`、空白或 `?#` 等非法字符。
- 保留顶层段禁止用作 API 前缀：`api`、`swagger`、`mcp`、`health`、`ws`、`pprof`、`icons`、`fonts`、`static`、`assets`；但放行形如 `/api/<单段>` 的两段路径（如 `/api/greader.php`、`/api/fever.php`），其中 `<单段>` 不得命中宿主已有 `/api` 一级命名空间（`ai` / `auth` / `backup` / `entries` / `feeds` / `filters` / `folders` / `plugins` / `settings` / `update` 等）。
- 前缀按**路径段边界**匹配，多个插件 API 前缀之间、API 前缀与公开路由前缀之间相等或互为嵌套时直接拒绝（安装校验 + 注册表校验），错误信息带冲突插件 id。
- 声明 `apiRoutes` 必须同时声明 `api:http` 权限；是否真的对外开放还要看插件**已启用**且用户已授予 `api:http`。停用 / 崩溃时保留壳 manifest 参与前缀匹配，请求返回 404 / 403，不会回落到 SPA 的 200。
- 插件需实现 SDK 可选接口 `plugin.APIHTTPProvider`（`ServeAPI(ctx, APIHTTPRequest) (APIHTTPResponse, error)`），`/meta.capabilities` 会自报 `"api-http"`；宿主先看自报能力再调用。请求 `Path` 已去掉命中的声明前缀（恒以 `/` 开头）。协议细节、限额与错误映射见 [protocol.md](protocol.md) 的「需鉴权的 API 路由」。

## network

`network.proxy` 声明插件通过 `POST /api/plugins/<id>/net` 代抓时的出网方式，优先级高于「域名代理规则」和全局代理设置：

| 值 | 含义 |
| --- | --- |
| `inherit` | 默认。跟随宿主解析：域名规则 → 订阅/文件夹 → 全局（智能档照常先直连、不通常走代理）。 |
| `direct` | 强制直连，忽略域名规则与全局代理。 |
| `proxy` | 强制走代理（用宿主全局代理节点）。 |
| `smart` | 强制智能：先直连，传输层不通再走代理，并按域记忆。 |

未知值按 `inherit` 处理。插件只能声明「怎么走」，**不能指定具体节点**——节点统一由宿主的网络设置管理，避免插件把流量导去未授权的地方。这个声明只影响代抓请求；插件进程自己直接发的网络请求不受宿主控制。

`network.hosts` 声明代抓允许访问的主机后缀（数组，如 `["bilibili.com", "b23.tv"]`）：

- 匹配规则：目标 host 等于后缀，或以 `"." + 后缀` 结尾（`bilibili.com` 覆盖 `api.bilibili.com`）。不接受通配符；`*.bilibili.com`、`.bilibili.com` 会被归一化成 `bilibili.com`。
- **空 / 缺省 = 不允许代抓**：`POST /api/plugins/<id>/net` 直接返回 `plugin_net_hosts_required`。宿主不再按插件 id 内置任何白名单，插件要代抓就必须自己声明。
- 每一次重定向都按同一份 `hosts` 重新校验；跳到未声明的主机一律拒绝。
- 私网 / 回环 / 链路本地 / ULA 地址默认拦截；云元数据地址（`169.254.169.254` / `169.254.170.2` / `fd00:ec2::254`）永远拦截。受控私网目标（自建实例）只能由本机用户在插件页通过 `/api/plugins/:id/net/hosts` 显式新增完整 origin 放行，与 `hosts` 声明是两套允许集；详见 [security.md](security.md) §4 受控私网信任模型。

`network.requestHeaders` 声明代抓请求允许附带的附加请求头名（数组，小写，如 `["x-zse-96"]`）：

- 宿主合并「基础白名单（`referer` / `user-agent` / `content-type` / `accept` / `accept-language` / `origin` / `cookie` / `x-requested-with`）+ 插件声明项」后才透传；未在这里声明的附加头一律丢弃，不再按站点隐式放行（旧版曾内置知乎 `x-zse-93` / `x-zse-96`，已移除）。
- 只接受合法 HTTP token 名；`host`、`cookie`、`authorization`、`proxy-*`、`content-length`、`transfer-encoding`、`connection` 等敏感 / 逐跳头即使声明也会被剔除。重复名去重保序。

```json
{
  "network": {
    "proxy": "inherit",
    "hosts": ["bilibili.com", "b23.tv"],
    "requestHeaders": ["x-zse-96"]
  }
}
```

## 站点凭证与 credentialSites

插件要接入统一站点凭证库，必须在 manifest `permissions` 里声明 `credentials`（外部插件需用户在授权面板同意；未声明或未授权不参与自动入池、反向同步，凭证接口返回 403）。站点身份按以下优先级解析：

1. **显式 `credentialSites`（优先）**：顶层声明 `["站点 key", ...]` 后**只使用这些站点**，完全覆盖下面的自动推导。key 可以规范化为注册域，也可用已知品牌别名（`bilibili.com` → `bilibili`）。`network.hosts` 表达「插件会访问哪些主机」，`credentialSites` 表达「哪些站点拥有可共享的用户凭证」，两者职责分开：多基础设施域名插件（Cloudflare Tunnel、Tailscale 等）应写全 `network.hosts` 并在 `credentialSites` 只保留用户账号所属主站，避免把边缘节点/CDN 当成凭证站点。
2. **`network.hosts` 固定域名（未显式声明时）**：把主机归一为注册域（如 `api-free.deepl.com` / `api.deepl.com` → `deepl.com`），已知品牌别名 `bilibili.com` / `b23.tv` → `bilibili`、`zhihu.com` → `zhihu`、`x.com` / `twitter.com` → `x`。适合单站点固定域名插件（DeepL 等）。
3. **`credentialSiteFrom` 自托管地址字段（未显式声明时）**：`network.hosts` 为 `*` 或需要用户填地址时，从设置字段 URL 推导 `主机[:非默认端口]`，保留完整子域名与端口（`https://reader.example.org` → `reader.example.org`，`http://127.0.0.1:8080` → `127.0.0.1:8080`），不同实例不会合并；设置值未落盘时读取 schema 里该字段的 `default` 兜底。

> 字段上写 `"site"` 时，取值必须命中上面解析出的站点（显式 `credentialSites` 优先）。`network.hosts` 还会用于安装授权展示与代抓白名单，不能为了少推导站点而漏写真实访问的主机；插件仓库提供 `scripts/audit_hosts.py`（静态扫描 + 本地观察代理）维护它，详见插件仓库 README 的「出网域名清单审计」。

```json
{
  "permissions": ["credentials"],
  "network": { "hosts": ["api.deepl.com"] },
  "settings": {
    "schema": {
      "groups": [{ "id": "general", "fields": [{ "key": "api_key", "type": "password", "secret": true }] }]
    }
  }
}
```

- **自动入池 / 反向同步**：`schema` 中 `secret: true` 或 `type: "password"` 的设置字段（非 `type: "credential"`）自动映射到插件解析出的站点。保存非空值即入凭证库账号池（字段名取 schema key），保存空值按当前账号清除对应字段（不会删除凭证库账号）；选择站点默认账号或插件未单独选账号时，凭证库修改会回写该设置字段。多站点插件必须在字段上显式写 `"site": "站点 key"` 绑定，否则该字段不参与自动映射（宿主不猜测归属）。
- **可见性校验**：插件只能读写自己推导/声明过的站点（可传站点键、完整主机或 URL，宿主解析后校验）；未声明站点读取返回空、写入返回 403。
- **字段通用**：凭证按规范键 `site.<site>.credentials` 存成 JSON 字段表 `{field: value}`；字段名不限定 `cookie`，`token` / `apiKey` / `username` 等任意字段都通用存、读回。同站点多字段并存、多账号独立存储；多个插件服务同一站点时共享同一份账号池并各自选择账号。
- **接口**：`GET /api/plugins/<id>/credentials` 返回 `{sites, accounts, selection}`（`sites` 为所选账号覆盖后的字段真值，`accounts` 为该站点凭证库账号列表，`selection` 为该插件已选账号）；`PUT /api/plugins/<id>/credentials` 写字段（新写入非空 cookie 自动入凭证库账号并切换插件选择）；`PUT /api/plugins/<id>/credential-account` 选账号；bridge `credentials.get(site)` / `credentials.set(site, values)`、settings schema `type:"credential"` 字段（`site` + `field`）都按站点 + 字段通用读写。凭证明文不回显在设置输入框。
- **多账号选择**：同一站点在凭证库里有多个账号且该插件还没选过时，bridge `credentials.get` 由宿主弹层让用户选账号并持久化到插件选择（选择由宿主管理，不写插件 settings）；只有一个账号或已选过直接使用该账号。
- **内嵌登录验证**：遇到风控时插件 `login.poll` 可返回 `verify` 描述（`actionId` / `resumeActionId` / `params` / `origin` / `entryPath` / `allowedPathPrefixes` / `successTexts`）；宿主签发 15 分钟一次性会话，用无 `allow-same-origin` 的 sandbox iframe 通过宿主代理加载（不新开标签页），页面出现成功文案后发 `postMessage({type:"krss-login-verified",token})`，宿主调 `resumeActionId` 续扫二维码。
- 旧站点键（`site.<site>.cookie` / `site.<site>.cookies` / legacy 评论插件设置键）仅作升级兼容回退读取，新插件按上面的字段表口径使用即可。

## sync

`sync` 段声明插件作为同步源（`sync.source`）时的通用订阅能力。宿主只按这份声明做路由、渲染与约束，不写死任何具体同步源的字段名或语义。

```json
"sync": {
  "feedOperations": ["create", "update", "delete"],
  "allowNestedFolders": false,
  "feedFields": [
    { "id": "custom_field", "label": "附加字段", "type": "text", "contexts": ["edit", "create"] }
  ],
  "newFeed": { "enabledSettingKey": "sync_enabled" }
}
```

| 字段 | 说明 |
| --- | --- |
| `feedOperations` | 支持的订阅变更操作：`create` / `update` / `delete`；缺省 = 不支持写操作（旧插件只读行为不变）。 |
| `feedFields` | 额外订阅字段声明：宿主在编辑弹层通用渲染，保存时原样回传插件；字段语义、校验、发送给上游全部由插件负责。`type` ∈ `text` / `textarea` / `select` / `password`；`contexts` ∈ `edit` / `create`，缺省 `["edit"]`；`select` 用 `options` 给候选值。 |
| `allowNestedFolders` | 是否允许把托管订阅放进嵌套文件夹；`nil` / `true` = 允许，`false` = 只能放顶层文件夹。 |
| `newFeed` | 新增订阅路由：`enabledSettingKey` 对应插件设置里的开关（switch，值 `"true"`）；开启后宿主把新增订阅先交本插件 `feed.create`。 |

> 只有声明了 `sync.source` 能力并授权的插件，`sync` 段才会被宿主用于订阅写路由；具体 op 载荷与错误码见 [sync-source.md](sync-source.md)。

## 兼容声明

`sdkVersion` / `minHostVersion` 是可选的向后兼容声明；缺省时宿主不据此拦截（声明字段之前的存量旧插件照常安装）。

- `sdkVersion`：插件编译时所用的 SDK 版本。宿主内嵌 SDK 与它不兼容时拒绝安装/更新：major 必须一致；SDK 0.x 阶段 minor 也视为破坏性变更，必须一致；patch 段向前兼容。
- `minHostVersion`：插件要求的最低宿主应用版本。**只有当插件依赖某个宿主专属能力时才需要声明**，填首个包含该能力的开发版号；SDK 能力已经覆盖的功能不要写 `minHostVersion`。宿主版本低于它时拒绝安装/更新，提示升级宿主。
- 校验发生在安装 / 更新时，市场安装与本地上传 zip 两条路径都走；已安装的存量插件不因新增字段被阻断。
- **版本号写法（严格 SemVer 2.0.0）**：`MAJOR.MINOR.PATCH` 三段数字，可附 `-prerelease` 与 `+build` 元数据（如 `1.4.9`、`1.4.9-dev.54`、`1.5.0-alpha.1+build.123`）。禁止 `v` 前缀、四段版本、缺段 / 空段、非数字段与非法字符；形状非法时安装 / 上传会被明确拒绝并报错，不会静默通过或崩溃。比较时按 SemVer 规则：数字段按数值比较（`dev.9` < `dev.10`），稳定版高于同号预发布，构建元数据不参与优先级。

## 上传包限制

「添加插件」只接受 `.zip`：

- 包大小 ≤ 64MB，解压后总量 ≤ 256MB，文件数 ≤ 2000。
- `plugin.json` 可以在 zip 根目录，也可以在唯一的顶层目录内；Finder 压缩产生的 `__MACOSX/`、`.DS_Store`、`._*` 会自动跳过。
- 拒绝绝对路径、`..` 越界路径、符号链接。
- `id` 必须匹配 `^[A-Za-z0-9][A-Za-z0-9._-]*$`；`name`、`version` 不能为空；`transport` 只能省略（默认 `http`）或显式写 `http`。
- `entrypoint` 必须是包内已存在的普通文件；上传时若缺可执行位会自动补上。
- `id` 已存在 → 409，不会覆盖。
- 安装成功后插件目录落在数据目录 `plugins/<id>/`，新装插件默认停用，需在设置页确认声明权限后才启用（仅旧版内置插件升级迁移会自动授权并启用）。
