# Krss 设置页精简 · 草图（2026-12-25；第一 / 二 / 三 / 四 / 五 / 六批已拍板项与验收修复已在隔离子树实施；2026-12-26 圆角改为 0–24px 可拖拽滑杆，默认 8px 保持旧版默认样式；同日完成第六批 6 项设置页改造）

参考：[https://tonenote.chendahuang.com/zh](https://tonenote.chendahuang.com/zh)（Tone UI / ToneNote 设计系统）与 `docs/design/tone-krss/DESIGN.md`。

> 状态说明：本文件最初记录「草图 A / B」的完整草拟方案。2026-12-25 k 逐项拍板了**第一批 6 件事**（基线 `c74d9faf`，已合入 main `de91e9b5`）、**第二批**（外观三子标签 + 按视图设置换形态 + 3 处收拢 + 图二 4 个保留项落位；基线 `de91e9b5` 的新子树 `feat/settings-layout-20261225`，已合入 main `40184291`）与**第三批**（基线 `40184291`；子任务 A/B/C/D 并行子树 + 集合树 `integration/settings-batch3-20261225`，**尚未合 main，待 k 验收**）及**第四批**（基线 `87fb07b8`，接在第三批集合树上并行子树 E/F/G 实施，**仍未合 main，待 k 验收**：通用 · 高级折叠、AI 子标签与折叠、网络记忆摘要 / 代理配置折叠）与**第五批**（基线 `7800b031`，接在第四批集合树上并行子树 H/I/J 实施，**仍未合 main，待 k 验收**：数据 MCP 出向摘要折叠、高级刷新历史 / 拉取折叠、外观圆角三合一；2026-12-26 按 k 拍板将圆角重做为 0–24px 可拖拽滑杆，默认 8px 保持旧版默认观感）与**第六批**（基线 `5b3fe8ba`，接在第五批集合树上并行 5 棵子树实施后合并回集合树，**仍未合 main，待 k 验收**：A 外观界面字体横向 + 圆角并入主题卡 + 主题文件独立；B 通用三卡合一「基础」；C AI 行为按草图 B 双 sheet 重排；D 订阅与文件夹图标入 tab + 工具栏合并 + 搜索与可见结果选择 / 删除；E 关于与数据导入导出合一、清理缓存 3 行、关于简化 4 行 sheet）。下方对应拍板结果为准，其余未拍板项保持原样等待后续决定。`audit.html` 已按同一拍板结果画删除线并更新标注；`index.html` 未动。

## 两张草图

1. **草图 A · 筛选清单**：`audit.html`
   - 逐项列出要**删除 / 合并 / 收拢**的内容、理由与前后对比（原草拟：11 → 9 个标签、外观 5188px → 3 个子标签、删除 13 行 + 1 个顶栏切换、合并 6 组、8 处收拢；其中**已落地：11 → 9 个标签（第一批订阅 + 文件夹、第三批数据控制 + 关于）、删除 6 项（第一批 4 项 + 第三批照片墙布局 / 悬停正文 2 项）、合并 5 组（第一 / 三批）、外观三子标签 + 按视图单面板 + 分类视图 / 文章工具栏 / 移动端样式 3 处收拢（第二批）、侧栏 3 组分组（第三批）、通用 · 高级 + AI 子标签与 4 组折叠 + 网络记忆摘要 / 配置折叠 3 处收拢（第四批）、高级刷新历史 / 拉取折叠 + 数据 MCP 摘要 2 处收拢与圆角三合一（第五批）**）。
   - 末尾 4 个待拍板问题已标注已解决 / 待拍板状态。
2. **草图 B · 最终样式**：`index.html`（纯静态交互草图）
   - `?tab=appearance&sub=theme|reading|views&view=notification|article|...`
   - `?tab=general|ai|feeds|network|advanced|data`
   - `?frame=mobile` 查看 390×844 移动端
   - `?bare=1` 隐藏顶部草图切换条
   - 侧栏、子标签、按视图分段条、折叠卡、详情展开、开关均可点。

## k 已拍板 · 本轮实施（基线 c74d9faf）

1. **通知视图只留新样式**：
   - 删除顶栏 / 移动端菜单的「目前样式 ↔ 新样式」切换按钮、`notificationCardStyle` 键、classic 渲染分支、classic 专用 props/state 与文案；
   - 删除通知专属「长贴自动展开」（`expandLongByView.notification`）与「折叠行数」（`timelineCollapseByView.notification`，该键仅通知使用，整套清理）；
   - **「正文显示位置」`notificationBodyOnHover` 保留并并入新样式**：时间轴与卡片流都支持「卡片内 / 悬停浮块」两档；触屏 / coarse pointer 沿用 inline 展开兜底；第一批时留在「外观 → 通知」原位，**第二批落到「外观 → 视图 → 按视图设置 → 通知」面板常驻行**（不埋进「更多细节」）；默认观感保持「标题 + 一句话摘要 + 展开箭头」；
   - 布局（时间轴 / 卡片流）、单列卡片、已读判定、时间粒度、时间基准第一批原位保留；第二批按视图单面板收拢（详见下）。
2. **预载并发数**：固定为 **5** 后删除设置项（`defaultUISettings`、fallback、`DEFAULT_PREFETCH_CONCURRENCY`、列表翻译并发统一为 5）。
3. **减少动态效果**：保留开关，上方增加提示「将在下一版本中删除，如果你需要就提 Issue 来保留」+ 链接 https://github.com/kue02/Krss/issues 。
4. **保留不动**：代码块行号、引文样式、第一栏订阅外观、实验性设置（第一批时为 ×5 全部保留不动；第三批按后续拍板精简为 ×3：移除照片墙布局 / 悬停正文 2 项，保留总开关 + 悬停大图 + 缩略图列表，见下）。
5. **合并「订阅」+「文件夹」**：侧栏合成一个「订阅与文件夹」标签，顶部按草图 B 做通栏胶囊分段「订阅源 / 文件夹」，标签带真实数量（`订阅源 76` / `文件夹 12` 这类；加载中显示省略号，失败且无缓存时只显示名称）；`FeedsSettings` / `FoldersSettings` 功能全保留；旧 `feeds` / `folders` 深链落到合并页并切到对应分段。
6. **合并「按来源覆盖」+「域名代理规则」**：同一张「代理规则」卡内收进按来源覆盖入口（管理覆盖…）+ 域名规则列表 + 添加规则；原有弹窗、接口与交互保留。

**第一批明确未做（待后续拍板）**：外观三子标签、按视图分段条改造、圆角三合一、视图切换样式 + 滑动方式合并、数据控制 + 关于合并、清理缓存 5 按钮合并、各类折叠 / 收拢、侧栏分组标题、死键大扫除等（其中视图切换合并、数据控制 + 关于合并、清理缓存合并、侧栏分组已由第三批实施；通用 · 高级折叠、AI 子标签与折叠、网络记忆摘要 / 配置折叠已由第四批实施；圆角三合一、高级刷新历史 / 拉取折叠、数据 MCP 摘要已由第五批实施；只剩其余死键清理（如 `unread_style_dot`）仍待拍板）。

## k 已拍板 · 第二批实施（基线 de91e9b5，子树 feat/settings-layout-20261225）

1. **外观拆三个子标签**：顶部全宽分段切换「主题 / 阅读 / 视图」，默认主题；子标签条按草图 B 的 `.subtabs-wrap` + `.s-body` 结构固定在滚动区外，正文独立滚动，不遮挡首屏卡片。
   - 主题：模式 · 浅/深配色 · 强调色 · 圆角（仍为 3 个下拉，**未合并**）· 导入 VS Code 主题。
   - 阅读：自托管字体 · 正文外观 · 界面字号 · 界面字体 · 第一栏订阅外观 · 内容区背景 · 未读标记 · 引文样式 · 代码块行号 · 减少动态效果（性能与动效组，保留开关 + 下线提示）；「文章工具栏」一行入口（弹层编辑）；「移动端样式」折叠卡（默认收起）。
   - 视图：视图切换（样式 + 滑动方式在第二批仍分两行，**未合并**；第三批已合到同一张卡，滑动方式仅经典样式显示）· 已读按钮（全局，左键执行的动作）· 按视图设置 · 分类视图一行入口。
2. **按视图设置换形态**：6 视图分段条（文章 / 图片 / 通知 / 社交 / 视频 / 播客）+ 单面板 +「更多细节」折叠；一次只显示当前视图，切换视图自动收起细节；默认「文章」。
   - 常驻行：文章 布局 / 缺全文时自动抓取 / 已读判定；图片 布局 / 多图叠加（网格档） / 已读判定；通知 布局 / 单列卡片 / **正文显示位置** / 已读判定；社交 长贴自动展开 / 已读判定；视频 布局 / 已读判定；播客 已读判定。
   - 细节行（按当前布局显示适用项，行数随布局变化）：文章 8 项（推入方向 / 覆盖条目栏 / 列表图片 / 摘要行数 / 行高 / 正文栏外框 / 移动端完整标题 / 行内快捷按钮）；图片 悬停大图行高 / 图片大小 / 多图切换 ×3；通知 时间粒度 / 时间基准；视频 每行视频数。
3. **其他标签页收拢（仅三处）**：分类视图 → 一行「N 个分类 · 拖拽排序 / 隐藏」+「管理分类视图…」弹层编辑（保留拖拽 / 隐藏 / 至少 1 个）；文章工具栏 → 一行「拖拽排序 · N 项」+「管理工具栏…」弹层编辑（保留 11 项、拖拽 / 三档 / 恢复默认）；移动端样式 → 阅读子标签内折叠卡默认收起。
4. **图二 4 个保留项落位（k 授权自行决定，全部不删）**：代码块行号 / 引文样式 / 第一栏订阅外观 → 外观 · 阅读（列表与卡片组，原位保留）；实验性设置（原 ×5；第三批按 k 拍板移除照片墙布局 / 悬停正文 2 项后为 ×3：总开关 + 悬停大图 + 缩略图列表）→ 高级标签原位不动，实验开关门控语义原样保留（不放开、不改逻辑）。减少动态效果不在图二 4 项内，仍留在外观 · 阅读。
5. **验收修复（2026-12-25，k 第二批预览反馈第 5 / 6 条）**：
   - 「订阅与文件夹」顶部改为草图 B 同款通栏 `.subtabs` 分段（真实数量 + 加载 / 失败降级），`feeds` / `folders` 深链与两个管理页原功能保留。
   - 外观子标签「主题 / 阅读 / 视图」不再 sticky 压在设置卡上：`SettingsModal` 对这两页使用「固定子标签区 + 独立滚动正文」的分栏内容区（草图 B 的 `subtabs-wrap` + `s-body`），初始与任意滚动位置、桌面 1440×900 与移动 390×844 都不遮挡、不透出。
6. **第二批未做、第三批已实施 / 剩余待拍板**：数据控制 + 关于合并为「关于与数据」、侧栏 9 标签三组分组、视图切换样式 + 滑动方式同卡、清理缓存 5 → 1 已由第三批完成（见下节）；通用 · 高级折叠、AI 模型 / 行为子标签与折叠、网络代理记忆摘要 / 配置折叠已由第四批完成（见下节）；高级刷新历史与拉取折叠、数据 MCP 摘要、圆角三合一已由第五批完成（见下节）；仍待拍板：其余死键清理（如 `unread_style_dot`）。`index.html` 未动。

## k 已拍板 · 第三批实施（基线 40184291，集合树 integration/settings-batch3-20261225，尚未合 main）

1. **彻底移除「图片视图 · 照片墙布局」与「文章视图 · 悬停正文」**（k 明确要求从项目中删除，不留残留）：
   - 删除两个实验键 `experimentalPictureWall` / `experimentalArticleHover`（类型 / 默认值 / setter / sanitize / 旧持久值兜底 / 测试）及高级 → 实验性设置中两行与 zh/en 文案；`experimental_master_hint` 的“四项”改为实际项数；实验性设置由 ×5 变 **×3**（总开关 + 悬停大图 + 缩略图列表）；
   - 删除布局值 `pictureLayout="wall"`、`articleLayout="hover"` 的选择器 / 顶栏循环 / 预设 / 渲染分支 / 悬停浮块与预览用法；整删 `frontend/src/components/picture-wall/`、`frontend/src/lib/picture-wall.ts`、`frontend/src/components/block/art-gallery.tsx` 及对应测试/仅使用样式/文案，移除仅其使用的 `three` / `@types/three` 依赖；`App.tsx`、`useVirtualizedArticleList.ts`、`EntryList.tsx`、`EntryListHeader.tsx`、`AppearanceSettings.tsx` 等引用一起清理；
   - 旧用户已存 `pictureLayout="wall"` / `articleLayout="hover"` 时安全回落到默认 `grid` / `list`（sanitize 显式白名单校验 + 测试）；全仓 grep 确认无残留；
   - **通知视图的「正文显示位置 / 悬停浮块」（`notificationBodyOnHover`、`NotificationBodyPreview`）保留不动**，只移除 EntryList 对文章 hover 的使用；`hover_multi_scope` 文案改为仅图片悬停。
2. **合并「数据控制」+「关于」为「关于与数据」**（en `About & Data`）：保留两边全部功能；`SettingsTab` / `SETTINGS_TAB_ORDER` / 标签标题 / 侧栏 / 移动端选择器 / 图标统一为一个入口；内容顺序为导入导出 / 备份（含 MCP 区原样）/ 清理缓存 / 关于与更新；旧深链 `data` 与 `about` 都落到这一页（`openWithTab("about")` / `openWithTab("data")` 等调用方与持久化 / 测试兼容）。
3. **「清理缓存」合并**：文章 / Readability / 图标 / AI / Anubis Cookie 5 个独立按钮 → 1 个「清理缓存…」按钮 + 弹层（5 项复选 + 一次确认，未选禁用确认；保留逐接口成功 / 失败结果与 loading；两个保留期天数仍留在外层）；删除旧 5 个行组件与专属文案按键，保留 API 逻辑；补齐选择 / 全选 / 取消 / 逐项调用 / 失败 / Esc / 焦点 / 移动端测试。
4. **「视图切换」同卡**：「视图切换样式（经典 / 面板）」+「视图切换滑动方式（滑动 / 挤压 / 换行）」合到同一张「视图切换」卡；**滑动方式一行仅在经典样式下显示**（面板时隐藏，不是禁用），切回经典恢复上次选项；`viewSwitcherStyle` / `viewSwitcherOverflow` 设置键与语义保持，更新文案 / 测试。
5. **侧栏三组重排**：按草图 B 最终样式，侧栏加 11px 灰字组标题（Tone UI 风格，语义可访问，不可点选）并排序：**偏好**（外观 / 通用 / AI）· **内容**（订阅与文件夹 / 自动化 / 插件）· **系统**（网络 / 高级 / 关于与数据）；`SETTINGS_TAB_ORDER`、tab 切换顺序、页面标题、深链解析与视觉顺序一致；移动端选择器同序，桌面与移动端均验证。
6. **明确未做（待拍板）**：圆角三合一（3 → 1）、通用 · 高级折叠、AI 模型 / 行为子标签与折叠、网络代理记忆摘要 / 配置折叠、高级刷新历史与拉取折叠、数据 MCP 摘要卡；其余死键清理（通用 · 高级折叠、AI 子标签与折叠、网络记忆摘要 / 配置折叠已由第四批实施）。`audit.html` 已同步第三批拍板与实施状态，`index.html` 不动。

## k 已拍板 · 第四批实施（基线 87fb07b8，集合树 integration/settings-batch3-20261225，尚未合 main）

1. **通用 · 高级折叠**：`GeneralSettings.tsx` 的「高级」`SectionCard` 改为默认收起的一行摘要「高级：导出目录 / 备用 User-Agent」（整行可点、`aria-expanded`、右侧 chevron），展开后保留导出目录 / 备用 User-Agent 输入与保存按钮、`useSettingsDirty` 脏检测、加载与保存状态；草稿 state 留在父组件，收起再展开不丢；其他卡片不动。
2. **AI 子标签与折叠**：`AISettings.tsx` 顶部改为通栏子标签「模型 / 行为」（复用 `SettingsSubTabsLayout`：固定头区 + 独立滚动正文，`SettingsModal` 的 `usesSplitContentLayout` 同步加入 `ai`，桌面与移动端无遮挡）；「模型」页保留提供商 + 分场景模型归位；「行为」页保留 5 行核心（摘要语言 / 免费翻译通道 / 自动翻译 / 自动摘要 / 条目一句话摘要），其余 4 组默认收起为摘要折叠卡：**高级选项**（兜底切回模型 / AI 走代理 / 全文后重打分 / 速率限制）、**文本朗读**（`SpeechSettings` 整个）、**阅读画像**（含重新生成 / 清空 / 确认弹层）、**质量打分预览**（打分按钮 + 历史 + 分页）；自动保存防抖、`behaviorSnapshot` 脏检测、加载态、提供商手动保存与离开确认保留；切换子标签不卸载组件、不丢未保存行为设置或提供商草稿。
3. **网络页收拢**：`NetworkSettings.tsx` 智能模式下不再直接铺域名 chips，改为一行摘要「已记住 N 个域名 · 按域记住直连 / 代理结论」+「清空记忆」+「查看」；「查看」打开单选弹层列出全部域名与直连 / 代理模式（空态 / 加载态、可滚动、窄屏无溢出、Esc 只关弹层并归还焦点）；清空保留原禁用 / 刷新 / toast 逻辑。代理配置无论启用与否默认显示摘要行（`HTTP · 主机:端口 · 已保存 / 未保存`，空配置有合理空态），点开保留类型 / 主机 / 端口 / 认证 / 测试连接 / 保存，提供收起按钮，收起不丢未保存编辑；测试 / 保存 / 摘要状态更新保留；「代理规则」组不动（第一批）。
4. **明确未做（当批待拍板，已由第五批实施）**：圆角三合一（3 → 1）、数据 MCP 摘要（k 第四批仅询问含义，第五批拍板）、高级刷新历史与拉取折叠；其余死键清理仍未拍板。`audit.html` 已同步第四批摘要、`3 · 其他标签页收拢` 三行画线与统计；`index.html` 不动。

## k 已拍板 · 第五批实施（基线 7800b031，集合树 integration/settings-batch3-20261225，尚未合 main）

1. **数据 · MCP 摘要折叠**（只动「关于与数据」里 Krss 作为 MCP 出向服务 `MCPOutboundSection`；AI「模型」页 MCP 入向连接表 `MCPServersSection` 不动）：保留卡片图标 / 标题（`data_control.mcp_outbound_title`）/ 描述，卡内默认收起为一行摘要按钮——状态摘要「已开启 / 已关闭 · X 个工具 / Y 个资源」、加载中显示「加载中…」、加载失败显示「加载失败」且仍可点开看到原错误块；右侧「管理 / 展开」+ chevron，`aria-expanded` / `aria-controls` 齐备。展开保留端点 / 协议 / 对外计数、启用出向服务与允许写操作开关、对外访问地址保存、长期 Token 复制 / 重新生成 / 撤销（含确认框）、客户端配置示例等全部内容与行为，收起不丢草稿 / 状态。
2. **高级 · 刷新历史 / 拉取折叠**：自动刷新历史默认收起为一行摘要「最近一次 今天 15:19 · 新增 2 / 失败 9」+ 条数 +「查看 / 收起」（用 `records[0]` 真实时间与 `newCount` / `failedCount`，无记录显示「暂无刷新记录」，摘要随记录变化）；拉取参数默认收起为一行摘要「每 15 分钟 · 并发 8 / 同主机 6 · 超时 15 秒」+「4 项」（用 `fetchDraft` 真实值，加载前降级「加载中…」，保存后同步）；展开保留历史时间分组 / 筛选全部 / 仅失败 / 清空确认 / 失败重试 / 明细与 4 个 NumberField / 保存 / scope 提示 / 状态文案，收起不丢未保存草稿；顺序为自动刷新历史 → 拉取参数 → 域名限速（原样）→ 实验性设置（原样）。
3. **形状 · 圆角三合一（重做为 0–24px 滑杆）**：3 个下拉（组件 / 表单 / 订阅图标）+ 预览 → 形状卡单一 **0–24px 可拖拽滑杆**（HeroUI v3 `Slider`，步长 1px、连续可拖，默认 **8px**）；行内显示当前值（如 `12px`）与 0 / 8 / 16 / 24 刻度，下方保留预览卡（按钮 / 输入框 / 下拉 / 卡片 / 两个 FeedAvatar 实时跟随）。**默认 8px 保持旧版默认观感**：`--radius = 8px`，HeroUI 原生 Button = `calc(var(--radius) * 3)` = **24px**（不再用规则把按钮压成 `var(--radius)`），表单原生 `--field-radius = calc(var(--radius) * 1.5)` = **12px**，订阅图标 `--ui-icon-radius = 8px`；**非默认按基准连续缩放**：v=12 → 按钮 36 / 表单 18 / 图标 12，v=16 → 按钮 48 / 表单 24 / 图标 16，v=24 → 按钮 72 / 表单 36 / 图标 24（全圆观感）。数据收敛为单一 `componentRadius` 数值（0–24，默认 8），移除 `fieldRadius` / `iconRadius` 的 UI、类型、默认值、setter、reset / sync 与旧 apply；旧字符串迁移 `default→8 / soft·xl→12 / large→16 / full→24 / none→0 / xs→2 / sm→4 / lg→10`，未知脏值回落 8，数字越界钳制到 0–24、NaN → 8；旧 `buttonRadius → componentRadius` 搬家链继续可用，旧 `fieldRadius` / `iconRadius` 键安全丢弃。`applyComponentRadiusToDocument(v)` 写 `--radius = {v}px`、`--ui-icon-radius = {v}px` 与 `data-component-radius` / `data-icon-radius`（字符串数值），不写内联 `--field-radius`（保留 HeroUI 原生 ×1.5），并清掉旧版 `--field-radius` / `data-field-radius` 残留。`index.css` 删除 `html[data-component-radius] [data-slot="button"]` 强制规则；大容器派生圆角（`--radius-2xl/3xl` 与 Tailwind `.rounded-2xl/3xl`）对 **所有 v 统一封顶 32px**（不再有 full 专用分支），避免 v=12–24 把设置分区 / 弹窗 / 预览容器裁成巨型椭圆。形状卡文案：行标签「圆角基准（0–24px）」/ en「Base radius (0–24px)」，描述说明「圆角基准 0–24px 连续可调，默认 8px 保持旧版默认样式；表单 ×1.5、订阅图标跟随、大容器 32px 封顶」，删除旧 `radius_default/soft/large/full` 键；预览卡按 HeroUI 原生 `min(32px, var(--radius-3xl))`（8px → 24px）。
   > 2026-12-26 验收再修正：k 看过四档下拉后拍板「直接做成一个可拖拽滑杆，既包含现在的默认值又包含以前的默认值」；遂由四档下拉重做为上述 0–24px 滑杆（默认 8px、旧版按钮 24px 观感保留），并同步文案、测试与 `audit.html`（`index.html` 未动）。
4. **明确未做（待拍板）**：仅剩其余死键清理（如 `unread_style_dot`）。`audit.html` 已同步第五批摘要、`3 · 其他标签页收拢` 高级与关于与数据画线、合并表圆角行、统计 / 剩余目标 / 4 件事 / 页脚；`index.html` 不动。

## k 已拍板 · 第六批实施（基线 5b3fe8ba，集合树 integration/settings-batch3-20261225，尚未合 main）

> 2026-12-26 k 追加 6 项设置页改造（A 外观 / B 通用 / C AI 行为 / D 订阅与文件夹 / E 关于与数据 / 文档与审查），按既有偏好从 `5b3fe8ba` 拆出 5 棵并行子树（appearance / general / ai / feeds / about），各自提交后合并回集合树统一测试、审查与归档。全部照 `docs/design/settings-refactor/index.html` 草图 B 与 Tone 风格，保留既有功能 / 脏检测 / 保存 / 确认框 / 错误态 / 测试覆盖；`index.html` 不动。

1. **A · 外观（主题 + 阅读界面字体）**
   - **界面字体横向**（`FontPairSelector` 新增 `variant?: "stack" | "inline"`，默认 `stack`；正文角色仍用 stack）：阅读页「界面字体」行改为草图 B 横向一行——左侧 `SegmentedControl`（同一字体 / 分别设置）在前，右侧宽 `Select` 在后同一行（桌面 `flex w-full min-w-0 sm:w-80`，行 `controlClassName="min-w-0 max-w-full flex-wrap"`）；切到「分别设置」时中文 / 英文两个 `Select` 紧凑向下排列（各自独立设置），重置按钮 / 写回 / 模式切换逻辑不变；提示对齐「作用于侧栏、按钮、设置等界面文字。」/ 对应英文（`ui_font_hint`）。
   - **圆角并入主题卡**：独立「形状」`SectionCard` 整体移除；「主题」卡在 模式 / 配色 / 强调色之后加入「圆角」0–24px `Slider`（默认 8px，交互 / 迁移 / reset / 数据收敛 / 测试逻辑全部保持），主题卡底部保留预览区（按钮 / 输入框 / 下拉 / 卡片 / 双 FeedAvatar 实时联动）。
   - **主题文件独立**：主题卡内虚线「从 VS Code 商店导入」移除，下方新建「主题文件」`SectionCard`（`FileBraces` 图标，一行「导入 VS Code 主题」+ hint + 右侧「导入主题…」按钮），仍打开既有 `VSCodeThemeImportModal`，Store 搜索与本地 JSON 导入都保留；配色 swatches 删除入口仍留在主题卡。新增 i18n `theme.files.{label,import_label,import_hint,import_button}`。
   - 结构：外观子标签仍为「主题 / 阅读 / 视图」；主题卡 = 模式 + 浅 / 深配色（含 swatches）+ 强调色（含 swatches）+ 圆角滑杆 + 预览；下方「主题文件」。
2. **B · 通用：「基础」三卡合一**
   - `GeneralSettings.tsx` 中「语言」「自动开启阅读模式」「R18 保护」三张独立 `SectionCard` 合并成一张「基础」卡（`SlidersHorizontal` 图标 + `divide-y` 3 行）：语言用 `SegmentedControl`（简体中文 / English）；自动开启阅读模式与 R18 保护为 Switch；保持原回调、`settingsDisabled` 禁用与失败回滚。
   - 新增 `settings.basic`（基础 / Basics），三条 hint 对齐草图 B；下方「正文视频」（`VideoEmbedSettings`）与「高级」折叠保持原样、原顺序。无旧 key 变孤儿。
3. **C · AI 行为按草图 B 重排**
   - 去掉外层包住行为页的「AI 行为」`SectionCard`；改为分组标题行「摘要与翻译」（右侧自动保存状态小字，行为不变）。
   - 第一张 sheet：摘要语言 + 免费翻译通道（编号 `1..` chips；排序 / 删除 / 添加收进「管理通道」HeroUI `Popover` 弹层，弹层内上移 / 下移 / 移除 + 剩余可加通道）。
   - 第二张 sheet（`mt-2.5` 隔 10px）：自动翻译 / 自动摘要 / 条目一句话摘要 三行开关。
   - 下方 4 个折叠项：高级选项 / 文本朗读 / 阅读画像 / 质量打分预览，顺序、默认收起、摘要与计数不变；自动保存防抖、`behaviorSnapshot` 脏检测、子标签往返不丢草稿、加载 / 错误态、API 与断言全部保留。「模型」子标签未改。
   - 删除不再使用的 `behavior_section` 与旧分组键 `behavior_group_model` / `behavior_group_quality`。
4. **D · 订阅与文件夹**
   - 顶部通栏分段标签加入 `Rss` / `Folder` 图标（`SegmentedControl.label` 原本已是 `ReactNode`）；`FeedsSettings` / `FoldersSettings` 的 `SectionCard` 标题旁图标移除（标题保留「已订阅的订阅源 (N)」/「文件夹 (N)」）；`SectionCard.icon` 改可选（无图标不渲染底板）。
   - 订阅源工具栏合并为一行（`flex flex-wrap items-center gap-2 px-1`）：筛选胶囊（全部 / 有自定义 N / 未自定义）→ spacer → 搜索框（`Search` 图标、`w-40 max-w-full`、placeholder / aria「搜索订阅源…」）→「全部更新」→「删除 (N)」。
   - 搜索：按 `title` / `url` 小写包含，与 `overrideFilter` 叠加；`visibleFeeds` / `visibleSelectedIds` 驱动全选 / 半选 / 计数 / 删除；隐藏已选项保留在 `selectedIds` 但只删除可见且勾选项；有 `feeds` 空态与 `no_matches`（「没有匹配的订阅源」）空态；刷新中转圈 / 409 / 失败、删除后 refetch 等保留。
   - 文件夹页保持「文件夹数 + 删除所选 + 警告条」，不加搜索；`FoldersSettings` 原功能不变。
   - 新增 i18n `feeds.search_placeholder` / `feeds.no_matches`；更新 `FeedsFoldersSettings.test.tsx`，新增 `FeedsSettings.test.tsx`（10 例）与 `FoldersSettings.test.tsx`（2 例）。
5. **E · 关于与数据**
   - 顺序对齐草图 B：**导入与导出 → MCP 服务器（Krss 作为 MCP）→ 清理缓存 → 关于 Krss**。
   - **导入与导出**（`SectionGroup` + `Sheet` 一张三行卡）：导入数据 / 选择文件…；导出数据 / 导出；备份与恢复 / 导出备份 + 导入备份。原备份分区多选与敏感凭证选项收进「导出备份」前弹层「备份内容」：5 个 checkbox（订阅与文件夹 / 应用设置 / 敏感凭证默认未选 / 插件 / MCP 连接）；勾选敏感凭证显示「已选择敏感凭证，导出文件将包含明文密钥。」并走强确认。OPML 选择 / 导入进度 / 取消 / 结果、导出、备份导入文件选择 / 预览 / 恢复、错误提示全部保留。
   - **MCP 服务器**：第五批折叠卡保持原样。
   - **清理缓存**（`Sheet` 3 行）：保留最近已读（30 天）/ 已清理文章保留期（180 天）/ 清理缓存…（选择并清理…）；自动保存防抖、脏检测与清理弹层（全选 / 半选 / 逐项结果 / 失败不中断 / 焦点 / Esc）全逻辑保留。
   - **关于 Krss** 简化为一张 4 行 `Sheet`：① 版本 `v{当前}` + hint「本地运行 · 可更新 · v1.4.7 · 上次检查：…」+ 必要时 blocked 文案 / 在 GitHub 查看 / 查看更新内容 / 重新检查（检查中禁用 / 转圈）；② 更新通道 + hint + 稳定版 / 开发版 `ToggleButtonGroup`；③ 自动检查更新 + Switch；④ 链接 + hint `GPL v2 · React · TypeScript · Go · SQLite` + GitHub 仓库 / 问题反馈 / 更新日志（`LINKS` 全保留）。移除品牌 logo、独立应用信息卡、独立链接卡、页脚；挂载自动检查（可关）、手动重查、更新详情弹层、忽略版本、429 / 404 / 一般失败与开发通道 404 分类提示、通道切换、自更新进度 / 禁用 / 回滚等全保留。
   - `AboutDataSettings.tsx` 两段合并，去重复外层标题与多余间距。新增 i18n `about.group_title` / `data_control.import_export_group` / `data_control.backup_row_hint`，更新缓存 / 通道 / 行提示文案，清理确认无引用旧 key（中英集合一致）。
6. **文案 / 测试 / 文档与验证**
   - i18n：清理旧 key `theme.import.button` / `theme.import.button_hint` / `appearance_shape.title` / `appearance_shape.description` / `ai_settings.behavior_section` / `ai_settings.behavior_group_model` / `ai_settings.behavior_group_quality`；补齐基线 `entry.unread_count` 中英复数键并删除未用 `entry.copy_feed_url` / `copied_feed_url`；中英扁平 key diff 均为空。新增 `settings-locale.test.ts`（用 `node:fs` + `process.cwd()` 读 `public/locales/{zh,en}/common.json`，断言全量 key 集一致、旧 key 不存在、第六批新增 key 成对）。
   - 新增 / 改写测试：`AppearanceSettings.test.tsx`、`GeneralSettings.test.tsx`、`FeedsFoldersSettings.test.tsx`、`FeedsSettings.test.tsx`、`FoldersSettings.test.tsx`、`AboutSettings.test.tsx`、`DataControl.backup.test.tsx`、`settings-locale.test.ts`；`AISettings.test.tsx` 与 `DataControl.autosave` / `cache-dialog` 行为覆盖保留。
   - 实测（2026-12-26，ego-browser 桌面 1440×900 / 移动 390×844）：6 项逐页无横向溢出（移动所有页 `dialog.scrollWidth/clientWidth = 388/388`、`doc 390/390`）；桌面外观主题卡 headings `[外观, 主题, 主题文件]`、无「形状」；主题滑杆默认 v8（Button 24 / Input 12 / Card 24 / FeedAvatar 8）；字体行 `segTop 467.5 / selTop 465.5` 同排，分别设置两 Select top `490 / 532` 紧凑；通用 h2 `[通用, 基础, 正文视频]`；AI 行为两 sheet + 管理通道 `Popover.Dialog`；订阅源搜索 / 勾选 / 删除临时行验证后恢复 76 条；关于与数据 h2 `[关于与数据, 导入与导出, MCP 服务器（Krss 作为 MCP）, 清理缓存, 关于 Krss]`；关于 4 行 sheet、更新详情弹层、重新检查后「上次检查」时间更新；备份弹层 5 个真实 checkbox 默认 `[true,true,false,true,true]`，勾第三项出现明文警告。预览库状态恢复 feeds 76 / folders 12、圆角默认 8；未合 main、未 push。
7. **明确未做（待拍板）**：其余死键清理（如 `unread_style_dot`）；备份导入的系统文件对话框交互未做自动化覆盖（沿用原预览 / 恢复实现）。`audit.html` 已同步第六批摘要 6 条全部 `.strike`、结构说明、统计 / 对比 / 4 件事 / 页脚；`DESIGN.md` 已同步本节；`index.html` 未动。

## 原草图：通知视图只保留新样式（已按上文拍板修订）

- 删除顶栏 / 移动端菜单切换按钮与 `notificationCardStyle` 键、classic 渲染分支与文案。
- 删除通知专属：长贴自动展开（通知视图）、折叠行数（通知视图）。
- **保留并并入新样式**：正文显示位置（`notificationBodyOnHover`）——卡片内 / 悬停浮块两档都可用，触屏降级卡片内。
- 保留：布局（时间轴 / 卡片流）、单列卡片、已读判定；时间粒度 / 时间基准第一批原位保留，第二批收进「通知」面板的「更多细节」。

## 原草图：删除（草拟 13 行 + 1 入口；第一 / 三批合计实际实施 6 项）

- **已拍板并删除**：通知旧样式专属 3 项（顶栏切换入口 / 长贴自动展开 / 折叠行数）+ 预载并发数（改为 5 后删，前两批 4 项）；第三批再彻底移除「图片视图 · 照片墙布局」与「文章视图 · 悬停正文」2 项（含两实验键、布局值 / 入口 / 渲染 / 组件 / 依赖 / 文案 / 测试与旧值安全回落）。
- **已拍板保留**：正文显示位置（并入新样式）、减少动态效果（保留 + 下线提示）、代码块行号、引文样式、第一栏订阅外观、实验性设置（原 ×5；第三批精简为 ×3：总开关 + 悬停大图 + 缩略图列表，原「照片墙布局 / 悬停正文」两项已按 k 拍板移除）。外观「性能与动效」组仍存在，只少 1 行。
- **未拍板、尚未实施**：草拟死键清理 `entryPrefetch`、`inoreaderSplitterAutoOff/PromptShown`、`splitterAutoHide/splitterVisibleByView`、`scrollReadDeferRemoval`、`ttsVoiceSource`、`videoMarkReadOnFinish/podcastMarkReadOnFinish`、`scrollReadByView/scrollReadTimingByView`，以及未使用 `unread_style_dot`。过期文案 `hover_multi_scope` 已随第三批移除文章悬停后改为仅图片悬停。

## 原草图：合并（草拟 6 组；第一 / 三批已确认并实施 5 组）

- **形状三圆角 → 一个 0–24px 可拖拽滑杆（默认 8px 保持旧版默认：按钮 24 / 表单 12 / 图标跟随；非默认按基准连续缩放，表单 ×1.5、大容器 32px 封顶）——已实施（第五批，单一数值 `componentRadius`；第六批并入「主题」卡）**。
- **主题导入独立 + 外观字体横向（第六批）**：主题卡内的虚线商店导入移出为独立「主题文件」卡（导入 VS Code 主题 +「导入主题…」）；界面字体改为同一行分段 + Select，分别设置紧凑向下。
- **视图切换样式 + 滑动方式 → 同一张「视图切换」卡，滑动方式仅经典样式显示——已实施（第三批）**。
- **订阅 + 文件夹 → 「订阅与文件夹」（第一批已实施）**；**数据控制 + 关于 → 「关于与数据」（第三批已实施，旧 data/about 深链兼容）**。
- **清理缓存 5 按钮 → 1 个「清理缓存…」按钮 + 弹层（第三批已实施：5 项复选 + 一次确认，未选禁用；逐接口成功/失败/loading；保留期留外层）**。
- **按来源覆盖 + 域名规则 → 「代理规则」组（第一批已实施）**。

## 原草图：收拢与排版（第二批实施 3 项、第三批侧栏分组、第四批通用 · 高级 / AI / 网络收拢、第五批高级历史 / 拉取与数据 MCP 收拢、第六批外观 / 通用 / AI / 订阅 / 关于与数据对齐草图 B 已实施，只剩死键清理待拍板）

- **已实施（第二批）**：外观 → 子标签「主题 / 阅读 / 视图」（每个子页约 1 屏，草图实测 686px）；按视图 → 6 个视图分段条 + 单面板 + 「更多细节」折叠；分类视图 / 文章工具栏 → 入口按钮 + 弹层，移动端样式 → 折叠卡。
- **已实施（第三批）**：侧栏 9 个标签按用途分 3 组（偏好 / 内容 / 系统）+ 11px 灰字组标题（不可点选、语义清楚）；`SETTINGS_TAB_ORDER`、切换顺序、页面标题、深链解析与视觉顺序一致。
- **已实施（第四批）**：通用 · 高级默认折叠一行摘要；AI → 子标签「模型 / 行为」，行为页 5 行核心 + 高级 4 项 / 朗读 / 画像 / 质量打分预览 4 组默认折叠，分场景模型归「模型」；网络 → 智能代理记忆收成 1 行摘要 + 查看弹层 / 清空，代理配置默认摘要折叠（已保存 / 未保存；代理规则合并第一批已实施）。
- **已实施（第五批）**：高级 → 自动刷新历史 / 拉取参数默认折叠为摘要行（展开保留全部历史筛选 / 清空 / 重试 / 明细与 4 个拉取字段 / 保存，收起不丢草稿）；数据 →「关于与数据」里 Krss 作为 MCP 出向服务默认折叠摘要（展开保留原长表单与错误块）；外观 → 形状卡圆角三合一（一个 0–24px 可拖拽滑杆：默认 8px 保持旧版默认，非默认按基准连续缩放；表单 ×1.5、订阅图标跟随、大容器 32px 封顶；单一数值 `componentRadius`，预览实时联动）。
- **已实施（第六批）**：外观 → 主题卡并入圆角滑杆与预览，导入主题独立为「主题文件」卡，阅读界面字体横向一行；通用 → 语言 / 自动开启阅读模式 / R18 保护合并为「基础」卡 3 行；AI 行为 → 分组标题「摘要与翻译」+ 两张 sheet（摘要语言 + 通道编号 chips + 管理通道弹层；自动翻译 / 自动摘要 / 条目一句话摘要）+ 下方 4 折叠；订阅与文件夹 → 图标入顶部分段，订阅源工具栏一行带搜索（可见结果选择 / 删除 / 空态）；关于与数据 → 导入数据 / 导出数据 / 备份与恢复合并三行一卡（备份分区与凭证警告进导出弹层）、清理缓存 3 行、关于 Krss 简化 4 行 sheet（版本状态 / 更新通道 / 自动检查 / 链接）。
- **待拍板、本轮保持原样**：其余死键清理（如 `unread_style_dot`）；实验性设置保持 ×3（总开关 + 悬停大图 + 缩略图列表）。

## 截图（`shots/`）

- `audit-full.png` — 草图 A 初版全页（历史草图；最新标注以 audit.html 为准）
- `final-theme-1440.png`、`final-reading-1440.png`、`final-views-notification-1440.png`、`final-views-article-1440.png`
- `final-general-1440.png`、`final-ai-models-1440.png`、`final-ai-behavior-1440.png`
- `final-network-1440.png`、`final-advanced-1440.png`、`final-data-1440.png`、`final-feeds-1440.png`、`final-folders-1440.png`
- `final-mobile-390.png`
- 第五批归档：`docs/dev/settings-batch5-shots/`（集合树内）；第六批归档：`docs/dev/settings-refactor-batch6-artifacts/shots/`（见 `docs/dev/settings-refactor-batch6-artifacts/`）。

## 实测

- 草图阶段 ego-browser（1440×900）：桌面各状态无横向溢出、无行内控件溢出；外观 3 个子页与 AI 两个子页均为 686px（= 容器可视高度，一屏不滚）；数据页 842px（约 1.1 屏，MCP 折叠后）；整体 document 宽度 = 1440。
- 草图阶段 ego-browser（460×920 视口、390×844 机身）：移动端 `.p-body` scrollWidth 388 = clientWidth 388，无横向溢出。
- 草图阶段 impeccable detect：仅保留 2 条 `cream-palette` 提示（Tone UI 暖纸底色是有意为之），其余检查清零。
- 本轮第一批 ego-browser 实测与截图见 `artifacts/shots/` 与 `docs/dev/变更记录.md`（集成树实测）。
