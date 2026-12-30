# 界面贡献、视图与沙箱 bridge v2

插件可以往 16 个固定挂点插入界面项，也可以注册整个视图页面。外部插件在 `plugin.json` 的 `contributions` / `views` 里声明；编译进二进制的插件实现 `ContributionsProvider` / `ViewProvider` 后由宿主聚合，两者走同一套结构。

沙箱页面与宿主之间的 postMessage 协议当前为 **bridge v2**：`krss.version === 2`，与宿主 `BRIDGE_VERSION = 2`（`frontend/src/plugins/bridge.ts`）对齐。SDK 脚本在 `sdk/ui/bridge.js`，不引依赖、不给插件塞构建链，`<script src="./bridge.js">` 之后直接用 `window.krss`。

## 16 个挂点（surface）

| Surface | 位置 |
| --- | --- |
| `entry.contextmenu` | 条目右键菜单 |
| `entry.list.toolbar` | 条目列表工具栏 |
| `entry.reader.toolbar` | 阅读器工具栏 |
| `entry.reader.body` | 阅读器正文浮动条 |
| `feed.contextmenu` | 订阅源右键菜单 |
| `folder.contextmenu` | 文件夹右键菜单（`selection.folderId`；渲染在宿主删除组之上） |
| `filter.contextmenu` | 智能文件夹右键菜单（`selection.filterId`；渲染在宿主删除组之上） |
| `filter.editor.footer` | 过滤规则编辑器底部 |
| `settings.section` | 设置弹窗插件页 |
| `app.command` | 设置 → 插件（已安装）页顶部「插件命令」区 |
| `view.toolbar` | 条目列表工具栏 |
| `entry.detail.footer` | 条目详情页底部富面板（沙箱 iframe，不是按钮） |
| `feed.edit` | 订阅编辑弹窗富面板（沙箱 iframe，不是按钮） |
| `add-feed.source` | 添加订阅源页面的插件来源入口（动作按钮 / 声明式 Modal / 沙箱面板；无条目上下文，`selection` 传空） |
| `reader.sidebar` | 文章阅读器正文栏侧边区块（动作入口 / 沙箱面板，位于评论面板之上） |
| `entry.detail.sidebar` | 条目详情页侧边区块（动作入口 / 沙箱面板，与 `entry.detail.footer` 并存、位于其上） |

除富面板挂点外，其余挂点是「按钮 / 菜单项」，点下去走 `action` → `Invoke`；其中 `settings.section` 也可声明为**富面板**或**宿主声明式面板**（见下）。`entry.detail.footer` / `feed.edit` / `reader.sidebar` / `entry.detail.sidebar` / `add-feed.source` 可承载**富面板**：贡献带 `page` 指向插件自带的 HTML，宿主渲染成 `sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"` 的 iframe；这些挂点上不带 `page` 的动作类贡献仍渲染为按钮入口。`page` 只允许出现在 `entry.detail.footer`、`settings.section`、`feed.edit`、`add-feed.source`、`reader.sidebar`、`entry.detail.sidebar`，塞进别的挂点（或 `feed.edit` 上不带 `page` 的动作类贡献）会被宿主丢弃并留一条 warn。`page` 富面板还要求插件声明 `ui:custom` 权限；`settings.section` 的宿主声明式面板（`"panel": true` + `action`）不需要 `ui:custom`，不加载 iframe，由宿主用 HeroUI 原生控件直接渲染。

全部挂点前端都已接上渲染：

