# 外部进程协议（Unix socket + JSON）

外部插件由宿主拉起后可执行文件，监听宿主指定的 Unix socket。协议版本为 **v1**（`apiVersion: 1`）；它与前端沙箱 postMessage bridge（当前 v2）是两套独立协议，各自演进。

## 连接与鉴权

- socket 路径：`KRSS_PLUGIN_SOCKET`（宿主创建在 `plugins/<id>/plugin.sock`，权限 0600）。
- token：`KRSS_PLUGIN_TOKEN`，**每个请求**都必须带 `X-Krss-Plugin-Token` 头，否则 401。
- 插件 id：`KRSS_PLUGIN_ID`，宿主以此覆盖 `/meta` 里的 `id` 并强制 `builtin=false`。
- 宿主 API 基址：`KRSS_PLUGIN_API`（插件需要回调宿主时使用）。
- 不开 TCP、不监听局域网。

## 端点

| 方法 | 路径 | 作用 |
| --- | --- | --- |
| GET | `/ready` | 就绪探针，200 即就绪 |
| GET | `/meta` | Meta + 扩展点清单 + `apiVersion` |
| GET | `/settings` | 读插件设置 `{"values":{...}}` |
| PUT | `/settings` | 覆盖设置 `{"values":{...}}` |
| POST | `/actions/<actionId>/execute` | 执行动作 |
| POST | `/actions/<actionId>/test` | 动作自测 |
| POST | `/actions/<actionId>/invoke` | 界面直调 |
| POST | `/entry-processors/<id>` | 阅读期处理 |
| POST | `/fetch-classifiers/<id>` | 抓取失败归类 |
| POST | `/decorate` | 正文装饰 |
| POST | `/feed-icon` | 订阅源图标（`{feed}` → `{icon}` / `{error}`；插件声明 `feed-icon` 能力时宿主才问） |
| POST | `/feed-badges` | 订阅图标角标（`{feed: FeedBadgeContext}` → `{badges: [{id,label?,description?,revision?}]}`；插件实现 `FeedBadgeProvider` / 自报 `feed-badges` 能力时宿主才问；id 必须已在 manifest `badges` 声明，label/description/revision 可随订阅动态返回，省略时回落到 manifest 文案；宿主远程客户端兼容旧 SDK/插件返回的 `{badgeIds: [...]}`，等价于仅返回 id 的命中列表） |
| POST | `/readability/match` | 这份原文 URL 是否由本插件抽正文（`{url}` → `{match}`） |
| POST | `/readability/extract` | 抽正文（`{url, body(base64)}` → `{html}` / `{error}`） |
| POST | `/original-site/match` | 这个站点是否由本插件接管（`{url}` → `{match}`） |
| POST | `/original-site/render` | 原文整页转可内嵌文档（`{url, body(base64)}` → `{html}` / `{error}`） |
| POST | `/public` | 匿名公开只读路由转发（`PublicHTTPProvider`；宿主只在插件已启用、已授权 `public:http` 且 `/meta.capabilities` 自报 `public-http` 时调用） |
| POST | `/api` | 需鉴权的对外 API 路由转发（`APIHTTPProvider`；宿主只在插件已启用、已授权 `api:http` 且 `/meta.capabilities` 自报 `api-http` 时调用） |
| POST | `/events` | 宿主事件投递（`EventHandler`；插件在 manifest `events` 订阅后才收到）。请求体 `Event{name, pluginId, payload, occurredAt}`；回 `{}` 或 `{"error": ...}` |
| POST | `/lifecycle` | 生命周期钩子（`LifecycleHandler`；install / upgrade / enable / disable / uninstall）。请求体 `LifecycleEvent{event, pluginId, fromVersion?, toVersion?}`；未实现接口时 SDK 回 `200 {}` no-op，实现后回 `{}` 或 `{"error": ...}` |
| GET | `/ui/<path>` | 插件自带界面资源 |
| GET | `/remote-access` | 远程访问状态快照（`RemoteAccessProvider`；宿主只在插件声明并获授权 `remote.access` 时问） |

`/feed-icon`、`/feed-badges`、`/readability/*`、`/original-site/*`、`/public`、`/api`、`/remote-access` 等扩展点端点是**按能力门控**的：`/meta` 的 `capabilities` 没声明对应项，宿主根本不会发这些 RPC（`remote.go` 先查自报能力 / `CapabilityReporter` 再连 socket），所以没实现这些接口的插件不受影响。`/decorate` 与 `/ui/` 不走这套门控：前者未实现时回空数组，后者由 `ui:custom` 权限和 `UIAssets` 接口共同决定。

`entries.bulk_changed` 汇总事件载荷 `{op, count, source?}`：`op` ∈ `opml_import`（OPML 导入）/ `backup_restore`（备份恢复）/ `sync_source_pull`（同步源拉取，`source=sync_source`，`count` 为本轮新增 + 更新条目数）；同步源拉取路径不逐条投递 `entry.created` / `entry.updated`，仅靠本汇总事件告知订阅者。

SDK `sdk.Serve(ctx, p)` 已实现上述全部路由，插件作者只需要实现 Go 接口。下面给出协议报文，便于非 Go 实现或调试。

## GET /meta

```json
{
  "id": "my-plugin",
  "name": "我的插件",
  "description": "一句话说明",
  "version": "0.0.1",
  "builtin": false,
  "apiVersion": 1,
  "actions": [
    {"actionId": "notify", "label": "发通知", "fields": [
      {"key": "url", "label": "地址", "type": "text", "required": true}
    ]}
  ],
  "sections": [
    {"id": "main", "title": "设置", "fields": []}
  ],
  "entryProcessors": [{"id": "marker"}],
  "fetchClassifiers": [{"id": "rsshub"}],
  "favoriteSources": [{"id": "self", "label": "书签"}],
  "mcpTools": [{"id": "search", "label": "站内检索"}],
  "searchProviders": [{"id": "web", "label": "网页"}],
  "commentProviders": [{"id": "bilibili", "label": "B 站评论", "hosts": ["bilibili.com", "b23.tv"], "sorts": ["hot", "new"]}],
  "capabilities": ["decorator", "feed-icon", "readability", "original-site", "ui"]
}
```

`capabilities` 由 SDK 按插件实际实现的接口自动推导，取值有 `ui`（`UIAssets`）、`decorator`（`RenderDecorator`）、`feed-icon`（`FeedIconProvider`）、`feed-badges`（`FeedBadgeProvider`）、`readability`（`ReadabilityExtractor`）、`original-site`（`OriginalSiteRenderer`）、`remote-access`（`RemoteAccessProvider`）、`public-http`（`PublicHTTPProvider`）、`api-http`（`APIHTTPProvider`）、`comments-provider`（`CommentProvider`）、`favorite-source`（`FavoriteSourceProvider`）等，插件不用手写。

订阅图标角标在 manifest 的 `badges` 段声明，每项为 `{id,label,description,icon?,lifecycle?}`：`label` 与 `description` 必填（悬浮提示的标题与解释，上限 64 / 280 字符）；`lifecycle` 取 `persistent`（默认，持续显示、不消费）或 `oneshot`（一次性：悬浮看过说明后沉底，有新变化再置顶），非法值会被宿主拒绝。动态内容通过 `FeedBadgeProvider.FeedBadges` 返回的 `[]FeedBadgeHit{id,label?,description?,revision?}` 覆盖，宿主按 `label`/`description`/`revision` 或新出现判定新变化并刷新 `badges[].changedAt` 排序；`sync` 角标固定 `oneshot`，`icon`/`view` 固定 `persistent`。

