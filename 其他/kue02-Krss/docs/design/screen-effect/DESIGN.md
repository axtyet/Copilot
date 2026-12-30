# 整页显示效果层（screen-effect）设计

## 1. 背景与边界

目标：把 Papiro（<https://github.com/jpdominguez/papiro>）式的「纸质」观感作用到整个 Krss 界面
（所有视图 / 弹窗 / 移动端）。

本仓只提供**通用整页显示效果层**：宿主存中性参数（染色基色 / 强度 / 纸纹 / 压暗 / 灰度），
**不认识** Papiro 的色调、面板、开关等语义。具体色调与面板由独立插件 `paper-screen`（在
krss-plugins 仓并行开发）经宿主效果 `screen.write` 与 bridge 通道下发参数。

## 2. 能力契约

| 项 | 值 |
| --- | --- |
| 权限词 | `screen.write`（SDK `sdk/plugin/permissions.go`，中英说明见权限描述表） |
| 宿主效果名 | `screen.write`（前端 `frontend/src/screen-effect/screen-write-effect.ts`） |
| 能力词（grants 闸门） | `screen.write` |
| 设置键 | `screenEffect`（`ui.shared` 段，跨设备同步） |

### 入参字段（`ScreenEffectState`）

| 字段 | 类型 | 夹取 / 归一规则 |
| --- | --- | --- |
| `enabled` | boolean | 非布尔回落默认；效果入参缺省视为 `true`（`defaultEnabled: true`），设置回读缺省视为 `false` |
| `tint` | string | 仅接受 `#rrggbb`（`/^#[0-9a-fA-F]{6}$/`），否则 `#ffffff`；入库前转小写 |
| `intensity` | number | 夹到 `[0,1]`；非有限值回落 `0`；缺省 `1` |
| `grain` | number | 夹到 `[0,1]`；非有限值回落 `0`；缺省 `0` |
| `dim` | number | 夹到 `[0,0.85]`；非有限值回落 `0`；**绝不压到纯黑**；缺省 `0` |
| `grayscale` | boolean | 非布尔回落 `false` |

非对象入参（`null` / 数组 / 字符串 / 数字）返回中性默认，不抛错。

## 3. 视觉映射公式

- **染色色**（Papiro 的「向白混合后 multiply」）：每通道
  `c' = 255 * (1 - intensity * (1 - c/255))`，再四舍五入到 0..255。
  强度为 0 或基色为白时结果仍是纯白，染色层不渲染。
- **纸纹不透明度**：`grain * 0.22`。
- **压暗不透明度**：`dim`（上限 0.85）。
- **可见判定**：`enabled` 且（`grayscale` 为真，或 `grain > 0`，或 `dim > 0`，或计算后染色色非纯白）。

### 纸纹噪点

复刻 Papiro `RGBAImage.Noise.grain`：

- 256×256，xorshift64，种子 `0x9E3779B97F4A7C15`；
- 步进：`state ^= state << 13`；`state ^= state >> 7`；`state ^= state << 17`（64 位无符号掩码）；
- 每像素：`alpha = (state >> 24) & 0xff`，白色 = `((state >> 40) & 1) === 1`，
  像素为 `rgba(255,255,255,alpha/255)` 或 `rgba(0,0,0,alpha/255)`；
- canvas `toDataURL()` 生成并缓存；无 `document` / 2d 上下文（SSR、无 canvas 的 jsdom）时安全返回 `null`，
  纸纹层随之跳过，不让测试或首屏崩。

## 4. 层结构、顺序与 z-index

叠加顺序对齐 Papiro：**去色 → 纸纹 → 染色乘算 → 压暗**。在 `document.body` 下平级渲染最多 4 层：

| 顺序 | 层名 `data-screen-effect-layer` | 样式 | z-index | 渲染条件 |
| --- | --- | --- | --- | --- |
| 1 | `grayscale` | `backdrop-filter: grayscale(1)`（含 `WebkitBackdropFilter`） | 100020 | `grayscale` 为真 |
| 2 | `grain` | `background-image: url(噪点 dataURL)`，`repeat`，`128px 128px`，opacity = `grain × 0.22` | 100021 | `grain > 0` 且纹理可用 |
| — | （通用浮层槽 `screenPanel`） | 不渲染节点，供宿主浮层挂入（见下） | 100022 | — |
| 3 | `tint` | `background-color: 计算后染色色`，`mix-blend-mode: multiply` | 100030 | 计算后非纯白 |
| 4 | `dim` | `background-color: #000`，opacity = `dim` | 100031 | `dim > 0` |

各层公共基础：`position: fixed; inset: 0; pointer-events: none; aria-hidden: true`，不挡任何交互。

