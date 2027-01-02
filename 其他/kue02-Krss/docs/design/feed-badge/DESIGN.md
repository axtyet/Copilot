# 订阅图标角标 · 设计说明（v7 定稿 + 子树实现）

- 日期：2026-12-29
- 状态：**v7 已实现于集合树 `integration/feed-badge-20261229`（feature `feat/feed-badge-20261229` 合入 main 后的最新修复），待独立审查与 k 验收后合并主树**（未合 main、未 push、未发版、未改 GitHub 仓库）
- 沿革：v1「四角分工」被否 → v2「左下叠一摞」被否（位置应为右下）→ v3「右下迷你头像组、横向相叠、向右散开」被否（超出头像框、订阅栏展开不对）→ v4「右下斜向硬币摞 + 向下展开」（k 认可展开方式 / 条目左侧沟 / 订阅栏白底浮层小卡片 / 开关与范围）→ v5「HeroUI AvatarGroup 式横向紧叠、步进 4px、右缘外探」被否 → v6「步进 3px、左右都不越出头像框」（k 语音输入更正：**不要往左顶，可以往右顶，但右边有边界，到边界后再加要更紧密**）→ **v7：身份角标整枚钉在头像右下角原位不动，其余往右紧叠——不往左顶、只往右长；最多长出头像右缘 6px 到边界；到边界后再加角标就收紧步进（总宽锁死 16px）；悬浮 / 点击 / 键盘聚焦时身份留在角上，后层向左下汇到身份正下方一列；条目栏落在头像下方左侧沟，订阅栏垫白底浮层小卡片**。
- 草图：同目录 [`index.html`](./index.html)（可真实悬浮、点击、键盘操作）；截图：`shots/`（01–15）。
- 本轮 k 追加需求（已实现）：
  1. 做成**通用能力**，插件可在 manifest 声明徽标并由宿主统一查询、显示和挂载；
  2. 设置页提供**全局统一设置**：总开关、显示范围（仅订阅栏 / 仅条目 / 都显示）、逐个徽标显示 / 隐藏；
  3. 「编辑订阅」和「文件夹批量设置」接入同一套控制，并支持逐订阅 / 逐文件夹覆盖；
  4. 范围三档：**仅订阅栏（默认）/ 仅条目 / 都显示**；
  5. 展开角标向下滑时必须是**顶层临时浮层**，不能被分类标题等后续内容覆盖或裁切；
  6. **每枚角标（含插件徽标）悬浮都要有文字提示**：第一行标题、第二行解释；插件 manifest 的 `label` 与 `description` 均为必填。

## 1. 要解决的问题

- Miniflux 同步源徽标与 GitHub 图标徽标都叠在订阅图标右下角，双存时同步源会顶掉图标徽标；后续推荐视图的「视图类型」标记还要再挤进来。
- 插件想挂自己的徽标（如 GitHub 仓库 / Release、Bilibili 直播）没有通用口子。
- 徽标是否显示、显示在哪里，需要统一管理：全局一处配置、单个订阅可覆盖、文件夹可批量覆盖。

## 2. 设计结论

### 2.1 参考与取舍

| 参考 | 做法 | 本设计取什么 |
| --- | --- | --- |
| HeroUI v3 AvatarGroup（`avatar-group.css`） | 圆片相叠；`overlap="ring"` 用背景色接缝描边；`max` 溢出收成 `+N` | 圆片 + 1px 背景色接缝描边（缩到 10px 角标）；叠得更紧（步进 3px、只露 2px 边）；**不做 `+N`、不加新头像**，到边界后收紧步进而不是外扩 |
| HASH Design / Koala UI AvatarGroup | 悬浮被盖住的那枚抬到最前；溢出用 `+N` | 悬浮 / 点击 / 聚焦时把后层展开成整列，每枚整枚露出 |
| 折叠文件夹式堆叠（k 的初始方向） | 叠在一起、悬浮 / 点击错开 | 收起 = 钉在右下角往右紧叠；展开 = 身份留在角上不动，后层向左下汇成一列 |

### 2.2 收起态：钉住右下角、只往右长、到边界收紧

- **锚点**（2026-12-31 修订）：身份角标整枚钉在头像右下角、右缘与下缘各外探 2px，与左上角未读标记的外探距离镜像一致（`left: calc(100% - var(--fb-chip) + var(--fb-out)); bottom: calc(-1 * var(--fb-out)); --fb-out: 2px`；20px 头像 x=12..22、y=12..22，16px 侧栏图标 x=8..18），不随枚数移动；其余角标叠在它右边。
- **形态**：每枚 10px 圆片，1px 背景色接缝描边（`box-shadow: 0 0 0 1px var(--ring)`）；插件徽标图标占满圆片，同步源 / 视图图标 6.5px 居中。
- **叠法**：flex 横排，从左到右 = 前 → 后（`z-index: calc(9 - var(--i))`，`--i:0` 是身份），相邻 `margin-left: calc(var(--step) - 10px)`；默认步进 3px（每枚露 2px 边 + 1px 接缝）。
- **枚数总占**（2026-12-31 修订）：首枚右缘已外探头像 2px（20px 头像右缘 22px）；其余往右紧叠，整摞右缘仍锁死在头像右缘 +6px（条目正文 / 侧栏名字从 +8px 起，留 2px 间隙）。
- **到边界后的兜底**：首枚占掉 2px 后剩余步进预算 4px，步进取 `min(3px, 4px / (n - 1))`（2 枚 3px、3 枚 2px、4 枚 4/3px、5 枚 1px），右缘恒为头像右缘 +6px。**到边界后不是继续外扩，而是自动收紧步进**。
- **层序（左 → 右 = 前 → 后）**：身份（同步源优先，否则图标徽标）→ 其余图标徽标（双存时保留不再被顶掉）→ 插件通用徽标（`pluginBadges`，后端按插件 id / 徽标键稳定排序）→ 视图角标（`view`）。只有视图角标时它独自站最左（身份）。

### 2.3 展开态：向下汇成一列（悬浮 / 点击 / 键盘聚焦）

