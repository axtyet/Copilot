# 插件 SDK Bridge v2 协议

> 真相源两份，必须一起改、版本同号：
> - 插件侧：`sdk/ui/bridge.js`（`var VERSION = 2`，第 53 行）
> - 宿主侧：`frontend/src/plugins/bridge.ts`（`export const BRIDGE_VERSION = 2`，第 58 行）
>
> 沙箱 iframe 是 opaque origin，插件页只能通过 `<script src="./bridge.js">` 拿到 `window.krss`。
> 三条硬规矩（两份文件都写着）：只发 `window.parent`、只发 `host:` 前缀当回执、只认 `event.source === window.parent` 发来的 `host:*`。

超时：普通请求 10s（`BRIDGE_TIMEOUT_MS`，bridge.ts:60）；动作直调 5 分钟（`BRIDGE_INVOKE_TIMEOUT_MS`）与 `plugin:net.get` 5 分钟（`BRIDGE_NET_TIMEOUT_MS`）——这两条可能带大载荷回来（主题导入要经宿主代抓下载最多 40MiB 的 VSIX），与后端各层预算同值。浏览器侧 `TIMEOUT_MS = 10000`（bridge.js:52），`actions.invoke` / `net` 请求传 `HEAVY_TIMEOUT_MS = 300000`。

---

## 1. 插件 → 宿主（`plugin:*`，请求/通知）

`krss.*` 是 `sdk/ui/bridge.js` 的入口行号；「宿主位置」是 `frontend/src/plugins/bridge.ts` 的 case 行 + 处理函数。

| krss 方法 | 消息 | payload | 回执 | 需要权限 | 宿主位置 |
| --- | --- | --- | --- | --- | --- |
| `ready()` (:286) | `plugin:ready` | `{version}` | 无（通知） | — | :1003 |
| `data.get` (:338) | `plugin:data.get` | `{id, collection, key}` | `host:data.result {value}` | `data` | :1009 / `handleData`:311 |
| `data.set` | `plugin:data.set` | `{id, collection, key, value}`（value 恒为字符串） | `host:data.result {value}` | `data` | :1012 / `handleData`:311 |
| `data.list` | `plugin:data.list` | `{id, collection, prefix?}` | `host:data.result {value}`（`Record<key,value>`） | `data` | :1015 / `handleData`:311 |
| `data.remove` | `plugin:data.remove` | `{id, collection, key}` | `host:data.result {value}` | `data` | :1018 / `handleData`:311 |
| `settings.get` (:306) | `plugin:settings.get` | `{id}` | `host:settings.result {values}` | `settings` | :1021 / `handleSettings`:510 |
| `settings.set` | `plugin:settings.set` | `{id, key, value}` | `host:settings.result {values}` | `settings` | :1024 / `handleSettings`:510 |
| `credentials.get` (:444) | `plugin:credentials.get` | `{id, site}`（site 必须非空字符串） | `host:credentials.result {values}` | `settings` + site 须在 manifest `credentialSites` 内 | :1027 / `handleCredentials`:559 |
| `credentials.set` | `plugin:credentials.set` | `{id, site, values}` | `host:credentials.result {values}` | 同上 | :1030 / `handleCredentials`:559 |
| `entries.get` (:367) | `plugin:entries.get` | `{id, entryId}` | `host:entries.result {entry}` | `entries:read`（正文需 `entries:full`） | :1033 / `handleEntriesGet`:367 |
| `entries.query`（v2 新增） | `plugin:entries.query` | `{id, filter?, limit?, offset?}` | `host:entries.query.result {entries}` | `entries:read` 或 `entries:full` | :1036 / `handleEntriesQuery`:764 |
| `feeds.list`（v2 新增） | `plugin:feeds.list` | `{id}` | `host:feeds.result {feeds}` | `feeds:read` 或 `feeds:write` | :1039 / `handleFeedsList`:826 |
| `panels.list`（v2 新增） | `plugin:panels.list` | `{id, entryId}` | `host:panels.result {panels}` | `entries:read` 或 `entries:full` | :1042 / `handlePanelsList`:873 |
| `actions.invoke`（v2 新增） | `plugin:actions.invoke` | `{id, actionId, params?}` | `host:actions.result {kind, message}` 或 `{error}` | 动作自身 permissions（只允许本插件声明过的 actionId） | :1045 / `handleActionInvoke`:937 |
| `net.get` (:422) | `plugin:net.get` | `{id, url, method?, headers?, body?}` | `host:net.result {status, headers, body}` | `network` | :1048 / `handleNet`:412 |
| `toast(msg)` (:457) | `plugin:ui.toast` | `{message}` | 无（通知） | — | :1063 |
| `confirm(title, body)` (:462) | `plugin:ui.confirm` | `{id, title, body}` | `host:confirm.result {confirmed}` | — | :1066 / `handleConfirm`:468 |
| `navigate(target)` (:470) | `plugin:navigate` | `{viewId?}` 或 `{entryId?}` | 无（通知） | — | :1069 / `handleNavigate`:496 |