- `entry.contextmenu` / `feed.contextmenu` / `folder.contextmenu` / `filter.contextmenu` / `entry.reader.toolbar` / `entry.reader.body` / `entry.list.toolbar` / `filter.editor.footer` → 右键菜单项 / 工具栏按钮（`PluginSlot`）。
- `settings.section` → 「设置 → 插件」里该插件的设置区：带 `panel: true` + `action` 的渲染成宿主声明式内嵌面板（按 `order` 排序，位于该插件授权区下方，无 iframe/独立滚动容器）；带 `page` 的渲染成沙箱面板；其余交给动作机制。
- `app.command` → 「设置 → 插件 · 已安装」页顶部的「插件命令」区（应用级命令，无需选中对象）。
- `view.toolbar` → 条目列表工具栏，接在宿主按钮之后（应用级动作，`selection` 传空）。
- `entry.detail.footer` → 条目详情页底部富面板。
- `feed.edit` → 订阅编辑弹窗内的富面板（`SandboxFrame`，`host:init` 带当前订阅上下文 `feed`）。
- `add-feed.source` → 添加订阅源页面（`FeedUrlForm` 之后）的插件来源入口：动作按钮走 `PluginSlot`，沙箱面板走 `PluginPanel`；无条目 / 订阅上下文，`selection` 传空。
- `reader.sidebar` → 文章阅读器正文栏侧边区块（`EntryContentBody` 内，评论面板之上；动作入口与沙箱面板，无贡献时整块不占位）。
- `entry.detail.sidebar` → 视频 / 播客 / 收藏条目详情页侧边区块（`entry.detail.footer` 之上，与评论插件并存；动作入口与沙箱面板，无贡献时整块不占位）。

## Contribution

```json
{
  "id": "export-md",
  "surface": "entry.contextmenu",
  "action": "export",
  "label": "导出为 Markdown",
  "icon": "download",
  "group": "export",
  "confirm": "确定导出所选条目？",
  "selection": "multi",
  "refresh": ["entries"],
  "fields": [
    {"key": "dir", "label": "目录", "type": "text", "required": false}
  ]
}
```

| 字段 | 说明 |
| --- | --- |
| `id` | 同一 surface 内唯一 |
| `surface` | 上表之一；不支持的值会被宿主丢弃 |
| `op` | 可选操作标记；UI 用来区分同 surface 的不同行为 |
| `target` | 可选目标 |
| `action` | 交给插件 `Invoke` 的动作 id；富面板（带 `page`）不用填；宿主声明式面板（`panel: true`）必填，作为首次拉取 `PanelSpec` 的加载动作 |
| `label` | 显示文字 |
| `icon` | 图标名（宿主图标白名单） |
| `group` | 分组 |
| `confirm` | 点击前二次确认文案 |
| `fields` | 需要用户填的参数 |
| `selection` | `none` / `single` / `multi`，缺省 `none` |
| `refresh` | 调用成功后前端失效哪些缓存 |
| `page` | 富面板的 HTML 入口（相对 `/api/plugins/<id>/ui/`），只能配 `entry.detail.footer`、`settings.section`、`feed.edit`、`add-feed.source`、`reader.sidebar`、`entry.detail.sidebar` |
| `panel` | 布尔值，仅 `settings.section`：声明为宿主声明式内嵌面板（配合 `action`，与 `page` 互斥、且不能带 `op`）；宿主调 `action` 取 `kind: "panel"` 的 `PanelSpec` 渲染 `form` / `linkList` / `info` / `tabs` 分段，不用 `ui:custom`、不渲染 iframe |
| `order` | 可选排序；同一挂点内按升序排列（`settings.section` 的富面板用它定先后） |
| `height` | 可选，仅 `settings.section` 富面板：建议 iframe 高度（px）；宿主收敛到 240–720，缺省 420 |
| `match` | 主机后缀匹配（如 `bilibili.com`，可用逗号写多个 `youtube.com,youtu.be`）；前端取当前条目 URL 的 hostname，等于后缀或以 `.`+后缀结尾才命中（`evil-bilibili.com` 不算）；空 = 不限制。只对富面板有意义 |
| `matchSpec` | 对象匹配谓词 `{types?, feedIds?, hosts?}`（与 `match` 二选一；`matchSpec` 优先）。三个维度同时满足才命中，空维度不限：`types` 内容类型白名单（article/picture/notification/social/video），`feedIds` 订阅源白名单，`hosts` 主机后缀白名单。旧字符串 `match` 仍被归一为 `{hosts: […]}` |