- **触发**：鼠标悬浮头像 / 角标、点击钉住（触屏点按）、键盘聚焦（`:focus-visible`）；移开、点击外部或 `Esc` 收回（`Esc` 同时把焦点移出头像，避免 `:focus-visible` 让展开态残留）。
- **形态**：身份（`--i:0`）留在角上不动，后层 `translate(calc(var(--i) * var(--step) * var(--fb-dir) * -1), calc(var(--i) * 12px))` 向左下汇到身份正下方一列（镜像变体 `--fb-dir: -1` 向右下汇列；从上到下：身份 → 后层），列步进 12px（2px 缝），每枚整枚露出；后层延迟 `i × 30ms`。
- **展开态统一走顶层 portal 浮层（订阅栏与条目栏共用）**：侧栏 `.list-box` 的 `overflow: clip`、`FeedCategory` 折叠容器的 `overflow-hidden`，以及条目行的 `overflow-hidden` 都会裁切/盖住向下展开的角标（曾出现分类标题「社交」盖在展开列上）。展开态用 `createPortal` 挂到 `document.body` 下的 `[data-slot="feed-icon-badges-overlay"]`：`position: fixed`（rect 取头像 / 图标根的 `getBoundingClientRect`，监听 scroll / resize 更新）、`z-index: 100002`（高于移动端 HeroUI Drawer overlay `100000`，低于 toast `100010`）。**订阅栏**多一层白底卡片 `.krss-fb-portal-card`（宽 = 浮层头像宽 + 8px、以头像为中心左右各 4px；上缘头像上方 6px、下缘到展开列最后一枚下方 4px；圆角 8px、1px 描边 + 轻投影）与头像副本：侧栏头像副本放大到 24px（常态 16px 的 1.5 倍，白卡 32px 宽，居中原 16px 头像、左/上各偏移 -4px），身份角标钉在 24px 头像右下角，避免 16px 图标在 24px 宽白条里被 10px 角标盖掉大半而显得过小（§7.8 实测）；**条目栏**不画卡片/头像副本，沿用原 20px 头像尺寸，只放展开角标栈，落在头像下方左侧沟，不压标题正文。root 加 `data-portal-active` 隐藏内联栈与旧 `::before` 卡片。悬停/聚焦/钉住状态由 JS 维护（160ms 离开缓冲、浮层内 pointerdown 不触发外部关闭、点击浮层等价点击头像、`Esc` 收起并失焦、`suppressHoverRef` 防止收起后指针仍在立刻复开）；`style` 里的自定义 CSS 变量（如 `--fb-ring`）透传到浮层。
- **悬浮桥**：浮层角标栈自身承接指针事件，指针从一排移到下方任一枚跨过 2px 缝也不断 hover。
- **动效**：只动 `transform`，`0.2s cubic-bezier(.2,.75,.3,1)`；portal 卡片与角标用 keyframes 淡入/展开；`prefers-reduced-motion: reduce` 关闭过渡。
- **提示**：每枚角标包 Radix `Tooltip`（`delayDuration={300}`，`disableHoverableContent`——角标竖排仅间隔 2px，若允许 hover 内容会形成 grace area 卡住相邻角标，导致下一枚提示不弹或显示上一枚）；第一行标题（同步源：xxx / 视图：xxx / 图标徽标 / 插件 `label`），第二行说明（内置徽标的 i18n 说明或插件 `description`）。`TooltipContent` 用 `z-[100003]` 高于 portal 浮层；不再保留原生 `title` 以免双重提示。root 用 `aria-label` 汇总所有角标提示（单枚时为该枚提示），每枚 chip 带 `aria-label={tooltip}`；无角标时 root 才回退到头像名 `title`。

### 2.4 规则与边界

1. **左上未读不动**：未读（墨点 / 数字）默认仍在左上。
2. **未读被自定义到右下时**：未读优先，角标排水平镜像到左下（首枚钉左下、左缘与下缘各外探 2px，`left: calc(-1 * var(--fb-out) - var(--fb-maxi) * var(--fb-step))` + `flex-direction: row-reverse`，其余往左紧叠、展开时向右下汇列），浮层 portal 同一套几何（`mirror`）。
3. **视图只留图标**：推荐视图在桌面与移动统一用角标；侧栏订阅行、推荐流顶行的「视图类型」文字药丸收进角标（范围含条目时）。文件夹行无头像，保留行尾 16px 图标 chip。
4. **关掉总开关**：所有角标隐藏，推荐视图恢复名称旁文字药丸，条目恢复「同步源」文字标签。
5. **通用徽标能力**：宿主、同步源、插件图标徽标、插件 manifest 徽标统一成一张「徽标目录」；视图与显隐只认徽标键。
6. **热区**：角标区可点击 / 聚焦；点击只负责展开钉住，不触发头像原跳转；其余头像区域保持原行为。

## 3. 通用插件徽标能力（新增）

### 3.1 插件声明（manifest / SDK）

```json
{
  "badges": [
    {
      "id": "repo",
      "label": "GitHub 仓库",
      "description": "来自 GitHub 的仓库徽标",
      "icon": "badges/repo.svg"
    }
  ]
}
```

- SDK 新增 `plugin.FeedBadgeSpec`、manifest `Meta.Badges` 校验与规范化；`badges[]` 最多 32 枚；`badges[].id` 必填且唯一（≤64 字符）；`label`（≤64 字）与 `description`（≤280 字）去首尾空白后都必须非空（否则 manifest 校验报错）；`icon` 相对插件包路径（校验越界 / 符号链接 / 类型 / 大小，和插件图标同一套安全规则）。
- 插件通过通用 `FeedBadgeProvider` 可选能力（`feed-badges` RPC）按订阅回答**命中的动态徽标列表**（`[]FeedBadgeHit{id,label?,description?,revision?}`，见 §7.6）；RPC 只传精简的 `model.FeedBadgeContext`（`id/title/url/siteUrl/type/sourceType`），由 `Feed.BadgeContext()` 投影，不发送 `ProxyConfig` / `MCPConfig` / `SyncFields` / 描述 / 错误信息等敏感字段。插件未声明 / 未启用 / 调用失败 / 超时不影响订阅其它功能（只丢弃该插件徽标）。
- 宿主统一徽标键：`view`（宿主视图标记）、`icon`（旧 `feed.iconBadgePath` 图标徽标）、`sync:<pluginId>`（同步源）、`<pluginId>:<badgeId>`（插件 manifest 徽标）。
- 宿主将命中键持久化到 `feeds.plugin_badges`（迁移 91，`SchemaVersion=91`）；在图标抓取 / 回填 / `RefreshProviderIcons` 时随订阅重算并缓存；`FeedService.Add` 与刷新 `saveEntries` 两条入库路径都会经 `EnqueueIconFetch → FetchAndSaveIconForFeed` 触发重算。
- `GET /api/plugins` 下发每个插件的 `badges`（含解析后的图标 URL `/api/plugin-icons/<pluginId>/badges/<badgeId>`）与 `sync` 声明；公开只读 `GET /api/plugin-icons/:id/badges/:badge` 返回徽标图片（带 CSP / `nosniff`）。前端设置页和编辑订阅的徽标目录直接由 `buildFeedBadgeCatalog(plugins, t)` 构建。

