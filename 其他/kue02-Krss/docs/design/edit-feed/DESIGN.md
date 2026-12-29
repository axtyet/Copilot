# 编辑订阅弹窗重构 · 设计方案（Feeder 双栏排版 × Krss / Tone UI）

- 日期：2026-12-28
- 基线：`main` `d49cd595`
- 草图：`docs/design/edit-feed/index.html`（`?view=overview|desktop|mobile`，分区导航与 URL 修改态可点）
- 截图：`docs/design/edit-feed/shots/`
  - `overview.png`
  - `desktop-1440-{general,ai,reading,network,general-url-edit}.png`
  - `mobile-390-{general,ai,reading,network,general-url-edit}.png`
- 参考：
  - 排版来源：Feeder 编辑订阅（`https://feeder.co/reader`，入口为订阅 / 条目右键菜单「编辑订阅」；左身份栏 + 分区导航 + 右侧卡片）
  - 设计系统：Tone UI `https://tonenote.chendahuang.com/zh` 与 `docs/design/tone-krss/DESIGN.md`
  - 项目 UI 规则：HeroUI v3 优先（`@heroui/react` 3.2.5），无现成的按 Nextflux / 既有设置页实现补
- 范围：**只重构 `frontend/src/components/settings/tabs/EditFeedDialog.tsx` 的视觉与排版**，不新增后端接口、不改保存语义、不新增 Feeder 的其它功能（删除订阅源 / 文件夹 / 颜色 / 更新频率 / 通知 / 规则 / 来源 / 导出）。

## 1. 布局

### 桌面（≥ sm）

- 双栏弹窗：宽 **800px**，高 **min(680px, calc(100dvh - 40px))**（视口 1440×900 居中），圆角沿用大容器上限（`rounded-3xl` 封顶 32px 的体系内，视觉 ~18px），`bg-background`/canvas 暖灰底，shadow-nf-md + 1px 外环。
- **左栏 rail 200px**：暖灰次级表面（`bg-secondary/40` 或等效 token），右侧 1px 发丝线（`border-border/60`），`padding: 14px 10px`。
  - 眉题「编辑订阅」（12.5px，muted，`px-2`）。
  - 身份块：`FeedAvatar` 38px 放进 38px 白底圆角盒（1px 发丝边）；订阅名 17px/650（最多两行省略，随「标题」输入实时联动：`title.trim() || feed.title`）；域名 11.5px muted（从 `feed.siteUrl || feed.url` 取 hostname，去 `www.`，取不到不显示）。
  - 分区导航 4 项（普通 `button`，沿用 `SettingsSidebar` 的导航样式）：高 32px，圆角 8px，`px-2.5`，图标 15px + 13.5px 文案，间距 9px；激活 `bg-item-active text-foreground font-semibold`，未激活 `text-muted-foreground hover:bg-item-hover`。顺序与文案：**常规 / AI / 阅读 / 网络**。
  - 左栏底部不新增「删除订阅源」等任何新入口（留白）。
- **右栏 main 600px**：`flex flex-col min-h-0`
  - 标题栏高 56px：左侧当前分区名 15.5px/650；右侧 32×32 关闭图标按钮（`X`，hover `bg-item-hover`），调用 `onOpenChange(false)`。下方 1px 发丝线。
  - 内容区：`flex-1 min-h-0 overflow-y-auto`，`padding: 18px 20px 22px`，卡片纵向间距 14px。
  - 卡片：`bg-card`（纸白）、1px `border-border/60`、大圆角（14px 观感）、`shadow-nf-sm`，内边距 16px；行间用 `divide-y divide-border/50` 发丝线，行高 ≥ 52px，标签 13.5px/500，控件右对齐。
  - 底部操作条：高 60px，上边 1px 发丝线，右对齐「取消 / 保存」；取消 ghost 描边，保存实心主色（墨黑 `bg-primary`）——沿用既有按钮语义与禁用条件。
