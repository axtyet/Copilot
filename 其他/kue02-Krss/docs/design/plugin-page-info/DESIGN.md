# 插件页信息补齐 · 设计方案（Tone UI × 来自插件分组）

- 日期：2026-12-28
- 基线：`main` `7bce2dfb`
- 范围：只改「设置 → 插件」页（已安装 / 发现 / 详情弹窗）与其依赖的目录、市场元数据；不动安装协议、签名校验、授权语义和其它设置页。
- 设计依据：
  - 设计系统：Tone UI `https://tonenote.chendahuang.com/zh` 与 `docs/design/tone-krss/DESIGN.md`（克制、纸白卡片、1px 发丝线、墨黑主按钮）
  - 分组来源：编辑订阅 →「来自插件」（`docs/design/edit-feed/impl-shots/desktop-1440-plugins-v3.png`）：每个插件一张可折叠分组卡，卡头 = 图标盒 + 名称 + 计数胶囊 + 折叠箭头，组内用发丝线分隔
  - 组件：HeroUI v3 优先（Popover / Disclosure / Button / Chip / Modal），不手搓新组件体系

## 1. 信息层级

### 已安装页

每个插件是一张**可折叠分组卡**（默认全部折叠），对齐「来自插件」：

```
┌──────────────────────────────────────────────────────────────┐
│ [图标][⌄] 插件名  [官方]  v0.1.0              [已启用 ○] [⋯] │
│          3.4 MB · SDK 0.1.6 · Krss ≥ 1.4.8                   │
├──────────────────────────────────────────────────────────────┤
│ 说明（展开后可见）                                            │
│ 授权 / 设置 / 任务 / 同步源（沿用现有组件，发丝线分隔）        │
└──────────────────────────────────────────────────────────────┘
```

- 卡头左侧是可折叠按钮（`aria-expanded` 随折叠切换，`aria-controls` 始终指向面板 `id`），占满剩余宽度：图标盒右侧紧邻下拉三角，之后才是名称/来源/版本/规格；开关与「⋯」卸载菜单独立在右侧，点它们不会折叠。窄屏（< md）时操作区另起一行右对齐，避免标题和规格行被挤成竖排。
- 默认全部折叠（`expandedPlugins` 初始为空）；展开状态按插件 id 记忆于本次挂载。
- 「⋯」卸载菜单中的「卸载」项配 `Trash2` 图标（与个人菜单退出项同款行内图标排布）。
- 折叠只隐藏、不卸载：展开区面板始终挂载，通过 `hidden` 属性显隐（不销毁内部组件实例），因此折叠不会丢失插件设置草稿、授权勾选或全局未保存提示注册，`aria-controls` 始终有效。
- 图标盒沿用分组样式：`28px` 方形、1px 发丝边、`bg-secondary/50`、图标 16px。
- 标题行：插件名 13px/600、来源 Chip、版本号胶囊（替代「来自插件」计数胶囊的视觉位置；插件没有自然计数，不显示无含义数字）。
- 规格行（11px muted、`tabular-nums`）：`大小 · SDK x · Krss ≥ y`；未声明写「不限」，内置插件大小写「随宿主」。
- 不兼容当前宿主的已装插件：对应规格文字改为 `text-destructive`（只提示，不阻断启停/卸载）。
- 组内继续复用现有授权、设置、任务、同步源组件；说明与 `lastError` 放在展开区顶部，折叠后隐藏。

### 发现页

列表行保持可点开详情；每行在名称下方增加规格行：

- 名称行：名称 + 来源 Chip + 版本号 +（已装/可更新提示）
- 规格行：`3.4 MB · SDK 0.1.6 · Krss ≥ 1.4.8`；未声明的字段写「不限」，当前平台无包时不显示大小。
- 与当前宿主不兼容时，未满足的那一项（SDK 或 Krss）文字标红，安装按钮置灰。

详情弹窗头部补齐同一组规格（大小、SDK、Krss），不再只显示最低宿主版本。

## 2. 不兼容安装按钮