### 3.2 前端徽标层解析

`frontend/src/lib/feed-badges.ts`：

- 层序：`sync:<pluginId>` → `icon` → `<pluginId>:<badgeId>`（`pluginBadges`，按插件 id / 徽标键稳定排序）→ `view`；只返回候选层。
- 插件徽标依赖插件目录解析标题/说明：目录未就绪（首屏异步加载 / 失败）或目录里找不到插件 / 徽标声明（已卸载 / 旧缓存残留键）时跳过该插件徽标，绝不把内部键 `plugin:badge` 显示成提示；目录加载失败后按 30s 退避，不随每次挂载重发请求。
- 全局 + 订阅设置合并：`resolveFeedBadgeSettings(overrides, global)` → `enabled`、`scope`、`isVisible(key)`；订阅覆盖优先全局，`visibility.show` 可覆盖全局隐藏列表。
- `coversPlacement(scope, placement)`：`sidebar` / `entries` / `both`。

## 4. 设置入口与覆盖语义

### 4.1 全局：设置 → 外观 → 阅读 →「卡片与列表」

插在 `未读标记` 与 `引文样式` 之间，组件 `FeedIconBadgesSettings`：

| 项 | 说明 |
| --- | --- |
| 总开关「订阅图标角标」 | 默认开；关闭后隐藏范围与逐徽标控制（渐进披露），预览显示关闭提示 |
| 显示范围 | 仅订阅栏（默认）/ 仅条目 / 都显示 |
| 徽标显隐 | 统一列出所有徽标：`视图标记`、`图标徽标`、各同步源（`Miniflux`）、各插件徽标（`GitHub 仓库`、`新版本`、`正在直播`…），逐个开关；关闭的徽标全局不显示 |
| 效果预览 | 「订阅栏」「条目」两处真实头像 + 可悬浮展开的角标示例，跟随当前选择即时变化 |

UI settings 键（`useUISettings.ts`，同步登记默认值 / 归一化 / 导入导出）：

- `feedIconBadges: boolean`，默认 `true`
- `feedIconBadgeScope: "sidebar" | "entries" | "both"`，默认 `"sidebar"`
- `feedIconBadgeHidden: string[]`，默认 `[]`

### 4.2 编辑订阅（`EditFeedDialog` → 阅读页签）

- 卡片「订阅图标角标」：角标开关三态（跟随全局 / 开 / 关）、显示范围四选（跟随全局 / 仅订阅栏 / 仅条目 / 都显示）、逐徽标三态（跟随全局 / 显示 / 隐藏）。
- **即时保存**：改动即 `PATCH /api/feeds/:id/icon-badge-overrides`，失败回滚到最近确认值并显示保存失败提示；保存后主界面角标即时生效。
- 覆盖对象 `feed.iconBadgeOverrides`：`{ enabled?: boolean; scope?: "sidebar" | "entries" | "both"; visibility?: Record<string, "show" | "hide"> }`；三项都没设置时后端归一化为 `null`。

### 4.3 文件夹批量设置（`FolderOverridesDialog` →「阅读与网络」→ 角标卡）

- 卡片「订阅图标角标」：开关四态（不修改 / 跟随全局 / 开 / 关）、显示范围五态（不修改 / 跟随全局 / 仅订阅栏 / 仅条目 / 都显示）、逐徽标四态（不修改 / 跟随全局 / 显示 / 隐藏）。
- 作用域覆盖当前文件夹自身及**全部子孙文件夹**的订阅（`folder-overrides-diff.ts` 计算）：
  - 只为真正有变化的订阅生成 `badgeUpdates`（已等于目标值的订阅不下发）；
  - 角标变化不进入 `standardChangedIds`（标准字段无改动也算有变化）；
  - 保存前进入确认层：逐条展示订阅头像、名称与「旧值 → 新值」（`徽标开关` / `显示范围` / `徽标：<label>`），只列出实际变化的订阅；
  - 清除所有覆盖时返回 `overrides: null`。
- `PATCH /api/feeds/:id/icon-badge-overrides` 由服务端校验 scope / visibility 值，写入 `feeds.icon_badge_overrides` JSON 列。

### 4.4 生效优先级

1. 订阅级 `enabled` / `scope` / `visibility[key]` 优先；
2. 否则全局 `feedIconBadges` / `feedIconBadgeScope` / `feedIconBadgeHidden`；
3. 订阅级 `visibility[key] === "show"` 可以覆盖全局隐藏；`"hide"` 覆盖全局显示。

## 5. 状态矩阵（全局）

| 开关 · 范围 | 订阅栏 | 条目（条目列表 / 推荐流 / 通知） |
| --- | --- | --- |
| **开 · 仅订阅栏**（默认） | 角标全开；推荐视图文字药丸收成角标；文件夹行文字药丸改为图标 chip | 无角标；推荐流文字药丸保留 |
| 开 · 仅条目 | 无角标；推荐视图恢复文字药丸（`useFeedBadgeViewInStack=false`）；同步源/插件/图标徽标直接隐藏（无文字兜底） | 角标全开；推荐流顶行文字药丸收掉 |
| 开 · 都显示 | 角标全开；推荐视图文字药丸收成角标 | 角标全开；推荐流顶行文字药丸收掉 |
| 关 | 无角标；推荐视图恢复文字药丸；同步源/插件/图标徽标隐藏 | 无角标；推荐视图恢复文字药丸；同步源/插件/图标徽标隐藏 |

- 升级用户默认「开 + 仅订阅栏」：订阅栏外观基本不变（单枚钉回右下角原位；双存时多一枚垫在右侧；三枚出头像 6px）。
- 单个订阅可覆盖任意一档；关闭单个订阅角标后其两处都不显示（推荐流恢复该条文字药丸）；文件夹批量可统一设置一批订阅。

## 6. 实现落点

### 前端