`plugin` 与 `permissions` 两个字段由宿主注入，插件不要填。宿主丢弃贡献项时会打一条 warn 日志（`reason` 说明是未知 surface、空 id、富面板塞进按钮挂点、没声明 `ui:custom`、`panel` 挂到非 `settings.section` 或同时带 `page`/`op`/缺 `action`、普通挂点缺 `action`，还是同 surface 内 id 重复）。

### 宿主声明式 UI（不写 HTML 的首选路径）

动作返回 `kind: "formModal"` / `"linkResult"` / `"panel"` 时，宿主用原生 HeroUI 控件渲染动态表单模态框、链接结果模态框和设置卡片内嵌面板；插件只交纯 JSON 声明（字段/选项/链接/动作/信息项），不传 HTML/JS/CSS。`panel` 的 `info` 分段用于展示只读连接信息 / 凭据 / 状态徽标：按组渲染 `dl` 行、等宽数字与带「已复制」反馈的复制按钮，支持段级/组级确认动作；分组还可声明 `fields` + `submit` 在 `items` 下方直接编辑保存（`copyable` 字段在输入框旁提供复制当前值按钮），与组级 `toggle`（HeroUI Switch）共用折叠：关闭时只保留标题与开关并折叠该组描述、`items`、字段与动作。`panel` 的 `tabs` 分段渲染设置页同款分段切换式标签页（HeroUI Tabs，按插件声明顺序，切换不丢未保存输入），标签内可放 `form` / `linkList` / `info`（不能再嵌套 `tabs`）。协议与字段见 [protocol.md](protocol.md) 的「声明式宿主 UI」一节。宿主声明式表单下拉使用 HeroUI 同款弹层/分组/多选控件，界面内不出现原生 `<select>`；可搜索多选把搜索框放在弹层顶部并随关闭重置，弹层按视口固定定位（移动端自动贴合视口），打开时 Esc 只关闭当前下拉、不关设置抽屉或插件弹框；`settings.section` 的 `panel: true` 贡献在设置卡片授权区下方内嵌渲染，整页只有设置抽屉一层滚动。

## View

```json
{
  "id": "stats",
  "label": "阅读统计",
  "icon": "chart",
  "kind": "declarative",
  "query": {"types": ["article"], "unread": true, "sort": "published_at_desc"},
  "layout": "list",
  "open": "reader"
}
```

| 字段 | 说明 |
| --- | --- |
| `kind` | `declarative`（用 query 由宿主查询）或 `custom`（沙箱 iframe 页面） |
| `query` | declarative 视图的筛选条件：`feedIds` / `types` / `hosts` / `unread` / `starred` / `search` / `sort` |
| `layout` | `list` / `grid` / `timeline` |
| `entry` | custom 视图的 iframe 入口（如 `index.html`） |
| `open` | `""` / `reader` / `external` |
| `permissions` | 宿主注入，插件填了也会被覆盖 |

`kind: "custom"` 必须声明 `ui:custom` 权限，否则宿主丢弃该视图。自定义视图的静态资源通过 `GET /api/plugins/<id>/ui/<path>` 提供。

## 沙箱页面

插件页面运行在：

```html
<iframe
  sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"
  referrerPolicy="no-referrer"
  src="/api/plugins/<id>/ui/index.html"
></iframe>
```

- **opaque origin**：没给 `allow-same-origin`，拿不到宿主 DOM、cookie、localStorage、登录态；`window.parent.document` 直接抛 SecurityError。
- **CSP** `connect-src 'none'`：不能 fetch/XHR/WebSocket；`form-action` / `base-uri 'none'` 掐掉外发通道。脚本/样式/图片不限来源，但真正的安全边界是 sandbox + bridge 权限校验，CSP 只是第二道。
- 与宿主只通过 `postMessage` 通信。

页面里引入 bridge：