z-index 统一取自 `frontend/src/lib/layer-slots.ts` 的 `HOST_LAYER_SLOTS`（不再各处写魔法数字），
整组数值盖过 HeroUI Modal（100000）、Toast（100010）、其它弹层（100003）。纸纹（100021）与染色（100030）
之间预留的 100022 是通用浮层槽 `screenPanel`：位于灰度 + 纸纹之上、染色 + 压暗之下。

### 通用浮层槽（layer slot）

- `HOST_LAYER_SLOTS` + `layerSlotStyle(slot)` 是宿主通用层级槽能力，任何宿主浮层都可按槽名插入，不针对某插件写特例。
- `PluginModal`（HeroUI 插件模态框，含全部 `pageModal` 富页面沙箱面板）把 `Modal.Backdrop` 放到 `screenPanel` 槽：
  面板本身及其色样不再被灰度 / 纸纹覆盖，保持本色；染色乘算与压暗仍会盖到面板——对齐 Papiro 面板位于灰度、纸纹之上，
  只有染色还会盖到面板的表现。其余设置弹窗 / 普通页面仍在灰度 + 纸纹层之下（整个界面变色）。

### 为什么 portal 到 body 平级、不套公共容器

`mix-blend-mode` 与 `backdrop-filter` 只能与**同一合成上下文内**的内容混合。如果把几层放进一个带
z-index 的公共容器：

- `mix-blend-mode: multiply` 会只在容器内找底色，无法与整页内容相乘；
- `backdrop-filter` 的可见背景也被限定在容器之内。

因此层经 `createPortal(..., document.body)` 直接挂在 `<body>` 下，彼此平级，各自独立合成；
组件本身不放进任何 `transform` / `filter` 祖先（portal 到 body 已规避）。

## 5. 设置与同步

- `UISettings.screenEffect` 属 **`ui.shared`** 段（跨设备同步），不放 device 维度；
- `defaultUISettings.screenEffect` 为中性默认（关闭、白、强度 1、无纸纹 / 压暗 / 灰度）；
- `sanitizeBag` 对 `screenEffect` 走显式归一分支（`normalizeScreenEffect`），非法 tint / 越界数值 /
  非布尔在入库前被夹取或回落，脏值不会注入 CSS；
- `"screenEffect"` 加入 `SILENT_SAVE_UI_KEYS`：滑杆拖动实时变化，不反复弹「已保存」toast；
- 组件挂在 `main.tsx` 根节点（与 `<App />` 并列、`ErrorBoundary` 之内），覆盖登录页、未登录 / 加载态、
  所有路由、弹窗与移动端。

## 6. bridge 通道（通用宿主效果）

消息：

| 方向 | 类型 | 负载 |
| --- | --- | --- |
| 插件 → 宿主 | `plugin:hostEffects.apply` | `{id, effect, input?}` |
| 插件 → 宿主 | `plugin:hostEffects.read` | `{id, effect}` |
| 宿主 → 插件 | `host:hostEffects.result` | `{id, result? \| input?, error?}` |

闸门顺序：

1. `effect` 非空字符串；
2. 注册表命中（未知 → `unknown effect`）；
3. manifest 声明权限 `can(capability)`（未声明 → `permission denied: <capability>`）；
4. 授权闸（未授权 → `permission denied: <capability>`）；
5. 执行：`apply` 回 `{applied, skipped, failed}`；`read` 回当前持久化入参（执行器无 `read` 能力时 `null`）。

授权查询按 bridge 实例缓存（按在途 Promise 去重）：同一插件连续拖动滑杆时只打一次
`GET /api/plugins/:id/grants`，不会每动一下都查授权。

SDK 侧：`krss.hostEffects.apply(effect, input?)` / `krss.hostEffects.read(effect)`，
`apply` resolve `{applied, skipped, failed}`，`read` resolve `input ?? null`，出错 reject。

## 7. 范围与已知限制

- 效果层覆盖整页视口；插件模态框（含 `pageModal` 沙箱面板）通过通用浮层槽 `screenPanel` 坐在灰度 + 纸纹之上、
  染色 + 压暗之下（对齐 Papiro 面板保持本色、仅被染色/压暗覆盖）；普通设置弹窗与页面仍在灰度 + 纸纹之下。
- `backdrop-filter` 与 `mix-blend-mode` 在不同浏览器 / 移动端的合成表现需真机预览确认；
  jsdom 无 canvas，纸纹纹理在测试中按桩处理。
- 宿主不持久化任何色调语义；切换账号 / 清设置后效果回到中性默认。
- 现有 area 动作返回 `kind: "hostEffects"` 的路径保持不变，本通道与其并行、互不影响。
