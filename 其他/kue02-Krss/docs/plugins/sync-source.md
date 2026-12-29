# 同步源（sync.source）

> 状态：SDK 0.1.4（`PermissionSyncSource = "sync.source"`，契约类型见 `sdk/plugin/sync.go`）。
> 宿主实现：`backend/internal/service/plugin_sync_source_service.go`、`backend/internal/repository/plugin_sync_repository.go`、`backend/internal/handler/sync_source_handler.go`。

同步源让一个插件（例如自托管 Miniflux）充当订阅与条目的**外部同步源**：宿主持久化远端订阅/条目到本地（统一走普通 RSS 的条目表与入库管道、过滤规则与质量/阅读判定后处理），并把用户在 Krss 里的显式状态操作回写给插件。

## 1. 角色与信任边界

- 同步源插件必须是已安装、**已启用**且用户显式授权了 `sync.source` 权限、并在注册表注册了 `sync.source` 能力的插件。
- 同步源当前选中的插件记录在设置 `plugin.provider.sync.source`（值为 `ProviderRef` JSON：`{"kind":"sync.source","pluginId":"<id>","id":"<providerId>"}`）。当可用 `sync.source` Provider 只有一个时，无需用户显式选择，ProviderService 自动将其视为当前生效同步源；多个同步源插件时由用户在插件卡片内部的「当前同步源」选择器切换。
- 插件由用户主动安装并授权；同步源能力调用走宿主的插件能力派发通道（`InvokeCapability`），不直接暴露给其他插件。
- 同步源创建的本地订阅 `source_type = "plugin"`（`model.FeedSourcePlugin`）。这类订阅的标题/文件夹/地址/额外字段/删除都经由通用同步源写网关先回写远端、成功后才落本地；远端失败本地保持不变。本地展示设置（阅读模式、自动翻译/摘要、R18 标记、代理覆盖等）仍只改本地，不回写远端。文件夹子树内含有插件源订阅时整棵拒绝删除的保护仍然有效。

## 2. 能力契约（`sync.source`）

与权限词同名，能力 key 常量 `plugin.CapabilityKeySyncSource = "sync.source"`。

### pull（拉取）

宿主入参：

```json
{
  "op": "pull",
  "cursor": "<上次持久化的游标，首轮为空>",
  "iconHashes": { "remote-feed-id": "<宿主已落盘图标内容 hash>" }
}
```

`iconHashes` 可选：key = `feeds[].key`，value = 宿主当前 `feeds.icon_path` 中仍存在的远端图标内容哈希（`remote-<hash>.<ext>` 文件名里的 16 位 hex），宿主没有/已清掉时缺省或为空。插件据此跳过未变化的图标拉取与传输。

插件出参：

```json
{
  "op": "pull",
  "pull": {
    "nextCursor": "opaque-cursor",
    "done": true,
    "replaceFeeds": false,
    "feeds": [
      { "key": "remote-feed-id", "url": "https://example.com/feed.xml", "siteUrl": "", "title": "Title", "description": "", "type": "article", "folder": "Tech", "iconUrl": "",
        "iconHash": "0123456789abcdef", "iconMimeType": "image/x-icon", "iconData": "<原始图片字节的 base64>" }
    ],
    "entries": [
      { "key": "remote-entry-id", "feedKey": "remote-feed-id", "url": "https://example.com/post", "title": "Post", "author": "", "content": "", "publishedAt": "2026-12-28T00:00:00Z", "thumbnailUrl": "", "enclosureUrl": "", "enclosureType": "", "read": false, "starred": false }
    ]
  }
}
```

宿主语义：

- **分页**：循环调用直至 `done=true`，最多 500 页；`done=false` 时 `nextCursor` 必须与当前游标不同且非空，否则判契约违规并保留旧游标。
- **游标持久化**：只有整轮 `pull` 在 `done=true` 结束并成功入库后才把 `nextCursor` 写入 `plugin_sync_state`。中途任一步失败，错误写入 `lastError`，旧游标保留，下次从旧游标重跑；已入库的订阅/条目幂等，不会重复。
- **`replaceFeeds` 全量对账**：`replaceFeeds=true` 时按本轮 `feeds`（空数组 = 远端没有订阅）对账本地：
  - 已映射且本地存在的订阅：更新标题、站点、描述、文件夹、URL（URL 换算后若撞到其它本地订阅的唯一约束则跳过该条并记 warning）。
  - 未映射但同 URL 已有本地订阅：若其 `source_type` 为 `rss` 或空，则接管为 `plugin`（保留条目与本地设置）并写映射；若已被其它同步源映射或 `source_type` 为非 RSS（如 `mcp`）则冲突跳过并记 warning。
  - 新订阅：创建为 `source_type=plugin`；`folder` 非空时按名复用或新建根级 `article` 文件夹。
  - 本轮未出现、但此前映射到本插件的订阅：删除本地订阅并清映射（条目随外键级联清理）。