```html
<script src="./bridge.js"></script>
<script>
  krss.ready();
  krss.onInit(function (init) {
    // init = {version, pluginId, permissions, locale, theme, baseUrl, entry?, feed?, view?, context?}
    const theme = krss.theme();
  });
  krss.onTheme(function (theme) {
    // 主题变化时回调；init 已带过一份主题，这里不重跑首屏
  });

  const value = await krss.data.get("cache", "last");
  await krss.data.set("cache", "last", { at: Date.now() });
  const entry = await krss.entries.get("2124014887091834880");
  const list = await krss.entries.query({ limit: 20 });
  krss.toast("已保存");
  const ok = await krss.confirm("删除？", "删除后不可恢复");
  krss.navigate({ entryId: "2124014887091834880" });
</script>
```

## bridge v2 API

`window.krss` 上的全部公开方法。数据值一律是**不透明字符串**，宿主一个字节都不改；`set` 传对象时 bridge 自己 JSON 序列化，`get` 原样返回字符串，要不要 `JSON.parse` 由插件自己决定。

### 握手与事件

| 调用 | 参数 | 返回 | 说明 |
| --- | --- | --- | --- |
| `krss.version` | — | `2`（数字） | 协议版本常量，与宿主 `BRIDGE_VERSION` 对齐 |
| `krss.ready()` | — | — | 通知宿主「我起来了」（`plugin:ready`，不等回执）；宿主不依赖它，排障时能看到握手 |
| `krss.onInit(fn)` | `fn(init)` | — | 收 `host:init`；init 已经到过就立刻回调（页面晚挂脚本也不会错过） |
| `krss.onEvent(fn)` | `fn(payload)` | — | 收宿主主动事件（`host:event`）；当前宿主只推主题/语言变化，预留 selection 等事件 |
| `krss.onTheme(fn)` | `fn(themeVars)` | — | 订阅主题变化；`host:init` 与 `host:theme` 到达时都会回调一次；已 init 再注册也立刻拿到当前主题 |
| `krss.theme()` | — | `{变量名: 值}` | 当前主题 CSS 变量；未 init 时给空对象，调用方 `??` 兜底 |
| `krss.close()` | — | — | 请求宿主关闭承载当前页面的模态框（动作返回 `pageModal` 时有效；设置页等无模态框场景忽略） |

### 插件数据（`data`）

| 调用 | 参数 | 返回 | 所需权限 |
| --- | --- | --- | --- |
| `krss.data.get(collection, key)` | `collection`, `key` 非空字符串 | `Promise<string>`（不存在走宿主错误回执） | `data` |
| `krss.data.set(collection, key, value)` | `collection`, `key` 非空；`value` 字符串原样存，对象/数组由 bridge JSON 序列化 | `Promise`（回执 `value`） | `data` |
| `krss.data.list(collection, prefix?)` | `collection` 非空；`prefix` 可选字符串 | `Promise`（该 collection 下命中前缀的键值，值仍为字符串） | `data` |
| `krss.data.remove(collection, key)` | `collection`, `key` 非空 | `Promise` | `data` |

### 设置与站点凭证（`settings` / `credentials`）

| 调用 | 参数 | 返回 | 所需权限 |
| --- | --- | --- | --- |
| `krss.settings.get()` | — | `Promise<{key: value}>`（本插件全部设置，值为字符串） | `settings` |
| `krss.settings.set(key, value)` | `key` 非空；`value` 字符串原样存，对象由 bridge JSON 序列化 | `Promise<{key: value}>` | `settings` |
| `krss.credentials.get(site)` | `site` 非空字符串 | `Promise<{field: value}>`（没填过/站点未声明给空对象；多账号未选择时宿主先弹选账号弹层） | `credentials` |
| `krss.credentials.set(site, values)` | `site` 非空字符串；`values` 为 `{field: 值}`，空串 = 删该字段 | `Promise<{field: value}>` | `credentials` |
| `krss.loginVerify.createSession(descriptor)` | `descriptor` 结构见 manifest `credentialSites`（`actionId` / `origin` / `entryPath` / `allowedPathPrefixes` / `successTexts` / `resumeActionId` / `params`） | `Promise<{token, url, expiresAt}>`（短期代理会话，iframe 加载 `url`） | `credentials` |
| `krss.loginVerify.resume(token)` | `token` 非空（`createSession` 返回的会话 token） | `Promise<InvokeResult>`（验证完成后续扫，返回新二维码 `qr` 首屏） | `credentials` |

