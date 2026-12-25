# Linker 调研与架构方案 v0.1

> 目标：做一个对标 Surge 的代理/VPN 客户端：好看、轻、跨平台，并且对 agent 友好（CLI + API + MCP）。
> 日期：2026-11-30（v0.2：已定 GPL 开源、macOS + Windows 同时做、兼容 Clash 订阅、UI 改用 Wails v3）

## 0. 一页结论

| 决策 | 选择 | 理由 |
|---|---|---|
| 代理内核 | **sing-box**（默认），通过 Core Adapter 可换 mihomo / Xray | 协议最全（VLESS-Reality / VMess / SS / Trojan / Hy2 / TUIC / AnyTLS / WireGuard / Naive / SSH / Tor），TUN、按进程规则、URLTest/Selector、Clash API 都有 |
| 授权 | **整个项目 GPL-3.0 开源**；sing-box 作为 Go 库直接嵌入 linkerd | 与 sing-box / mihomo 的授权一致，不必再靠进程隔离。需遵守 sing-box 的附加条款：产品名和宣传中不能用 sing-box 的名称，也不能暗示与它有官方关联 |
| 守护进程 | **linkerd**（Go），常驻、提权 | 把用户友好的 Linker 配置编译成 sing-box JSON；订阅、智能选路、统计、规则解释、对外 API/MCP |
| UI | **Wails v3 + React + TypeScript + Tailwind** | Wails v3.1.0 已于 2026-11-01 发布正式版；全栈只用 Go 一种语言，前端与 linkerd 共享类型；myco 也在用 Wails v3，团队熟悉它在 macOS 和 Windows 上的坑。同样用系统 WebView，包体和内存与 Tauri 同一量级。详见 §6.1 |
| Agent 接入 | `linker` CLI（JSON 输出）+ 本地 HTTP API + MCP（stdio / Streamable HTTP） | Surge 已经提供带 MCP 的 HTTP API，我们要做得更好：工具分级、dry-run、临时规则带 TTL、“为什么走这条线”解释 |
| 按 App 分流 | TUN 模式 + `process_name` / `process_path` / `package_name` 规则 | sing-box 原生支持 |
| 订阅 | 兼容 Clash YAML（以及 base64 链接列表、sing-box JSON） | 国内机场普遍提供 Clash 订阅；解析器把 proxies / proxy-groups / rules 转成 Linker 模型 |
| 浏览器分流 | Linker 浏览器扩展 + 本地 mixed 入站，用代理用户名（`auth_user`）区分 → 选出口 | 支持“这个浏览器 / 这个 Profile / Firefox 容器走某节点” |
| 自动最快 | 第一版用 URLTest；第二版自研 **Smart 组**（按真实连接延迟 + 丢包 + 每站记忆） | 对标 Surge Smart Group |

## 1. 内核调研

### 1.1 候选内核

| 内核 | 语言 | 授权 | 优点 | 缺点 |
|---|---|---|---|---|
| **sing-box** | Go | GPL-3.0+（附名称条款） | 协议最全、跟进新协议最快；TUN（含 Linux auto_redirect）；规则字段极丰富；有 libbox 供 iOS/Android 嵌入；Clash API 兼容 | 配置格式版本间常有破坏性变化（需要我们做编译层隔离）；GPL |
| mihomo（Clash.Meta） | Go | GPL-3.0 | Clash YAML 生态、订阅兼容最好、资料多 | 协议跟进略慢；GPL |
| Xray-core | Go | MPL-2.0 | VLESS/Reality 的原产地；授权宽松 | 偏服务端，客户端功能（TUN、进程规则、规则集）弱 |
| leaf / clash-rs / shoes | Rust | Apache-2.0 / MIT | 授权宽松、内存低 | 协议覆盖和成熟度明显不足 |

**建议**：默认 sing-box；`CoreAdapter` 接口隔离，后续可接 mihomo（兼容 Clash 订阅的用户）或 Xray。不要自研协议栈。

### 1.2 sing-box 能力（官方文档）

- **出站**：Direct、Block、SOCKS、HTTP、Shadowsocks、VMess、Trojan、Naive、WireGuard、Hysteria/Hysteria2、ShadowTLS、VLESS、TUIC、AnyTLS、Snell、Tor、SSH、Selector、URLTest。
- **入站**：Mixed、SOCKS、HTTP、TUN、Redirect、TProxy，以及各协议的服务端入站。
- **路由规则字段**：domain / domain_suffix / keyword / regex、geosite / geoip、ip_cidr、port、`process_name`、`process_path(_regex)`、`package_name`（Android）、`user`、`inbound`、`auth_user`、`network_type`、`wifi_ssid`、`clash_mode`、`rule_set`、逻辑规则等。
- **实验特性**：Clash API（连接列表、流量、切换 Selector、延迟测试；我们用它做统计和控制）、cache file。

