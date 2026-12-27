# Krss 插件开发

Krss 的插件把「特化能力的实现」从本体里拆出来：本体继续管阅读体验与管理，Bark 推送、RSSHub 适配、GitHub 头像这类能力由插件提供。插件可以启停，但**不能改变本体行为语义**。

插件有两条轨道，同一份 Go 契约：

| 轨道 | 形态 | 怎么装 | 能否卸载 |
| --- | --- | --- | --- |
| 内置（builtin） | 编译进 `krss` 二进制 | 改代码、重新编译 | 不能，只能停用 |
| 外部（http） | 独立进程 + Unix socket | 设置 → 插件 →「添加插件」上传 zip，或放进数据目录 `plugins/<id>/` | 能，目录归档、数据清空 |

内置轨保留给「想跟主程序一起分发」的自建插件，Krss 自己已经不再内置任何插件，官方能力全部走外部轨。

外部插件默认停用：手动上传、放进数据目录或从「官方插件市场」安装后都保持停用，需在授权弹窗确认插件声明的能力 / 访问主机 / 替换设施后再启用（「声明 ≠ 授权」）。唯一例外是老实例升级时，原来已启用的旧内置插件由后台自动补装，并按 manifest 声明写入迁移授权后直接启用。宿主不把插件当成安全边界——插件的 `permissions` 是能力声明，不是沙箱；安装外部插件等于在本机运行它的代码。

## 官方插件仓与插件市场

原本内置的 7 个插件（bark、rsshub、B 站 / YouTube / 知乎评论、GitHub 头像、微信公众号正文）已迁到官方仓 <https://github.com/kue02/krss-plugins>，不再编译进主程序。插件页的「官方插件市场」直接读该仓的 `registry.json`，一键安装 / 更新；升级老实例时，原来启用的内置插件会在后台自动从市场补装。

后端三个接口（都需要登录态）：

- `GET /api/plugins/market` — 官方市场清单，带本机安装 / 更新状态；
- `GET /api/plugins/market/search?q=` — 官方清单 + GitHub topic `krss-plugin` 社区发现（社区项只做展示，`tier=community`，无平台包时不提供安装）；
- `POST /api/plugins/market/install` `{id, version?}` — 下载当前平台包 → 校验 sha256 → 签名校验（按策略）→ 安装（已装则先归档旧目录，实现更新）。

`registry.json` 可用环境变量 `KRSS_PLUGIN_MARKET_URL` 指向私有镜像；GitHub topic 发现可用 `KRSS_PLUGIN_TOPIC_URL` 覆盖，设为 `off` 关闭。

#### registry 平台条目与包签名

`registry.json` 每条目 `platforms` 按下表平台键（`<os>-<arch>`，如 `darwin-arm64`）挂包：

```json
"platforms": {
  "darwin-arm64": {
    "url": "https://.../my-plugin-1.0.0-darwin-arm64.zip",
    "sha256": "<包字节 sha256 小写 hex>",
    "size": 123456,
    "signature": {
      "alg": "ed25519",
      "keyId": "krss-official-2026",
      "signature": "<base64url(ed25519 签名)>"
    }
  }
}
```

签名方案（detached，签名不写进包内 manifest）：

- 被签名的规范串（canonical message，UTF-8、LF、字段顺序固定、末尾一个换行）：

  ```
  krss-plugin/v1
  plugin=<插件 id>
  version=<源版本>
  platform=<平台键>
  sha256=<包字节 sha256 小写 hex>
  ```

- `signature` = base64url（无填充）`ed25519.Sign(私钥, 规范串)`；宿主按 `keyId` 从信任列表取公钥验签。规范串带上平台与 sha256，防止把 A 插件 / 别的平台 / 别的版本的有效签名包挪到 B 条目下。

信任公钥配置（三源合并，优先级：内置 < 设置项 < 环境变量；同名 `keyId` 后者覆盖前者）：

- 内置官方公钥：发布构建经 ldflags `-X github.com/kue02/krss/backend/internal/service.builtinOfficialSigningKeysJSON=<JSON>` 注入，格式 `{ "<keyId>": "<base64url 32 字节 ed25519 公钥>" }`；仓库默认留空，不在缺少真实官方私钥的条件下内置任何「官方公钥」；
- 设置项 `plugin.signing_keys`：JSON 对象，格式同上；
- 环境变量 `KRSS_PLUGIN_SIGN_KEYS`：同格式 JSON。

签名策略（设置项 `plugin.signing_policy` / 环境变量 `KRSS_PLUGIN_SIGN_POLICY`）：

- `off`：不要求签名，有无签名都放行；
- `warn`：未签名放行并记一条 warn；签名存在但不可信 / 不通过一律拒绝；
- `enforce`：未签名也拒绝；签名不可信 / 不通过同样拒绝。

缺省推导（未在设置项 / 环境变量显式配置策略时）：配了任一可信公钥（内置 / 设置 / 环境变量）→ 自动收紧到 `enforce`；没有任何可信公钥 → 维持 `warn` 并记告警。显式配置的 `off` / `warn` / `enforce` 一律优先，不被缺省推导覆盖。