- `settings.*` 与「设置 → 插件」里那张卡片共用同一份值（键 `plugin.<id>.<key>`）。
- 凭证按站点存、跨插件共享；插件只能读写 `manifest.credentialSites` 声明过的站点，未声明站点宿主拒绝。凭证读写与内嵌登录验证都要 manifest 声明 `credentials` 权限并获授（旧 `settings` 权限不再放行）。
- 统一凭证库按站点一对多保存账号（同一站点可保存多个登录账号，带一个默认账号）；收藏登录、评论插件、播放器与设置页共用同一份。多个插件声明同一站点时共享字段真值；插件自己可以选使用哪个账号（选过则用所选账号 cookie，未选用站点默认账号；多账号且未选时宿主弹层选一次并持久化）。
- 内嵌登录安全验证（`krss.loginVerify.*`）只在扫码弹窗内用 sandbox iframe 加载宿主代理页（`sandbox="allow-scripts allow-forms allow-popups"`，不给 `allow-same-origin`），绝不打开新标签页；验证页检测成功文案后 `postMessage({type:"krss-login-verified", token})`，宿主只认当前 iframe 且 token 匹配后自动续扫。

### 条目 / 订阅源 / 面板（`entries` / `feeds` / `panels`）

| 调用 | 参数 | 返回 | 所需权限 |
| --- | --- | --- | --- |
| `krss.entries.get(entryId)` | `entryId` 非空字符串 | `Promise<entry \| null>`；条目正文取决于权限（见下） | `entries:read` 或 `entries:full` |
| `krss.entries.query(options?)` | `options.filter?`, `options.limit?`, `options.offset?` | `Promise<entry[]>`（只含身份与展示字段，**绝不下发正文**） | `entries:read` 或 `entries:full` |
| `krss.feeds.list()` | — | `Promise<feed[]>`（只含身份与展示字段，不含凭证/代理配置） | `feeds:read` 或 `feeds:write` |
| `krss.panels.list({entryId})` | `entryId` 非空字符串 | `Promise<panel[]>`：`{plugin, id, title, icon, page, order}`，按 `order` 升序 | `entries:read` 或 `entries:full` |

`entries.get` 的正文裁剪：只有 `entries:full` 才给 `content` / `readableContent`；仅有 `entries:read` 时这两个字段被抹掉，其余元信息照给。`entries.query` 的投影字段固定为 `{id, title, url, feedId?, contentType?, date?, author?, summary?, thumbnailUrl?}`，正文要拿必须再按 `entries:full` 走 `entries.get`。

`entries.query` 的过滤条件（宽进严出：认不出的键/值丢弃，不报错）：

- `filter.types`：内容类型字符串数组；
- `filter.feedIds`：订阅源 id 数组（非法数字丢弃）；
- `filter.unread` / `filter.starred`：布尔；
- `filter.search`：标题 / 作者 / 链接文本包含匹配；
- `filter.sort`：`"newest"`（缺省）/ `"oldest"`；
- `limit`：1..100，宿主兜底 30；`offset`：≥ 0，兜底 0。

### 动作直调与网络代抓（`actions` / `net`）

| 调用 | 参数 | 返回 | 所需权限 |
| --- | --- | --- | --- |
| `krss.actions.invoke({actionId, params?})` | `actionId` 非空；`params` 可选对象（非对象按 `{}`） | `Promise<{kind, message, payload}>`（`payload` 原样带回，如扫码登录二维码图） | 无独立权限词；只允许命中本插件自己声明的 actionId，其余回 `unknown action` |
| `krss.net.get(url, opts?)` | `url` 非空 http/https 绝对地址；`opts.method?`（`GET` 缺省 / `POST`），`opts.headers?`（字符串值），`opts.body?` | `Promise<{status, headers, body}>` | `network`；可访问主机由 `manifest.network.hosts` 白名单限定 |