- `components/feed/FeedIconBadges.tsx` + `feed-icon-badges.css`：统一角标组件（头像 + 头像图 / 占位 + 角标层叠 / 展开 / 可选 `onAvatarClick`）；根节点 `data-slot="feed-icon-badges"`，每枚 `data-badge-key` / `data-badge-source`，`data-placement="sidebar|entry"`，`data-badge-count`，`aria-expanded` 跟随钉住态。
- `components/feed/FeedBadgeCatalogIcon.tsx`：设置页 / 编辑订阅 / 批量设置里渲染目录徽标图标。
- `components/settings/FeedIconBadgesSettings.tsx`：全局统一设置（外观 → 阅读）。
- `components/sidebar/FolderOverridesDialog.tsx`、`folder-overrides-diff.ts`：文件夹批量与确认层。
- `components/settings/tabs/EditFeedDialog.tsx`：编辑订阅角标覆盖与即时保存。
- `hooks/useFeedBadgeViewInStack.ts`：判断当前推荐流是否把视图标记收进角标；`hooks/useFeeds.ts` / `api/index.ts` 增角标覆盖 mutation。
- `plugins/plugin-catalog-store.ts` + `usePluginCatalogLite`：不依赖 react-query Provider 的模块级插件目录快照（5 分钟 TTL，测试环境跳过网络），供任意位置（设置表格、侧栏）读取插件徽标定义。
- 替换调用点：`FeedItem`、`FeedCategory`、`Sidebar`、`SmartViewFolder`、`ArticleRowsList`、`ArticlePlainList`、`EntryListItem`、`NotificationCards`、`NotificationTimeline`、`RecommendAvatarCard`、`RecommendSourceRow`、`FeedsSettings`。旧 `FeedIconWithSyncSourceBadge.tsx` 已删除（无调用点）。
- `i18n`：`common.json` 中英同步新增 `feeds.feed_badge_*`、`appearance_reading.feed_icon_badge*`。

### 后端

- 迁移 91：`feeds` 新增 `plugin_badges TEXT`、`icon_badge_overrides TEXT`；`SchemaVersion=91`；合并 main 后确认 Migration 90/91 源码顺序为 90 → 91。
- 模型 / 仓库：`model.Feed` 增 `PluginBadges []string`、`IconBadgeOverrides *FeedIconBadgeOverrides`；`FeedRepository.UpdatePluginBadges`、`UpdateIconBadgeOverrides`；feed JSON 输出 `pluginBadges`、`iconBadgeOverrides`。
- `service/feed_badge.go`：`resolveFeedBadges` / `updateFeedBadges`；`icon_service.go` 在 `FetchAndSaveIconForFeed`、`BackfillIcons`、`RefreshProviderIcons` 调用；`plugin_host.go` manifest 校验与规范化 `badges`；`plugin_icon.go` 徽标图标路由解析。
- `handler/feed_handler.go`：`PATCH /api/feeds/:id/icon-badge-overrides`；`handler/plugin_handler.go`：`/api/plugins` 输出 `badges`（修复 `pluginCatalogItem` 投影遗漏）；路由公开只读徽标图片路由。
- SDK：`sdk/plugin/feed_badge.go`、`registry_feed_badge.go`、`serve.go` 新增 `feed-badges` RPC，`remote.go` 客户端方法；`sdk/model/feed.go` 模型与校验。

## 7. 验证记录

### 7.1 单元测试（最终质量门见 §7.3）

- 前端：`FeedIconBadges.test.tsx`（2 枚 step=3px / 3 枚 step=2px / 5 枚 step=1px；外探 2px 与镜像几何样式断言；点击 / Enter / Esc（含失焦）/ 外部点击；全局开关 / 范围 / 隐藏 / 订阅覆盖；未命中范围 count=0；单枚点击回调；未读右下镜像及浮层镜像类）；`unread-indicator.test.tsx`（未读标记 z-index 高于悬浮图标 30 层）；`folder-overrides-diff.test.ts` 追加角标开关 / 范围 / 逐徽标 diff 与 `badgeUpdates`、清除覆盖为 `null`；`EditFeedDialog.test.tsx` 追加角标覆盖即时保存与失败回滚；旧断言迁移到 `feed-icon-badges`。
- 后端：SDK `FeedBadgeSpec` 解析校验；`service/feed_badge_test.go`、`plugin_badge_internal_test.go`；`repository/feed_badge_test.go`；`handler/feed_badge_handler_test.go`、`routes_test.go`（PATCH overrides）；`plugin_handler_test.go` 新增 `/api/plugins` `badges` 投影断言。

### 7.2 ego 浏览器真实 UI 实测（隔离后端 18092 + Vite 15173，1440×900 / 390×844）

- **侧栏 5 枚（Miniflux + 图标 + GitHub 仓库 + 正在直播 + 视图：文章）**：收起 `data-badge-count=5`、步进 1.5px，身份在 x6/y6 不动，其余 x=7.5/9/10.5/12、y=6，总宽 16px、最大出头像右缘 6px；悬浮 → 5 枚 x 全 6、y=6/18/30/42/54，白底卡片垫在头像与角标之下；`aria-label` 完整列出 5 枚名称。
- **全局设置页**：外观 → 阅读 →「订阅图标角标」渲染开关、显示范围三档（默认仅订阅栏选中）、6 项徽标目录（视图标记 / 图标徽标 / 正在直播 / GitHub 仓库 / 新版本 / Miniflux）；关闭「GitHub 仓库」→ 预览 6→5 枚且实际侧栏同步少一枚；切「都显示」→ 预览订阅栏与条目均 5 枚；关闭总开关 → 主界面所有角标消失，侧栏与条目恢复「Miniflux」「synced via Miniflux」文字标签；重新打开恢复正常。
- **文件夹批量设置**：右键「技术」→ 批量设置订阅 → 阅读与网络 → 角标卡；选择显示范围「仅条目」、视图标记「隐藏」、GitHub 仓库「显示」→ 保存弹出确认层，列出 5 条订阅及旧值 → 新值（无变化的字段不列）；确认后 `GET /api/feeds` 中 5 条订阅的 `iconBadgeOverrides` 全部更新，主界面立即生效：feed1 侧栏 0 枚 / 条目 4 枚（sync、icon、GitHub 仓库、正在直播；视图已隐藏），feed4/5/6 同步覆盖。
- **编辑订阅**：右键「Miniflux 技术日报」→ 编辑 → 阅读页签 → 角标卡回显当前覆盖（范围仅条目、视图隐藏、GitHub 仓库显示）；点「都显示」立即 PATCH 并 toast「已保存」，再把视图标记改「显示」、GitHub 仓库改「隐藏」→ API 立即更新为 `{scope:"both",visibility:{view:"show",repo:"hide"}}`，关闭弹窗后侧栏与条目即时变为 4 枚（sync、icon、正在直播、视图）。
- **文章视图 / 推荐视图**：角标在条目头像下方展开完整可见，未被卡片 `overflow-hidden` 裁切；文章视图条目不再重复显示「视图：文章」角标（侧栏仍保留）。
- **深色模式**：设置页 / 预览 / 侧栏 / 条目角标准确使用深色背景接缝与卡片；文字与图标可辨。
- **移动端 390×844**：推荐流条目角标点按展开列完整露出（不裁切、不挡标题）；抽屉侧栏订阅角标点按展开为带底卡的纵列。
- **交互修正**：`Esc` 在 `focus-visible` 状态下会同时 `blur()` 头像，收起后不会因焦点残留而重新展开（`FeedIconBadges.test.tsx` 断言 `document.activeElement !== root`）。
- **文件夹批量角标卡布局**：将角标开关说明列限宽 `288px`，四态控件「不修改 / 跟随全局 / 开 / 关」保持单行（原 185px 宽时「关」换行）。