签名校验在归档旧版本之前完成：验不过直接返回，已装版本目录、设置、插件数据原样保留，不进安装 / 回滚流程。降级策略：默认拒绝把已装插件降到更旧的版本（同版本重装允许）。

**手动上传**不再被自动视为显式信任：本地 zip 不携带 detached 签名，一律按未签名包处理。`enforce` 策略下未签名上传直接拒绝；`off` 策略显式不要求签名、不卡确认；`warn` 策略下必须由用户在前端确认弹窗里显式同意，请求带 `acknowledgeUnsigned=true`（表单字段）才放行，缺确认回 400（`code=plugin_upload_unsigned_ack_required`）。

## 5 分钟跑通一个外部插件

1. 新建目录 `my-plugin/`，写 `plugin.json`（字段见 [manifest.md](manifest.md)）：

   ```json
   {
     "id": "my-plugin",
     "name": "我的插件",
     "version": "0.0.1",
     "transport": "http",
     "entrypoint": "./my-plugin",
     "autostart": false,
     "permissions": ["entries:read"],
     "contributions": [],
     "views": []
   }
   ```

2. 写 `main.go`，用 SDK 托管（完整可运行模板见仓内 `examples/hello-menu/`，只依赖 SDK、不看宿主源码即可写完打包）。SDK 是独立 module `github.com/kue02/krss/sdk`，怎么把它接进来见下面「SDK 怎么引用」。

   ```go
   package main

   import (
       "context"

       "github.com/kue02/krss/sdk"
       "github.com/kue02/krss/sdk/plugin"
   )

   type Plugin struct{}

   func (Plugin) Meta() plugin.Meta {
       return plugin.Meta{ID: "my-plugin", Name: "我的插件", Version: "0.0.1"}
   }
   func (Plugin) Actions() []plugin.Action                   { return nil }
   func (Plugin) SettingsSections() []plugin.SettingsSection { return nil }
   func (Plugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
   func (Plugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

   func main() {
       if err := sdk.Serve(context.Background(), Plugin{}); err != nil {
           panic(err)
       }
   }
   ```

3. 编译成可执行文件，命名为 `plugin.json` 里 `entrypoint` 指向的名字：

   ```bash
   cd my-plugin
   GOCACHE=/tmp/krss-gocache go build -o my-plugin .
   ```

4. 打包：`plugin.json` 放在 zip 根目录（或唯一顶层目录里）：

   ```bash
   zip -r my-plugin.zip plugin.json my-plugin
   ```

5. 打开 Krss → 设置 → 插件 →「添加插件」，选中 zip。安装成功后插件默认是「已停用」，打开开关后宿主会启动进程并握手。安装说明文字就在上传按钮下方。

## SDK 怎么引用

SDK 随 Krss 仓 `sdk/` 以 Go 子目录 module 发布，tag 形如 `sdk/vX.Y.Z`（SemVer 2.0.0，三段）。第三方插件不看宿主源码，`go get` 即可：

```bash
go get github.com/kue02/krss/sdk@v0.1.3
```

`go.mod` 里写 `require github.com/kue02/krss/sdk v0.1.3`，不需要 `replace`。

**本地联调**（改 SDK 想即时生效，或 SDK 还没发对应 tag）：在插件目录旁放一份 `go.work`，把 SDK 指到本机 Krss 仓的 `sdk/` 目录。`go.work` 不进版本库，模板见官方插件仓 `go.work.example`：

```text
go 1.25.5

use ./plugins/my-plugin
use ../krss/sdk

replace github.com/kue02/krss/sdk v0.1.3 => ../krss/sdk
```

`use` 与 `replace` 写一条即可解析：`use` 让 `../krss/sdk` 成为工作区模块，`replace` 把版本号指到本机目录。注意 `go.work` 只在 workspace 模式生效（`GOWORK=off` 或不带 workspace 构建读不到它）；Krss 主仓内的示例在 `backend/` 模块下，`backend/go.mod` 已经用 `replace => ../sdk` 接好，直接编译即可。

### 兼容声明