`entryId` 一律是**字符串**（int64 走 JS number 会丢精度，见 `frontend/src/plugins/types.ts` 的注释）。

宿主对「认不出的 `plugin:*`」统一回 `host:data.result {id, error:"unknown message: …"}`（bridge.ts:1083），不会让请求一直挂着。

---

## 2. 宿主 → 插件（`host:*`，回执/主动推送）

| 消息 | payload | 触发 | 插件侧处理（bridge.js） |
| --- | --- | --- | --- |
| `host:init` | `{version, pluginId, permissions, locale, theme, entry?, view?}` | iframe onLoad / `plugin:ready`（只发一次） | 存 initPayload；`theme` 对象逐项 `setProperty`；回调 `onInit`，再补一次 `onTheme`（:212） |
| `host:theme`（v2 新增） | `{theme: {--var: 值}}`（也兼容直接一个变量表） | 宿主主题变化（`SandboxFrame` 用 MutationObserver 盯 `<html>` 的 class/data-theme/style） | `applyTheme` 逐项 `setProperty` + 回调 `onTheme`（:223 / `applyTheme`:80） |
| `host:event` | `{…}` | 宿主主动事件（**保留**，当前宿主未发） | 回调 `onEvent`（:234） |
| `host:data.result` | `{id, value?, error?}` | data.* 回执 / 未知消息兜底 | `settle` 落到 `resolve(payload.value)`（:189） |
| `host:entries.result` | `{id, entry?, error?}` | `plugin:entries.get` | `resolve(payload.entry)`（:139） |
| `host:entries.query.result` | `{id, entries?, error?}` | `plugin:entries.query` | `resolve(entries ?? [])`（:164） |
| `host:feeds.result` | `{id, feeds?, error?}` | `plugin:feeds.list` | `resolve(feeds ?? [])`（:168） |
| `host:panels.result` | `{id, panels?, error?}` | `plugin:panels.list` | `resolve(panels ?? [])`（:172） |
| `host:actions.result` | `{id, kind?, message?, error?}` | `plugin:actions.invoke` | `resolve({kind, message})`（:177） |
| `host:confirm.result` | `{id, confirmed, error?}` | `plugin:ui.confirm` | `resolve(confirmed === true)`（:135） |
| `host:settings.result` | `{id, values?, error?}` | settings.get/set | `resolve(values ?? {})`（:144） |
| `host:credentials.result` | `{id, values?, error?}` | credentials.get/set | `resolve(values ?? {})`（:159） |
| `host:net.result` | `{id, status?, headers?, body?, error?}` | `plugin:net.get` | `resolve({status, headers, body})`（:182） |
| `host:export.result` | `{id, error?}` | **保留**：宿主对 `plugin:export` 只回 error（bridge.ts:1072），SDK 没有 `export()` API | 无（`settle` 兜底，若有 pending 会按 error reject） |

任何带 `error` 的回执统一 `reject(new Error(String(payload.error)))`（bridge.js:130），插件侧用 `try/catch` 或 Promise `.catch` 接。

---

## 3. v1 插件升级到 v2 的行为变化

1. **主题真正生效**：v1 的 `host:init` 已经带 `theme`（`{--var: 字符串}` 的对象），但 bridge 只把 init payload 转给 `onInit`，**没有把变量写到 `<html>` 上**，插件页拿不到宿主配色（已确认缺陷）。v2 起：
   - `host:init` / `host:theme` 的 `theme` 都**逐项** `document.documentElement.style.setProperty(name, value)`；
   - 新增 `host:theme` 主动推送（宿主主题切换时）；
   - 新增 `krss.onTheme(fn)` 与 `krss.theme()`；`onTheme` 在 init 之后注册也会立即回调一次。
   - 插件若原来自己读 `init.theme` 手动拼 CSS，现在可以删掉，直接用自动注入的变量。