`net.get` 只在宿主侧做形状校验（http/https 绝对地址、GET/POST）；白名单 / SSRF / 超时 / 大小上限都在后端代抓端点。当前条目所属订阅会随请求带给宿主，按订阅解析代抓代理（含智能档）。

### 宿主效果（`hostEffects`）

通用宿主效果通道：把中性参数交给宿主写状态，或读回当前持久化入参。两道门：manifest 声明对应能力词 → 用户在授权面板授予；两道都过才执行。未知效果回 `unknown effect`，未声明 / 未授权回 `permission denied: <capability>`。

| 调用 | 参数 | 返回 | 所需权限 |
| --- | --- | --- | --- |
| `krss.hostEffects.apply(effect, input?)` | `effect` 非空宿主效果名；`input?` 效果入参（缺省 `null`） | `Promise<{applied, skipped, failed}>` | 该效果声明的能力词 |
| `krss.hostEffects.read(effect)` | `effect` 非空 | `Promise<unknown \| null>`（当前持久化入参；执行器无读回能力时为 `null`） | 同上 |

当前内置效果：`screen.write`（整页显示效果：染色 / 纸纹 / 压暗 / 灰度），入参字段、夹取规则与视觉映射见 [design/screen-effect/DESIGN.md](../design/screen-effect/DESIGN.md)。宿主只存中性参数，不认识具体色调 / 面板语义。

### 后台任务（`tasks`）

| 调用 | 参数 | 返回 | 所需权限 |
| --- | --- | --- | --- |
| `krss.tasks.submit(handler, input?)` | `handler` 非空；`input` 可选（缺省 `null`） | `Promise<Task>`（初始 `queued`） | 无独立权限词；后端按插件归属校验，只操作本插件任务 |
| `krss.tasks.get(taskId)` | `taskId` 非空 | `Promise<Task>` | 同上 |
| `krss.tasks.cancel(taskId)` | `taskId` 非空 | `Promise<Task>`（状态 `cancelled`） | 同上 |
| `krss.tasks.list()` | — | `Promise<Task[]>` | 同上 |

任务处理器由插件在代码 / manifest 声明；bridge 只把沙箱侧调用转成一次带插件令牌的请求，状态轮询与错误透传在后端。`Task` 形状见 `frontend/src/plugins/types.ts`（`id` / `handler` / `status` / `progress` / `output` / `error`）。

### 界面与导航（`ui` / `navigate`）

| 调用 | 参数 | 返回 | 所需权限 |
| --- | --- | --- | --- |
| `krss.toast(message)` | `message` 任意值，转字符串 | — | 无 |
| `krss.confirm(title, body?)` | `title`, `body` 转字符串 | `Promise<boolean>`（宿主没接确认能力时一律回 `false`） | 无 |
| `krss.navigate({viewId?, entryId?})` | 二选一，均转字符串 | — | 无；只允许「切视图 / 打开条目」，其余键丢掉（沙箱不能揣任意 URL 进宿主路由） |
| `krss.copyText(text)` | `text` 转字符串，上限 1 MiB | `Promise<true>` | 无；宿主优先 `navigator.clipboard.writeText`，被拒时用 `execCommand("copy")` 回退（并恢复原焦点），失败 reject |
| `krss.openExternal(url)` | 仅绝对 `http://` / `https://` | `Promise<true>` | 无；宿主以 `window.open(url, "_blank", "noopener,noreferrer")` 打开，非法 scheme 或调用抛异常时 reject；浏览器拦截弹窗不报错 |
| `krss.saveFile(filename, content, mime?)` | 文件名宿主清洗（去路径/控制字符、限长 200），内容上限 10 MiB，mime 缺省 `text/plain;charset=utf-8` | `Promise<true>` | 无；宿主用 Blob 触发下载，超限 reject |

参数校验提示：`requireText` 等同步参数校验失败会直接抛出 `Error`（同步 throw）；调用前先保证参数是字符串可避免未捕获异常。

### 超时与错误