### 7.3 质量门（集合树最终代码 `4c505ff7`）

- 前端：`bunx tsc -b` **EXIT=0**；`bun run test` **382 文件 / 4031 用例通过 EXIT=0**（日志 `/tmp/krss-feed-badge-int-fe-test4.log`）。
- 后端：`GOFLAGS=-timeout=25m PATH="$HOME/go/bin:$PATH" make test` **EXIT=0**（`internal/service` -race 872.126s；日志 `/tmp/krss-feed-badge-int-maketest2.log`）；`make lint` **0 issues**；`go build ./...` 通过；SDK `go test ./...` 全部 ok；`make docs`（swag init）无额外 diff。
- `impeccable detect --json --changed`：`[]`。
- 注意：`make test` 必须带 `GOFLAGS=-timeout=25m`（service 包 -race 约 10–15 分钟，默认 10m 会超时）。

### 7.4 二轮返修 ego 实测（集合树预览后端 18093 + Vite 15194，数据 `/tmp/krss-feed-badge-int-data`）

- **顶层浮层覆盖**：侧栏 5 枚展开挂在 `document.body` 的 `[data-slot="feed-icon-badges-overlay"]`，chip y=253.5/265.5/277.5/289.5/301.5、x=38，白卡 x=28 y=241.5 w=24 h=74；`elementsFromPoint` 最底层 chip 在最上层，依次为 chip → 白卡 → 下方文件夹文本，分类标题不再遮盖/裁切。
- **状态互通**：悬浮展开 → 移入浮层 → 点击钉住 → 移开仍保持 → 外部点击关闭 → Esc 关闭且指针仍在不再复开 → 离开再悬浮正常 → 再次点击收起；截图 `/tmp/feed-badge-shots/int-04-zoom.png`。
- **每枚悬浮说明**（真实鼠标移动 700–900ms，Radix `disableHoverableContent` 修复相邻 12px 角标提示串台/不弹）：
  - `sync:miniflux`：「同步源：Miniflux / 同步源插件（如 Miniflux）的托管标记」
  - `icon`：「图标徽标 / 插件在订阅图标旁提供的次图标（旧图标徽标）」
  - `github:repo`：「GitHub 仓库 / 来自 GitHub 的仓库徽标」
  - `bilibili:live`：「正在直播 / UP 主正在直播时显示的徽标」
  - `view`：「视图：文章 / 推荐视图里标出订阅 / 条目属于哪个内容视图」
  - feed2 `github:release`：「新版本 / 仓库发布了新版本时显示的徽标」
  截图 `/tmp/feed-badge-shots/int-06-tooltip-plugin.png`、`int-07-tooltip-view.png`、`int-08-tooltip-release.png`。
- 实测边界：单枚角标 root `aria-label` = 该枚标题（如「同步源：Miniflux」），多枚 root `aria-label` =「图标角标：…」汇总列表，chip 各自带 `aria-label`；不再输出原生 `title`（无角标时 root 才回退 `title={avatarTitle}`）。
- 无障碍补充：root 带 `aria-description`（拼出每枚「标题：说明」），`aria-expanded` 反映实际展开状态（含 hover/focus）；`aria-label` 单枚 = 该枚标题、多枚 = 汇总标题。文件夹行 `folder-view-chip` 也用同一 Radix Tooltip（标题 + 解释）。
- 待观察：键盘聚焦 root 可展开/收起并读写汇总标题与说明，但逐枚 chip 没有单独键盘焦点（逐枚说明主要靠鼠标悬浮 tooltip）。

### 7.5 独立审查与返修（审查者结论：初版暂不可交付）

独立审查列出 4 项 P1 与 9 项 P2，已全部修复并在集合树重跑质量门：

- **P1-1 设置页预览丢描述**：`catalogEntryToLayer` 漏拷 `description`，已补并加 `FeedBadgeCatalogIcon.test.tsx`。
- **P1-2 插件徽标漏出内部键**：`resolveFeedBadgeLayers` 在插件目录未就绪/请求失败时回退成 `pluginId:badgeId`、已卸载插件也继续渲染；现改为目录未就绪或声明找不到时跳过插件徽标，声明缺 `description` 用插件名兜底；`plugin-catalog-store` 失败后 30s 退避（不再随每次挂载重发请求）。补 `feed-badges.test.ts` 与 `plugin-catalog-store.test.ts`。
- **P1-3 `feed-badges` RPC 向第三方插件发完整 `model.Feed`**（含代理密码/MCP 配置/同步字段）：新增 `model.FeedBadgeContext`（仅 `id/title/url/siteUrl/type/sourceType`）+ `Feed.BadgeContext()`，SDK `FeedBadgeProvider`/remote/serve 与后端 `resolveFeedBadges` 全部改用精简上下文；补 SDK `TestFeedBadgeContext_ExcludesSensitiveFeedFields` 与 `TestRemotePlugin_FeedBadgesSendsLeanContext`。既有 `feed-icon` RPC 仍是旧签名（本次不改，记入待观察）。
- **P1-4 目录失败请求风暴**：同 P1-2，`plugin-catalog-store` 新增 `RETRY_MS=30s` 与 `lastAttemptAt`，保留旧快照并退避。
- **P2 修复**：`feedBadgeOverridesEqual` 对 `visibility` 键排序后比较（不再因键序误判脏态）；`FolderOverridesDialog` 更易触发确认；文件夹行 `folder-view-chip` 补标题+说明 Tooltip；条目栏也统一走 portal（补测试与 `--fb-ring` 等 CSS 变量透传）；`FeedIconBadges` 的 `globalSettings` 改 `useMemo`、`aria-expanded` 随真实展开态、root 补 `aria-description`；插件徽标 manifest 加数量/长度上限（32 枚、label ≤64 字、description ≤280 字）并删 `normalizePluginBadges` 死代码；更新实现落点与状态矩阵（范围仅条目时订阅栏恢复视图文字药丸，非“保持干净”）。
- **保留边界/待观察（非阻塞）**：`feed-icon` RPC 仍发送完整 `model.Feed`（既有能力，单独收敛）；每个 `FeedIconBadges` 实例挂本地 Radix `TooltipProvider` 的成本；关闭角标后 `ContentTypeBadge` 文字药丸仍用原生 `title`；旧草图 `index.html` 为历史稿；真机多尺寸截图未覆盖。