2. **新增 4 个命名空间**（契约 v2 §6.5）：
   - `krss.entries.query({filter, limit, offset})` → `Promise<Entry[]>`（**不含正文**）；
   - `krss.feeds.list()` → `Promise<Feed[]>`（只身份+展示字段，无凭证/代理）；
   - `krss.panels.list({entryId})` → `Promise<Panel[]>`（该条目命中的面板）；
   - `krss.actions.invoke({actionId, params})` → `Promise<{kind, message}>`（只能调本插件声明的动作）。
3. **凭证 site 更严**：`krss.credentials.get/set` 的 site 必须是非空**字符串**，数字/对象在插件侧就抛错（`requireSite`），不再 `String()` 化成 `"[object Object]"` 发给宿主。
4. **panels.list 只认 `entryId`**：不再拿回执 `payload.id` 兜底当条目 id（漏参会明确回 `entryId is required`）。
5. **基础样式**：新增可选 `sdk/ui/plugin-ui.css`（`<link rel="stylesheet" href="./plugin-ui.css">` 或让宿主 `/ui/plugin-ui.css` 直出）。纯 CSS，`@layer krss-plugin-ui` + 低特异性单类（`.kc-card .kc-field .kc-input .kc-button .kc-button--primary .kc-list .kc-list__item .kc-empty .kc-error .kc-badge`），插件可自带同名类覆盖，也可完全不用。

---

## 4. 方法对照与兼容结论

审计范围：`sdk/ui/bridge_test.go` 钉住的入口/令牌、`sdk/ui/bridge.js` 的全部对外方法、`frontend/src/plugins/bridge.ts` 的 `handleMessage` switch。

| bridge_test.go 里的断言 | 对应方法/消息 | 宿主是否处理 |
| --- | --- | --- |
| `TestBridgeScript_ExposesWindowKrss` | `onInit` / `onEvent` / `ready` / `theme` | 是（init/event 推送、ready、theme 注入均实现） |
| `TestBridgeScript_CredentialsNamespace` | `plugin:credentials.get/set` → `host:credentials.result` | 是（`handleCredentials`） |
| `TestBridgeScript_IsVersion2` | `var VERSION = 2` | 是（`BRIDGE_VERSION = 2`） |
| `TestBridgeScript_AppliesTheme` | `document.documentElement`/`style.setProperty`/`host:theme`/`onTheme` | 是（`pushTheme` + `SandboxFrame` MutationObserver） |
| `TestBridgeScript_QueryNamespaces` | entries.query/feeds.list/panels.list/actions.invoke 四对消息 | 是（四个 handler） |
| `TestBridgeScript_CredentialsSiteTypeCheck` | `requireSite` | 是（宿主也复核非空字符串） |
| `TestBridgeScript_PostsToParentWithWildcard` | 发送通道 | 宿主只认 `event.source===parent` |

**结论（本次审计）**：
- 插件侧发出的 **22 条** `plugin:*` 消息，宿主 switch 全部有对应 case，**0 条「bridge 发了宿主不认」**。
- 宿主会发出 **16 种** `host:*` 回执/推送，SDK `settle`/专项分支全部能落值，**0 条「宿主发了 bridge 不认」**。
- 两处**保留/未用**（非缺陷，已在表内标注）：
  1. `plugin:export` / `host:export.result`：宿主保留一个「v1 不做导出」的 error stub（bridge.ts:1072），SDK 没有 `export()`，属预留；
  2. `host:event` / `krss.onEvent`：SDK 侧已接，宿主当前未主动发送（留作 selection 等事件的接口）。
- 未发现 typo、payload 字段名不一致或已删消息被继续调用的情况。

---

## 5. 内置插件页面核对

- 本仓的内置插件页面只有 `backend/cmd/examples/annotate/ui/index.html`：
  - 第 35 行 `<script src="./bridge.js"></script>` —— 符合，bridge.js 由宿主/SDK 直出，插件目录不需要拷贝；
  - 页面只调用 `krss.onInit` / `krss.ready` / `krss.data` / `krss.theme` —— 均为 v2 现存方法，无已删方法。