- **远端图标**：`feeds[]` 可选携带 `iconHash`（图标内容 sha256 前 8 字节 hex）、`iconMimeType`、`iconData`（原始图片字节的标准 base64，不带 `data:` 前缀）。宿主校验 MIME 以 `image/` 开头、实际图片格式（非图片拒绝）与大小（解码后 ≤2MiB），落盘 `remote-<hash>.<ext>` 并写 `feeds.icon_path`；文件名含内容哈希，同一张图幂等。`iconData` 为空但 `iconHash` 非空表示宿主已持有该哈希（插件无需重复传）；`iconHash` 为空表示远端当前无图标，宿主清理旧的远端图标并回落 favicon 异步抓取。图标无效/获取失败只记 warning，不阻断订阅与条目同步；远端图标存在时通用 favicon/插件头像回填不会覆盖它。插件应缓存图标版本/哈希，避免每轮重复拉取并放大 sync 载荷。
- **条目入库**：`entry.feedKey` 必须命中本轮之前/当时已建立的订阅映射，否则跳过并记 warning。条目映射按 `(pluginId, remoteEntryKey)` 稳定关联；无映射时按 `(feed_id, hash=sha256(remote key))` 或同 URL 收养已有本地条目；命中 `entry_tombstones` 的条目不回流、不建映射。条目走与 RSS 相同的 `itemToEntry` 构造、入库前 `enrich`/`classify` 流水线、入库后过滤规则与质量/阅读判定后处理（规则只作用于本次真正新增的条目）。
- **远端状态应用**：`read`/`starred` 在入库后应用，但若该本地条目存在 pending outbox（用户有尚未回写成功的本地意图），跳过应用、不回显、不清 outbox。
- 远端缺失 `key` / `url` 的条目、缺 `url`/`key` 的订阅、重复 key 等只跳过并记入 `lastWarning`，不拖垮整轮；单轮 warning 最多保留 50 条。

### feeds（轻量订阅元数据同步，可选能力）

插件在 `plugin.json` 的 `sync` 段显式声明 `"metadataSync": true`（SDK `SyncCapabilities.MetadataSync`）后，宿主才会发这个 op；未声明的旧插件自动回退跳过（不报错、不影响整轮 `pull`/`push`）。宿主轻量轮询与「打开编辑弹层/窗口回前台」按需刷新都走它。

宿主入参：

```json
{ "op": "feeds", "iconHashes": { "remote-feed-id": "<宿主已落盘图标内容 hash>" } }
```

插件出参：

```json
{ "op": "feeds", "feeds": { "feeds": [ { "key": "remote-feed-id", "url": "https://example.com/feed.xml", "title": "Title", "folder": "Tech", "fields": { "rewrite_rules": "..." } } ] } }
```

宿主语义（SDK 0.1.6 起）：

- **只对账订阅元数据**：复用 `reconcileFeeds`（含 detached exclusion 跳过不复活、URL 冲突/其它插件映射冲突跳过、远端缺失删除本地并清映射、文件夹按名复用/新建、`fields` 非 nil 整体覆盖 `feeds.sync_fields` 等与 `pull.replaceFeeds` 相同的完整清单对账语义）。不调用条目接口、不写 `plugin_sync_entries`、不消费/推进 `cursor`、不推/不 flush `plugin_sync_outbox`。
- **完整性契约**：`feeds.feeds` 必须是显式数组（远端没有订阅时返回 `[]`，不能缺省或 `null`）；宿主只在收到显式非 nil 数组时才进入对账，缺字段/`null`/插件错误一律视为异常响应并跳过，不删本地任何订阅。插件拉取分类或订阅清单任一步失败时必须返回错误，不能退化成空清单。
- **独立状态**：成功只推进 `plugin_sync_state.last_feeds_sync_at` 并清空 `last_feeds_error`；失败只写独立 `last_feeds_error` 与 warning 日志，不覆盖整轮 `last_sync_at`/`last_attempt_at`/`last_error`/`last_warning`/`cursor`。
- **互斥与去重**：与整轮同步/转换/outbox 互斥且不排队（任一进行中直接跳过，返回 `busy`）；单飞（并发按需请求加入进行中的那一次）；自动与按需共用短去重窗口（默认 5s，窗口内返回 `cooldown`），前端即使收到跳过也会 refetch 本地 feeds 以显示后台轮询已更新的数据。