- 分区内容：
  - **常规**：一张卡「基本信息」——
    - 标题字段：label「标题」+ 40px 输入框（沿用原生输入或 HeroUI `Input`，label 用 `htmlFor` 关联，保持 `getByLabelText("feeds.feed_title")` 可用）。
    - 订阅源地址字段：label「订阅源地址」+ **拼接组**（1px 边框圆角 10px 容器）：只读 input（单行，flex-1，无独立边框）+ 右侧带左发丝线的「复制」按钮（icon+文字；小屏可仅图标）+ 铅笔/取消修改图标按钮。编辑态切回可编辑并显示既有 `feeds.url_change_hint`。复制成功/失败沿用 `copyToClipboard`。
    - MCP 订阅（`sourceType === "mcp"`）在地址下方追加一张小卡：`feeds.mcp_config_title` + 当前摘要（`feeds.mcp_config_summary`）+ 「编辑取数配置…」按钮（打开既有 `MCPSubscriptionWizard`）；RSS 订阅不渲染。
  - **AI**：两张卡——
    - 卡 1：小标题 `feeds.overrides_group`（「订阅级覆盖」） + 三行：自动翻译 / 自动摘要 / 自动质量打分，右侧沿用 `TriStateControl`（跟随全局 / 开 / 关）。
    - 卡 2：标题行「摘要自定义提示词」+ 右对齐计数 `n / 2000`；下方 textarea（min-h ~126px）；超限红字 `feeds.summary_prompt_reminder_too_long` 并禁用保存（既有行为）。
  - **阅读**：一张卡两行——正文打开方式（`TriStateControl`：跟随全局 / 阅读模式 / 原文）；R18 内容（标签 + 既有说明小字 + `HeroSwitch` 开关；基于现有 `Switch` 或统一到 `HeroSwitch`，行为不变）。
  - **网络**：一张卡——「代理」行（`TriStateControl`：跟随上级 / 走代理 / 直连）+ 底部分隔线 + 右对齐 `ProxyEffectiveLine`（沿用组件与数据）。
- 表单与提交流程不变：名称留空 = 恢复默认提示（`feeds.title_reset_hint`）、URL 校验（`isValidFeedUrl`）、改地址前预检合并（`getFeedMergePreview` / 409 兜底）、`updateFeedUrl` → `updateFeed` → `updateFeedAI` → `updateFeedProxy` → 改地址后 `refreshFeeds(force)` + 失效 queries。跨分区 state 留在弹窗顶层，切分区不丢。

### 移动（< sm，390×844 验证）

- 全屏（`!inset-0 !translate-x-0 !translate-y-0 h-dvh w-full max-w-none max-h-none rounded-none`），`flex flex-col`，safe-area 处理沿用 SettingsModal 移动端做法。
- 顶部：眉题「编辑订阅」+ 右侧关闭 X（行高 ~44px）；下方身份块（38px 图标 + 标题 + 域名）。
- 横向分段导航：4 项等宽（图标 14px + 13px 文案），高 32px，轨道 `bg-secondary/50` 或 `bg-muted/60` 圆角 11px，激活白底胶囊 + 发丝边/微影。
- 内容区独立滚动，卡片同桌面（内边距 14px）。
- 底部操作条：白底 + 上发丝线 + safe-area 底距；「取消」固定宽 ~92px、高 42px；「保存」flex-1 高 42px。

## 2. 状态

- **URL 修改态**：点铅笔 → 可编辑 + 下方提示；再点 X → 复位 `feed.url` 并退出编辑；按钮 `aria-label`/`title` 保持 `feeds.url_edit` / `feeds.url_edit_cancel`。
- **地址冲突合并**：保留弹内确认（不嵌弹窗）。冲突时右栏内容区显示单张确认卡（`feeds.url_conflict_title` 15px/650 + `feeds.url_conflict_body` 说明）+ 操作条替换为「取消 / `feeds.url_merge_confirm`」；取消复位 URL 回表单，确认走 `handleConfirmMerge`（含 `mergingRef` 防双击）。左栏仍显示身份，分区导航可保持显示但避免切走丢失确认（建议冲突态禁用分区切换或保持当前分区即可）。
- **错误条**：`error`（URL 非法 / 更新失败 / 冲突提示）显示在当前分区内容顶部，danger 浅底圆角条；渲染位置不再挤占底部操作条。
- **保存中**：保存按钮显示 `settings.saving` 并禁用；超长时禁用逻辑不变。
- **MCP**：仅 MCP 订阅显示取数配置小卡。