### 1.3 协议怎么支持

Linker 不实现协议，只负责：
1. **导入**：解析 `vless://`、`vmess://`（base64 JSON）、`ss://`（SIP002）、`trojan://`、`hysteria2://` / `hy2://`、`tuic://`、Clash YAML 订阅、sing-box JSON 订阅、Surge 风格 `[Proxy]` 行。
2. **统一模型**：内部统一成 `Node{type, server, port, auth, transport(ws/grpc/h2/httpupgrade), tls(sni, alpn, reality, utls fingerprint), mux}`。
3. **编译**：`Node` → sing-box outbound JSON（换内核时换 Adapter）。
4. **插件化**：每个协议一个 `ProtocolCodec`（parse URI ↔ Node ↔ core JSON），新增协议只加一个文件和测试向量。

## 2. Surge 功能拆解与对应方案

| Surge 功能 | 说明 | Linker 方案 | 阶段 |
|---|---|---|---|
| 出站模式（直连 / 全局 / 规则） | 一键切换 | 编译为 `clash_mode` | MVP |
| 系统代理 / 增强模式（虚拟网卡接管） | 两种接管方式 | 系统代理 = mixed 入站 + 设系统代理；增强模式 = TUN | MVP |
| 策略组：select / url-test / fallback / load-balance | — | Selector、URLTest；fallback 和负载均衡在 linkerd 中实现 | MVP / v1 |
| Smart 组 | 按真实连接的延迟加权平均 + 重传率惩罚（约 1% 丢包 ≈ 50 ms）+ 优先级系数；每站点记忆约 1 小时；首 MB 速度慢则换线 | linkerd 读取 Clash API 连接数据计分，动态切换 Selector；后续考虑在内核侧按站点分流 | v1 |
| 规则：DOMAIN / IP / GEOIP / PROCESS-NAME / RULE-SET / 逻辑 / FINAL | — | 一一映射到 sing-box 规则 | MVP |
| DNS：DoH / DoT / DoQ、Fake IP、映射 | — | sing-box DNS 模块 | MVP |
| 请求查看器 / Dashboard：按进程、域名、设备看连接和流量，右键直接加规则 | Surge 的招牌 UI | Clash API 连接流 + linkerd 聚合（子进程归并到 App） | MVP |
| 流量统计（按月，按主机名） | Surge 6 新功能 | linkerd 落盘到 SQLite | v1 |
| MitM / Rewrite / 脚本 | 进阶 | 暂不做（工作量大、风险高） | v2+ |
| 模块 / 托管配置（远程更新） | — | 订阅 + 规则集远程更新；“模块” = 可开关的配置片段 | v1 |
| 网关模式 / DHCP | 给局域网设备当网关 | 暂不做 | v2+ |
| HTTP API + MCP + CLI | 给 AI 用 | 核心卖点，见 §5 | MVP |

**Surge 的界面结构**（Mac，凭印象整理，正式设计前应找最新截图核对）：
- 左侧边栏：概览 / 活动、策略、规则、请求（Dashboard）、进程、设备、模块、设置。
- 概览页：上下行速率曲线、出站模式切换、系统代理 / 增强模式开关、当前策略组选择及延迟。
- 策略页：策略组卡片，节点带延迟色块（绿 / 黄 / 红），一键测速。
- 请求页：实时请求流，列为进程图标、主机、匹配的规则、策略、流量；右键“为此添加规则”。
- 菜单栏图标：实时速率，以及快速切换模式和节点。

## 3. 按 App / 浏览器分流

### 3.1 按 App
- 需开启增强模式（TUN），才能拿到所有进程的流量。
- 规则：`process_name`（如 `Telegram`）、`process_path_regex`，Android 用 `package_name`。
- UI：进程页列出最近联网的 App（带图标），每个 App 下拉选“走哪个策略组 / 节点 / 直连”，后台生成规则并插到规则表最前。
- macOS 上子进程（Helper）要归并到 .app bundle；Windows 按 exe 路径。