- `docs/plugins/*.md` 是文档不是页面；其中 `docs/plugins/ui.md:109` 的示例也仅用 `<script src="./bridge.js">`。
- 插件二进制仓（bilicomments 等）不在本仓、无法读取；本仓无其它内置插件页面模板，故无从核对它们的页面脚本。

> 提示：`docs/plugins/ui.md:143` 仍写着「SDK 封装随 SDK owner 补齐」，v2 已补齐 `krss.credentials.*`，下次维护 docs/plugins 时可同步该句（本次未改 docs/plugins）。

---

## 6. P6 端到端实测记录（2026-12-11）

环境：隔离数据目录 `/tmp/krss-p3-e2e/e2e2`，服务 `127.0.0.1:18094`，四个官方外部插件 + 语料库 `hello-plugin` + 探针 `bridge-probe` 全部由宿主 spawn。

1. **设置页「扫码登录」（P2 回归）**
   - 修复前 `POST /api/plugins/bilicomments/actions/login.start/invoke` → `{"error":"plugin action not found"}`；根因是 P1 分支未合入 P2 的 `login_actions.go/login.go`，`Plugin.Actions()` 为空。
   - 合入插件仓 `1a824f3`（bili `19d96ee`）后：bili `login.start` 返回 `kind=qr` + `data:image/png;base64` 二维码，`login.poll` 返回 `status=not_scanned`；zhihu 返回二维码 + `status=risk_control`（原有风控行为）。真实 ego-browser 点「扫码登录」弹出 HeroUI 二维码弹窗。
2. **自定义页面 bridge（真实宿主 iframe）**
   - `hello-plugin`：`settings.get` 读到 2 项、`settings.set` 保存成功并弹「设置已保存」toast；`onInit` 收到主题 `--background=oklch(97.02% 0 0)`。
   - `bridge-probe`：`entries.query` 返回 3 条、`feeds.list` 返回 2 个源、`panels.list` 返回 3 个 panel、`toast` 正常；证明 P5 四个新命名空间在真实宿主全链路可用。
3. **SDK 资源两轨直出**：内置/外部插件 `GET /api/plugins/<id>/ui/bridge.js`（`var VERSION = 2`）与 `/ui/plugin-ui.css` 均 200 `text/css`，commit `fc0dadd`。
4. **语料库**：`krss-plugin-corpus` 分支 `plugin-corpus` commit `342a96d`，`node scripts/record.mjs` 真跑 9 步 9 图、`trace.json`、`consoleErrors=[]`。

---

## 7. 外部记忆 Provider（memory，2026-12-31 推荐极简化）

宿主新增一类通用 Provider：`kind = "memory"`，权限词 `memory.context`（「作为外部记忆通道：按当前工作上下文返回只读记忆条目」）。契约类型在 SDK `plugin` 包：`MemoryRequest` / `MemoryItem` / `MemoryResponse`，经通用能力派发入口调用，未选中 / 失败 / 超时 / 响应 `error` 非空时宿主静默回落为空快照，不影响推荐；记忆条目只读、不写回画像 / 偏好 / 约束 / 条目状态。

- 宿主打分链只消费确定性词项匹配结果，情境加分封顶 0.08，放在少看约束乘数（×0.5）之前；诊断只读暴露命中的约束与记忆来源。
- **Nowledge Mem 映射建议（不实现专属适配器）**：Nowledge Mem 作为一个 `memory` 类外部插件接入，而不是 Krss 内置 Nowledge 专用适配器：
  - Provider 描述：`Descriptor.Kind = "memory"`，权限声明 `memory.context`；
  - 请求侧：把 `MemoryRequest.Context`（当前视图 / 候选条目上下文）转给 Nowledge 的检索/记忆读取接口；
  - 返回侧：把 Nowledge 的笔记 / 片段映射到 `MemoryItem`（`id` 用 Nowledge 条目 id，`title` 标题，`summary`/`text` 正文片段，`keywords` 标签，`confidence` 相关度，`updatedAt` 更新时间）；
  - 仍由 Krss 宿主做词项匹配与加分封顶，插件只负责取数与字段映射；写回（回写 Krss 条目或画像）不属于 memory 通道职责。
  - 缓存 `cacheTtlSeconds` 为建议值 300（秒）；宿主按 30–3600 秒 clamp，未填走默认 300。
