# plugin.json —— 外部插件清单

每个外部插件是一个目录，目录名必须等于 `id`，目录里必须有 `plugin.json`。宿主**只信这份磁盘清单**来定身份、启动方式和界面声明，不信插件进程自报的 `/meta`（`/meta` 只用来核对协议版本和它实现了哪些扩展点）。

```json
{
  "id": "my-plugin",
  "name": "我的插件",
  "version": "0.0.1",
  "sdkVersion": "0.1.4",
  "minHostVersion": "1.4.8",
  "transport": "http",
  "entrypoint": "./my-plugin",
  "autostart": false,
  "capabilities": ["decorator", "ui"],
  "permissions": ["entries:read", "data", "ui:custom"],
  "replaces": ["core.readability"],
  "network": { "proxy": "inherit" },
  "contributions": [],
  "views": []
}
```

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `id` | 是 | 全局唯一，规则/设置/数据都用它。只允许 `[A-Za-z0-9][A-Za-z0-9._-]*`，不能包含 `.removed-`。必须与目录名一致。 |
| `name` | 是 | 设置页显示名。 |
| `version` | 是 | 插件版本，建议语义化版本。 |
| `sdkVersion` | 否 | 插件构建所用 SDK 的语义版本（如 `0.1.4`）。宿主在安装/更新时校验内嵌 SDK 是否兼容；缺省 = 声明该字段之前的旧插件，按现状放行。规则见下文 [兼容声明](#兼容声明)。 |
| `minHostVersion` | 否 | 插件要求的最低宿主应用版本（如 `1.4.8`）。宿主版本低于它时安装/更新被拒绝并提示升级宿主；缺省 = 不限制。 |
| `transport` | 否 | 空值按 `http` 处理；外部插件固定 `http`。 |
| `entrypoint` | 是 | 可执行文件相对路径（相对插件目录），必须是存在的普通文件。 |
| `autostart` | 否 | 仅作为首次登记时的默认启用建议；当前安全策略下**所有新发现外部插件一律先停用**，需要在界面手动打开。 |
| `capabilities` | 否 | 能力标签，供展示/排障用。宿主不读它——`feed-icon` / `readability` / `original-site` 这几类 RPC 发不发，由插件进程 `/meta` 自报的 `capabilities` 决定（见 [protocol.md](protocol.md)）。 |
| `permissions` | 否 | 向宿主申请的数据能力，见下表。 |
| `replaces` | 否 | 声明本插件要接管（替换）的宿主核心设施，见下文 [replaces](#replaces)。 |
| `network` | 否 | 出网策略，见下文 [network](#network)。缺省等价于 `{"proxy":"inherit"}`。 |
| `credentialSites` | 否 | 本插件使用的站点共享凭证站点 key 列表（如 `["bilibili"]`，站点可任意自取）；凭证按站点存于统一凭证层（规范键 `site.<site>.credentials`，JSON 字段表 `{field: value}`，字段名不限 `cookie`），同站点跨插件共享；插件凭据接口只能读写这里声明过的站点，详见下文 [credentialSites](#credentials)。 |
| `contributions` | 否 | 界面贡献声明，见 [ui.md](ui.md)。其中 `feed.edit` 仅接受富面板（`page`，需要 `ui:custom`），宿主在 `host:init` 里附带当前订阅身份 `feed: {id, title?, url?, type?}`；非 `page` 的 `feed.edit` 贡献会被丢弃并留 warn。 |
| `views` | 否 | 视图声明，见 [ui.md](ui.md)。 |
| `sync` | 否 | 同步源通用订阅能力声明（写操作、额外字段、文件夹约束、新增订阅路由），见下文 [sync](#sync)。 |

## permissions

词表唯一出处是 SDK `sdk/plugin/permissions.go`（`PermissionWords()`），插件级 `permissions` 只能从下表取值：

| 值 | 含义 |
| --- | --- |
| `data` | 读写插件自己的数据（bridge `data.*` 与插件专属 KV 存储 `plugin_data`）。 |
| `entries:read` | 读取条目（标题与摘要）；界面直调可拿到标题、链接、摘要，不含正文。 |
| `entries:full` | 读取条目全文；在 `entries:read` 基础上包含正文，蕴含 `entries:read`。 |
| `feeds:read` | 读取订阅列表。 |
| `feeds:write` | 修改订阅（合并 / 改地址）；不隐含 `feeds:read`，读也要显式声明。 |
| `filters:read` | 读取过滤规则信息。 |
| `export` | 可通过 `InvokeResult.Files` 产出导出文件。 |
| `network` | 访问网络（由宿主代抓，只限 `network.hosts` 声明的域名）；bridge `net.get` 与后端 `/api/plugins/:id/net` 都以此为门。 |
| `sync.source` | 充当同步源（如自托管 Miniflux）：注册并处理 `sync.source` 能力，供宿主拉取（`op=pull`）与回写（`op=push`）订阅和条目状态；用户需在授权面板显式授权后宿主才会调用，详见 [sync-source.md](sync-source.md)。 |
| `theme.write` | 写入主题（应用 VS Code 配色，按能力 key 派发）。 |
| `ui:custom` | 自绘界面面板：允许注册 `kind: "custom"` 视图、声明 `feed.edit` 等 `page` 富面板并访问 `/api/plugins/<id>/ui/*` 沙箱资源（`host:init` 会携带当前 `entry` / `feed` 上下文）。 |
| `settings` | **宿主内部词**，不是可向用户授予的能力：不出现在授权面板 / 安装确认清单里。它是 bridge `settings.get/set` 与 `credentials.get/set` 的读写门；写进 manifest 时上传校验与契约自检都放行。 |

两级权限的区别：

- **插件级 `permissions`**：manifest 顶层声明，用户在授权面板显式同意后才生效；bridge 各消息按这套词放行（矩阵见 [ui.md](ui.md) 的「权限矩阵」）。
- **动作级 `permissions`**：`settings.schema.groups[].actions[].permissions`（归一为贡献的 `requirePermissions`）。它声明「这个动作执行需要哪些插件级权限」，必须逐条是上表内的合法词，且 ⊆ 插件级 `permissions`；未满足的贡献不渲染，Invoke 时也被动作级门拒绝。动作级门只在直调该动作时施加，不放大插件整体能力。

`permissions` 不是沙箱：外部插件终究是本机进程。它只决定宿主在直调、bridge 和视图资源上**给不给数据/入口**。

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

## credentialSites

`credentialSites` 声明本插件要读写的站点凭证（按站点跨插件共享）。站点 key 由插件自取，宿主不内置固定白名单，也不解释站点语义。

```json
{
  "credentialSites": ["bilibili", "my-site"]
}
```

- **可见性校验**：插件只能读写自己 `credentialSites` 声明过的站点；未声明站点读取返回空、写入返回 403。
- **字段通用**：凭证按规范键 `site.<site>.credentials` 存成 JSON 字段表 `{field: value}`；字段名不限定 `cookie`，`token` / `apiKey` / `username` 等任意字段都通用存、读回。同站点多字段并存；多个插件声明同一站点时共享同一份值。
- **接口**：`GET/PUT /api/plugins/<id>/credentials`、bridge `credentials.get(site)` / `credentials.set(site, values)`、settings schema `type:"credential"` 字段（`site` + `field`）都按站点 + 字段通用读写，不硬编码字段名。
- **边界**：统一凭证层只存 `site → 字段值`，不存账号列表、主账号标记、昵称头像、来源标签、同步状态等账号元数据；这类收藏视图模型归宿主收藏模块自有存储。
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
- `minHostVersion`：插件要求的最低宿主应用版本。宿主版本低于它时拒绝安装/更新，提示升级宿主。
- 校验发生在安装 / 更新时，市场安装与本地上传 zip 两条路径都走；已安装的存量插件不因新增字段被阻断。
- 版本号写法：SemVer 2.0.0 三段，可带 `v` 前缀；预发布标识 / 构建元数据按 SemVer 规则比较。

## 上传包限制

「添加插件」只接受 `.zip`：

- 包大小 ≤ 64MB，解压后总量 ≤ 256MB，文件数 ≤ 2000。
- `plugin.json` 可以在 zip 根目录，也可以在唯一的顶层目录内；Finder 压缩产生的 `__MACOSX/`、`.DS_Store`、`._*` 会自动跳过。
- 拒绝绝对路径、`..` 越界路径、符号链接。
- `id` 必须匹配 `^[A-Za-z0-9][A-Za-z0-9._-]*$`；`name`、`version` 不能为空；`transport` 只能省略（默认 `http`）或显式写 `http`。
- `entrypoint` 必须是包内已存在的普通文件；上传时若缺可执行位会自动补上。
- `id` 已存在 → 409，不会覆盖。
- 安装成功后插件目录落在数据目录 `plugins/<id>/`，新装插件默认停用，需在设置页确认声明权限后才启用（仅旧版内置插件升级迁移会自动授权并启用）。