### 3.2 浏览器（按浏览器 / Profile / 站点用不同节点）
| 粒度 | 做法 |
|---|---|
| 整个浏览器 | 进程规则：`Google Chrome` → 节点 A，`Firefox` → 节点 B |
| 浏览器 Profile | Linker 扩展用 `chrome.proxy` 把该 Profile 指向 `127.0.0.1:7890`，代理用户名 = `profile-work`；sing-box 规则 `auth_user: profile-work → 节点 A` |
| 站点 | 规则表本身按域名分流 |
| 单个标签页 / 容器 | 仅 Firefox：`proxy.onRequest` 能按 tab / cookieStoreId（容器）选不同的代理用户名。Chrome 只能按 Profile，做不到按标签页 |

扩展同时显示当前站点走了哪个节点、延迟多少，并能一键切换。这是 Surge 没有的差异化点。

## 4. 总体架构

```
┌──────────────────────────────┐    ┌───────────────────────────┐
│  Linker App (Wails v3)       │    │ Agents                    │
│  React UI · 托盘 · 更新      │    │ Claude Code / Codex / ... │
└──────────┬───────────────────┘    └──────┬─────────┬──────────┘
           │ 本地 HTTP + WS (token)         │ MCP     │ CLI `linker`
┌──────────▼────────────────────────────────▼─────────▼──────────┐
│ linkerd (Go, 提权 helper / 系统服务)                            │
│  Profile 模型 ─▶ Compiler ─▶ CoreAdapter ─▶ 内核进程            │
│  订阅/节点导入(ProtocolCodec 插件)  规则集更新                 │
│  Smart Selector(测速/打分/切换)  统计(SQLite)  事件总线         │
│  API: REST + WebSocket 事件 + MCP + 审计日志                    │
└──────────┬─────────────────────────────────────────────────────┘
           │ 进程内调用 (box.New / Close / 规则热更新)
┌──────────▼────────────┐       ┌────────────────────┐
│ sing-box (Go 库，嵌入) │◀──────│ 浏览器扩展          │
│ TUN / mixed 入站 / 出站│ proxy │ (auth_user 标记)    │
└───────────────────────┘       └────────────────────┘
```

**可插拔点**（Go interface）：
- `CoreAdapter`：Start / Stop / Reload / Stats / Select / Test。实现：singbox、mihomo、xray。
- `ProtocolCodec`：URI ↔ Node ↔ core JSON。
- `SubscriptionParser`：base64 列表 / Clash YAML / sing-box JSON / Surge。
- `Selector`：urltest / fallback / loadbalance / smart。
- `SystemIntegrator`：系统代理、TUN 权限、开机启动（按 OS 分别实现：mac / win / linux）。

**配置**：用户只写 Linker Profile（YAML，Surge 式的易读结构：proxies / groups / rules / dns），由 linkerd 编译成内核 JSON。这样内核升级只改编译层，用户和 agent 不受影响。

**提权**：macOS 用 SMAppService 注册 LaunchDaemon（第二阶段可走 Network Extension 上架）；Windows 用服务 + wintun；Linux 用 systemd + `CAP_NET_ADMIN`。

**移动端（后续）**：iOS 用 Network Extension + libbox，Android 用 VpnService + libbox，UI 用原生实现（SwiftUI / Compose），通过同一套 linkerd API 访问。

## 5. Agent 友好设计（核心卖点）

1. **CLI**：`linker <noun> <verb>`。非终端时输出 JSON；错误结构化（code / suggestion / retryable）；不同错误类型有不同退出码；有副作用的命令支持 `--dry-run`；`linker schema` 自描述。
   - `linker status`、`linker node list --group Proxy --with-latency`、`linker node test`
   - `linker group select --group Proxy --node "HK-01"`
   - `linker rule add --process Cursor --policy US --ttl 30m`（临时规则，到期自动删除）
   - `linker route explain --host api.openai.com [--process curl]`：返回命中哪条规则、走哪个节点、为什么
   - `linker conn list --process Chrome`、`linker traffic top`
   - `linker profile get|patch --revision N`（乐观锁）
2. **MCP**：与 CLI 同源；工具标注 read-only / test / settings / destructive 四级，客户端可据此要求确认。默认只读，写操作需在 App 里授权（每个 agent 一个 token，可撤销，审计日志可查）。
3. **事件流**：WebSocket 或 `linker events --follow`，推送节点掉线、切换、规则命中异常，agent 可以订阅并自动修复。
4. **为 agent 场景预置的能力**：例如“让这个终端 / 这个进程临时走美国节点”“检测 OpenAI / Anthropic 连通性并选最快的节点”。

## 6. UI 方向

