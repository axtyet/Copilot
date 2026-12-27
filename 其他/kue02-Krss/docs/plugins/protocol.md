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
| POST | `/readability/match` | 这份原文 URL 是否由本插件抽正文（`{url}` → `{match}`） |
| POST | `/readability/extract` | 抽正文（`{url, body(base64)}` → `{html}` / `{error}`） |
| POST | `/original-site/match` | 这个站点是否由本插件接管（`{url}` → `{match}`） |
| POST | `/original-site/render` | 原文整页转可内嵌文档（`{url, body(base64)}` → `{html}` / `{error}`） |
| GET | `/ui/<path>` | 插件自带界面资源 |

`/feed-icon`、`/readability/*`、`/original-site/*` 这 5 个端点是**按能力门控**的：`/meta` 的 `capabilities` 没声明对应项，宿主根本不会发这几个 RPC（`remote.go` 里先查 `hasCapability` 再连 socket），所以没实现这些接口的插件不受影响。`/decorate` 与 `/ui/` 不走这套门控：前者未实现时回空数组，后者由 `ui:custom` 权限和 `UIAssets` 接口共同决定。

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
  "capabilities": ["decorator", "feed-icon", "readability", "original-site", "ui"]
}
```

`capabilities` 由 SDK 按插件实际实现的接口自动推导，取值只有 `ui`（`UIAssets`）、`decorator`（`RenderDecorator`）、`feed-icon`（`FeedIconProvider`）、`readability`（`ReadabilityExtractor`）、`original-site`（`OriginalSiteRenderer`）五种，插件不用手写。

宿主校验 `apiVersion`；不匹配时拒绝启动该插件（不进入崩溃重启循环）。

## 设置

```json
GET /settings  →  {"values": {"token": "abc"}}
PUT /settings  ←  {"values": {"token": "abc"}}
PUT /settings  →  {"values": {"token": "abc"}}
```

`PUT` 是**整体覆盖**：请求体里没出现的键会被删掉，写完回一份新的全量 `values`。SDK 把设置写到插件目录下的 `settings.json`（0600，先写临时文件再 rename）。外部插件不直接写 Krss 数据库。

`/settings` 这条 RPC 返回的是**原始值**；把敏感字段换成 `***` 是宿主（后端 service 层）在返回给前端时做的，不在这条协议里。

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
    "filter": {...}
  }
→ {"message": "已导出", "level": "success", "refresh": ["entries"], "files": [
    {"filename": "krss/2026-11-21 标题.md", "content": "...", "mime": "text/markdown"}
  ]}
```

注意：条目/订阅 id 是 19 位整数，宿主一律用 **JSON 字符串**传，避免 JavaScript 精度丢失；SDK 的 `Selection.UnmarshalJSON` 也兼容数字形式。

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

## 界面资源

`GET /ui/<path>` 返回插件目录里的静态文件。宿主会套 CSP 并放进 `sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"` iframe；`bridge.js` 由宿主/SDK 提供，插件页面用 `<script src="./bridge.js">` 引入即可。详见 [ui.md](ui.md)。