## 3. 实现约定

- 组件优先：`Button` / `Input` / `TextArea` / `Switch`（走 `HeroSwitch` 包装）等 HeroUI v3；注意 HeroUI 未分层样式优先级（必要时用结构/原生类名而不是硬覆盖），必要时保留既有 `TriStateControl`、`ProxyEffectiveLine`、`FeedAvatar`、`copyToClipboard` 与 `@/components/ui/dialog`（Radix Dialog 骨架，避免嵌套 HeroUI Modal 吃掉滚轮——见移植笔记）。
- 分区切换用本地 `state` + 普通 `<button>`（沿用 SettingsSidebar 的竖向/横向分段导航套路）即可；如用 HeroUI `Tabs`，**不要渲染 `Tabs.Indicator`**（缺 `SharedElementTransition` 会抛错）。导航容器加 `role="tablist"`/`aria-selected` 或 `aria-current` 保证可访问性。
- 新增 i18n key（zh/en 同步，扁平 key 集一致）：分区名与必要结构标签，如 `feeds.edit_section_general`（常规 / General）、`feeds.edit_section_ai`（AI）、`feeds.edit_section_reading`（阅读 / Reading）、`feeds.edit_section_network`（网络 / Network）、必要的小标题（如需要）。不要留下无人引用的旧 key；`feeds.edit_feed` 仍用作弹窗标题/眉题（现译为「编辑订阅源」/「Edit Feed」，可保留）。
- 不新增任何网络请求、不改后端、不改 `Feed` 类型语义。
- 测试：更新 `EditFeedDialog.test.tsx`（切分区后再操作对应字段；保留既有 12 个行为断言），新增：分区导航切换、跨分区编辑汇总一次提交、关闭按钮调用 `onOpenChange(false)`、移动端/桌面同构渲染下导航可点、冲突态显示确认卡与按钮、URL 修改态切换、MCP 小卡。
- 验收：桌面 1440×900 与移动 390×844 无横向溢出；卡片与导航无遮挡；滚动正常；`impeccable detect --json --changed` 返回 `[]`；前端 `bun run test` exit 0 + `bunx tsc -b` 0 error + eslint 改动文件 0 error；后端未改也跑 `make test && make lint` 确认全绿。
---

# 二期增量（2026-12-28 · 基于 main `c9e2e0a0` 的一期实现）

k 在原「编辑订阅」弹窗基础上追加三项：

1. **常规顶部统计条**（Feeder 同位置）：最新帖子 / 文章每天 / 未读 / 过去 4 周柱状图。
2. **常规加「名字」「文件夹」**：把既有 `feeds.feed_title` 文案从「标题」改为「名字」；文件夹复用 `useFolders()` + `updateFeed({ folderId })`，仅列 `folder.type === feed.type` 的文件夹，空 = 无文件夹。
3. **新增「规则」分区**（导航第 2 项，常规之后）：把既有全局规则能力收进弹窗，不重造规则编辑器。

草图截图：`shots/desktop-1440-{general,rules}-v2.png`、`shots/mobile-390-{general,rules}-v2.png`。

## 4. 统计条