- 普通请求超时 **10 秒**；`actions.invoke` 与 `net.get` 是大载荷调用，超时 **5 分钟**（与宿主侧 `BRIDGE_INVOKE_TIMEOUT_MS` / `BRIDGE_NET_TIMEOUT_MS` 同口径）。
- 超时后 bridge 从待处理表里摘掉并 `reject`；迟到的回执不会二次结算。
- 权限不足时宿主回 `permission denied: <权限名>`，**不去打接口**；其它失败回执带 `error` 字符串，bridge 据此 reject。

## 权限矩阵

bridge 每条消息对应的权限门（宿主 `frontend/src/plugins/bridge.ts`）：

| 插件调用 | 宿主消息 | 所需权限 | 权限不足回执 |
| --- | --- | --- | --- |
| `data.get/set/list/remove` | `plugin:data.*` | `data` | `permission denied: data` |
| `settings.get/set` | `plugin:settings.*` | `settings` | `permission denied: settings` |
| `credentials.get/set` | `plugin:credentials.*` | `credentials` | `permission denied: credentials` |
| `loginVerify.createSession/resume` | `plugin:loginVerify.*` | `credentials` | `permission denied: credentials` |
| `entries.get` | `plugin:entries.get` | `entries:read` 或 `entries:full` | `permission denied: entries:read` |
| `entries.query` | `plugin:entries.query` | `entries:read` 或 `entries:full` | `permission denied: entries:read` |
| `panels.list` | `plugin:panels.list` | `entries:read` 或 `entries:full` | `permission denied: entries:read` |
| `feeds.list` | `plugin:feeds.list` | `feeds:read` 或 `feeds:write` | `permission denied` |
| `net.get` | `plugin:net.get` | `network` | `permission denied: network` |
| `actions.invoke` | `plugin:actions.invoke` | 无（限本插件声明动作） | 非本插件动作回 `unknown action` |
| `tasks.submit/get/cancel/list` | `plugin:tasks.*` | 无（后端按插件归属校验） | 缺 `handler` / `taskId` 本地回错误 |
| `ui.toast` / `ui.confirm` / `ui.close` / `navigate` | `plugin:ui.toast` / `plugin:ui.confirm` / `plugin:ui.close` / `plugin:navigate` | 无 | — |
| `copyText` / `openExternal` / `saveFile` | `plugin:clipboard.write` / `plugin:external.open` / `plugin:file.save` | 无 | 非法参数 / 超限 / 宿主拒绝时回 `error` |

`ui:custom` 不对应某条 bridge 消息：它是「能不能访问 `/api/plugins/<id>/ui/*` 沙箱资源、能不能注册 custom 视图」的入口门。

## 消息协议

### 插件 → 宿主

```text
plugin:ready                         {version}
plugin:data.get|set|list|remove      {id, collection, key?, value?, prefix?}
plugin:settings.get                  {id}
plugin:settings.set                  {id, key, value}
plugin:credentials.get               {id, site}
plugin:credentials.set                {id, site, values}
plugin:loginVerify.createSession      {id, descriptor}
plugin:loginVerify.resume             {id, token}
plugin:entries.get                   {id, entryId}
plugin:entries.query                 {id, filter?, limit?, offset?}
plugin:feeds.list                    {id}
plugin:panels.list                   {id, entryId}
plugin:actions.invoke                {id, actionId, params?}
plugin:hostEffects.apply             {id, effect, input?}
plugin:hostEffects.read              {id, effect}
plugin:tasks.submit                  {id, handler, input?}
plugin:tasks.get                     {id, taskId}
plugin:tasks.cancel                  {id, taskId}
plugin:tasks.list                    {id}
plugin:net.get                       {id, url, method?, headers?, body?}
plugin:ui.toast                      {message}
plugin:ui.confirm                    {id, title, body}
plugin:ui.close                      {}（请求宿主关闭承载页面模态框）
plugin:navigate                      {viewId? | entryId?}
plugin:clipboard.write               {id, text}
plugin:external.open                 {id, url}
plugin:file.save                     {id, filename, content, mime?}
plugin:export                        {id}（保留桩：当前一律回 error，导出仍由宿主接管）
```