## 8. 待 k 拍板 / 待观察

- 默认范围「仅订阅栏」、默认「开」。
- 文件夹批量角标四态（不修改 / 跟随全局 / 显示 / 隐藏）与编辑订阅三态（跟随全局 / 显示 / 隐藏）为当前实现。
- 条目展开列在推荐流 / 文章列表中已验证可见；后续如果新增更矮的条目行样式（例如单行紧凑模式），需复查 `overflow-hidden` 与行高是否足够。
- `Esc` 收起会移走焦点（键盘用户需 Tab 回来），这是为了避免 `:focus-visible` 残留导致「按了 Esc 还展开」。
- **动态徽标生命周期口径待 k 确认**：k 原句「比如 Miniflux，它就不是一次性的」当前按口误处理（Miniflux 同步徽标 = `oneshot`，主播正在直播 = `persistent`，逻辑见 §7.6）；若 k 原意相反，改 manifest / `sync` 生命周期常量即可。
## 7.6 动态徽标排序与生命周期（子树 `feat/feed-badge-activity-20261229`，2026-12-29）

### 需求与语义

- **最新、有变化的排最前**：可见徽标不再固定身份优先；统一由 `orderFeedBadgeLayers` 排序：
  1. 有 `changedAt` 且仍生效（`persistent` 或 `oneshot` 未消费）的动态徽标，按 `changedAt` 倒序；
  2. 已消费的 `oneshot` 徽标，按 `changedAt` 倒序（沉到队尾）；
  3. 无 `changedAt` 的静态徽标（`view` / 未变化 `sync` / 静态 `icon` 等）按原候选顺序垫底。
  时间相同按原候选 index 稳定排序；最前一枚仍钉头像右下角，其余右叠，几何与 v7 一致。
- **一次性 / 持续由插件声明**：manifest `badges[].lifecycle` 取 `persistent`（默认，省略等价）或 `oneshot`；宿主自带的 `sync` 角标固定 `oneshot`，`icon` / `view` 固定 `persistent`。非法值在 manifest 校验/规范化阶段拒绝（`plugin_icon.go`）。
- **显示内容由插件控制**：`FeedBadgeProvider.FeedBadges` 返回 `[]FeedBadgeHit{id,label?,description?,revision?}`；`label` / `description` 非空时覆盖 manifest 静态文案（上限 64 / 280 字符，超限整枚跳过），`label` 缺省回落 manifest `label`，`description` 缺省回落 manifest `description` 或插件名兜底。
- **变化判定**：`revision` 可选；后端 `updateFeedBadges` 对每个命中键比较 `Label / Description / Revision`，任一变化或徽标从无到有即写入新的 `changedAt`（UTC RFC3339Nano），否则保留原 `changedAt`；未返回 `revision` 的插件靠文案变化 / 新出现触发新变化。同步源（Miniflux 等）拉到新条目或更新条目时，由 `syncSourceService.postProcessTouched` → `markSyncBadgeChanged` 刷新 `sync:<pluginId>` 的 `changedAt`。
- **消费时机**：前端在 `oneshot` 徽标的 Radix Tooltip 真正打开（悬浮延迟/聚焦）时记入 pending；多枚展开时等整组浮层收起（离开/外点/Esc/失焦）后一次性提交，避免鼠标停留时顺序跳动；单枚 tooltip 关闭即提交；组件卸载也会提交。跨订阅栏/条目栏按同一 `feedId` 共享消费记录（`localStorage["krss.feedBadgeConsumed.v1"]`，token = `changedAt|revision`）；token 变化（再次变化）自动作废旧消费记录并重新置顶。`persistent` 徽标悬浮不会写入消费记录。
- **k 原句修正说明**：原话「比如 Miniflux，它就不是一次性的」结合前文「当它被消费之后…再到后面去，然后再显示主播正在直播」按口误处理——Miniflux 同步徽标为一次性，主播正在直播为持续动态；若 k 原意相反，改 manifest / `sync` 生命周期常量即可。

### 数据与接口落点

- SDK：`sdk/plugin/feed_badge.go` 增 `FeedBadgeLifecyclePersistent/Oneshot`、`FeedBadgeSpec.Lifecycle`、`FeedBadgeHit`；`FeedBadgeProvider.FeedBadges` 签名改为返回 `([]FeedBadgeHit, error)`；`sdk/serve.go` `/feed-badges` 响应 `{badges:[hits]}`；`sdk/plugin/remote.go` 兼容旧 `{badgeIds}` 响应。
- 迁移 92：`feeds.badge_states TEXT`（JSON：徽标键 → `{label?,description?,revision?,changedAt?}`），`SchemaVersion=92`；`FeedRepository.UpdateBadgeStates/Get/List/Clear`；feed JSON 输出 `badgeStates`。
- 后端：`service/feed_badge.go` 重写解析/状态保存；仓库层 `MergePluginBadgeStates`（锁内重读当前列 → 保留全部 `sync:*`、按 key 替换插件状态、删除未命中旧插件键、内容/版本未变沿用旧 `changedAt`，变化刷新）与 `UpdateSyncBadgeChangedAt`（只补丁 `sync:<pluginId>.changedAt`，保留该键其它字段）串行保护 `badge_states` 读改写（§7.8）；`plugin_sync_source_service.go` 的 `markSyncBadgeChanged` 在条目新增/更新时写 `sync:<pluginId>` 变化时间；`updateFeedBadges` 只提交本次命中的插件键。
- 前端：`types/api.ts` 增 `FeedBadgeState` / `Feed.badgeStates`；`plugins/types.ts` 增 `lifecycle`；`lib/feed-badges.ts` 增 layer 动态字段、`feedBadgeStateToken`、`isFeedBadgeConsumed`、`orderFeedBadgeLayers`、`parseFeedBadgeChangedAt`（RFC3339Nano 小数秒规范 3 位 + NaN 回退）；`lib/feed-badge-consumption.ts`（含 `storage` 跨标签页同步、过期/已删订阅清理、按 feed 快照订阅）；`FeedIconBadges.tsx` 接入排序/消费/卸载提交/侧栏浮层头像 24px；`FeedItem` / `Sidebar` / `SmartViewFolder` 透传 `badgeStates`。

### 验证记录