### 收藏来源 / MCP 工具 / 搜索扩展（能力派发）

这三类扩展点走**既有通用能力派发**（`/capabilities/<权限词>`），不另起进程间 RPC；清单来自 `/meta` 对应数组，调用体按载荷里的 `op` 区分动作。能力 key 与权限词同名：

| 能力 key | 权限 | `op` | 载荷 | 响应 |
| --- | --- | --- | --- | --- |
| `favorites.sync` | `favorites.sync` | `pull` | `{op:"pull", sourceId, accountId?, cursor?}` | `{items:[{id,title,url,author,authorUrl,feedTitle,publishedAt,summary,imageUrl,content,meta,stats}], nextCursor, done, truncated?, warnings?}`；失败 `{error:{code,message,retryAfterSeconds}}` |
| `favorites.sync` | `favorites.sync` | `scopes` | `{op:"scopes", sourceId, accountId?}` | `{scopes:[{scopeKey,kind,folder,title,total,hasMore,nextCursor,meta}], complete, warnings?}` |
| `favorites.sync` | `favorites.sync` | `scope_page` | `{op:"scope_page", sourceId, accountId?, scopeKey, cursor?, meta?}` | `{items, nextCursor, hasMore, total, folder, title, meta, warnings?}` |
| `favorites.sync` | `favorites.sync` | `content` | `{op:"content", sourceId, accountId?, itemId, url?}` | `{content, audioUrl, durationSeconds, audioReferer}` |
| `favorites.sync` | `favorites.sync` | `refresh_public_account` | `{op:"refresh_public_account", sourceId, account}` | `{account:{id,source,input,label,name,avatar,uid,routes}}` |
| `favorites.sync` | `favorites.sync` | `fetch_public_account` | `{op:"fetch_public_account", sourceId, account}` | `{items, nextCursor, done, truncated?, warnings?}` |
| `favorites.write` | `favorites.write` | `remove` | `{op:"remove", sourceId, ref:{itemId,url,accountId?,meta?}}` | `{error?}`（空 = 成功） |
| `favorites.write` | `favorites.write` | `parse_public_account` | `{op:"parse_public_account", sourceId, input, label?}` | `{account:{...}}` |
| `mcp.tool` | `mcp.tool` | `call` | `{op:"call", toolId, args}` | `{content:[...], error}` |
| `search.provider` | `search.provider` | `search` | `{op:"search", query}` | `{hits:[{id,title,url,summary,author,sourceLabel}]}` |
| `comments.provider` | `comments.provider` | `list` | `{op:"list", list:{providerId,target:{entryId,url,title,feedId,contentType},sort,cursor,limit}}` | `{page:{items:[{id,rootId,author:{id,name,avatarUrl,profileUrl},content,createdAt,createdAtText,likeCount,likeText,replyCount,repliesCursor}],total,nextCursor,hasMore,sort}}` |
| `comments.provider` | `comments.provider` | `replies` | `{op:"replies", replies:{providerId,target,rootId,sort,cursor,limit}}` | 同上 `{page:...}`；失败回 `{error:{kind,message,retryable}}` |

宿主在调用前先校验插件已启用且已授权对应权限；停用 / 卸载插件后其清单条目不再下发。MCP 工具名在宿主侧加 `<pluginId>.<toolId>` 前缀；搜索命中在条目搜索响应 `providerHits` 字段返回，单个插件失败 / 超时只跳过。

评论来源（`comments.provider`）与收藏来源（`favorites.sync` / `favorites.write`）的失败同样不另起 RPC 错误：能力 handler 一律回 `Go error=nil`，失败归类写进 `payload.error`（评论 `kind` / `message` / `retryable`；收藏 `code` / `message` / `retryAfterSeconds`）；成功 `items` 恒非 null。收藏来源的能力 handler 由 SDK 按实现的接口自动生成（`FavoriteSourceProvider` 必须，`FavoriteScopeProvider` / `FavoriteContentProvider` / `FavoritePublicAccountProvider` 可选），插件无需手写 `CapabilityProvider`。

宿主校验 `apiVersion`；不匹配时拒绝启动该插件（不进入崩溃重启循环）。

### 插件间互调（`/host/invoke`）