### push（回写）

宿主入参：

```json
{ "op": "push", "changes": [ { "entryKey": "remote-entry-id", "action": "read" } ] }
```

`action` 取值：`read` / `unread` / `star` / `unstar`。插件出参：

```json
{
  "op": "push",
  "push": {
    "accepted": [ { "entryKey": "remote-entry-id", "action": "read" } ],
    "failed": [ { "entryKey": "other-id", "action": "star", "error": "reason", "retryable": false } ]
  }
}
```

宿主语义：

- 用户显式操作（单条已读/未读、批量已读/未读、全部已读及其筛选口径、星标/取消星标、标记读完、感兴趣/不感兴趣置真、取消静音）中，**已映射到当前同步源**的条目才入队 `plugin_sync_outbox`；未映射条目静默不入队。
- 入队按 `(plugin_id, entry_id, kind)` 分维度排队：`kind ∈ status|star`（`read/unread → status`，`star/unstar → star`）。同一维度内 `ON CONFLICT DO UPDATE` 以最新动作为准（例如先标未读再标已读，最终只回写已读）；同一条目的 status 与 star 两维度互不覆盖，可各保留一条待回写。
- 入队后去抖（默认 500ms）触发 `FlushOutbox`；每次 `pull` 结束后也会推一轮。`pull` 进行中不并发推送。
- 每批最多 200 条、最多 20 轮。插件逐条 `accepted` / `failed` 回报：
  - `accepted`：仅当当前行的 `kind` 与 `action` 仍等于本次回报时删除；期间用户又改了状态则保留最新意图，同条目另一维度的行不受影响。
  - `failed` 或调用失败/响应缺失：行保留并累加 `attempts`、记录 `last_error`，等待下次触发重试。
  - 未在 `accepted`/`failed` 中回报的变更按失败处理（记录「插件未回报该条结果」）。
  - 本批没有任何成功删除则停手返回，避免空转；有成功删除则继续下一轮直到清空或失败保留。

### feed.create / feed.update / feed.delete（订阅变更）

`sync.source` 能力除 pull/push 外还支持通用订阅写操作。载荷与结果都放在 `SyncRequest` / `SyncResponse` 的对应字段，错误不通过 RPC 传输错误丢，而是放在 `SyncResponse.Error`（`SyncError`）。

**op=feed.create**（宿主在本地新建订阅、且路由策略开启时先调用）：

```json
{
  "op": "feed.create",
  "feedCreate": {
    "url": "https://example.com/feed.xml",
    "title": "用户填写的标题（可空）",
    "folder": "Tech",
    "fields": { "field-id": "原始文本值" }
  }
}
```

成功出参：

```json
{ "op": "feed.create", "feedCreate": { "feed": { "key": "remote-id", "url": "https://example.com/feed.xml", "title": "Title", "folder": "Tech", "fields": { "field-id": "值" } } } }
```

**op=feed.update**（按远端 `feedKey` 更新；nil 指针维度不改；`folder` 非 nil = 移动，空串 = 移到根目录；`fields` 非 nil = 覆盖对应额外字段，空串 = 清空）：

```json
{ "op": "feed.update", "feedUpdate": { "feedKey": "remote-id", "title": "新标题", "url": "https://example.com/feed.xml", "folder": "Tech", "fields": { "field-id": "值" } } }
```

成功出参：`{ "feedUpdate": { "feed": { ... } } }`，字段同 create。

**op=feed.delete**：

```json
{ "op": "feed.delete", "feedDelete": { "feedKey": "remote-id" } }
```

成功出参：`{ "feedDelete": { "deleted": true } }`；远端 404 用 `{ "alreadyGone": true }`（宿主同样清本地映射）。

**错误（`SyncError`）**：

```json
{ "code": "invalid", "message": "上游返回的可读文案", "upstreamStatus": 422, "retryable": false }
```

宿主按 `code` 映射 HTTP 状态，`message` 原样透出给前端：