- 前端：`tsc -b` EXIT=0；`bun run test` **386 文件 / 4053 用例通过 EXIT=0**（二轮返修后，含 `feed-badges.test.ts` 的 RFC3339Nano 6/9 位小数与 NaN 回退、`feed-badge-consumption.test.ts` 的 storage 事件/过期清理/上限、`FeedIconBadges.test.tsx` 的 feedId 变化清空 pending/过期清理/浮层头像尺寸）；新增/更新 `feed-badges.test.ts`（动态文案覆盖、最新排序、消费沉底、再变化失效置顶、persistent 不消费、feed 隔离）、`feed-badge-consumption.test.ts`、`FeedIconBadges.test.tsx`（真实 Tooltip 打开/收起后消费并重排、changedAt 变新后重新置顶）。
- 后端：`make test` 全量 **EXIT=0**（二轮返修后含 -race）；`make lint` **0 issues**；`make docs` 重新生成 swagger（`feedResponse.badgeStates`）已同步；SDK `go test ./...` 全 ok；新增仓库层合并/并发测试、`postProcessTouched` 接线测试、非法 `lifecycle` 拒绝断言、旧 `{badgeIds}` 兼容测试（§7.8）。
- ego 预览实测（Vite 15194 + 新后端 18093，数据 `/tmp/krss-feed-badge-int-data`，假插件 `github` / `bilibili` 按订阅返回动态文案与 revision）：
  - 初始 feed1（Miniflux 技术日报）订阅栏与条目栏均为 `sync:miniflux → bilibili:live → github:repo → icon → view`（`sync` 种子 changedAt 最新）；
  - 真实鼠标悬浮展开 → 等动画结束（每枚延迟 30ms）→ 悬浮 `sync:miniflux` 显示「同步源：Miniflux / 同步源插件（如 Miniflux）的托管标记」→ 离开收起后顺序变为 `bilibili:live → github:repo → sync:miniflux → icon → view`，`localStorage` 记录 `{"1":{"sync:miniflux":"2026-12-29T14:50:00Z|"}}`；条目栏同样消费重排（截图 `activity-03/04/08`）；
  - 后端把 feed1 `sync:miniflux.changedAt` 更新为 14:55 后刷新 → 旧消费 token 失效，重新 `sync:miniflux` 置顶（截图 `activity-05`）；
  - 悬浮 `bilibili:live` 显示动态文案「主播正在直播 / 房间：今晚 8 点开播 · 已播 2 小时」，离开后顺序不变且 `localStorage` 无 `bilibili:live`（persistent 不消费，截图 `activity-06`）；
  - 预览最终状态已清空消费记录、恢复 `sync:miniflux` 置顶；截图 `/tmp/feed-badge-shots/activity-09-final.png`。
- 审查：见 §7.7。

### 待观察

- 前端 feed 列表依赖页面刷新/轮询拿到新 `badgeStates`；同步源后台拉取后若页面长时间不重新拉 feeds，需要等下一次 feeds 刷新才看到最新排序（与现有徽标刷新时机一致）。
- 多枚展开时消费提交在整组浮层收起后触发，收起瞬间会重排；若 k 希望单枚 tooltip 一关闭即重排（即使浮层还开着），可调整提交时机。
- `sync` 徽标的变化时间目前只在同步源 `newCount/updatedCnt > 0` 时刷新；仅元数据（标题/图标）变更不刷新。
- 假插件仅用于预览演示，未提交入仓库。
- `badge_states` 读改写使用进程内全局互斥锁（非 per-feed、不跨实例）；单进程后端写量低足够，多副本部署需换 DB 行锁/乐观并发。


## 7.7 动态徽标独立复核（2026-12-29）

只读复核范围 `97c0f024..682982c0`（`7d8c00d6`、`e0ec9f62`、`682982c0`），工作树干净；结论：**可交付（P0 0 项，P1 0 项）**。

- 已确认需求语义、SDK/API 兼容、后端迁移 92/状态写入、前端排序/消费/提交链路、全量测试与文档证据均满足；未发现阻塞交付的缺陷。
- 保留 P2（非阻塞，已记入本文件待观察与后续跟进）：① `badge_states` 整列读改写存在低概率并发覆盖窗口（下一次刷新自愈）；② `Date.parse` 对 RFC3339Nano 6/9 位小数的依赖（当前 V8 / JavaScriptCore 实测可解析）；③ 多标签页未监听 `storage`、消费记录长期累积、`viewedBadgesRef` 未按 `feedId` 隔离、消费广播导致同页角标实例一起重渲染；④ 少量测试盲区（非法 `lifecycle` 拒绝、旧 `{badgeIds}` 兼容分支、`postProcessTouched` 接线、仅文案变化刷新 `changedAt`）；⑤ 文档口径（本轮已补 protocol manifest `lifecycle` 说明、修正旧描述并补齐待拍板项）；⑥ 上一轮保留的待观察项仍在（单枚角标不可键盘聚焦、`feed-icon` RPC 仍发完整 `Feed`、每行 `TooltipProvider` 成本、关闭角标后 `ContentTypeBadge` 原生 `title`）。
- 复核证据：前端全量 386 文件 / 4047 用例 EXIT=0；后端全量 `go test ./... -race` 0 FAIL / 0 DATA RACE、`make lint` 0 issues；swagger 已同步；ego 实测截图 `activity-01..09` 与 DESIGN §7.6 记录一致。


## 7.8 二轮返修：P2 收尾与悬浮白条 Feed 图标尺寸（2026-12-29）

### k 反馈与实测根因