`plugin.json`（与代码里的 `Meta`）可选 `sdkVersion`（构建所用 SDK 版本）与 `minHostVersion`（要求的最低宿主版本）。缺省 = 声明字段之前的旧插件，宿主不据此拦截；显式声明后，安装/更新时宿主校验：SDK major 必须一致（0.x 阶段 minor 也视为破坏性变更），宿主版本低于 `minHostVersion` 会被拒绝并提示升级宿主。细节见 [manifest.md](manifest.md#兼容声明)。

## 插件能扩展什么

| 扩展点 | Go 接口 | 用途 |
| --- | --- | --- |
| 自动化动作 | `plugin.Action` | 过滤规则命中后执行动作（如推送） |
| 设置段 | `plugin.SettingsSection` | 在设置 → 插件里渲染配置表单 |
| 阅读期处理 | `plugin.EntryProcessor` | 对某类订阅源的条目做正文加工 |
| 抓取失败归类 | `plugin.FetchClassifier` | 把 403/验证码/RSSHub 错误翻成人话 |
| 阅读模式正文 | `plugin.ReadabilityExtractor` | 按站点接管阅读模式的正文抓取（如微信公众号 `#js_content`） |
| 查看原文网站 | `plugin.OriginalSiteRenderer` | 原站拒绝被 iframe 内嵌时，由插件抓页清洗成可内嵌 HTML |
| 界面贡献 | `plugin.ContributionsProvider` | 右键菜单、工具栏、正文浮动条等 10 个挂点（含详情页富面板） |
| 界面直调 | `plugin.Invoker` | 界面点按钮直接调用插件动作 |
| 自定义视图 | `plugin.ViewProvider` + `plugin.UIAssets` | 视图切换器里的沙箱 iframe 页面 |
| 正文装饰 | `plugin.RenderDecorator` | 高亮/下划线/批注区间，DOM 由宿主画 |
| 订阅源图标 | `plugin.FeedIconProvider` | 为订阅源提供头像/图标 URL |
| 扫码登录动作 | settings.schema 动作 `result:"qr"` + `loginSite` | 收藏页/来源管理按站点发现并挂通用扫码登录入口（协议见 [通用化-契约-v2.md](通用化-契约-v2.md) §7） |

接口签名与示例见 [go-api.md](go-api.md)；外部进程协议见 [protocol.md](protocol.md)；沙箱页面与 bridge 见 [ui.md](ui.md)。

## 生命周期与排障

- **发现**：宿主每 5 秒扫一次数据目录 `plugins/`。只认目录里的 `plugin.json`，目录名必须等于 `id`。名字里含 `.removed-` 的目录（形如 `<id>.removed-<UTC>`）是卸载归档，不会被扫描。
- **首次发现**：外部插件一律写入 `plugins` 表并置为**停用**；用户明确打开后才启动。
- **启动**：插件 SDK 自己 `net.Listen` 创建 `plugins/<id>/plugin.sock` 并 `Chmod 0600`；宿主只注入路径与环境变量 `KRSS_PLUGIN_SOCKET`、`KRSS_PLUGIN_TOKEN`、`KRSS_PLUGIN_ID`、`KRSS_PLUGIN_API`。插件进程只继承最小白名单环境变量，不再继承服务端全部环境。
- **协议**：宿主拉 `/meta`，校验 `apiVersion`。版本不兼容时**不重启**，只在插件卡片显示错误，避免旧二进制被反复拉起。
- **崩溃**：单个插件连续崩溃 5 次后停止看护并显示 `lastError`；其他插件不受影响。
- **日志**：`plugins/<id>/plugin.log`，启动时超过 5MB 会轮转。
- **读路径超时**：`EntryProcessor` 由宿主按单个插件 2 秒超时注入 `ctx`；插件必须尊重 `ctx.Done()`，否则宿主仍可能被同步调用拖住。
- **卸载**：外部插件目录改名为 `<id>.removed-<UTC>` 归档，同时清 `plugin_data`、`plugin.<id>.*` 设置和 `plugins` 行；编译进二进制的插件只能停用。

## 安全边界

- 外部插件 = 本机代码。只在信任来源时安装、启用。
- `permissions` 只控制宿主**给插件多少数据**（例如 `entries:read` / `entries:full` / `data` / `ui:custom`），不是进程隔离。
- `network.proxy` 控制代抓请求怎么出网（`inherit` / `direct` / `proxy` / `smart`），缺省 `inherit` 跟随域名规则与全局设置；插件不能指定具体节点。见 [manifest.md](manifest.md#network)。
- 插件界面跑在 `sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"` 的 iframe 里：拿不到宿主 DOM、cookie、localStorage，`connect-src 'none'` 禁止 fetch/XHR/WebSocket；与宿主只通过 `postMessage` bridge 通信，bridge 按 `permissions` 放行。
- 插件设置里 `type: "secret"` 的字段会从设置导出中排除，界面回显时掩码。
- 进程 / 权限 / 资源隔离的具体措施、平台差异与残留边界见 [security.md](security.md)。

## 相关文档

- [manifest.md](manifest.md) —— `plugin.json` 每个字段
- [go-api.md](go-api.md) —— Go 接口、请求/响应结构、权限
- [protocol.md](protocol.md) —— 外部进程 Unix socket + JSON 协议
- [ui.md](ui.md) —— 界面贡献、挂点、沙箱 bridge v2
- [runtime-extensions.md](runtime-extensions.md) —— 异步任务 / Provider 注册表 / 流水线（P4-3/4/5）
- [security.md](security.md) —— 进程 / 权限 / 资源隔离与残留边界
- [凭证-e2e-烟测.md](凭证-e2e-烟测.md) —— 站点凭证层只读冒烟脚本、环境变量与本轮实测边界
- 运行时 HTTP API 见 `GET /swagger/index.html` 的 `plugins` 分组