请求 `id` 由 bridge 自增生成（`r1`、`r2`…），放进 payload；宿主 `requestIdOf` 先读 `payload.id`，顶层 `id` 也认。

### 宿主 → 插件

```text
host:init                            {version, pluginId, permissions, locale, theme, baseUrl, entry?, feed?, view?, context?}
host:theme                           {theme}
host:event                           {type: "theme", theme, locale}（主题/语言变化；后续可带 selection 等事件）
host:data.result                     {id, value?, error?}
host:entries.result                  {id, entry?, error?}
host:entries.query.result            {id, entries?, error?}
host:feeds.result                    {id, feeds?, error?}
host:panels.result                   {id, panels?, error?}
host:actions.result                  {id, kind?, message?, payload?, error?}
host:hostEffects.result              {id, result? | input?, error?}
host:tasks.result                    {id, task? | tasks?, error?}
host:confirm.result                  {id, confirmed, error?}
host:settings.result                 {id, values?, error?}
host:net.result                      {id, status?, headers?, body?, error?}
host:credentials.result               {id, values?, error?}
host:loginVerify.result               {id, session?, result?, error?}
host:export.result                    {id, error?}
```

`host:init` 负载字段：

- `version`：宿主协议版本（2）；
- `pluginId`：宿主给这个插件的 id；
- `permissions`：宿主下发的权限词数组（缺省空数组）；
- `baseUrl`：宿主当前对外 origin（`window.location.origin`，无尾斜杠），供插件拼完整分享 URL；取不到为空串；
- `locale`：界面语言（缺省 `zh`）；
- `theme`：`{变量名: 值}` 主题 CSS 变量；
- `entry?`：当前条目身份 `{id, title?, url?, feedId?}`（正文不在这里）；
- `feed?`：当前订阅身份 `{id, title?, url?, type?}`（`feed.edit` 弹窗面板上下文；订阅细节不在 init 里，需要时按权限走 bridge 拉取）；未传时该字段不出现；
- `view?`：当前自定义视图 `{id, title?}`；
- `context?`：页面模态框（动作返回 `kind: "pageModal"`）交给页面的通用上下文对象，原样注入；其他场景不出现。

## 初始化时序与事件

1. iframe `onLoad` 后宿主发一次 `host:init`；插件脚本挂好 `onInit` 后才发 `plugin:ready` 也不会错过——`plugin:ready` 到达时宿主补发一次 init（幂等，`host:init` 全程只发一次，避免首屏跑两遍）。
2. 主题 / 语言变化走 `host:event`（或 `host:theme`），**不重发** `host:init`：init 带着 entry / 权限，重发会让插件重跑首屏。事件只带变化项，插件只重上色。
3. 每条要回执的请求带自增 id + 超时；宿主侧卡住时插件能 reject 收尾，不是永远转圈。
4. 宿主认不出的 `plugin:*` 也会答一声（`unknown message: …`），不让插件一直挂着等回执。

## 安全规则

- **插件侧**：只向 `window.parent` 发消息，不往 top、不广播；只收来自 `window.parent` 的 `host:*`，别的窗口发来的 `host:*` 是冒名顶替，整条丢掉；`host:` 前缀之外的消息不认。
- **宿主侧**：只认自己那个 iframe 的 `contentWindow`，别的窗口（含宿主自己的 top）发来的 `plugin:*` 一律丢弃，连回执都不发；只认 `plugin:` 前缀，从沙箱冒出来的 `host:*` 当冒名顶替。
- 沙箱 origin 是 opaque（宿主读到的 `event.origin` 恒为 `"null"`），两端给不出具体 origin，postMessage 目标 origin 只能用 `"*"`；安全性由「只发 `window.parent`」+ 宿主只认自己持有的那个 frameWindow 保证。

## 插件数据配额

- 单值 ≤ 256KB
- 单插件 ≤ 100,000 个键
- key ≤ 200 字节
- collection 名由插件自定；卸载插件时整插件数据清除