| code | 含义 | HTTP |
| --- | --- | --- |
| `invalid` | 参数/规则校验失败 | 400 |
| `not_configured` | 插件未配置（缺地址/Token 等） | 400 |
| `unsupported` | 插件不支持该操作/字段 | 400 |
| `conflict` | 冲突/重复（重复 URL 等） | 409 |
| `unauthorized` | 未认证/无权限 | 409 |
| `disabled` | 插件/能力不可用 | 409 |
| `not_found` | 远端对象不存在 | 404 |
| `upstream` | 上游 5xx / 网络错误 | 502 |

宿主语义：

- 新增订阅是否先交给插件，由 manifest `sync.newFeed.enabledSettingKey` 对应的插件设置开关决定（见 manifest 文档）；0 个开关开启走本地 RSS/MCP 原路径，>1 个开启返回 409 冲突。
- 编辑/移动/删除托管订阅时，宿主先按本地映射反查 `pluginId + remote feedKey` 调对应 op；插件停用/未授权/缺能力/不可达时保留本地订阅并返回错误。
- 删除远端返回 404 / `alreadyGone` 视为成功；本地无映射时直接清本地。
- 文件夹嵌套约束由插件 manifest `sync.allowNestedFolders` 声明：`false` 时托管订阅只能放顶层文件夹，宿主按插件名生成拒绝文案，不写死具体同步源。
- 本地展示设置（阅读模式、翻译/摘要、R18、代理等）不进入上述 op，只改本地。
- **OPML 导入**：自动新增策略开启时，OPML 里每条订阅同样先走插件创建分支（落为 `plugin` 托管订阅，不抓取、不重复抓取）；目标文件夹被插件声明为不允许嵌套时，该条被拒绝。单条远端创建失败按现有 OPML 导入行为中止整批并回显错误，不静默回退成本地 RSS。

## 3. 持久化（迁移 81）

| 表 | 作用 |
| --- | --- |
| `plugin_sync_state` | 每个插件一份游标与最近状态：`cursor`、`last_sync_at`、`last_attempt_at`、`last_error`、`last_warning`、`updated_at`；迁移 87 新增独立轻量元数据状态 `last_feeds_sync_at`、`last_feeds_error`（不覆盖整轮字段）。 |
| `plugin_sync_feeds` | 远端 feed key ↔ 本地 feed 映射；`feed_id` 全局唯一（一个本地订阅只能归属一个同步源），`ON DELETE CASCADE`。 |
| `plugin_sync_entries` | 远端 entry key ↔ 本地 entry 映射；与发布者插件绑定，不靠 URL 认条目；`ON DELETE CASCADE`。 |
| `plugin_sync_outbox` | 待回写状态变更队列（`plugin_id, entry_id, kind, action, created_at, updated_at, attempts, last_error`），主键 `(plugin_id, entry_id, kind)`；`kind ∈ status|star`（迁移 83 新增，旧行按 action 归入对应 kind）。 |
| `feeds.sync_fields` | 托管订阅的额外编辑字段（迁移 84，`TEXT` JSON，`map[string]string`）；远端拉取对账时以远端返回的非 nil `fields` 整体覆盖，`nil` 保留本地既有值。宿主只存原始键值对，不解释字段语义。 |

### 插件清单与 Provider 展示字段

- 外部插件 `plugin.json` 支持可选 `"icon": "<图标名>"`，必须命中 SDK 图标白名单（`plugin.IsIconName` / 前端 `PLUGIN_ICONS`），未知图标名在扫描/上传时拒绝；`miniflux` 为内置白名单图标。插件清单 `GET /api/plugins` 返回 `icon` 与 `permissions`（停用壳也保留）。
- `GET /api/plugins/providers` 的每个 Provider 额外返回 `icon`（取自所属插件 manifest 图标名），供插件卡片内部同步源区、Provider 选项等通用渲染，不写死具体插件。
- `GET /api/feeds` 为 `sourceType=plugin` 的订阅附加 `syncSource: { pluginId, label, icon }`（由同步源映射 + 插件/Provider 元信息动态解析），供设置订阅表与侧栏在 Feed 图标右下角绘制同步源角标。

## 4. HTTP API（登录态 `/api`）

### `GET /api/sync-source/status`

始终返回 200（未配置也返回结构），字段名是前端契约：