- 位置：常规分区内容最顶部、基本信息卡上方；其余分区不显示。
- 桌面：四列横排，无卡片底（直接落在画布上），列间 1px 发丝线，首列无左线；标签 11.5px muted，值 14px/600 `tabular-nums`。移动：一张 2×2 统计卡（纸白、14px 圆角），与下方卡片同宽。
- 四格口径：
  1. **最新帖子**：标签前 6px 绿点（`bg-success` 或既有成功色 token）；值为 `formatRelativeTime(latestEntryAt, t)`（复用 `@/lib/date-utils`，> 1 周自动显示绝对日期）；无条目显示 `—`。
  2. **文章 / 天**：近 28 天日均，保留 1 位小数（`toFixed(1)`）；无条目为 `0.0`。
  3. **未读**：`{{count}} 条未读` / `{{count}} unread`；数字复用 `useUnreadCounts()`（`/api/entries/unread-counts` 的 `counts[feed.id] ?? 0`），不塞进后端 stats 接口，避免两处口径漂移。
  4. **过去 4 周**：4 根柱，旧→新各 7 天桶；柱高按最大值归一化（全 0 时显示 4 根 2px 矮柱），每根 `title` 为「N 周前 · X 篇」（最后一根「本周 · X 篇」），容器 `role="img"` + `aria-label` 列出四周篇数。
- 数据接口（新增）：`GET /api/feeds/:id/stats`（登录鉴权）→ `{ latestEntryAt: string | null, entriesPerDay: number, weeklyCounts: [number, number, number, number] }`（旧→新）；feed 不存在 404。口径：`entries.feed_id = ?`，`published_at` 解析后与当前时间比较；近 28 天窗口 `[now-28d, now]` 内日均 = 总数 / 28（保留 1 位小数）；周桶 = `[now-7k, now-7(k-1)]` 内条目数（k=1..4）。
- 前端 hook：`useFeedStats(feedId)`（query key `["feed-stats", feedId]`，`enabled` 仅弹窗打开时；保存/改地址/刷新 feed 后失效）；请求中显示占位（值 `—`，柱 4 根 2px），失败静默显示 `—`，不阻塞表单。

## 5. 名字与文件夹

- 常规基本信息卡第一行改为两列表单（桌面 `grid-cols-2 gap-3.5`，移动堆叠）：左「名字」（i18n `feeds.feed_title` 值改为 名字 / Name，仍是 `htmlFor` 关联，`getByLabelText("feeds.feed_title")` 测试不受影响），右「文件夹」。
- 文件夹用 `Select`（`@/components/ui/select`，HeroUI Select 包装）：首项 `{ value: "", label: t("feeds.no_folder") }`（无文件夹 / No folder）+ 过滤后的文件夹；state `folderId` 初值 `feed.folderId ?? ""`，保存时 `updateFeed({ title, folderId: folderId || undefined, ... })`（既有 `updateFeed` 参数结构以当前实现为准；空串需转 undefined 或按后端空值语义处理，确保能把已有文件夹移回「无文件夹」——实现时核对后端 `folderId` 空值更新语义，若 `omitempty` 无法清空则改用既有 `moveFeedToFolder`/`PATCH /feeds/:id/folder` 或传 null，以实测为准）。
- 移动端顺序：名字 → 文件夹 → 订阅源地址。

## 6. 规则分区

- 导航顺序：**常规 / 规则 / AI / 阅读 / 网络**；「规则」项位于常规之后，图标用 lucide `ListFilter`；桌面导航项右端显示数量角标（当前订阅的直接规则数，0 时不显示），移动分段 tab 用 10px 小角标放在「规则」文字后；移动 5 项等宽、可正常点按不溢出。
- 右栏标题「规则」，不显示保存类主按钮以外的特殊按钮；底部「取消 / 保存」保持原位（规则即时生效，不随表单保存；在规则分区底部放一行 muted 小字说明：`feeds.edit_rules_live_hint`：规则即时生效，不需要点「保存」；名字、文件夹等字段仍点右下角保存）。
- 卡片 1「此订阅的规则」（header 右端 `+ 新建规则` 按钮，HeroUI ghost 小按钮）：
  - 直接规则 = `kind !== "view"` 且 `scopeType === "feed"` 且 (`scopeId === feed.id` 或 `scopeIds` 包含 `feed.id`)；
  - 每行：HeroUI Switch（行内启停，打开中/禁用态用 mutation pending 保护）→ 规则名（点击打开编辑）→ 右侧命中数 `automation.hits` 与铅笔图标按钮（打开编辑）；第二行条件→动作摘要（复用 `describeConditions` / `describeActions`，中间 `→`）；第三行 meta：`automation.last_matched` 相对时间或 `automation.never_matched`；停用规则整行降透明度并标注 `已停用`（沿用 AutomationSettings 文案）。
  - 覆写/更新规则用与 `AutomationSettings.tsx` 的 `toWritePayload(rule, position)` 等价的完整 payload，走 `useFilterMutations().update`（成功后既有逻辑失效 filters/entries/unread 等）。
  - 空状态：无直接规则时卡片内显示 `automation.empty`（可带一行提示文字 / 或沿用现有空状态语汇）+ 引导点「新建规则」。
  - 「新建规则」/ 点击行 / 铅笔：一律复用既有 `useFilterEditorStore`（`openEdit(rule)`；新建用 `openFilterEditorForFeed(feed, rules, mergeNote)`，与右键菜单同语义：已有该订阅规则时打开最早一条并提示合并）。