- 视觉：与普通「安装」同尺寸的按钮，但灰底、灰字、1px 发丝边、无主色、`cursor-not-allowed`，`aria-disabled="true"`。
- 悬停：打开只读 HeroUI `Tooltip` 浮层显示原因（打开延时 100ms、关闭延时 80ms，offset 8px；由独立定时器控制，不会绕过延迟）；移出按钮/移入浮层后延时收起。
- 点击 / 键盘 Enter / 空格：同一个 Tooltip 打开并保持，直到移出/失焦/点外部；按键聚焦时即展示原因。
- 触屏点按（`hover: none`）：点按钉住同一个 Tooltip（避免点按后合成的 hover end 立刻关闭），点别处、再点一次或 Esc 收起；浮层宽度限制为 `min(20rem, 100vw - 2rem)`，390px 下不溢出。
- 触发件的点击与键盘事件 `stopPropagation`，不冒泡到外层列表行去打开详情弹窗；置灰按钮带 `aria-label`（含动作与原因摘要），规格行有不兼容的 `sr-only` 文本供读屏读取。
- 原因文案（中英同步）：
  - SDK major 不匹配：`需要 SDK v0.2.0，当前内置 SDK v0.1.6（主版本不匹配）`
  - SDK 0.x minor 不匹配：`需要 SDK v0.2.0，当前内置 SDK v0.1.6（0.x 次版本不匹配）`
  - 宿主 SDK 过旧：`需要 SDK v0.1.8，当前内置 SDK v0.1.6`
  - 宿主应用过旧：`需要 Krss v1.5.0，当前 v1.4.8`
  - 同时不满足两项时逐行列出；无结构化原因时给通用兜底文案。
- 点击置灰按钮不会触发安装确认弹窗，也不发安装请求。

## 3. 数据契约

- 兼容规则单一来源仍在后端 `plugin_compat.go`；接口只下发结构化结果：
  - `compatibility: { compatible: boolean, issues?: [{ code, requiredVersion, currentVersion }] }`
  - `code`: `sdk_major | sdk_minor | sdk_too_old | host_too_old`
- 已安装清单 `GET /api/plugins` 每项新增：`size`（字节，外部插件目录静态占用，不跟符号链接；排除规则仅作用于插件根目录的直接子项 `.home/`、`tmp/`、`plugin.log`、`plugin.sock`，嵌套目录内同名文件照常计入）、`sdkVersion`、`minHostVersion`、`compatibility`。目录大小按插件目录缓存，根目录 mtime 变化时失效；`PluginHost.Decorate` 会以磁盘 manifest 覆盖运行中的旧版本/要求值，handler 通过可选 `pluginSizeProvider` 断言补齐大小（不改动 `PluginService` 接口与 mock）。
- 市场清单 `GET /api/plugins/market` 每项新增：`size`（当前平台安装包字节数，取 `platforms[当前平台].size`）、`compatibility`；原有的 `sdkVersion`、`minHostVersion` 继续下发。
- 后端安装/更新入口仍以 `checkPluginCompat` 硬拦截，前端置灰只是提前反馈，不是安全边界。

## 4. 边界与验收

- 已安装分组：默认全部折叠；展开状态按插件 id 记忆于本次挂载；移动端 390px 无横向溢出。
- 大小格式化：`< 1 KB` 按 B，`< 1 MB` 按 KB 一位小数，其余按 MB 一位小数；0/缺省不显示虚假数字。
- 不改变授权勾选、设置保存、卸载确认、更新确认等既有行为。
- i18n 中英同步；测试覆盖：规格展示、分组折叠、不兼容按钮悬停/点击原因、不弹安装确认、后端大小与兼容判定。
- 验收：ego-browser 桌面 1440×900 + 移动 390×844（截图存 `docs/design/plugin-page-info/shots/`：`installed-{1440,390}`、`expanded-1440`、`uninstall-menu-1440`、`discover-{1440,390}`、`hover-blocked-1440`、`click-blocked-1440`、`tap-blocked-390`、`detail-{1440,390}`）；`impeccable detect --json --changed` 返回 `[]`；后端 `make test && make lint`；前端 `bun run test` + `bunx tsc -b`。

## 5. 独立审查与修复闭环

独立审查（全新上下文子代理，只读需求与集合树代码/运行结果）结论：三项需求主流程均已实现，无 P0；发现 1 个 P1、2 个 P2、5 个 P3，已全部在集合树修复并复验：