- 技术：Wails v3 + React + Tailwind + Radix/shadcn，图表用 uPlot（实时流量曲线，低开销）。
- 风格：macOS 原生感（侧边栏 + 毛玻璃 vibrancy、SF 字体、系统强调色）；Windows 用 Mica；支持亮色和暗色。
- 关键页面：概览（实时速率、模式切换、当前线路）、策略（节点卡片 + 延迟色块）、App（进程列表，下拉选线路）、请求（实时流，右键加规则）、规则（拖拽排序）、订阅、Agent（已授权 agent、调用日志）、设置。
- 菜单栏或托盘的小面板要能完成 80% 的日常操作。

### 6.1 为什么改用 Wails v3（而不是 Tauri 2）

上一版推荐 Tauri 2，依据是“Wails v3 仍在 alpha”，这已经过时：v3.1.0 已于 2026-11-01 发布正式版。重新比较：

| | Wails v3 | Tauri 2 |
|---|---|---|
| 语言 | 全 Go（UI 外壳、linkerd、sing-box 都是 Go） | Rust 外壳 + Go 守护进程，两种语言、两套工具链 |
| 与内核的关系 | 可直接 import linkerd 的类型和客户端，自动生成 TS 绑定 | 需另外维护一份 Rust/TS 类型 |
| 成熟度 | v3.1.0 刚 GA，插件生态小一些；托盘、多窗口、单实例都内置 | 2024 年 GA，插件生态更大（updater、autostart、deep-link 等） |
| 团队经验 | myco 在用，macOS 签名公证、Windows WebView2 的坑已踩过 | 需要从头熟悉 |
| 移动端 | 不支持 | 支持（但我们移动端本来就打算原生） |
| 体积 / 内存 | 系统 WebView，同一量级 | 系统 WebView，同一量级 |

关键在于：UI 只是一个薄外壳，真正的逻辑在 linkerd（Go），并且要提权、与 UI 分进程。外壳用 Go，整个项目就只有一种语言，构建、CI、贡献门槛都更低。Tauri 唯一明显的优势是自动更新等插件更成熟，这部分可以参考 myco 的做法自己实现，或者用 Sparkle（macOS）和 WinSparkle（Windows）。

## 7. 路线图

| 阶段 | 内容 |
|---|---|
| M0（1–2 周） | 仓库骨架（GPL-3.0、macOS + Windows CI）；linkerd 起停 sing-box；导入 vless / vmess / ss / trojan / hy2 链接和订阅；规则模式；系统代理；CLI 基础命令 |
| M1（3–4 周） | TUN 增强模式 + 按 App 分流；URLTest 自动最快；Wails UI（概览 / 策略 / 请求 / App）；MCP server |
| M2 | Smart 组；浏览器扩展；流量统计；临时规则 TTL；Windows 打磨 |
| M3 | 签名、公证、自动更新；Linux；移动端评估（iOS 方案见 [ios-plan.md](ios-plan.md)，Android 方案见 [android-plan.md](android-plan.md)） |

## 8. 待决定

已定（2026-11-30）：GPL-3.0 开源；macOS + Windows 同时做；兼容 Clash 订阅；UI 用 Wails v3。

仍待定：
1. **项目名与 sing-box 条款**：确认 “Linker” 名称和宣传不涉及 sing-box 名称。
2. **最低系统版本**：建议 macOS 13+、Windows 10 1809+（WebView2）。

## 来源
- sing-box 配置文档：https://sing-box.sagernet.org/configuration/
- sing-box 路由规则字段：https://github.com/SagerNet/sing-box/blob/testing/docs/configuration/route/rule.md
- sing-box LICENSE（GPL-3.0+ 与名称条款）：https://github.com/SagerNet/sing-box/blob/testing/LICENSE
- Surge 手册索引：https://manual.nssurge.com/llms.txt
- Surge HTTP API 与 MCP：https://manual.nssurge.com/tools/http-api.html
- Surge Smart 组：https://manual.nssurge.com/policy-groups/smart.html
- Surge Mac 6 发布说明：https://kb.nssurge.com/surge-knowledge-base/release-notes/surge-mac-6-release-note
- 内核对比（社区）：https://www.chonglangbiji.com/protocols/sing-box-vs-mihomo-2026/ ，https://www.v2ex.com/t/1149486
- Wails v3.1.0 发布：https://proxy.golang.org/github.com/wailsapp/wails/v3/@latest
- 桌面框架对比（社区，数字差异大，需自测）：https://www.youngju.dev/blog/culture/2026-05-16-cross-platform-desktop-apps-2026-tauri-2-electron-wails-neutralinojs-flutter-desktop-sciter-deep-dive.en