- 卡片 2「来自文件夹或全部订阅」（仅当有继承规则时显示）：
  - 继承规则 = `kind !== "view"` 且（`scopeType === "all"` 或 `scopeType === "folder"` 且规则范围命中该订阅所在文件夹或其祖先链）；
  - 可折叠（`<button>` header + 数量角标 + Chevron，默认展开），行内展示 scope 标签（`文件夹 · <name>` / `全部订阅`）、规则名、条件→动作摘要、铅笔编辑入口（点击打开同一规则抽屉），不显示开关（避免误改全局/文件夹规则）。
- 弹出抽屉防误关：照搬 `SettingsModal.tsx` 的 `useFilterEditorStore(s => s.open)` → `childOverlayOpen` 守卫，在 EditFeedDialog 的 `DialogContent` 上加 `onInteractOutside` / `onEscapeKeyDown`（并保留 alertdialog 判断），抽屉打开时点它/按 Esc 不得关掉编辑订阅弹窗；冲突态（确认合并卡）沿用一期禁用分区切换行为（规则分区同样禁用）。
- 规则列表用 `useFilters()`（query key `["filters"]`），规则抽屉在 App 根 `FilterEditorDialog`，保存后自动刷新；确保与弹窗 z-index 叠放正确（抽屉在弹窗之上）。

## 7. 文案与测试

- 新增/调整 zh/en i18n：`feeds.feed_title` 标题→名字 / Name；`feeds.edit_section_rules` 规则 / Rules；`feeds.no_folder` 无文件夹 / No folder；`feeds.edit_stats_*`（最新帖子 / 文章 / 天 / 未读 / `{{count}} 条未读` / 过去 4 周 / `{{weeks}} 周前 · {{count}} 篇` / 本周 · `{{count}}` 篇 / 无数据 `—`）；`feeds.edit_rules_*`（此订阅的规则 / 新建规则 / 来自文件夹或全部订阅 / 文件夹范围 / 全部订阅 / 即时生效说明 / 空状态）。
- 后端测试：repository 统计口径（空 feed、跨 28 天边界、周桶旧→新、未读不计入/只算发布）、service 透传与 1 位小数、handler 200/404/未授权；`make gen` 重生成 mock、`swag init` 重生成文档。
- 前端测试：`EditFeedDialog.test.tsx` 增加 stats 渲染与占位、文件夹选项过滤与保存 payload、规则分区列表/开关/新建/打开编辑、继承规则折叠、抽屉打开时 Dialog 不关闭、移动端 tab 数量。mock `getFeedStats` / `useUnreadCounts` / `useFolders` / `useFilters`。
- 验收：ego-browser 桌面 1440×900 + 移动 390×844 实测（含规则抽屉叠加不误关、启停生效、保存名字+文件夹、统计数字与库中一致）；impeccable detect `[]`；全量门禁。

---

# 三期增量（2026-12-28 · 基于二期 `8a45d0d9`）

k 的三期要求（全部在编辑订阅弹窗内）：