- k 原话：“订阅的那个鼠标悬浮之后，不是会出现那个长条吗？那个长条白色的那一块，为什么把 Feed 的图标弄得那么小？Feed 图标应该没有那么小吧？你看一下”。
- ego 真实悬浮实测（活动子树预览 15195 + 后端 18093，1440×900）：常态侧栏图标 `.krss-fb-avatar` = 16×16；portal 内 `.krss-fb-portal-avatar` 也是 16×16（`size-4` 与 portal CSS 都没有把图片缩小），**不是图片被缩放**。真正原因是比例与遮挡：白卡宽 24px（=16+8）×高 74px（5 枚），16px 图标只占白条宽 2/3、高度约 22%；同时 10px 身份角标钉在 16px 头像右下角，覆盖头像右下约 10×10（宽高各 62.5%），回退 SVG 图标可见部分只剩左上 L 形小块，白条又窄又长，视觉上 Feed 图标显得很小。修复前实测：root 16×16（x=32,y=247.5），overlay/avatar/svg 16×16，card x=28,y=241.5,w=24,h=74；chips x=38..48，首枚 y=253.5..263.5。
- 修复：仅订阅栏 portal 头像副本放大到 24px（`portalAvatarSize = placement === "sidebar" ? Math.max(24, size + 8) : size`；常态内联头像仍 16px，portal 以原头像为中心偏移 -4px/-4px 居中覆盖），白卡宽度随变量变为 32px（=24+8），身份角标继续钉在 24px 头像右下角、其余角标仍 12px 步进向下展开；条目栏 portal 仍用原 20px，不画白卡/头像副本。
- 修复后实测：overlay/avatar/svg 24×24（x=28,y=243.5），card x=24,y=237.5,w=32,h=82（右缘 56 正好贴到侧栏标题起点 56，不遮标题；圆角 8px、白底/暗色底与描边沿用原规则），chips x=42..52：首枚 42,257.5..52,267.5（对齐 24px 头像右下角），其余 269.5/281.5/293.5/305.5；桌面侧栏、390 移动抽屉一致。截图：`shots/16-sidebar-hover-before-16px-zoom.png`（修复前）、`shots/17-sidebar-hover-after-24px-zoom.png`、`shots/18-sidebar-hover-after-dark-zoom.png`、`shots/19-mobile-drawer-hover-24px.png`。
- ego 回归（15195 活动子树）：悬浮展开 5 枚（顺序 `sync:miniflux → bilibili:live → github:repo → icon → view`），移入浮层不断 hover，点击钉住后移开仍展开，外点关闭；悬浮 `sync:miniflux` 打开真实 Tooltip（「同步源：Miniflux / 同步源插件（如 Miniflux）的托管标记」）→ 离开收起后顺序变为 `bilibili:live → github:repo → sync:miniflux → icon → view`，`localStorage["krss.feedBadgeConsumed.v1"] = {"1":{"sync:miniflux":"2026-12-29T14:55:00Z|"}}`；悬浮 `bilibili:live`（persistent）打开 Tooltip（「主播正在直播 / 房间：今晚 8 点开播 · 已播 2 小时」）后离开，顺序与消费记录不变；条目栏 portal 20×20、无 card/avatar、chips 相对位置与上一轮一致（x=635，y=87/99/111/123/135）；暗色模式白卡背景 `oklab(...)` / 描边 `rgba(255,255,255,0.1)` / 头像 24px 正常；390×844 抽屉内 sidebar portal 同样 24×24、白卡 32×82、chips x=42..52。

### P2 修复落点

- 后端并发：`FeedRepository` 新增 `MergePluginBadgeStates(ctx,id,pluginStates,now) (merged, changed, err)` 与 `UpdateSyncBadgeChangedAt(ctx,id,key,changedAt)`；仓库内包级 `feedBadgeStatesMu` 串行化所有 `badge_states` 读改写（含保留的 `UpdateBadgeStates`），锁内重读当前列再按 key 合并：保留全部 `sync:*`（防御性忽略 pluginStates 里的 `sync:` 键与空 key）、删除本次未命中的旧插件键、`Label/Description/Revision` 全等且旧 `ChangedAt` 非空才沿用否则写 `now`（无变化不写库）。`updateFeedBadges` 只提交本次命中的插件键；`markSyncBadgeChanged` 只补丁 `sync:<pluginId>.changedAt`（保留该键其它字段）；删除 `withSyncBadgeChanged` / `equalFeedBadgeStates`。测试：仓库层合并/删除/仅 Label 变化/仅 Description 变化（Revision 不变）/仅 Revision 变化/无变化不写/并发 16×2 goroutine（`-race`）；服务层 `postProcessTouched` 真实 SQLite 接线测试（有新条目刷新 `sync:miniflux.changedAt` 且保留 `gh:repo`；零新增零更新不刷新）。
- 前端时间解析：`parseFeedBadgeChangedAt` 把 RFC3339Nano 小数秒规范到 3 位毫秒后解析，空值/`NaN` 显式返回 `undefined`（排序回退静态桶、保持原候选顺序），补 6/9 位小数与非法字符串、毫秒位排序单测。
- 前端消费：`feed-badge-consumption.ts` 监听 `storage` 事件跨标签页同步（忽略其它 key，相同内容不重复通知）；`pruneFeedBadgeConsumedForFeed` 清理同 key 已过期 token（不在当前层集合的 key 保留，避免插件目录未加载误删）；`Sidebar` 按 feeds 列表 `pruneFeedBadgeConsumed` 清理已删订阅；`MAX_CONSUMED_FEEDS = 200` 上限兜底；`useFeedBadgeConsumedForFeed(feedId)` 按 feed 取快照引用，避免同页其它角标实例一起重渲染；`viewedBadgesRef` 改为 `{feedId, entries}`，feedId 变化时同步丢弃未提交记录（组件测试断言不会记到新 feed）。
- 测试盲区：`TestNormalizePluginBadges` 直接断言非法 lifecycle（`always`、` once `、`persistent;DROP`、`oneshot2`）被拒绝且错误含 `lifecycle`；SDK 旧 `{badgeIds}` 响应兼容及 `badges` 优先断言；`postProcessTouched` 接线测试；仓库层「仅文案/description 变化、revision 不变也刷新 changedAt」断言。

### 质量门（活动子树，合入集合树后同一树内容）

- 前端：`./node_modules/.bin/tsc -b` EXIT=0；`bun run test` **386 文件 / 4053 用例通过 EXIT=0**。
- 后端：`GOFLAGS=-timeout=25m PATH="$HOME/go/bin:$PATH" make test` **EXIT=0**（0 FAIL / 0 DATA RACE，含新增合并/并发/接线/生命周期用例；日志 `/tmp/feed-badge-round2/make-test.log`）；`make lint` **0 issues**；SDK `go test ./...` 全部 ok。
- `impeccable detect --json --changed` → `[]`。
- 预览：15195（活动子树）验证后停掉临时 vite；合并后 15194 已加载集合树最新代码（Vite HMR），后端 18093 保持运行供 k 验收。

### 待观察

- 仓库锁为进程内全局互斥锁（非 per-feed、不跨实例）；单进程后端写量极低足够，多副本部署需换 DB 行锁/乐观并发（代码注释已标）。
- 消费清理不删除「当前不在可见层集合里的 key」以避免插件目录未就绪误删；删掉的订阅靠 Sidebar feeds 列表清理 + 200 条上限兜底；若长期不挂 Sidebar 最多保留 200 条记录。
- 侧栏展开态头像放大 24px 是 hover 时的视觉增强，与常态 16px 有尺寸跳变（浮层白卡与头像副本淡入覆盖原头像）；若 k 希望与常态完全一致可把 `portalAvatarSize` 改回 `size`，但会回到图标在白条中过小的观感。
- 其余上轮待观察项（单枚角标不可键盘聚焦、`feed-icon` RPC 仍发完整 `Feed`、每行 `TooltipProvider` 成本、关闭角标后 `ContentTypeBadge` 原生 `title`、Miniflux 持续/一次性口径待 k 确认）仍在。