```json
{
  "configured": true,
  "pluginId": "miniflux",
  "providerId": "default",
  "label": "Miniflux",
  "enabled": true,
  "reason": "",
  "syncing": false,
  "lastSyncAt": "2026-12-28T00:00:00Z",
  "lastAttemptAt": "2026-12-28T00:00:00Z",
  "lastError": "",
  "lastWarning": "",
  "lastFeedsSyncAt": "2026-12-28T00:00:00Z",
  "lastFeedsError": "",
  "pendingChanges": 0
}
```

- `configured`：是否已选择同步源插件；`enabled`：插件存在、已启用、已授权 `sync.source` 且注册了能力（可用）；不可用时 `reason` 说明原因。
- `syncing`：当前是否有 pull 在跑；`pendingChanges`：outbox 待回写条数。

### `POST /api/sync-source/sync`

异步触发一轮同步：

```json
{ "started": true }
```

- 已在同步中返回 `{"started": false}`（200）。
- 错误映射：未配置 → 400；插件未安装/停用、未授权 `sync.source`、未注册能力 → 409。

### `POST /api/sync-source/sync-feeds`

按需立即执行一次 `op=feeds` 轻量元数据同步并短等待完成（服务端 ctx 上限约 8 秒）：

```json
{ "synced": true, "lastFeedsSyncAt": "2026-12-28T00:00:00Z", "reason": "" }
```

- `synced=false` 时 `reason` 为 `cooldown` / `busy` / `in_progress` / `unsupported` / `error`，不阻塞调用方；`error` 的详情记在独立 `lastFeedsError`，不影响整轮同步状态。
- 已有整轮同步/转换/outbox 在跑直接返回 `busy`；已有轻量同步在跑时本次请求会短等待加入（`reason=joined` 表示加入完成），超时返回 `in_progress`。
- 鉴权与错误映射同 `POST /api/sync-source/sync`：未配置 → 400；插件停用/未授权/缺能力 → 409。

### `GET /api/sync-source/add-policy`

返回当前新增订阅路由策略，字段名是前端契约：

```json
{
  "active": true,
  "pluginId": "miniflux",
  "pluginName": "Miniflux",
  "allowNestedFolders": true,
  "feedOperations": ["create", "update", "delete"],
  "feedFields": [ { "id": "custom_field", "label": "附加字段", "type": "text" } ],
  "unavailableReason": ""
}
```

- `active=false`：新增订阅走本地 RSS/MCP 原路径。
- `active=true` 且 `unavailableReason` 非空：策略指向的插件已停用/未授权/缺能力，宿主新建订阅会直接报错，不静默回退本地。
- 多个开关同时开启 → 409。

## 5. 自动同步路径

- 全局刷新结束后、单插件源订阅刷新、调度器每 tick 后调用 `SyncIfConfigured`：未配置静默跳过；不可用记 warning 并跳过；自动路径有去重窗口（默认 10s）避免同一轮连跑；pull 单飞，手动触发期间重复点返回 `started=false`。
- 单次能力调用 ctx 超时 4 分钟（宿主对 `sync.source` 能力派发预算 5 分钟）。
- 轻量订阅元数据轮询：调度器常驻独立协程每 60 秒调用 `SyncFeedsIfConfigured`（固定常量，不新增 UI 设置；单次能力调用上限 30 秒）；未配置/不可用/旧插件未声明 `metadataSync` 时静默跳过。与整轮同步/转换/outbox 互斥且不排队；单飞 + 5 秒 cooldown。`POST /api/sync-source/sync-feeds` 走同一套单飞/cooldown/互斥逻辑。

## 6. 错误与只读保护

服务错误（`backend/internal/service/errors.go`）与 HTTP 状态：

- `ErrSyncSourceNotConfigured` → 400。
- `ErrSyncSourceDisabled` / `ErrSyncSourceNotAuthorized` / `ErrSyncSourceCapabilityMissing` / `ErrPluginFeedManaged` → 409。
- 订阅变更的 `*service.SyncSourceError`：按 `code` 映射（见 §2「订阅变更」表），`message` 原样透出，响应 `code` 前缀 `sync_source_`。

`ErrPluginFeedManaged` 目前只用于文件夹删除保护（子树内含托管订阅整棵拒绝）；单条/批量删除、改 URL 均改由网关按先远端后本地处理，远端失败保留本地。同步源对账内部删除使用仓储层 `Feeds.Delete`，不受该保护拦截。