1. **文件夹下拉完整层级**：列出与订阅同 `feed.type` 的全部文件夹，按 `parentId` 构树保留任意深度父子层级（跨 type/孤儿父级当根、防环、防重复），兄弟按 `sortOrder` 升序再按 `name.localeCompare` 稳定排序；首项仍「无文件夹 / No folder」；选项按 `depth` 缩进，trigger 选中值仍只显示文件夹名；同名不同层级靠 value 区分；桌面/移动一致。
2. **最新帖子绿点 + 删除普通 footer / 全部即时保存**：
   - 「最新帖子」绿点从标签前移到值行相对时间前（`● 3 小时前`），标签保持「最新帖子」不动；无数据 `—` 不显示绿点。
   - 删除桌面/移动底部普通态「取消 / 保存」footer；冲突态「取消 / 确认合并」放进内联冲突卡片；标题栏/顶部显示轻量非按钮保存反馈（`保存中…` / 短暂 `已保存`，aria-live polite），失败走顶部错误条。
   - 即时保存：文件夹 change 立即 `PATCH /feeds/:id/folder`（乐观更新，失败回滚 + 错误条）；名字 blur/Enter 保存（trim，未变不发请求，空标题由后端回默认名并同步输入框）；摘要提示词 600ms 防抖 + blur/关闭/卸载 flush，超 2000 字符不请求并内联报错；名字/提示词都走 `PUT /feeds/:id` 且携带当前已保存 title/folderId（不传 summaryPromptReminder 以外的覆盖字段），PUT 串行/读最新 savedRef 防并发互相覆盖；AI/阅读开关 change 立即 `PATCH /feeds/:id/ai` 只发变更字段；代理模式立即 `PATCH /feeds/:id/proxy` 用返回 effective 同步并 pending 禁用控件防竞态；URL 保持铅笔编辑，编辑态 Enter/blur/确认图标提交，取消 X 用 onMouseDown preventDefault 防误提交，先校验格式再 merge preview，冲突内联卡片；规则分区即时保存保留；MCP 向导不动。
   - `useEffect([feed])` 改为只在打开/切换 `feed.id` 初始化；feeds 查询刷新不重置草稿、不跳回 general 分区。
   - 规则分区旧文案「右下角保存」等全部改即时/自动保存口径，中英同步。
3. **底部新增「来自插件 / From plugins」下拉页签**：
   - 桌面左导航在「网络」后追加第 6 项（名称严格「来自插件 / From plugins」）；移动分段 tab 第 6 项，390 宽容纳且不溢出（移动端可隐藏图标只留文字，规则数量角标保留）。图标 `Puzzle`。
   - 内容按插件分组、可折叠（下拉）分组：组头 = 插件图标 + 插件显示名（`fetchPlugins` 查询，查不到/失败回退 pluginId）+ 可选条目数 + Chevron；默认展开，组内按 order/id 稳定排序；button `aria-expanded`/`aria-controls`。
   - 空态：虚线卡片 + Puzzle 图标 +「还没有插件提供编辑订阅设置」+「安装并启用带有编辑订阅设置的插件后，会按插件显示在这里。」中英同步。
   - 通用宿主机制，不写单插件特判，按 pluginId 合并两类贡献：① 统一 area 渲染：`sdk/plugin` 新增 `AreaFeedEdit = "feed.edit"`（加入 `Areas` 与 `unifiedAreas`），前端 `areas.ts` 的 `AreaName`/`UNIFIED_AREAS` 同步；组内用既有 `AreaEntry`（variant `"settings"`，`block` 可用 block）渲染，`selection={{ feedIds: [String(feed.id)] }}`，order 排序。② 插件自定义沙箱页：`SurfaceFeedEdit Surface = "feed.edit"` 加入 `Surfaces` / 前端 `SURFACES`；registry `isPanelSurface` 允许它（仍要求 `ui:custom` 与安全相对 page 路径；仅接受 page，非 page 的 feed.edit 贡献 warn 丢弃）；组内渲染 `SandboxFrame`，`SandboxFrame` 新增可选 `feed` prop，`createPluginBridge` 的 `host:init` 新增可选 `feed: { id, title?, url?, type? }`（仅传入时出现，不改已有协议字段）；弹窗内沙箱容器稳定高度约 240–280px、内部滚动、带标题/aria。
   - 测试：sdk `go test ./...` + 后端 `make test`；后端 unified area/manifest 接受 feed.edit、旧轨 page 仅 ui:custom、安全 page、非 page 丢弃；前端分组/折叠/空态/两类合并/feedIds selection/order/插件名回退/bridge+SandboxFrame host:init feed 有无两态；i18n zh/en 同步。