通用派发入口 `POST /api/plugins/:id/capabilities/:key` 除内置能力词外，也接受插件自定义命名空间 key，形如 `<pluginId>.<localName>`（两段均匹配 `[A-Za-z0-9][A-Za-z0-9._-]*`，总长 ≤ 64，拒绝冒号 / 斜杠 / 空白 / 控制字符；规则见 [manifest.md](manifest.md#provides-与自定义能力-key)）。插件在 manifest `provides` 声明对外 key，加载期校验自定义 key 必须归属本插件命名空间。

插件 A 调插件 B 的能力走独立通道：

```
POST /api/plugins/<self>/host/invoke
← {"target": "<目标插件 id>", "key": "<目标能力 key>", "payload": <不透明 JSON>,
   "chain"?: {"depth": <已走跳数>, "seen": [<插件 id>, ...]}}
→ {"result": <CapabilityResult>}
```

- **门禁**：调用方必须声明并授权 `plugin.invoke`（未授权 403）；目标插件必须存在且已启用；目标 key 必须在目标 `provides`（兜底 `/meta` 自报）内；宿主再按目标 key 复用目标自己的声明 / 授权门禁。
- **链状态跨跳传递**：互调链状态随每跳请求体 `chain` 传递（SDK `plugin.InteropChain`；宿主 → 插件进程的 socket 派发随 `CapabilityRequest.Chain` 同构透传），深度上限与成环检测在整条链上累积，而不是每跳重新归零。
  - **校验**（宿主 handler `InteropChainContext`）：`depth` 取值 0–5；`seen` 每项 trim 后非空、≤64 字符且匹配 `^[A-Za-z0-9][A-Za-z0-9._-]*$`，去重后 ≤6 条；伪造 / 非法链按 400 拒绝。
  - 旧插件不带 `chain`：按零值（单跳）处理，向后兼容。
- **调用链限制**：链最多 5 跳（第 6 跳 `ErrPluginInteropDepthExceeded`，409）；链路上已出现过的插件再被调判成环（`ErrPluginInteropCycle`，含 A 调 A 自调用，409）；单跳超时 15s；错误链原样保留回传调用方；目标不可达 / 超时 502。
- **SDK**：外部插件经 `Host.InvokePluginCapability(ctx, targetPluginID, key, payload)` 发起（见 [go-api.md](go-api.md#宿主只读数据--凭证--写操作sdkhost)）；链状态从 ctx 读取并随请求体带上；内置插件不走本通道，直接调宿主 service 层同名方法。
- **审计**：每跳互调记一条审计，字段 `time` / `caller` / `target` / `key` / `depth` / `outcome`（`ok` / `rejected` / `error`）/ `reason?` / `payloadBytes?` / `elapsedMs`；内存环缓冲最近 200 条（重启清空）+ 结构化 slog 落 stdout，不进 DB 表。审计不落 payload 内容、headers、token、设置值；错误摘要只取稳定原因码（哨兵归类，不读插件原始错误消息文本）。
- **查询端点**：`GET /api/plugins/:id/interop/audit`（登录态 JWT，鉴权同 `/net/audit`）。可选查询参数：`caller`（缺省取路径 `:id`，即本插件作为调用方）、`target`、`limit`（默认 50，最大 200，与环形缓冲容量一致）。响应 `200 {"entries": [InteropAuditEntry...]}`，空集为 `[]`；未知插件返回空数组；service 不支持审计查询时 503。只回结构化元数据，仍不落 payload / headers / token / 设置值。
- **边界**：旧插件零改动，不实现 `plugin.invoke` 就与该通道完全无关。

## 设置

```json
GET /settings  →  {"values": {"token": "abc"}}
PUT /settings  ←  {"values": {"token": "abc"}}
PUT /settings  →  {"values": {"token": "abc"}}
```

`PUT` 是**整体覆盖**：请求体里没出现的键会被删掉，写完回一份新的全量 `values`。SDK 把设置写到插件目录下的 `settings.json`（0600，先写临时文件再 rename）。外部插件不直接写 Krss 数据库。

`/settings` 这条 RPC 返回的是**原始值**；把敏感字段换成 `***` 是宿主（后端 service 层）在返回给前端时做的，不在这条协议里。

## 远程访问（remote.access）

插件在 manifest 声明 `permissions: ["remote.access"]` 并实现 `plugin.RemoteAccessProvider`（Go：`RemoteAccess(ctx) RemoteAccessStatus`）后，SDK 自动提供 `GET /remote-access` 并在 `/meta` 里自报 `capabilities: [..., "remote-access"]` 与 `remoteAccess: true`。宿主只在**已启用且已授权**时调用，单次超时 1.5s，失败只把该插件降级为 `error`。

```json
{
  "state": "running",
  "message": "隧道已运行",
  "endpoints": [
    { "label": "临时隧道", "url": "https://demo.trycloudflare.com", "kind": "public" }
  ]
}
```

- `state`：`unconfigured` | `starting` | `needs_login` | `running` | `error` | `stopped`（宿主另加 `disabled` / `unauthorized` 两态，不来自插件）。
- `endpoints[].kind`：`public`（公网）| `tailnet`（Tailnet 内）| `login`（登录引导链接，不是 Krss 访问地址）。
- 实现方必须**只读内存快照**、并发安全、不阻塞；**不许**把 token / authKey 等凭据写进 `message` 或 `endpoints`（这些字段会下发到前端）。
- 实现该接口（或宿主注入 `KRSS_PLUGIN_REMOTE_ACCESS=1`）的长驻隧道插件，SDK 与宿主包装进程跳过累计 CPU / 地址空间两项 rlimit（保留 NOFILE / FSIZE / NPROC），macOS 沙箱额外放行回环出站 / 回环入站 / 本地地址绑定，fork 拒绝与文件隔离不变。

## 公开只读路由（public.http）

插件在 manifest 声明 `public:http` 权限与 `publicRoutes`（见 [manifest.md](manifest.md#publicroutes)），并实现 `plugin.PublicHTTPProvider` 后，SDK 自动提供 `POST /public` 并在 `/meta.capabilities` 自报 `"public-http"`。

```json
POST /public
← {
    "method": "GET",
    "path": "/t/abc/json",
    "query": "x=1",
    "headers": {"Accept": "application/json", "Accept-Language": "zh-CN"},
    "baseUrl": "https://krss.example"
  }
→ {
    "status": 200,
    "contentType": "application/json; charset=utf-8",
    "headers": {"Content-Language": "zh-CN"},
    "body": "<base64 或 JSON 数组字节>"
  }
→ {"error": "token expired"}
```

字段说明：

- `method`：只可能是 `GET` 或 `HEAD`；`path` 是去掉公开前缀后的相对路径（以 `/` 开头，已由宿主拒绝 `//`、`.`、`..` 与含 NUL / 反斜杠的形态）；`query` 是原始查询串（不含 `?`）。
- `headers`：只透传白名单 `Accept` / `Accept-Language` / `User-Agent` / `If-None-Match` / `If-Modified-Since`（值 ≤ 512 字节）；Cookie、Authorization、X-Forwarded-* 等一律不转给插件。
- `baseUrl`：宿主按当前请求推导的对外 origin（如 `https://krss.example`，无尾斜杠），供插件拼完整分享链接；推导不出时为空串。
- 响应：`status` 为空/0 按 200；必须为合法 HTTP 状态码（100–599）；`contentType` 为空时回落 `text/plain; charset=utf-8`；`headers` 仅允许 `Content-Language`；`body` ≤ 4 MiB（超限宿主按 502 处理）。
- 宿主侧统一行为：仅 `GET`/`HEAD`（其它方法 405 + `Allow: GET, HEAD`）；安全头固定覆盖（`Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'`、`X-Content-Type-Options: nosniff`、`Referrer-Policy: no-referrer`、`X-Robots-Tag: noindex, nofollow`、`Cache-Control: no-store`）；HEAD 返回同头但不写 body。
- 限额与错误：单次超时 10s；令牌桶限流按「插件 id + 客户端 IP（只认 RemoteAddr，不信 X-Forwarded-For）」60 次/分钟、突发 20，超限 429 + `Retry-After`；插件不存在 / 停用 404，未授权 `public:http` 403，未实现 `PublicHTTPProvider` / 自报无 `public-http` 501，插件报错、超时或响应超限 502。

SDK 的 `sdk.Host` 提供只读数据 helper（见下），外部插件用 `sdk.NewHost()` 读取宿主数据；`ServePublic` 的请求/响应结构与 `plugin.PublicHTTPRequest` / `PublicHTTPResponse` 一致。

## 需鉴权的 API 路由（api.http）

插件在 manifest 声明 `api:http` 权限与 `apiRoutes`（见 [manifest.md](manifest.md#apiroutes)），并实现 `plugin.APIHTTPProvider` 后，SDK 自动提供 `POST /api` 并在 `/meta.capabilities` 自报 `"api-http"`。用于 Google Reader API、Fever API 等第三方客户端协议；与 `public:http` 的区别是放行全部 HTTP 方法、透传 `Authorization` / `Cookie` 等请求头，鉴权由插件自行完成。

```json
POST /api
← {
    "prefix": "/api/greader.php",
    "method": "POST",
    "path": "/accounts/ClientLogin",
    "query": "x=1",
    "headers": {"Authorization": "Basic ...", "Content-Type": "application/x-www-form-urlencoded", "Cookie": "a=b; c=d"},
    "body": "<base64 或 JSON 数组字节>",
    "baseUrl": "https://krss.example"
  }
→ {
    "status": 200,
    "contentType": "application/json; charset=utf-8",
    "headers": {"WWW-Authenticate": "Basic realm=\"Krss\""},
    "body": "<base64 或 JSON 数组字节>"
  }
→ {"error": "..."}
```

字段说明：

- `prefix`：命中的规范化 API 前缀（最长前缀匹配）；`path` 是去掉该前缀后的相对路径（以 `/` 开头；前缀本身为 `/`）。
- `method`：`GET` / `HEAD` / `POST` / `PUT` / `PATCH` / `DELETE` / `OPTIONS`；其它方法 404。
- `headers`：除逐跳头、`Host`、`Content-Length` 外全部端到端转发（同名多值用 `, ` 拼接，Cookie 用 `; ` 拼接）；最多 48 个头 / 总 16KiB / 单值 4KiB，超限 431。
- `body`：最多 2MiB，超限 413。`baseUrl` 同 `public` 请求。
- 响应：`status` 为空/0 按 200；`contentType` 为空回落 `text/plain; charset=utf-8`；响应头只透传白名单 `Content-Type` / `Content-Language` / `WWW-Authenticate` / `X-Reader-Google-Bad-Token` / `Location` / `Retry-After`（单值 ≤ 2KiB，不含 CR/LF）；`body` ≤ 16MiB，超限或插件报错 / 超时 502；`HEAD` 返回同头不写 body。安全头由宿主强制覆盖（同 `public`：CSP `default-src 'none'`、`X-Content-Type-Options: nosniff`、`Referrer-Policy: no-referrer`、`X-Robots-Tag: noindex, nofollow`、`Cache-Control: no-store`）。
- 限额与错误：单次超时 30s；令牌桶限流按「插件 id + 客户端 host（只认 RemoteAddr）」1200 次/分钟、突发 240，超限 429 + `Retry-After`；插件不存在 404，停用 404，未授权 `api:http` 403，未实现 `APIHTTPProvider` / 自报无 `api-http` 501，非法路径 400。


## 插件自有数据（回调宿主）

插件进程通过 `KRSS_PLUGIN_API` 基址回调宿主读写自己的键值；注入的 token 只放行 `/api/plugins/<自己>/data/*`，别人的 collection 连路径都拼不出来。

| 方法 | 路径 | 作用 |
| --- | --- | --- |
| GET | `/api/plugins/:id/data/:collection?entryId=&prefix=&limit=` | 列该 collection 的键值（`?prefix=` 前缀过滤，`?limit=` 缺省 200、上限 1000） |
| GET | `/api/plugins/:id/data/:collection/:key?entryId=` | 读单个键 |
| PUT | `/api/plugins/:id/data/:collection/:key?entryId=` | 写 / 覆盖一个键 |
| DELETE | `/api/plugins/:id/data/:collection/:key?entryId=` | 删单个键（不存在算成功） |
| DELETE | `/api/plugins/:id/data/:collection?entryId=` | 删整个 collection（只清当前作用域） |

- `entryId` 缺省 / 0 = 插件级作用域；非 0 = 条目级作用域。条目之间数据隔离：列、删 collection、删键都只作用于当前条目，条目 A 读不到条目 B 写的键；不带 `entryId` 的旧调用行为零变化。非数字 / 负数回 400。
- 响应：读单键 `{"key": "...", "value": "..."}`；列键值 `{"values": {"k": "v"}}`；写 / 删成功 200 / 204。
- 停用插件 409，未知插件 404；值 ≤ 256KB，键 ≤ 200 字节，每插件键数有配额。

## 宿主只读数据 API（插件 token 域）

插件进程用 `X-Krss-Plugin-Token` 回调宿主的通用只读数据端点，路径形如 `/api/plugins/<自己>/host/*`；中间件只放行自己的插件 id，首段为 `feeds` / `folders` / `filters` / `entries` / `credentials` / `themes` / `semantic-search` / `embedding-status` 的路径及其子路径（只读端点用固定尾段，写操作走子路径），其余路径仍要登录态 JWT。每个端点都校验插件已启用且用户已授予对应权限：

| 方法 | 路径 | 所需权限 | 返回 |
| --- | --- | --- | --- |
| GET | `/api/plugins/:id/host/feeds` | `feeds:read` | `{"feeds":[{"id","title","url","siteUrl","folderId","type","sourceType","iconPath?","lastFetchedAt?"}]}` |
| GET | `/api/plugins/:id/host/folders` | `feeds:read` | `{"folders":[{"id","name","parentId"}]}` |
| GET | `/api/plugins/:id/host/filters` | `filters:read` | `{"filters":[{"id","name","kind","enabled"}]}`（`kind`: `view` 智能文件夹 / `rule` 规则） |
| GET | `/api/plugins/:id/host/entries` | `entries:read`（`content` / `fullContent` 需 `entries:full`） | `{"entries":[{"id","feedId","feedTitle","title","url","author","read","starred","publishedAt","createdAt","updatedAt","summary","content?"}],"total":123}` |
| GET | `/api/plugins/:id/host/stats` | `entries:read` | `{"totalUnread":123,"feedUnread":{"<feedId>":1},"folderUnread":{"<folderId>":2},"starred":4}`（文件夹含子孙子树递归计数） |
| GET | `/api/plugins/:id/host/entry-ids?unread=true|false&starred=true` | `entries:read` | `{"ids":["1","2"]}`，按条目 ID 升序；`unread` 缺省不限已读状态，`starred=true` 仅星标 |
| GET | `/api/plugins/:id/host/semantic-search?q=&limit=20&offset=&feedId=&unreadOnly=true&starredOnly=true` | `entries:read` | `{"query","mode":"semantic|keyword","fallback?":"keyword","fallbackReason?","total","hits":[{"entry":{宿主条目字段},"score"}]}`；未配置 / 未就绪 / 失败自动回退关键词，`fallbackReason` 为原因码（`not_configured` / `empty` / `stale` / `invalid_config` / `error` / `unavailable`），关键词命中 `score` 省略 |
| GET | `/api/plugins/:id/host/entries/:entryId/similar?limit=10` | `entries:read` | `{"entryId","hits":[{"entry","score"}]}`（不含自身）；语义检索未配置 / 不可用返回 503（错误信息含「语义检索不可用」） |
| GET | `/api/plugins/:id/host/embedding-status` | `entries:read` | `{"configured","ready","source?","providerName?","model?","dim","embedded","failed","pending","limitReached","needsRebuild","running","scopeDays","maxEntries","reason?","message?"}`；只读，不暴露重建 / 回填 |
| GET | `/api/plugins/:id/host/themes` | `theme:read` | `{"themes":[{"id","name","mode","builtin"}]}` |
| GET | `/api/plugins/:id/host/themes/:themeId` | `theme:read` | 主题详情 `{id,name,mode,builtin,detail}` |
| DELETE | `/api/plugins/:id/host/themes/:themeId` | `theme.write` | 204；内置主题删除 403 |

`host/entries` 的查询参数（六个目标必须且只能给一个）：

- `view=article|picture|notification|social|video|podcast|recommended`：与宿主内容视图同口径；`recommended` 走推荐服务，推荐服务不可用时明确返回 503。
- `folderId=<id>`：范围 = 该文件夹整棵子树（含自身与后代文件夹）。
- `filterId=<id>`：只接受 `filters.kind = view` 的智能文件夹；规则 id 返回 404。
- `feedIds=1,2,3`：可重复或逗号分隔，最多 100 个；已删除 / 查不到的订阅跳过；结果跨订阅去重后按发布时间倒序（同刻按 id 倒序，无时间排最后）。
- `all=true`：全部条目（按后续筛选条件过滤，默认发布时间倒序）。
- `entryIds=1,2,3`：按条目 ID 精确取（可重复或逗号分隔，最多 100 个，保持请求顺序，缺失忽略）；与 `q` / `unread` / `starred` / `before` / `after` / `beforeId` / `afterId` / `sort` 互斥。

额外筛选与排序：

- `fullContent=true`：`entries:full` 时返回不截断正文（含可读正文优先）；未授权时忽略并保持摘要截断口径。
- `beforeId=<id>` / `afterId=<id>`：按条目 ID 范围过滤（不含边界）；`sort=id_asc|id_desc`：按条目 ID 升序 / 降序；缺省仍按发布时间倒序。
- `total`：与筛选条件同口径的命中总数（不随 `offset` / `limit` 变化；`recommended` 视图总数为 0）。

可叠加的组合筛选（缺省 = 不限；与上面的目标条件 AND 组合）：

- `unread=true|false`：`true` 仅未读，`false` 仅已读；不带 = 不限已读状态。
- `starred=true`：仅取已星标条目。
- `q=<关键词>`：标题 / 正文 / 作者 / 链接检索；**仅支持全局视图或单个订阅范围**，文件夹 / 规则 / 多订阅 / 推荐范围带关键词返回 400。
- `before=<RFC3339>`：只取发布时间早于该时刻的条目。
- `after=<RFC3339>`：只取发布时间晚于该时刻的条目（与 `before` 组成区间）。
- `offset=<n>`：分页偏移，缺省 0。
- `limit`：默认 50，上限 100；必须是正整数。

响应字段：`summary` 为纯文本（HTML 去标签后截断 300 字符，超出加 `…`）；`read` / `starred` 为条目已读 / 星标状态；`content` 仅在已授予 `entries:full` 时下发（优先可读正文，否则原始正文，不截断）；`publishedAt` 为 UTC RFC3339。不返回任何凭证、代理配置、正文以外的订阅私有字段。

错误：插件不存在 404；停用 / 未授权对应权限 403；目标文件夹 / 视图不存在 404；参数非法（目标缺失/冲突、未知视图、非法 id、超 100 个订阅、关键词范围受限）400；推荐/数据服务不可用 503。SDK `sdk.Host` 提供 `HostFeeds/HostFolders/HostFilters/HostEntries` 客户端 helper。

## 宿主站点凭证读写（插件 token 域）

与前端登录态凭证接口同一凭证层（规范键 `site.<site>.credentials`，JSON 字段表 `{field: value}`，同站点跨插件共享），插件进程凭 token 直接读写自己声明过的站点：

| 方法 | 路径 | 所需权限 | 返回 |
| --- | --- | --- | --- |
| GET | `/api/plugins/:id/host/credentials?site=<site>` | `credentials` | `{"values":{field: value}}`；未配置返回空表 |
| PUT | `/api/plugins/:id/host/credentials?site=<site>` | `credentials` | `{"values":{field: value}}`；请求体 `{"values":{field: value}}`，空值字段删除 |

门禁：插件存在且已启用、已授予 `credentials` 权限、站点在 manifest `credentialSites` 声明内；未声明站点读取返回空、写入返回 403（与既有 `PluginCredentials` 语义一致）。插件不存在 404；停用 / 未授权 403。

## 宿主写操作 API（插件 token 域）

各写操作复用宿主既有业务服务，不复制业务逻辑；统一校验插件已启用 + 对应权限已授予。ID 一律用 JSON 字符串传，避免大整数精度丢失。

| 方法 | 路径 | 所需权限 |
| --- | --- | --- |
| POST | `/api/plugins/:id/host/entries/:entryId/read` | `entries:write`（body `{"read":bool}`） |
| POST | `/api/plugins/:id/host/entries/:entryId/starred` | `entries:write`（body `{"starred":bool}`） |
| POST | `/api/plugins/:id/host/entries/state` | `entries:write`（body `{"ids":["1","2"],"read":true,"starred":false}`；`read` / `starred` 至少给一个，IDs 去重后 1..500 个，缺失 ID 忽略；返回 `{"updated":2}`） |
| POST | `/api/plugins/:id/host/entries/mark-all-read` | `entries:write`（body `{"feedId?":"1","folderId?":"2","before?":"RFC3339"}`；`feedId` / `folderId` 不能同时给，均为空 = 全部订阅；`before` 按发布时间上界；默认排除 muted / folded） |
| POST | `/api/plugins/:id/host/feeds` | `feeds:write`（body `HostFeedInput`，返回创建后的订阅） |
| PUT | `/api/plugins/:id/host/feeds/:feedId` | `feeds:write`（body `HostFeedUpdate`，nil 字段不改） |
| POST | `/api/plugins/:id/host/feeds/:feedId/move` | `feeds:write`（body `{"folderId":""}`，空串 = 根目录） |
| DELETE | `/api/plugins/:id/host/feeds/:feedId` | `feeds:write` |
| POST | `/api/plugins/:id/host/folders` | `folders:write`（body `HostFolderInput`，返回创建后的文件夹） |
| PUT | `/api/plugins/:id/host/folders/:folderId` | `folders:write`（body `HostFolderUpdate`，nil 字段不改） |
| POST | `/api/plugins/:id/host/folders/:folderId/move` | `folders:write`（body `{"parentId":""}`，空串 = 根目录） |
| DELETE | `/api/plugins/:id/host/folders/:folderId` | `folders:write` |
| POST | `/api/plugins/:id/host/filters` | `filters:write`（body `HostFilterInput`，返回创建后的规则） |
| PUT | `/api/plugins/:id/host/filters/:filterId` | `filters:write`（body `HostFilterInput`） |
| POST | `/api/plugins/:id/host/filters/:filterId/toggle` | `filters:write`（body `{"enabled":bool}`） |
| DELETE | `/api/plugins/:id/host/filters/:filterId?revert=true\|false` | `filters:write`（`revert=true` 撤销规则已施加到条目上的动作） |

错误：插件不存在 404；停用 / 未授权对应权限 403；目标条目 / 订阅 / 文件夹 / 规则不存在 404；参数非法（非法 id、字段冲突等）400；宿主写服务暂不可用 503。请求体类型与 SDK 客户端方法见 [go-api.md](go-api.md) 的「宿主写操作」。

## 授权对照（前端 ↔ 宿主）

`GET /api/plugins/:id/grants` 返回一个插件的「声明 vs 已授权」对照；`PUT /api/plugins/:id/grants` 整份替换授权。形状向后兼容：旧客户端忽略新增字段，旧请求体只带 `capabilities` / `hosts` 也能跑。

GET 200 字段：既有 `declared` / `granted` / `hostsDeclared` / `hostsGranted` / `unknownCapabilities` / `sources`；新增：

- `replacesDeclared`：声明的已知可替换设施（申请，未授权不生效）。
- `replacesGranted`：已授权的可替换设施。
- `unknownReplaces`：声明里不在宿主词表内的词（面板标未知、禁授权）。
- `replacesConflicts`：可替换设施目标 → 声明它的插件 id 列表（含本插件）；同一目标被多个插件声明时前端标冲突。
- `sources` 的 key 除 `capability:<词>`、`host:<域名>` 外，新增 `replace:<目标>`。

PUT body：`{"capabilities": [], "hosts": [], "replaces": []}`。只能给 manifest 声明过的项，越出声明（含未知 / 未声明的 replace 目标）后端 400；内置插件不接受逐条授权（409）。`replaces` 即授权 `core.readability` 这类替换设施；**未授权的 replaces 不接管任何设施**，未声明 replaces 的既有插件行为不变。门禁同时覆盖正文抽取与 `original-site` 渲染两条阅读链路：未授权 `core.readability` 的插件在两条链路都不被询问。

## 动作

`POST /actions/<id>/execute`

```json
← {"Filter": {...}, "Feed": {...}, "Entry": {...}, "Config": {"note": "hi"}}
→ {}
→ {"error": "地址没填"}
```

`ActionRequest` 的四个字段没有 json tag，宿主发出的键就是 Go 字段名（首字母大写）；`encoding/json` 解字段名不区分大小写，所以手写小写的 `filter`/`feed`/`entry`/`config` 也认。插件回了 `{"error": "..."}` 就等于执行失败，宿主按插件报错处理。

`POST /actions/<id>/test`：请求体 `{}`，成功 `{}`，失败 `{"error":"..."}`。

`POST /actions/<id>/invoke`（界面直调）：

```json
← {
    "surface": "entry.contextmenu",
    "selection": {"entryIds": ["2124014887091834880"], "feedIds": []},
    "config": {"text": "..."},
    "entries": [...],
    "feeds": [...],
    "filter": {...},
    "baseUrl": "https://krss.example"
  }
→ {"message": "已导出", "level": "success", "refresh": ["entries"], "files": [
    {"filename": "krss/2026-11-21 标题.md", "content": "...", "mime": "text/markdown"}
  ]}
```

`InvokeResult` 字段：`kind` / `payload` / `message` / `level` / `refresh` / `files` 之外，新增可选 `errorCode`（`json:"errorCode,omitempty"`），SDK 常量 `plugin.ErrorCode*`、集合 `plugin.ErrorCodes` 与校验 `plugin.ValidErrorCode`：

| `errorCode` | 含义 | 前端恢复引导 |
| --- | --- | --- |
| `not_configured` | 插件缺配置（缺地址 / Token 等） | 引导去设置补齐 |
| `auth_expired` | 授权 / 凭证过期 | 引导去授权 / 站点凭证 |
| `rate_limited` | 上游限流 | 提示稍后重试 |
| `upstream_error` | 上游出错 / 网络错误 | 提示可重试 |

- `errorCode` 与 `message` 并存：`message` 仍是兜底展示文案，前端按 code 决定是否给直达入口。
- **兼容**：旧插件不带 `errorCode`，行为完全不变；未知 code 前端忽略、保持原 `message` 展示，不报错。

**`navigate`（可选宿主跳转）**：`InvokeResult` 另带可选 `navigate`（`json:"navigate,omitempty"`），形状 `{viewId?, entryId?, settings?}`（SDK `plugin.NavigateTarget`，归一化 `plugin.NormalizeNavigateTarget`：去空白、截长 200 字符、丢弃空目标，三类都空 ⇒ nil）：

- `viewId`：切到本插件自己注册的视图。宿主先做归属校验：`viewId` 必须是本插件在注册表里声明过的视图（后端 `registryOwnsView`），越权 / 未知视图丢弃该项；`entryId` 不做归属校验，宿主按存在性回落。
- `entryId`：打开指定条目。
- `settings`：`true` 时打开宿主设置弹窗的插件标签页。
- 声明式动作 / 面板结果不带沙箱 iframe，导航直接走本回执通道（不经 bridge `plugin:navigate` 报文）；bridge 沙箱页的导航仍是既有 `krss.navigate` 通道，见 [ui.md](ui.md#界面与导航ui--navigate)。

注意：条目/订阅 id 是 19 位整数，宿主一律用 **JSON 字符串**传，避免 JavaScript 精度丢失；SDK 的 `Selection.UnmarshalJSON` 也兼容数字形式。`selection` 字段可含 `entryIds`、`feedIds`、`filterId`、`folderId`、`viewId`、`textRange`（`folder.contextmenu` 填 `folderId`，`filter.contextmenu` 填 `filterId`）。

`baseUrl` 是当前请求推导出的对外 origin（宿主按 Host / 代理头注入，无尾斜杠；推导不出为空串），插件用它拼完整公开链接，不是用户输入。`InvokeResult` 的 `kind: "dialog"` 结果载荷（`payload`）支持可选 `copy` 字符串：有值时宿主在对话框渲染「复制」按钮（复制该文本），无值时与旧行为一致。

`InvokeResult` 的 `kind: "pageModal"` 是通用富页面模态框：`payload` 为 `{ "title": string, "page": string, "size"?: "sm"|"md"|"lg", "context"?: object }`。宿主在 App 顶层用插件模态框（桌面居中 / 移动底部抽屉）加载 `/api/plugins/<id>/ui/<page>` 沙箱页面，并把 `context` 原样经 `host:init.context` 注入；`page` 必须是插件 `ui/` 目录下的安全相对路径（禁止绝对路径、`..`、反斜杠与协议）。页面用 `krss.close()` 请求宿主关闭模态框。适合右键菜单等「一点就卸载」的触发器：模态框挂在全局容器，不随菜单卸载。

### 声明式宿主 UI（`formModal` / `linkResult` / `panel`）

插件不交付 HTML/JS，只返回纯 JSON 声明；宿主用 HeroUI 原生控件渲染（宿主层按通用规则解析，不写插件 id 特判）。所有文案字段 `Text` 支持字面量或 `{"$t":"key"}`（按请求 `lang` 解析），一律按纯文本渲染。

**`kind: "formModal"`**：动态表单模态框，`payload` 为 `FormSpec`：

```json
{
  "title": "分享文件夹「技术」",
  "description": "生成只读分享链接",
  "icon": "share2",
  "size": "md",
  "fields": [
    {
      "key": "target",
      "type": "select",
      "label": "分享目标",
      "required": true,
      "default": "",
      "exclusiveGroup": "target",
      "sections": [
        {"id": "views", "label": "内容视图", "options": [{"value": "view:article", "label": "文章视图"}]},
        {"id": "folders", "label": "订阅文件夹", "options": [{"value": "folder:7", "label": "技术", "depth": 0}]}
      ]
    },
    {
      "key": "feeds",
      "type": "multiSelect",
      "label": "或按订阅分享",
      "exclusiveGroup": "target",
      "searchable": true,
      "options": [{"value": "1", "label": "少数派"}]
    },
    {"key": "expiryDays", "type": "select", "label": "有效期", "default": "7", "options": [{"value": "7", "label": "7 天"}]},
    {"key": "webEnabled", "type": "switch", "label": "开放网页版", "default": true}
  ],
  "rules": [{"type": "anyOf", "keys": ["target", "feeds"], "message": "请选择分享目标或至少一个订阅"}],
  "submit": {"action": "createLink", "label": "生成链接", "surface": "settings.section", "params": {"targetType": "folder"}},
  "cancelLabel": "取消"
}
```

- 字段 `type` 仅支持 `select` / `multiSelect` / `switch` / `text` / `textarea` / `number` / `url`；`select` / `multiSelect` 必须且只能给 `options` 或 `sections` 之一，`value` 非空且不重复；`default` 形状随类型（`switch`: bool、`multiSelect`: string[]、其它: string）且必须是合法选项值。
- `exclusiveGroup`：同组字段互斥，某一个拿到非空值会清空同组其它字段（例如「选文件夹」与「多选订阅」二选一）。
- `rules`：`anyOf`（keys 至少一项非空）/ `allOf`（keys 全部非空），失败时标红相关字段并展示 `message`；`required` 字段单独必填校验。
- 宿主在 App 顶层用 `PluginModal` 渲染（不随右键菜单卸载）；不通过校验不发请求；提交时调用 `submit.action`，`surface` 缺省沿用本次触发挂点（跨挂点声明时 selection 置空），`params` = `submit.params` 打底 + 各字段值（`switch` 还原 bool、`multiSelect` 还原 string[]）。提交失败保留输入并给行内错误 + 重试；提交成功关闭表单并按结果 `kind` 继续展示（常见为 `linkResult`）。

**`kind: "linkResult"`**：宿主链接结果模态框，`payload` 为 `LinkResultSpec`：

```json
{
  "title": "分享链接已生成",
  "description": "可选说明",
  "icon": "link",
  "size": "md",
  "items": [
    {"label": "网页", "url": "https://krss.example/share/abc", "open": true, "hint": "可选"},
    {"label": "JSON", "url": "/share/abc/json"}
  ],
  "note": "可选脚注",
  "doneLabel": "完成"
}
```

- 每条 `label` + `url` 由宿主渲染成只读输入框 + 复制按钮（`copyToClipboard`，带已复制反馈）；`open: true` 时仅在 URL 是绝对 `http://` / `https://` 才额外显示打开按钮（`window.open(..., "_blank", "noopener,noreferrer")`）。
- URL 白名单：仅 `http://` / `https://` 或宿主相对路径（单 `/` 开头，禁止 `//host`、`\`、控制字符、超长），不合法时整份 `linkResult` 判非法、宿主回落通用结果提示。

**`kind: "panel"`**：宿主声明式内嵌面板，需配合 `settings.section`、`feed.edit` 或 `folder.edit` 贡献项声明 `"panel": true` + `"action"`（`panel` 与 `page` 互斥；`folder.edit` 只接受 `panel`）；在设置卡片 / 订阅编辑 / 文件夹编辑的「来自插件」区里由宿主直接渲染 HeroUI 原生控件（无 iframe；设置页整页只走设置抽屉一层滚动），按贡献 `order` 排序；面板动作结果可带 `refresh: ["decorations"]` 通知宿主失效条目装饰缓存。`payload` 为 `PanelSpec`：

```json
{
  "sections": [
    {
      "type": "form",
      "title": "新建分享",
      "description": "可选说明",
      "fields": [/* 同 FormSpec.fields */],
      "rules": [/* 同 FormSpec.rules */],
      "submit": {"action": "createLink", "label": "生成链接", "surface": "settings.section"}
    },
    {
      "type": "info",
      "title": "连接信息",
      "description": "在第三方阅读器中填入下面地址与密码",
      "groups": [
        {
          "title": "Google Reader API",
          "description": "支持 Reeder / NetNewsWire 等",
          "badges": [{"label": "已启用", "tone": "success"}],
          "items": [
            {"key": "url", "label": "服务器地址", "value": "https://krss.example/reader", "mono": true, "copyable": true, "hint": "可选说明"},
            {"key": "password", "label": "专用密码", "value": "abcd...", "mono": true, "copyable": true}
          ]
        }
      ],
      "actions": [
        {"id": "rotate", "action": "rotatePassword", "label": "重新生成密码", "style": "danger", "surface": "settings.section", "confirm": "旧密码会立即失效。", "confirmLabel": "重新生成", "cancelLabel": "取消"}
      ]
    },
    {
      "type": "tabs",
      "tabs": [
        {
          "key": "fever",
          "title": "Fever API",
          "sections": [
            {
              "type": "info",
              "groups": [
                {
                  "key": "fever",
                  "title": "Fever API 配置",
                  "items": [
                    {"key": "url", "label": "服务器地址", "value": "https://krss.example/fever/", "mono": true, "copyable": true}
                  ],
                  "fields": [
                    {"key": "feverUsername", "type": "text", "label": "用户名", "default": "krss", "required": true, "copyable": true},
                    {"key": "feverPassword", "type": "text", "label": "密码", "default": "abcd...", "required": true, "copyable": true}
                  ],
                  "submit": {"action": "saveSettings", "label": "保存 Fever API 设置", "style": "primary", "surface": "settings.section"},
                  "toggle": {"key": "feverEnabled", "label": "启用 Fever API", "checked": true, "action": {"action": "saveSettings", "surface": "settings.section"}}
                }
              ]
            }
          ]
        },
        {
          "key": "greader",
          "title": "Google Reader API",
          "sections": [/* 同 info 等子段，不能嵌套 tabs */]
        }
      ]
    },
    {
      "type": "linkList",
      "title": "已有链接",
      "count": "2 条",
      "emptyTitle": "还没有分享链接",
      "emptyDescription": "可选空态说明",
      "rows": [
        {
          "key": "abc123",
          "title": "技术",
          "badges": [{"label": "文件夹", "tone": "neutral"}, {"label": "有效", "tone": "success"}],
          "meta": ["创建于 2026-12-29 10:00", "7 天后过期"],
          "links": [{"label": "JSON", "url": "/share/abc123/json"}],
          "actions": [
            {
              "id": "revoke",
              "action": "revokeLink",
              "label": "撤销",
              "style": "danger",
              "surface": "settings.section",
              "params": {"id": "abc123"},
              "confirm": "撤销后该公开链接立即失效。",
              "confirmLabel": "确认撤销",
              "cancelLabel": "取消"
            }
          ]
        }
      ]
    }
  ],
  "refresh": {"action": "settingsPanel", "label": "刷新", "surface": "settings.section"}
}
```

- 面板首次挂载调贡献的 `action` 拉 `PanelSpec`（`kind` 必须为 `panel`）；加载中显示骨架，失败给行内错误 + 重试；`refresh` 缺省回退贡献 `action`，表单提交成功 / 行内动作成功 / 点刷新都按 `refresh` 重拉面板并刷新表单初值。`refresh.params` 可带固定参数。
- `linkList.rows` 的 `badges[].tone` 仅 `neutral` / `info` / `success` / `warning` / `danger`；`links` 与 `linkResult.items` 同 URL 校验/复制/打开规则；`actions` 走同一 `invoke` 门禁，声明 `confirm` 时宿主先显示两段式确认条（取消/确认），失败保留列表并给行内错误；`disabled: true` 渲染成不可点、不调插件动作。
- `info` 段用于连接地址、凭据、运行状态等只读信息：`groups` 最多 16 组、每组 `items` 最多 24 条，`value` ≤ 4096 字符（纯文本，不解析 HTML / 链接）、`hint` ≤ 512 字符，`key` 整段全局唯一；`mono` 用等宽数字排版，`copyable` 显示复制按钮并带已复制反馈；组级 `badges` 复用 `linkList.rows.badges` 的 tone；组级 `toggle`（`key`、`checked`、`action`、可选 `label`）在分组标题行右侧渲染开关，切换时调用 `action` 并把 `{ [toggle.key]: 新状态 }` 合并进 `action.params`（开关 `key` 同样占用整段唯一 `key`）；`checked=false` 时该组只渲染标题与开关，其下描述、`items` 与动作全部折叠隐藏。组级 `actions` 与段级 `actions` 各自最多 4 条，走与 `linkList.rows.actions` 相同的 invoke 门禁与两段式确认，可带 `confirm` / `confirmLabel` / `cancelLabel`，组级动作只在分组展开时显示。文本禁止 C0/C1 控制字符。
- `tabs` 段渲染为设置页风格的分段切换式标签页（HeroUI Tabs，受控选中第一个标签）：`tabs` 最多 8 个，`key` 在段内唯一、`title` 必填，每个标签的自有 `sections` 非空且最多 16 段；标签内允许 `form` / `linkList` / `info`，**不允许再嵌套 `tabs`**。未选中的标签面板用 `inert` + `hidden` 隐藏但保持挂载（切换标签不丢未保存输入）；字段 `key` 在同一 `info` 段内唯一，宿主表单控件 DOM `id` 按 `DeclarativeFields` 实例命名空间生成，跨标签复用相同 `field.key` 也不会撞 id / label 关联。
- `info` 分组的 `fields` + `submit` 用于在分组内直接编辑并保存字段：`fields` 复用 `FormSpec.fields` 的校验/控件/互斥规则（1–64 个、必须与 `submit` 成对出现），`submit` 是保存动作（`params` 同样由 `submit.params` 打底 + 字段值还原，`surface` 缺省沿用当前挂点），渲染在分组 `items` 下方、随组级 `toggle` 一起折叠；保存成功按面板 `refresh` 重拉，字段默认值变化后表单重挂并回填新值。`Field` 的 `copyable: true` 仅允许 `text` / `textarea` / `url`，在输入框旁显示复制按钮（复制当前输入值，含未保存修改，带已复制反馈）；分组至少要有 `items` 或 `fields` 之一。
- 数量与安全边界（超出整份判非法）：表单最多 64 字段、选项最多 2000、规则最多 32；面板最多 16 段、列表行最多 500、每行链接/动作各 8 条、info 每组最多 24 项 / 组级与段级动作各最多 4 条，分组开关最多 1 个、每份链接结果最多 20 条；`params` 仅纯 JSON（深度 ≤ 8、数组 ≤ 200、字符串 ≤ 4096）。动作/图标/表面标识仅收安全字符，禁止 HTML/脚本/内联样式。

> `pageModal` 仍保留兼容（见上）；新插件优先用上述声明式能力，不再为配置/结果弹框或设置面板交付自绘 iframe。`pageModal` 的兼容路径不要求 `ui:custom` 之外的额外开关，但新建插件不再需要 `ui:custom`。
## 扫码登录（qr 动作）

`result: "qr"` 的动作走通用扫码协议（契约 v2 §4.4，详见 [通用化-契约-v2.md](通用化-契约-v2.md) §7）：

- 首动作返回 `{ "kind": "qr", "payload": { "image", "expiresAt", "poll": { "actionId", "params", "intervalMs" }, "statusMap" } }`；
- 宿主按 `poll.actionId` 轮询，轮询结果 `{ "status", "message", "redirect", "credentials": { "site", "values" } }`；`success` 时宿主把 `credentials.values` 落到站点凭证库（规范键 `site.<site>.credentials` 的字段表 `{field: value}`，字段名通用、跨插件共享）；
- 动作在 `settings.schema` 上用 `loginSite` 标注登录站点；宿主 `GET /api/plugins/login-actions` 据此把登录入口下发给收藏页，宿主不做站点特判。

## 阅读期处理

`POST /entry-processors/<id>`

```json
← {"feed": {...}, "entry": {...}}
→ {"entry": {...}}
→ {"error": "..."}
```

## 抓取失败归类

`POST /fetch-classifiers/<id>`

```json
← {"feed": {...}, "statusCode": 403, "bodyHead": "<base64>", "error": "..."}
→ {"message": "需要登录或验证码"}
```

`bodyHead` 是 base64 编码的响应体前若干字节。

## 正文装饰

`POST /decorate`

```json
← {"entry": {...}, "text": "纯文本正文"}
→ {"decorations": [
    {"id": "d1", "start": 5, "end": 8, "style": "highlight", "color": "#ff0", "data": {}}
  ]}
```

`start/end` 是纯文本 rune 下标。宿主校验越界并回填 `data["text"]`。

## 流水线阶段与扩展 Provider

流水线阶段（`fetch.request` / `fetch.response` / `extract` / `rank`）与扩展 Provider（`summary` / `quality` / `classify` / `asr` / `theme` / `notify`）都走通用能力派发入口 `POST /capabilities/<key>`：请求体 `CapabilityRequest{payload}`，响应 `CapabilityResult{payload, errorCode?}`。

- 流水线阶段 key 为 `pipeline.<stage>`；请求 / 响应载荷是 `PipelineContext`（`feed` / `entry` / `payload` 及阶段回填字段）。宿主逐阶段调度，超时 / 错误隔离。
- Provider 类别 key 与权限词同名（`summary.generate` / `quality.judge` / `classify.tag` / `asr.transcribe` / `theme.write` / `notify.send`）；请求载荷是对应 `*Request` JSON，响应反序列化 `*Response`。宿主只调用当前选中且已授权的 Provider，未选中 / 失败回落内置逻辑。
- `CapabilityResult.errorCode` 是派发链上的附加引导码，只取四码名单（`plugin.ValidErrorCode`）；它不替代契约自身的错误对象（`TranslateResponse` 无错误码字段，`FavoriteError` / `SyncError` 自带 Code）。

## 界面资源

`GET /ui/<path>` 返回插件目录里的静态文件。宿主会套 CSP 并放进 `sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"` iframe；`bridge.js` 由宿主/SDK 提供，插件页面用 `<script src="./bridge.js">` 引入即可。详见 [ui.md](ui.md)。

## conformance 契约校验

SDK conformance（开发期契约自检）对声明做严格校验，运行期归一化则按下列口径优雅降级：

- **refresh**：贡献 / 动作结果里的 `refresh` 必须命中五个语义名 `entries` / `feeds` / `filters` / `views` / `decorations`（`plugin.RefreshTargets` / `plugin.ValidRefreshTarget`）；未知值 conformance 报错，运行期被前端静默忽略。
- **图标**：`icon` 写法必须是合法内置图标名或包内资产相对路径（`plugin.IsBuiltinIconNameSyntax` / `plugin.IsIconAssetPath`）；conformance 可选传 `PluginDir` 时校验资产文件存在。运行期未知名 / 缺失 / 读取失败静默回退，不拒装、不阻塞其余贡献。
- **组件树**：conformance 仍用严格 `ValidateComponentTree` 对未知组件、超 8 层、超 200 节点报错；运行期归一化改为清洗降级——未知组件节点跳过（保留其余合法节点）、超深度 / 超节点截断并记 warn，area 贡献不再因组件树问题整条丢弃。
- **capabilities**：manifest 声明标签与进程 `/meta.capabilities` 自报不一致只列诊断 issue（`capability.mismatch`，区分 `missing` / `extra`，两侧都空不记；插件未运行 / 无自报列表时跳过比对），不构成 conformance 硬失败，旧插件不受影响。
- **provides / 自定义 key**：`provides` 内自定义 key 必须格式合法且归属本插件命名空间；内置词与内部时机 key 走内置轨。
- **cli-json**：`transport=cli-json` 必须带合法 `cli` 段（`plugin.NormalizeCliJSONSpec`：contract 已知、command 目录内相对路径、限额在区间内、`interpreter` 命中白名单），并声明契约所需权限词：`translate` → `translate.text`；`favorite` → `favorites.sync` + `favorites.write`；`sync` → `sync.source`。
- **权限词 / 事件 / replaces**：逐条命中 SDK 词表；`plugin.invoke` 为互调专用权限词。