- **P1 折叠面板被条件渲染卸载，丢未保存设置草稿并清除全局未保存提示** → 展开区面板始终挂载，改为 `hidden={collapsed}` 隐藏，`aria-controls` 始终指向面板 `id`；不重挂授权/设置内部组件。单测断言折叠后 `plugin-group-body` 仍在 DOM 且 `hidden=true`；浏览器实测展开 157.25px ↔ 折叠 72px，面板始终在 DOM（折叠时 `hidden=true`）、`aria-controls="plugin-panel-cloudflare-tunnel"`、右侧开关仍可见。
- **P2 每次清单同步递归统计无缓存、嵌套目录排除过宽** → `pluginService.sizeCache sync.Map` 按插件目录缓存、根目录 mtime 变化失效；`.home/`、`tmp/`、`plugin.log`、`plugin.sock` 仅在插件根目录直接子项生效（`atRoot`）。测试覆盖嵌套 `assets/tmp`、`assets/.home`、嵌套 `plugin.log`/`plugin.sock` 计入、mtime 失效、不可读子目录跳过且兄弟文件继续计入、`PluginHost.Decorate` 以磁盘 manifest 覆盖运行中旧值、handler `pluginSizeProvider` 真实接线。
- **P2 测试缺口** → 前端补更新态 aria-label、触屏点按钉住/再点收起/点外关闭、键盘 focus/Enter/Space/失焦、悬停打开 100ms/关闭 80ms 定时器、点击置灰按钮不打开详情弹窗（`queryByRole("dialog")` 为 null）等用例；`PluginsSettings.test.tsx` 32→34 用例。
- **P3 HeroUI Tooltip 悬停延时被自定义 handler 绕过** → 用 `openTimerRef`/`closeTimerRef` 独立控制 100ms 打开、80ms 关闭；点击/聚焦/键盘立即打开。浏览器实测：移入 immediate=`false`、+150ms=`true`；移出 immediate=`true`、+120ms 淡出中、+200ms 已从 DOM 移除。
- **P3 无障碍与英文分号** → `PluginSpecs` 不兼容时加 `sr-only`「不兼容 / Incompatible」；置灰按钮 `aria-label` 改为带动作名与 `; ` 分隔的 `compat_blocked_label`，中英同步。
- **P3 市场缓存注释、验收截图重复** → `decorateMarketItem` 注释修正；`click-blocked-1440.png` 改为真实点击 `future-bridge` 展示双原因（SDK v1.0.0 + Krss v1.6.0），与 `hover-blocked-1440.png` 的 SHA-256 不同，且点击后未打开详情弹窗、未弹安装确认。

## 6. 集合树验收记录

- 设计检查：`impeccable detect --json frontend/src/components/settings/tabs/PluginsSettings.tsx` 返回 `[]`。
- 前端（最新 `fb619f78`）：定向 `PluginsSettings.test.tsx` 34/34；全量 `bun run test` **362 文件 / 3822 用例通过**（84.00s，EXIT=0，日志 `/tmp/krss-plugin-info-preview/integration-frontend-test-fb619f78.log`）；`bunx tsc -b` EXIT=0。
- 后端：定向 `go test ./internal/service -run 'TestPluginDirSize|TestPluginServiceSizeBytes'` 4/4（含不可读目录用例，0.414s）、`go test ./internal/handler -run 'TestPluginHandler_List'` 通过；全量 `make test && make lint` 结果见 `/tmp/krss-plugin-info-preview/integration-backend-gate-final.log`（`19697213` 上已跑至 EXIT=0 / 0 issues，`fb619f78` 只改前端分组展示，后端未动）。
- 浏览器（局域网预览 `http://192.168.5.2:18191`，`dev`/`dev`，集成树后端 18190、假市场 18092）：
  - 基础功能：桌面 1440×900 已安装 3 张分组卡（Cloudflare 24.1 MB · SDK 0.1.6 · Krss ≥ 1.4.9 标红；Notion 20.8 MB · 兼容；Tailscale 20.8 MB · Krss ≥ 1.4.9 标红）；发现页 AI 摘要（SDK 0.2.0）、Webhook 中继（Krss ≥ 1.5.0）、未来桥接（SDK 1.0.0 + Krss ≥ 1.6.0）均置灰按钮并显示原因；点击未来桥接显示两条原因、`dialogs=1`（仅设置弹窗自身）、无安装确认；移动 390×844 无横向溢出、真实 CDP touch 点按钉住原因浮层、点外收起、键盘 focus/Enter/Space 正常且 Tab 失焦关闭。
  - 最新反馈微调（默认全部折叠 / 箭头移到图标右边 / 卸载项加图标）：桌面 1440×900 刚打开时 3 张卡均为 `aria-expanded="false"`、`panel.hidden=true`、面板仍在 DOM（`aria-controls` 有效），卡高 72px；展开 Cloudflare 后卡高 157.25px、`aria-expanded="true"`、`panel.hidden=false`，再点收起回到 72px；卡头 DOM 中箭头紧邻图标盒（`icon.nextElementSibling === chevron`），实测图标 x=474、箭头 x=510、标题在箭头右侧；打开「⋯」菜单仅一项「卸载」，`[role="menuitem"]` 内为 `lucide-trash2 size-4`；移动 390×844 三张卡同样默认折叠（卡高 110px）、`scrollWidth=390` 无横向溢出、箭头位于图标右且标题左；截图见 `shots/installed-1440.png`、`shots/expanded-1440.png`、`shots/uninstall-menu-1440.png`、`shots/installed-390.png`。
- 增量独立复查：无 P0/P1/P2，可合并；唯一 P3 建议「点开关/更多菜单不改变折叠状态」中的更多菜单断言已补入 `PluginsSettings.test.tsx` 的分组用例。