---

# 文件夹批量设置改版 + 保存前确认（2026-12-28 · 子树 `feat/folder-overrides-redesign-20261228`，基线 main `180880fb`）

k 要求：侧栏文件夹右键「批量设置订阅」弹窗统一到 EditFeedDialog 语言（桌面双栏 800×560、移动全屏），保留 Save/Cancel 提交型批量语义，并增加保存前的二次确认层与按当前真实订阅数据计算的变更明细。

## 1. 主弹窗（`FolderOverridesDialog.tsx`）

- 桌面外壳：`w-[800px] max-w-[calc(100vw-32px)] h-[560px] max-h-[calc(100dvh-40px)] rounded-3xl border border-border/70 bg-background shadow-nf-md`；左栏 200px（`bg-secondary/40`，Folder 图标框 + 文件夹名 + 订阅数 + 两项导航 `AI` / `阅读与网络`），右栏 header h-14（分区标题 + `aria-live` 保存状态 + 关闭 X）、滚动内容区、底部右对齐「取消 / 保存」。
- 内容：AI 一张卡（`订阅级覆盖`：自动翻译 / 自动摘要 / 自动质量打分）；阅读与网络两张卡（正文打开方式 + R18；代理：不修改/跟随上级/走代理/直连）。多档控件为新增 `PillChoiceGroup`（独立 `ui/pill-choice-group.tsx`，不覆盖既有 `segmented-control.tsx`）：`rounded-full border border-border p-0.5` 药丸，active `bg-item-active`，`aria-pressed`，窄屏可换行。
- 移动端（`<768px`）：全屏 `!inset-0 ... h-dvh w-full max-w-none rounded-none border-0`，`safe-area-inset` 容器；顶部标题+关闭、身份块、两等宽 segmented tab（`role=tablist/tab`、`aria-selected`）、滚动内容、底部固定操作条（取消 92px、保存 flex-1、高 42px）。
- 提交语义：默认全部「不修改」；全不修改或空文件夹禁用保存；`open` 变化时重置分区/档位/错误/确认层。提交仍走 `useUpdateFeedsOverrides`（六字段 payload：keep=undefined、global=null、on=true、off=false），但只发送实际变化的 `feedIds`。
- 完整数据范围：Sidebar 传入 `allFeeds.filter(feed => feed.folderId === bulkOverridesFolderId)`（不是按当前视图/推荐计数过滤后的 `feeds`），避免「推荐」视图下丢订阅、算错变更明细。

## 2. 变更计算（`folder-overrides-diff.ts` 纯函数）

`computeFolderOverridesDiff(feeds, selection)` 按字段顺序 自动翻译 → 自动摘要 → 自动质量打分 → 正文打开方式 → R18 → 代理：

- AI 三项 / 正文打开方式：当前 `null/undefined` 都等价「跟随全局」；目标 global=`null`、on=`true`、off=`false`；语义相等则跳过。
- R18：`feed.isR18 === true` 为开，`undefined/false` 为关；目标 on/off 与当前相同则跳过。
- 代理：当前 `feed.proxyMode ?? "inherit"`（`undefined` 等价 `inherit`）；当前可能为 `smart`，显示「智能 → X」；目标 inherit/proxy/direct 与当前相同则跳过。
- 只统计至少一个选中字段会变化的订阅 → `changed`、`changedIds`；`hasCustom` 仅看**被改变字段**中当前值非默认（AI/正文显式 true/false、R18 true、代理非 inherit）；分组为 `hasCustom`（已有自定义的订阅）与 `other`（其他将改变设置的订阅）。
- i18n key 复用/补齐（zh/en 同步）：`feeds.auto_translate/auto_summary/quality_auto_score/reader_mode/r18_content`、`feeds.follow_global/on/off/reader_mode_on/off`、`proxy.override_label/follow_parent/use_proxy/direct/smart` 及 11 个 `feeds.folder_overrides_*` 新 key。

