# plugin.json —— 外部插件清单

每个外部插件是一个目录，目录名必须等于 `id`，目录里必须有 `plugin.json`。宿主**只信这份磁盘清单**来定身份、启动方式和界面声明，不信插件进程自报的 `/meta`（`/meta` 只用来核对协议版本和它实现了哪些扩展点）。

```json
{
  "id": "my-plugin",
  "name": "我的插件",
  "version": "0.0.1",
  "sdkVersion": "0.1.8",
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
| `icon` | 否 | 插件图标，两种来源二选一：包内相对路径文件（如 `"icon.svg"`），或外部 `https://` 网址（详见下文 [icon](#icon)）。未声明 / 来源非法时前端统一显示默认图标。界面贡献上的 `icon`（area 贡献、modal、RowAction、组件树、声明式面板、legacy 贡献、`badges[].icon`）另支持内置 lucide 图标名，规则见 [ui.md](ui.md#图标icon)。 |
| `sdkVersion` | 否 | 插件构建所用 SDK 的语义版本（如 `0.1.8`）。宿主在安装/更新时校验内嵌 SDK 是否兼容；缺省 = 声明该字段之前的旧插件，按现状放行。规则见下文 [兼容声明](#兼容声明)。 |
| `minHostVersion` | 否 | 插件要求的最低宿主应用版本（如 `1.4.9`）。宿主版本低于它时安装/更新被拒绝并提示升级宿主；缺省 = 不限制。 |
| `transport` | 否 | 插件运行时形态：空值按 `http`（常驻 Go 二进制 + Unix socket HTTP 协议）；可选 `cli-json`（声明式包装外部 CLI，不起常驻进程，见下文 [cli-json 运行时](#cli-json-运行时)）。 |
| `entrypoint` | 是 | 可执行文件相对路径（相对插件目录），必须是存在的普通文件。 |
| `autostart` | 否 | 仅作为首次登记时的默认启用建议；当前安全策略下**所有新发现外部插件一律先停用**，需要在界面手动打开。 |
| `badges` | 否 | 订阅图标角标声明 `[{"id","label","description","icon?","lifecycle?"}]`：`label`（≤64）与 `description`（≤280）必填；`lifecycle` 取 `persistent`（默认）或 `oneshot`；动态文案与「有没有新变化」由 `FeedBadgeProvider` 按订阅返回（见 [protocol.md](protocol.md) 的 `/feed-badges`）。 |
| `capabilities` | 否 | **仅是 manifest 声明标签，已废弃、不参与 RPC 能力派发**。`feed-icon` / `readability` / `original-site` 这几类 RPC 发不发，由插件进程 `/meta.capabilities` 自报的能力决定（见 [protocol.md](protocol.md)）。不要按 manifest `capabilities` 以为某项能力已生效。诊断会比对「manifest 声明标签」与运行态自报能力：`missing`=manifest 声明了但进程没自报，`extra`=进程自报了但 manifest 没声明；两侧都空不记；warning 级、`scope=capability`，params 只含能力名。插件未运行 / 适配器不提供自报列表（cli-json 轨）时跳过比对、不造假；比对读的是上一次注册保留的 meta，不是实时探针。不一致列一条 `capability.mismatch` issue（仅提示，不构成 conformance 硬失败，旧插件标签与 `/meta` 允许不同）。 |
| `provides` | 否 | 本插件对外派发的能力 key 声明（见下文 [provides 与自定义能力 key](#provides-与自定义能力-key)）。内置词直接放行；自定义 key 形如 `<pluginId>.<localName>`，加载期校验必须归属本插件命名空间。 |
| `cli` | 条件 | 仅 `transport: "cli-json"` 使用：声明包装的外部命令、参数占位符与限额（见下文 [cli-json 运行时](#cli-json-运行时)）；其它传输形态不读此字段。 |
| `permissions` | 否 | 向宿主申请的数据能力，见下表。 |
| `dependencies` | 否 | 插件依赖的其他插件：`[{"id":"core","minVersion":"1.2.0","optional":false}]`。必选依赖必须已安装、已启用、版本 ≥ `minVersion` 才能启用本插件；被其他已启用插件必选依赖时禁止停用/卸载（409）。`minVersion` 必须为空或严格 SemVer；不能依赖自己或重复。见下文 [dependencies](#dependencies)。 |
| `replaces` | 否 | 声明本插件要接管（替换）的宿主核心设施，见下文 [replaces](#replaces)。 |
| `network` | 否 | 出网策略，见下文 [network](#network)。缺省等价于 `{"proxy":"inherit"}`。 |
| `publicRoutes` | 否 | 匿名公开只读路由前缀列表 `[{"prefix":"/share"}]`，见下文 [publicRoutes](#publicroutes)。声明后仍需用户授予 `public:http` 才对外生效；宿主在 JWT 与静态兜底之前按最长前缀转发 GET/HEAD。 |
| `apiRoutes` | 否 | 需鉴权的对外 API 路由前缀列表 `[{"prefix":"/reader"}]`，见下文 [apiRoutes](#apiroutes)。声明后仍需用户授予 `api:http` 才对外生效；宿主转发读写请求，鉴权与业务限流由插件自行处理。 |
| `credentialSites` | 否 | 显式指定本插件的凭证站点 key 列表（如 `["cloudflare.com"]`）。声明后**只使用这里列出的站点**，不再从 `network.hosts` 自动推导——适合真实出网域名多于用户凭证站点的插件（如 Cloudflare Tunnel 访问 `cloudflare.com`/`trycloudflare.com`/`argotunnel.com`，但共享凭证只属于 `cloudflare.com`）。未声明时才自动推导，详见下文 [站点凭证与 credentialSites](#credentials)。 |
| `credentialSiteFrom` | 否 | 自托管插件填写站点地址的设置字段 key（如 Miniflux 的 `"serverUrl"`、RSSHub 的 `"base_url"`、Bark 的 `"url"`）。宿主从该字段的用户输入 URL 推导站点键 `主机[:非默认端口]`（如 `reader.example.org`、`127.0.0.1:8080`），保留子域名与端口以区分不同实例；设置尚未落盘时回退读取该字段在 schema 中的 `default`。仅在未显式声明 `credentialSites`、且 `network.hosts` 无法推导固定站点（如 `*`）时使用。 |
| `contributions` | 否 | 界面贡献声明，见 [ui.md](ui.md)。其中 `refresh` 取值仅限 `entries` / `feeds` / `filters` / `views` / `decorations` 五个语义名，conformance 对未知 refresh 值报错（见 [ui.md](ui.md#refresh-名单)）。`feed.edit` 接受富面板（`page`，需要 `ui:custom`，宿主在 `host:init` 里附带当前订阅身份 `feed: {id, title?, url?, type?}`）或宿主声明式面板（`panel: true` + `action`），不带 page/panel 的动作贡献会被丢弃并留 warn；`folder.edit` 仅接受宿主声明式面板（`panel: true` + `action`）。 |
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

- **包内相对路径**：如 `"icon.svg"` / `"assets/logo.png"`。只接受插件目录内的相对路径；越界（`..`）、绝对路径、符号链接、非图片扩展名、文件不存在或超过 2MB 都按没提供图标处理。允许的扩展名：`.svg` `.png` `.jpg` `.jpeg` `.webp` `.gif` `.ico` `.avif`。包内资产经宿主公开只读路由 `GET /api/plugin-icons/:id/assets/*path` 提供；conformance 用 SDK `plugin.IsIconAssetPath` / `plugin.IsBuiltinIconNameSyntax` 判定写法，可选传 `PluginDir` 时校验文件存在。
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
| `local.network` | 访问本机回环服务（`127.0.0.1` / `localhost`）：仅放行回环出站，用于接入本机运行的桥接服务或本地模型（如 Nowledge Mem）；不放开入站 / 绑定 / 子进程派生。 |
| `sync.source` | 充当同步源（如自托管 Miniflux）：注册并处理 `sync.source` 能力，供宿主拉取（`op=pull`）与回写（`op=push`）订阅和条目状态；用户需在授权面板显式授权后宿主才会调用，详见 [sync-source.md](sync-source.md)。 |
| `public:http` | 提供匿名公开只读路由：允许宿主把 `publicRoutes` 匹配的匿名请求（仅 GET/HEAD）转给插件 `PublicHTTPProvider`（协议 `POST /public`）。宿主统一做限流、安全头、超时与响应体上限；未授权 / 停用插件时公开路由返回 403 / 404，不落进 SPA。 |
| `api:http` | 提供需鉴权的对外 API 路由：允许宿主把 `apiRoutes` 匹配的读写请求转给插件 `APIHTTPProvider`（协议 `POST /api`）。鉴权（Basic / Bearer / Cookie / 登录接口等）与业务限流由插件负责；宿主统一做来源限流、安全头、超时、请求/响应体上限与响应头白名单；未授权 403、停用 404。 |
| `translate.text` | 充当翻译通道：接收待翻译文本并返回译文（`translate` Provider 类别，按能力 key 派发）。 |
| `remote.access` | 提供远程访问（把 Krss 通过隧道 / 组网开放到外网或 Tailnet；按能力 key 派发 `/remote-access`，见 [protocol.md](protocol.md)）。 |
| `theme.write` | 写入主题（应用 VS Code 配色，按能力 key 派发）；删除主题库条目也以此为门。 |
| `summary.generate` | 充当摘要生成通道：宿主把标题 / 正文交给插件取回一段摘要（`summary` Provider 类别）。 |
| `embedding.generate` | 充当文本向量化通道：宿主把待向量化文本交给插件取回 embedding 向量（`embedding` Provider 类别；语义检索未单独指定模型时回退使用）。 |
| `quality.judge` | 充当质量打分通道：宿主把标题 / 正文交给插件取回分值判定（`quality` Provider 类别）。 |
| `classify.tag` | 充当条目分类通道：宿主把条目交给插件取回标签 / 分类（`classify` Provider 类别）。 |
| `asr.transcribe` | 充当音频转写通道：宿主把音频地址交给插件取回转写文本（`asr` Provider 类别）。 |
| `memory.context` | 充当外部记忆通道：宿主在推荐打分前向插件请求只读记忆上下文（`memory` Provider 类别）；召回结果只用于小幅情境加分，不写回画像 / 偏好。 |
| `notify.send` | 充当通知推送通道：宿主把通知内容交给插件发出（`notify` Provider 类别）。 |
| `theme:read` | 读取宿主主题库（列出 / 读取导入主题）。 |
| `screen.write` | 设置整页显示效果（染色 / 纸纹 / 压暗 / 灰度）；经宿主效果 `screen.write` 通道下发中性参数，宿主不认识具体色调 / 面板语义。 |
| `favorites.sync` | 提供收藏来源并分页拉取收藏 / 范围分页 / 正文解析 / 公开账号刷新与拉取（只读）；按 `favorites.sync` 能力派发。 |
| `favorites.write` | 取消其收藏来源下的收藏、解析公开主页账号；按 `favorites.write` 能力派发。 |
| `mcp.tool` | 提供 MCP 出站工具：声明工具并响应 `call`；按 `mcp.tool` 能力派发。 |
| `search.provider` | 提供条目搜索之外的补充结果 / 建议；按 `search.provider` 能力派发。 |
| `comments.provider` | 提供评论数据（声明评论来源并响应顶层评论 / 楼中楼回复拉取）；按 `comments.provider` 能力派发，契约见 [go-api.md](go-api.md)「评论区来源」。 |
| `plugin.invoke` | 插件间互调：允许经宿主通道调用另一个已启用插件对外派发的能力（SDK `Host.InvokePluginCapability`，协议见 [protocol.md](protocol.md#插件间互调hostinvoke)）；未声明 / 未授权时互调回 403。 |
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
| `entries.bulk_changed` | 批量入库汇总事件，载荷 `{op, count, source?}`：`op` 为批量来源（`opml_import` OPML 导入、`backup_restore` 备份恢复、`sync_source_pull` 同步源拉取），`count` 为本次入库条目数（`sync_source_pull` 为本轮新增 + 更新条目数），`source?` 为可选来源备注（`sync_source_pull` 为 `sync_source`）。完成后发一次汇总，不逐条发 `entry.created` / `entry.updated`。 |

「全部已读」这类按范围操作会发 `entry.read`，载荷 `all=true` 且 `entryIds` 为空，范围由 `feedId` / `folderId` 表示（0 = 不限定）；`entryIds` 自动去重。单条星标事件若未查订阅则 `feedId` 可能为 0。宿主不提供单条 `entry.deleted` 事件（没有单条删除入口，删除订阅/文件夹带来的级联删除见 `feed.deleted` / `folder.deleted`）。

**覆盖边界**：事件覆盖用户/服务层 API 触发的变更（含新建订阅首抓失败分支，且 `feed.created` 先于首批 `entry.created`）；`refresh_service.saveEntries()` 与 `feed_service.Add()` 两条既有入库路径仍逐条发 `entry.created`，保持不变。`entries.bulk_changed` 目前覆盖 **OPML 导入**（`op=opml_import`）、**备份恢复**（`op=backup_restore`）与 **同步源拉取**（`op=sync_source_pull`，`source=sync_source`，`count` 为本轮新增 + 更新条目数；该路径不逐条投递 `entry.created` / `entry.updated`）。**未覆盖 / 未改动**：规则引擎派生动作、MCP、收藏来源等其它路径不产生新条目，仍不逐条发 `entry.created`，也暂不发汇总事件；文件夹批量改类型只发 `folder.updated`，不逐个子订阅发 `feed.updated`。事件载荷统一脱敏：不含代理用户名/密码、MCP 配置、同步字段、抓取错误详情、webhook 地址、插件动作私有配置与规则 lastError。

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
- 诊断：声明了 `network` 权限却没有任何 `network.hosts` 记一条 `permission.network_without_hosts`（warning）；cli-json 轨另记 `permission.cli_child_unmanaged`（info：子进程出网不由宿主代抓 / 拦截，`network` + `hosts` 只是声明与授权口径，宿主不拦截子进程自行连接）。

`network.requestHeaders` 声明代抓请求允许附带的附加请求头名（数组，小写，如 `["x-zse-96"]`）：

- 宿主合并「基础白名单（`referer` / `user-agent` / `content-type` / `accept` / `accept-language` / `origin` / `cookie` / `x-requested-with`）+ 插件声明项」后才透传；未在这里声明的附加头一律丢弃，不再按站点隐式放行（旧版曾内置知乎 `x-zse-93` / `x-zse-96`，已移除）。
- 只接受合法 HTTP token 名；`host`、`cookie`、`proxy-*`、`content-length`、`transfer-encoding`、`connection` 等敏感 / 逐跳头即使声明也会被剔除。重复名去重保序。
- `authorization` 特例：宿主不会向代抓请求注入自己的身份；插件向第三方 API 出示自己的凭证（如 GitHub PAT）时可在 `requestHeaders` 显式声明 `"authorization"`，未声明仍丢弃。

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

## provides 与自定义能力 key

通用能力派发入口 `POST /api/plugins/:id/capabilities/:key` 认两条轨，共存、向后兼容：

- **内置能力词**：宿主设施命名（`sync.source` / `translate.text` / `mcp.tool` 等，词表以 SDK `plugin.IsCapabilityWord` 为准），按既有权限门禁派发。
- **自定义命名空间 key**：插件自己实现、宿主没有对应设施的能力，形如 `<pluginId>.<localName>`，如 `bark.notify`、`bilibili.fetch-thread`。

规则：

- 整条 key 两段式，两段均匹配 `[A-Za-z0-9][A-Za-z0-9._-]*`，总长 ≤ 64；拒绝冒号、斜杠、空白、控制字符与空段；分隔点取第一个 `.`。
- manifest `provides` 声明本插件对外派发的 key；加载期校验：内置词直接放行，自定义 key 必须格式合法且归属本插件命名空间（`plugin.CustomCapabilityOwnedBy`），不属于自己命名空间的 key 安装 / 登记时拒绝。
- 派发门禁：目标插件必须存在且已启用；key 必须在目标 `provides`（兜底 `/meta` 自报）内；宿主再按目标 key 走目标自己的声明 / 授权门禁。
- 插件间互调经 `POST /host/invoke` 通道，调用方需声明并授权 `plugin.invoke`；链状态随请求体 `chain`（depth / seen）跨跳传递，宿主校验非法链 400，协议见 [protocol.md](protocol.md#插件间互调hostinvoke)。

## cli-json 运行时

`transport: "cli-json"` 是除常驻 Go 进程外的第二种运行时形态：插件**不起常驻进程**，宿主在每次能力调用时短生命周期拉起一次外部命令，请求 JSON 走 stdin、响应 JSON 从 stdout 取回，映射到既有 SDK 契约。已落地三个契约：`translate`（翻译通道）、`favorite`（收藏来源）、`sync`（同步源）。

```json
{
  "transport": "cli-json",
  "permissions": ["translate.text"],
  "cli": {
    "contract": "translate",
    "command": "./translate.sh",
    "args": ["--target", "{{targetLang}}", "--texts", "{{texts}}"],
    "timeoutMs": 5000,
    "maxOutputBytes": 262144,
    "provider": { "id": "demo", "label": "本地 CLI 示例翻译" }
  }
}
```

| `cli` 字段 | 说明 |
| --- | --- |
| `contract` | 契约名，合法取值 `translate` / `favorite` / `sync`；决定 stdin / stdout 的 JSON 形状。契约与必须声明的权限词一一对应：`translate` → `translate.text`；`favorite` → `favorites.sync` + `favorites.write`；`sync` → `sync.source`。conformance 与加载校验按 SDK `plugin.CliJSONContractPermissions` 同源核对。 |
| `command` | 插件目录内的相对脚本 / 可执行文件路径（如 `./translate.sh`）。边界：拒绝绝对路径、`..` 穿越、`~` 开头与反斜杠分隔符；先 `lstat` 拒绝符号链接，再 `EvalSymlinks` 解析真实路径，真实路径必须仍落在插件目录内；必须是普通文件。不经 shell（argv 逐元素传入）。 |
| `interpreter` | 可选解释器名，白名单仅限 `python3` / `node` / `nodejs`（刻意不含 `bash` / `sh` / `zsh` 等 shell 解释器）。缺省时 `command` 是插件目录内的可执行文件本体（保留可执行位校验，由内核按 shebang 解析）；声明后 `command` 是脚本文件（普通文件、非 symlink，不强求可执行位，执行权限由解释器赋予）。 |
| `args` | 静态参数数组（≤16 个元素，单元素 ≤4096 字节）；元素可含占位符（见下）。占位符解析后仍是**单独一个 argv 元素**，不会被 shell 拆分。 |
| `timeoutMs` | 单次调用超时毫秒；范围 100–30000，缺省 8000；超时强杀进程组。 |
| `maxOutputBytes` | stdout 最大读取字节数；范围 1KiB–10MiB，缺省 256KiB。 |
| `provider` | 对外暴露的 Provider 描述 `{id, label}`；缺省用 id `default`。仅 `translate` 契约经 Provider 注册表暴露；`favorite` / `sync` 走对应能力派发。 |

**参数占位符**（`args` 元素内 `{{name}}` 整体替换）：

| 占位符 | 取值 |
| --- | --- |
| `{{targetLang}}` | 目标语言（TranslateRequest.targetLang） |
| `{{sourceLang}}` | 源语言（可为空） |
| `{{providerId}}` | Provider 描述 id |
| `{{text}}` | 首条待翻译文本（批量时为空；批量完整内容走 stdin JSON） |
| `{{texts}}` | 全部待翻译文本的 JSON 数组 |
| `{{request}}` | 完整请求对象的 JSON 字符串 |

**stdin 信封**（宿主 → 命令）：`{"request": <契约请求本体>, "settings": <插件自己的 settings>}`；不含宿主凭证 / token。

**stdout 报文**（命令 → 宿主）：

- 成功：按契约映射既有 SDK 响应体——`translate` 返回 `{"texts": ["译文", ...]}`（返回条数必须与请求条数一致）；`favorite` 的 `pull` 返回 `{items, nextCursor, done, truncated?, warnings?}`，`remove` 返回空对象；`sync` 返回 `SyncResponse`（按 `op` 携带订阅清单 / 条目增量 / push 回执）。
- 失败：各契约有各自的错误形状——`translate` 为扁平 `{"error": "可读错误", "errorCode"?: "..."}`；`favorite` 为 `{"error": {"code": "login_required|risk_control|rate_limited|not_found|other", "message": "...", "retryAfterSeconds"?: n}}`，兼容扁平 `{"error": "...", "errorCode"?: "..."}`（扁平 `errorCode` 不落 `FavoriteError.Code`，归 `other`）；`sync` 为 `SyncError` 结构化错误。收藏 code 合法集合 `login_required` / `risk_control` / `rate_limited` / `not_found` / `other`（SDK `plugin.FavoriteErrorCodes` / `ValidFavoriteErrorCode`）；命令自报的未知 / 非法 code 经白名单校验不通过统一归一为 `other`，不冒充合法引导码。
- 错误码载体：`CapabilityResult.ErrorCode` 只取动作四码名单（`not_configured` / `auth_expired` / `rate_limited` / `upstream_error`，SDK `plugin.ValidErrorCode`），与收藏五码是两套互不混用的名单；`ErrorCode` 是能力派发链上的附加引导码，**不替代**契约自身的错误对象（`TranslateResponse` 无错误码字段，`FavoriteError` / `SyncError` 自带 Code）。现有消费方不读取派发层 `ErrorCode`，前端四码引导（ActionErrorBanner）对 cli-json 通道暂不适用。
- 非零退出码：stderr 截取前 4KiB 拼成可读错误。错误文本只留首个非空行、去控制字符、对常见凭证形态脱敏、截断 512 rune（兜底非完整扫描，命令不得在 stderr / stdout 回显凭证）；stdout 超出 `maxOutputBytes` 判超限错误。

**安全边界与残留限制**：命令不经 shell（argv 逐个元素传入）；环境变量最小白名单，HOME / TMPDIR / XDG_* 指到插件专属目录；工作目录 = 插件目录。解释器白名单已落地，仅限 `python3` / `node` / `nodejs`，刻意不收录 bash / sh / zsh 等 shell。**CLI 自己发起的出网连接宿主拦不住**（不经过代抓守卫）：需要出网的命令必须声明 `network` 权限与 `network.hosts`，授权门禁与 http 轨一致；`network` + `hosts` 只是声明与授权口径，宿主不拦截子进程自行建立的连接。诊断 code：`permission.network_without_hosts`（warning：声明了 `network` 但无 `network.hosts`）；`permission.cli_child_unmanaged`（info，仅 cli-json 轨：子进程出网不由宿主代抓 / 拦截，如实提示残留边界，不构成失败）。运行态诊断字段 `runtime.cliJson = {contract, command, lastOk, lastError, lastInvokedAt}`（`lastError` 同源脱敏）。conformance 校验 `cli` 段合法形状与所需权限词。示例：`examples/cli-translate-demo/`（`translate.sh` 经 `--texts {{texts}}` 按输入条数逐条返回示例译文；脚本用逗号计数文本条数，含逗号的文本属示例局限）、`examples/cli-sync-demo/`（`sync.sh` 返回 `feeds` 轻量快照，含成功 / 失败两种报文形状）。详细进程边界见 [security.md](security.md#272-cli-json-子进程边界transport-cli-json)。

**动作结果导航（`navigate`）**：声明式 area / 动作贡献的 `InvokeResult` 可带可选 `navigate` 目标 `{viewId, entryId, settings}`，三类目标由宿主分流：切本插件自己注册的视图 / 打开条目 / 打开宿主设置弹窗的插件标签页。`viewId` 必须是本插件在注册表里声明过的视图（宿主补 owner 前缀并按已注册视图清单校验归属），越权 / 未知视图丢弃该项；`entryId` 不做归属校验，宿主按存在性回落；`settings` 为 `true` 时打开设置弹窗插件标签页；三类都空视同没带导航。协议与前端通道见 [protocol.md](protocol.md) 的「动作」与 [ui.md](ui.md#界面与导航ui--navigate)。

**`entry.list.actions` 挂点**：条目行内动作的统一 area，挂在文章 rows / plain 列表、通知卡、条目卡、推荐壳与移动面板上；密集铺排的图片 / 视频墙与社媒画廊不挂行内动作，插件动作经长按 / 右键菜单进入。挂点清单与变体见 [ui.md](ui.md)。

## 兼容声明

`sdkVersion` / `minHostVersion` 是可选的向后兼容声明；缺省时宿主不据此拦截（声明字段之前的存量旧插件照常安装）。

- `sdkVersion`：插件编译时所用的 SDK 版本；按该插件实际使用能力填写，不要在 SDK 发版时把所有旧插件一起抬高。宿主内嵌 SDK 与它不兼容时拒绝安装/更新：major 必须一致；要求版本不能高于宿主 SDK；SDK 0.x 阶段允许一个向后兼容窗口——声明版本落在 `[SDKMinCompatibleVersion, 宿主 SDK]` 内即兼容（0.1.8 相对 0.1.7 / 0.1.3 保持向后兼容），低于基线按不兼容拒绝；1.x 及以后 major 相同即走 patch 向前兼容。
- `minHostVersion`：插件要求的最低宿主应用版本。**只有当插件依赖某个宿主专属能力时才需要声明**，填首个包含该能力的开发版号；SDK 能力已经覆盖的功能不要写 `minHostVersion`。宿主版本低于它时拒绝安装/更新，提示升级宿主。
- 校验发生在安装 / 更新时，市场安装与本地上传 zip 两条路径都走；已安装的存量插件不因新增字段被阻断。
- **版本号写法（严格 SemVer 2.0.0）**：`MAJOR.MINOR.PATCH` 三段数字，可附 `-prerelease` 与 `+build` 元数据（如 `1.4.9`、`1.4.9-dev.54`、`1.5.0-alpha.1+build.123`）。禁止 `v` 前缀、四段版本、缺段 / 空段、非数字段与非法字符；形状非法时安装 / 上传会被明确拒绝并报错，不会静默通过或崩溃。比较时按 SemVer 规则：数字段按数值比较（`dev.9` < `dev.10`），稳定版高于同号预发布，构建元数据不参与优先级。

## 上传包限制

「添加插件」只接受 `.zip`：

- 包大小 ≤ 64MB，解压后总量 ≤ 256MB，文件数 ≤ 2000。
- `plugin.json` 可以在 zip 根目录，也可以在唯一的顶层目录内；Finder 压缩产生的 `__MACOSX/`、`.DS_Store`、`._*` 会自动跳过。
- 拒绝绝对路径、`..` 越界路径、符号链接。
- `id` 必须匹配 `^[A-Za-z0-9][A-Za-z0-9._-]*$`；`name`、`version` 不能为空；`transport` 只能省略（默认 `http`）或显式写 `http` / `cli-json`。
- `entrypoint` 必须是包内已存在的普通文件；上传时若缺可执行位会自动补上。
- `id` 已存在 → 409，不会覆盖。
- 安装成功后插件目录落在数据目录 `plugins/<id>/`，新装插件默认停用，需在设置页确认声明权限后才启用（仅旧版内置插件升级迁移会自动授权并启用）。