## 3. 保存前确认层

- 主「保存」不再调用 `mutateAsync`，只 `setConfirmOpen(true)`；确认层为第二层 `<Dialog>` 叠在主弹窗之上：桌面 560px 宽（`max-w-[calc(100vw-32px)]`）、最大高 `calc(100dvh-40px)`，移动全屏 + safe-area。
- 头部 FolderCog 图标框 + 「确认批量设置」+ 摘要「将改变 X 个订阅（共 Y 个订阅，其余不会变化）」；列表 `overflow-y-auto`，按「已有自定义的订阅」/「其他将改变设置的订阅」分组（空组不显示）；每行左 `FeedAvatar` + 可截断标题 + 「已有自定义」徽标，下方逐条字段 diff：字段名 + 冒号、旧值 muted、`ArrowRight` SVG、新值 `font-medium`。
- X=0：显示「所有订阅已是所选设置」，确认按钮禁用，只能返回；返回后保留主弹窗档位。
- 确认按钮提交 `diff.changedIds`；成功关闭确认层与主弹窗；部分失败/抛错关闭确认层、保留主弹窗与档位、显示原有错误条，可再次保存重试；`onOpenChange(false)` 只在全部成功后调用。
- 确认层打开时主弹窗的 Esc / 遮罩 / `onOpenChange(false)` 被守卫拦住；确认层关闭只收起确认层。
- 顺带修复 `useUpdateFeedsOverrides` 的 `hasAiChange` 未包含 `isR18` 的既有缺陷：仅选 R18 时会静默成功但无请求；修正后只改 R18 也发 AI 请求（请求体只带 `isR18`，其它字段缺省=后端保持原值）。

## 4. 测试与验收

- 纯函数：`folder-overrides-diff.test.ts` 7 例（null/undefined 语义、smart、R18、部分字段、0 变化、已有自定义、字段顺序）。
- 组件：`FolderOverridesDialog.test.tsx` 16 例（分区/默认禁用/回未选/先确认不提交/摘要与分组/avatar/diff/排除相同项/只提交 changedIds/六字段 payload/tab 保留/取消/0 变化禁用/打开重置/空 feeds/部分失败与抛错/Esc 与遮罩守卫/取消/移动全屏与 safe-area）。
- Hook：`useFeeds.overrides.test.tsx` 6 例（含仅改 R18 发 AI 请求且不带其它字段）。
- 门禁：`bun run test` 354 文件 / 3703 用例通过；`bunx tsc -b --force` 0；改动文件 eslint 0 errors；`impeccable detect --json --changed` → `[]`；zh/en i18n 2675/2675 对称。
- ego 实测（隔离预览后端 18640 / 前端 15640，隔离库 `/tmp/krss-folder-overrides-preview/data`）：桌面 1440×900 主弹窗 800×560 无横向溢出、切换阅读与网络；保存先弹确认层（560px，8 项跨组含「已有自定义」徽标与 diff），未确认不落库；取消确认回主弹窗保留档位且无请求；确认后真实请求（后端日志 8 条 overrides updated、DB autoTranslate/readerMode 更新，Jason 无变化未提交）；重复设置同值显示 0 变化且确认禁用；仅选 R18 确认后真实更新 7 条且其它字段保持；推荐视图下仍显示文件夹全部 9 个订阅；移动 390×844 从侧栏 Sheet 长按菜单打开全屏主弹窗与确认层（390×844 无溢出、safe-area、底部按钮可点、确认后关闭）。截图：`impl-shots/folder-overrides-{desktop-1440,reading-1440,mobile-390,confirm-desktop,confirm-mobile}.png`。
