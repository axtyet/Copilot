# Krss 插件开发

Krss 的插件把「特化能力的实现」从本体里拆出来：本体继续管阅读体验与管理，Bark 推送、RSSHub 适配、GitHub 头像这类能力由插件提供。插件可以启停，但**不能改变本体行为语义**。

插件有两条轨道，同一份 Go 契约：

| 轨道 | 形态 | 怎么装 | 能否卸载 |
| --- | --- | --- | --- |
| 内置（builtin） | 编译进 `krss` 二进制 | 改代码、重新编译 | 不能，只能停用 |
| 外部（http） | 独立进程 + Unix socket | 设置 → 插件 →「添加插件」上传 zip，或放进数据目录 `plugins/<id>/` | 能，目录归档、数据清空 |

内置轨保留给「想跟主程序一起分发」的自建插件，Krss 自己已经不再内置任何插件，官方能力全部走外部轨。

外部插件默认停用：手动上传、放进数据目录或从「设置 → 插件 → 发现」的插件市场安装后都保持停用，需在授权弹窗确认插件声明的能力 / 访问主机 / 替换设施后再启用（「声明 ≠ 授权」）。唯一例外：老实例升级时，原来已启用的旧内置插件由后台自动补装，并按 manifest 声明写入迁移授权后直接启用。宿主不把插件当成安全边界——插件的 `permissions` 是能力声明，不是沙箱；安装外部插件等于在本机运行它的代码。

## 官方插件仓与插件市场

原本内置的 7 个插件（bark、rsshub、B 站 / YouTube / 知乎评论、GitHub 头像、微信公众号正文）已迁到官方仓 <https://github.com/kue02/krss-plugins>，不再编译进主程序。现在官方仓共 15 个插件（新增 DeepL 翻译、Miniflux 适配、纸感屏幕、只读分享链接、Google Reader API / Fever API 适配、Cloudflare 隧道、Tailscale、VS Code 主题商店等）和 2 个插件包（`starter`「开箱即用」、`yyds`「YYDS！必装」），逐项说明与版本见该仓 README 的「插件列表」。插件页「设置 → 插件 → 发现」里的插件市场直接读该仓的 `registry.json`，一键安装 / 更新；升级老实例时，原来启用的内置插件会在后台自动从市场补装。

后端插件市场与插件包接口（都需要登录态）：

- `GET /api/plugins/market` — 市场清单（官方 / 配置 registry 源 + GitHub topic `krss-plugin` 社区仓 + 插件包持久化条目：导入包排在市场清单之前；含本机安装 / 更新状态、`bundleInstalled` / `sourceRemovable` 等字段；插件包成员附带解析出的成员条目 `plugin` 与失败原因 `error`）；
- `GET /api/plugins/market/search?q=` — 在市场清单 + GitHub topic `krss-plugin` 社区发现（含各仓 `registry.json` 的 `bundles[]` 与仓库根 `bundle.json` 插件包）里按 id / 名称 / 描述过滤，插件包另外按解析后的成员插件 id / 名称或成员链接 fragment 匹配；无平台包的社区项仍可见，安装时返回没有当前平台安装包；
- `POST /api/plugins/market/install` `{id, version?, source?}` — 下载当前平台包 → 校验 sha256 → 签名校验（按策略）→ 安装（已装则先归档旧目录，实现更新）；`source` 可选，非空时只从该 registry 定位条目，tier 按官方源地址精确匹配实时判定，安装记录 `Source` 写该来源；留空保持旧行为（在市场清单里按 id 查找）；
- `POST /api/plugins/market/bundles/import` `{"url":"..."}` — 拉取并记住一个 URL 导入的插件包来源，返回 `{"bundle": ...}`；
- `DELETE /api/plugins/market/bundles/imported?url=` — 移除记住的导入来源（204），只删来源链接，不动已装插件与本地安装记录；
- `POST /api/plugins/market/bundles/installed` `{"id":"..."}` — 把插件包写入持久化「已安装」记录（只写记录与当前成员快照，不安装成员），返回 `{"bundle": ...}`；
- `DELETE /api/plugins/market/bundles/installed?id=&uninstallMembers=true|false` — 移除本地安装记录，返回 `{"plugins": [...], "failed?": [...]}`；`uninstallMembers=true` 时按当前合并成员集合逐个卸载已装的外部插件，单个失败不阻断其余成员；仅移除记录时返回的 `plugins` 为当前插件清单；记录不存在 404，非法参数 400。

`registry.json` 可用环境变量 `KRSS_PLUGIN_MARKET_URL` 指向私有镜像（多个源用逗号分隔，第一个为 `official`，其余为 `community`）；GitHub topic 发现可用 `KRSS_PLUGIN_TOPIC_URL` 覆盖，设为 `off` 关闭；topic 名默认 `krss-plugin`，设置项 `market.github_topic` 可改。topic 仓原始文件根地址默认 `https://raw.githubusercontent.com`，可用环境变量 `KRSS_PLUGIN_RAW_BASE` 覆盖（用于本地 mock GitHub topic + 本地 raw 路径走完整链路；显式配置的 `marketRawBase` 优先级高于环境变量）。

#### 社区插件仓（GitHub topic）

社区作者可以独立建仓发布插件，和官方仓走同一套安装 / 更新流程，唯一区别是来源徽章标「社区」（`tier=community`）：

1. 仓库默认分支根目录放一份 `registry.json`（格式与官方仓一致：插件 id、名称、版本、description、README、`iconUrl` 市场图标、`platforms` 各平台包 URL 与 `sha256`）；
2. 给仓库打 GitHub topic `krss-plugin`；
3. 插件即可出现在「发现」清单里，像官方插件一样一键安装 / 更新；同 id 与官方 / 优先配置源冲突时以官方为准。

仓库没有 `registry.json` 时仍会以仓库级条目出现在发现里，但没有安装包（按钮显示不可用）。社区来源不要求内置官方公钥签名：未签名或作者自带未信任 `keyId` 的包在 `enforce` 策略下同样放行（仍校验 `sha256`、兼容性与安装确认）；若签名命中宿主信任的公钥但验不过，照常拒绝。已安装插件的来源按 `plugin.<id>.source` 记录、来源仓库按 `plugin.<id>.repo` 记录，升级 / 刷新后徽章不变。

#### 审核清单（reviewed.json）

除来源徽章外，社区插件还带「已审核 / 未审核」标记。审核清单由官方插件仓根目录的 `reviewed.json` 提供，宿主从第一个官方 registry 源同目录推导其地址（把 `registry.json` 文件名替换为 `reviewed.json`），走既有镜像 / 无缓存请求逻辑拉取；也可用环境变量 `KRSS_PLUGIN_REVIEWED_URL` 显式覆盖为自建审核清单地址（同一信任级别：仅部署者本机环境变量可设，插件 / registry 无法自报，本地预览也用它挂载 reviewed.json 覆盖而不改官方仓）：

```json
{
  "version": 1,
  "plugins": [
    { "repo": "owner/repo", "id": "plugin-id", "versions": ["1.0.0"] }
  ],
  "bundles": [
    { "repo": "owner/repo", "id": "bundle-id" }
  ]
}
```

`version` 仅接受 `1`；其它版本按空清单降级并记 warn，不接受未知版本结构。插件匹配规则：`repo`（owner/repo，大小写不敏感）+ `id` + `versions` 中的版本三者同时命中才算已审核；只按 id 不命中；`repo` 为空视为未审核。插件包匹配规则：仅 community 包参与，`repo` 大小写不敏感 + 清单自报的包原始 id 精确命中即算已审核（不带版本）。`repo` 由宿主按来源推导（`raw.githubusercontent.com/<owner>/<repo>/...` 或 `KRSS_PLUGIN_RAW_BASE` 同构路径、`github.com/<owner>/<repo>`、topic 仓 `full_name`，额外源路径含 `/<owner>/<repo>/<branch>/registry.json` 语义时取前两段），不读 registry / 插件自报。已安装插件按已安装版本实时比对；市场条目按清单版本比对；插件包成员插件的审核标记随成员条目一起回填。清单拉取失败按空清单降级：市场照常可用，所有社区条目视为未审核，不会拖垮整个市场。清单内存缓存成功 5 分钟、失败 30 秒短 TTL，避免每次打开插件页都打网络。`reviewed` 标记仅作展示，不构成信任保证；审核状态与签名门禁是两条独立链路。

### 插件包（bundle）作者契约

插件包只是成员插件的链接清单（可选 `minVersion`），**不含**二进制、下载地址、权限、凭证或设置；成员由宿主按链接指向的 registry 跨仓库解析，逐个走现有单插件安装与权限确认链路。所有包（官方 / 社区 / 导入）的新装成员默认停用、启用前需权限确认；宿主不再内置任何默认包，也不会在首启自动安装包。清单格式（`registry.json` 的 `bundles[]` 与独立 `bundle.json` 同构）：

```json
{
  "schemaVersion": 1,
  "id": "starter",
  "name": "常用组合",
  "description": "常用插件一次装好",
  "author": "Alice",
  "homepage": "https://github.com/alice/krss-bundles",
  "plugins": [
    { "url": "https://raw.githubusercontent.com/kue02/krss-plugins/main/registry.json#bilicomments" },
    { "url": "https://raw.githubusercontent.com/alice/krss-plugins/main/registry.json#rsshub", "minVersion": "0.0.2" }
  ]
}
```

- 成员格式为 `{ "url": "<registry.json 地址>#<插件 id>", "minVersion": "可选" }`：`url` 必填，必须是 http(s) 地址且 `#` 后带非空插件 id；旧的 `{ "id": "..." }` 形态在清单解析时直接判非法，不按当前市场清单猜来源。成员按 `url + fragment` 去重，至少 1 个、最多 64 个成员。
- 包 id 为 `[A-Za-z0-9][A-Za-z0-9._-]*`；`BundleID` 保留清单自报的原始包 id（命名空间化后的 `id` 与原始 `bundleId` 同时保留在条目与安装记录里）。
- 来源命名空间：官方市场源（第一源）的包保持清单自报 id；非官方市场源的包 id 为 `thirdparty:<sha256(来源 URL)[:6]hex>:<清单 id>`；社区发现包 id 为仓库 `owner/repo`；URL 导入包 id 为 `imported:<sha1(来源 URL)[:6]hex>:<清单 id>`，不同链接发布同 id 清单不会互相覆盖。同一市场源内插件包 id 不能与插件 id 重复。
- 成员解析：拆出成员链接的 registry 基地址 + fragment 插件 id → 拉取该 registry（复用 GitHub 镜像；生产路径走 SSRF 守卫，重定向逐跳复核；单次超时 ≤12 秒、响应 4MB 上限；成功缓存 5 分钟、失败短缓存 2 分钟，同轮同 registry 复用）→ 按 id 定位条目；tier 仅当基地址精确命中第一个官方 registry 源时为 official，其余为 community。官方包可引用第三方 registry，第三方包也可引用官方 registry，不按当前市场清单猜来源。单个成员找不到或来源拉取失败只标该成员 `plugin=null,error=...`，不影响其它成员；解析结果只用于响应，不写入本地安装快照。
- 社区发现：GitHub topic `krss-plugin` 下的仓库同时探测 `registry.json`（插件 + `bundles[]`）与仓库根 `bundle.json`，社区包直接进入发现列表并可搜索；探测与 URL 导入走同一套 SSRF 守卫（逐跳复核重定向）。
- 官方/mirror 源：在 `registry.json` 顶层 `bundles` 数组里列插件包，排在 `plugins` 之前返回。
- 用户导入：前端工具条「导入插件包」输入插件包 JSON 的 http(s) 链接（GitHub blob 链接会自动转为 raw 链接）；后端 `POST /api/plugins/market/bundles/import` 拉取并持久化记住来源（最多 20 个），之后市场刷新时按缓存重新拉取（成功缓存 5 分钟、失败占位保留 2 分钟并继续留在发现页）；`DELETE /api/plugins/market/bundles/imported?url=` 移除导入来源，只删记住的链接，不动已安装插件包记录与已装插件。导入链接启用 SSRF 守卫并逐跳复核重定向；单条拉取超时 8 秒、最多 4 条并发。
- 持久化安装记录：`market.installed_bundles` 保存插件包展示快照、来源与成员快照，来源失效 / 移除后仍以「本地」快照保留在发现页和已安装页；记录与来源解耦，移除来源后不再跟随链接刷新，但仍可管理已安装记录。升级时旧版本遗留的内置默认包记录（`builtin:starter`）与 `plugin.default_bundle.handled` 标记会被幂等清理，已装插件保留，不再自动重装任何包。
- 插件包本身不可通过 `POST /api/plugins/market/install` 直接安装（返回 `plugin_market_not_installable`），不占插件 id；成员按链接来源解析，找不到显示「来源未配置」，市场版本低于 `minVersion` 显示「需要 vX 及以上」，无平台可安装包显示「暂不可安装」；已装成员不自动升降（已装低于 `minVersion` 时，只有市场版本本身满足 `minVersion` 且比已装新才提供更新按钮）。
- 演示数据见 `docs/design/plugin-bundles/` 设计文档。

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

`iconUrl`（可选）：发现页图标的原始 `https://` 地址。插件未安装时本机没有插件包，由宿主按该地址代理拉取并缓存，不 302 暴露用户 IP。安全口径与 manifest 外部图标一致：仅 https、SSRF 拒绝私网 / 回环 / 链路本地与非 https 重定向、超时 10 秒、上限 2MB、仅接受图片内容；未配置或拉取失败时发现页回落默认图标。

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
- 例外：非官方来源（`tier=community` / `local` / `builtin`）的市场包不要求官方公钥签名——未签名或 `keyId` 不在信任列表按未签名放行；若签名命中信任公钥但验不过仍拒绝。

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

SDK 随 Krss 仓 `sdk/` 以 Go 子目录 module 发布，tag 形如 `sdk/vX.Y.Z`（SemVer 2.0.0，三段）。第三方插件不看宿主源码，`go get` 即可（最新已发布 tag 是 `sdk/v0.1.7`，`git tag --list 'sdk/v*'` 可查）：

```bash
go get github.com/kue02/krss/sdk@v0.1.7
```

`go.mod` 里写 `require github.com/kue02/krss/sdk v0.1.7`，不需要 `replace`。

**本地联调**（改 SDK 想即时生效，或 SDK 还没发对应 tag）：在插件目录旁放一份 `go.work`，把 SDK 指到本机 Krss 仓的 `sdk/` 目录。`go.work` 不进版本库，模板见官方插件仓 `go.work.example`：

```text
go 1.25.5

use ./plugins/my-plugin
use ../krss/sdk

replace github.com/kue02/krss/sdk v0.1.7 => ../krss/sdk
```

`use` 与 `replace` 写一条即可解析：`use` 让 `../krss/sdk` 成为工作区模块，`replace` 把版本号指到本机目录。注意 `go.work` 只在 workspace 模式生效（`GOWORK=off` 或不带 workspace 构建读不到它）；Krss 主仓内的示例在 `backend/` 模块下，`backend/go.mod` 已经用 `replace => ../sdk` 接好，直接编译即可。

### 兼容声明

`plugin.json`（与代码里的 `Meta`）可选 `sdkVersion`（构建所用 SDK 版本）与 `minHostVersion`（要求的最低宿主版本）。缺省 = 声明字段之前的旧插件，宿主不据此拦截；显式声明后，安装/更新时宿主校验：SDK major 必须一致、要求版本不高于宿主；0.x 阶段允许 `[SDKMinCompatibleVersion, 宿主 SDK]` 向后兼容窗口，低于基线才拒绝；宿主版本低于 `minHostVersion` 会被拒绝并提示升级宿主。细节见 [manifest.md](manifest.md#兼容声明)。

## 插件能扩展什么

| 扩展点 | Go 接口 | 用途 |
| --- | --- | --- |
| 自动化动作 | `plugin.Action` | 过滤规则命中后执行动作（Bark 推送） |
| 设置段 | `plugin.SettingsSection` | 在设置 → 插件里渲染配置表单 |
| 阅读期处理 | `plugin.EntryProcessor` | 对某类订阅源的条目做正文加工 |
| 抓取失败归类 | `plugin.FetchClassifier` | 把 403/验证码/RSSHub 错误翻成人话 |
| 阅读模式正文 | `plugin.ReadabilityExtractor` | 按站点接管阅读模式的正文抓取（如微信公众号 `#js_content`） |
| 查看原文网站 | `plugin.OriginalSiteRenderer` | 原站拒绝被 iframe 内嵌时，由插件抓页清洗成可内嵌 HTML |
| 界面贡献 / 挂点 | `plugin.ContributionsProvider`、`plugin.AreaContributionsProvider` | 右键菜单、工具栏、正文浮动条等 16 个挂点，以及按 area 声明的统一贡献（含订阅编辑面板、设置分区插件块） |
| 界面直调 | `plugin.Invoker` | 界面点按钮直接调用插件动作 |
| 需鉴权对外 API | `plugin.APIHTTPProvider` + manifest `apiRoutes` | 把 `/reader` 等前缀的读写请求交给插件自行鉴权（如 Google Reader API / Fever API 服务端） |
| 匿名公开只读路由 | `plugin.PublicHTTPProvider` + manifest `publicRoutes` | 免登录只读网页 / JSON / Atom 链接（只读分享链接） |
| 自定义视图 | `plugin.ViewProvider` + `plugin.UIAssets` | 视图切换器里的沙箱 iframe 页面 |
| 正文装饰 | `plugin.RenderDecorator` | 高亮/下划线/批注区间，DOM 由宿主画 |
| 订阅源图标 / 头像 | `plugin.FeedIconProvider`、`plugin.FeedIconWithBadgeProvider` | 为订阅源提供头像 / 图标 URL（可带角标小图） |
| 订阅图标角标 | `plugin.FeedBadgeProvider` + manifest `badges[]` | 在订阅头像上叠插件徽标，动态文案与「有没有新变化」由插件返回（GitHub 头像） |
| 评论区数据 | `plugin.CommentProvider`（`comments.provider`） | 为宿主内置评论区提供评论与楼中楼数据（B 站 / YouTube / 知乎评论） |
| 收藏来源 | `plugin.FavoriteSourceProvider`（`favorites.sync`、`favorites.write`） | 把外部收藏夹接进「收藏」视图 |
| 同步源 | `plugin.CapabilityProvider` 注册 `sync.source` | 与外部阅读服务双向同步订阅、条目与已读 / 星标（Miniflux 适配） |
| 后台任务 | `plugin.TaskProvider`、`TaskHandler`、`ScheduledTaskHandler` | 耗时工作交给宿主后台队列执行与周期调度（见 [runtime-extensions.md](runtime-extensions.md)） |
| Provider 注册表 | `plugin.ProviderProvider` | 注册翻译、摘要、质量打分、分类、ASR、通知、主题、外部记忆等 Provider，由宿主在设置里选一个生效 |
| 处理流水线 | `plugin.PipelineProvider` | 往「抓取 → 入库 → 阅读」链路的阶段挂处理器 |
| 宿主事件 | `plugin.EventProvider` / `plugin.EventHandler` + manifest `events` | 订阅条目、订阅、文件夹、规则、刷新完成、规则命中及批量入库汇总（`entries.bulk_changed`）等 18 类事件 |
| 生命周期钩子 | `plugin.LifecycleHandler` | install / upgrade / enable / disable / uninstall 时收到一次回调 |
| MCP 工具 | `plugin.MCPToolProvider`（`mcp.tool`） | 把插件工具并入宿主 `/mcp` 的 tools/list |
| 搜索扩展 | `plugin.SearchProvider`（`search.provider`） | 在本地全文搜索之外补充结果 / 建议 |
| 整页显示效果 | 沙箱 bridge `hostEffects`（`screen.write`） | 染色 / 纸纹 / 压暗 / 灰度（纸感屏幕） |
| 远程访问 | `plugin.RemoteAccessProvider`（`remote.access`） | 隧道 / 组网把 Krss 开放出去（Cloudflare 隧道、Tailscale） |
| 扫码登录动作 | settings.schema 动作 `result:"qr"` + `loginSite` | 收藏页/来源管理按站点发现并挂通用扫码登录入口（协议见 [通用化-契约-v2.md](通用化-契约-v2.md) §7） |
| cli-json 外部 CLI 运行时 | manifest `transport: "cli-json"` + `cli` 段 | 不起常驻进程，每次调用短生命周期拉起外部命令，stdin/stdout JSON 映射既有契约（`translate` / `favorite` / `sync` 三契约；示例 `examples/cli-translate-demo/`、`examples/cli-sync-demo/`） |
| 插件间互调 | SDK `Host.InvokePluginCapability` + manifest `provides` + `plugin.invoke` 权限 | 插件 A 经宿主通道调用已启用插件 B 的内置能力词或自定义命名空间 key；链状态随请求体 `chain` 跨跳传递（depth / seen，非法链 400），链 ≤5 跳、成环 / 深度超限 409、不可达 502 |
| 作者工具链 | `sdk/cmd/krss-plugin`（`init` / `validate` / `test`）+ `conformance` 断言 helper | 脚手架（本地 SDK replace / go.sum，离线可跑）、静态契约校验（含 `provides` 归属校验）、go test 包装；详见 [go-api.md](go-api.md#作者工具链sdkkrss-plugin) |

接口签名与示例见 [go-api.md](go-api.md)；外部进程协议见 [protocol.md](protocol.md)；沙箱页面与 bridge 见 [ui.md](ui.md)；任务 / Provider / 流水线细节见 [runtime-extensions.md](runtime-extensions.md)；同步源协议见 [sync-source.md](sync-source.md)。仓内示例：`examples/hello-menu/`（基础动作）、`examples/plugin-sandbox-view/`（沙箱页面，`entries.query` 回执带 `read` / `starred` 已读 / 星标展示）、`examples/cli-translate-demo/` 与 `examples/cli-sync-demo/`（cli-json 翻译 / 同步源）。

## 生命周期与排障

- **发现**：宿主每 5 秒扫一次数据目录 `plugins/`。只认目录里的 `plugin.json`，目录名必须等于 `id`。名字里含 `.removed-` 的目录（形如 `<id>.removed-<UTC>`）是卸载归档，不会被扫描。
- **首次发现**：外部插件一律写入 `plugins` 表并置为**停用**；用户明确打开后才启动。
- **启动**：插件 SDK 自己 `net.Listen` 创建 `plugins/<id>/plugin.sock` 并 `Chmod 0600`；宿主只注入路径与环境变量 `KRSS_PLUGIN_SOCKET`、`KRSS_PLUGIN_TOKEN`、`KRSS_PLUGIN_ID`、`KRSS_PLUGIN_API`。插件进程只继承最小白名单环境变量，不再继承服务端全部环境。
- **协议**：宿主拉 `/meta`，校验 `apiVersion`。版本不兼容时**不重启**，只在插件卡片显示错误，避免旧二进制被反复拉起。
- **崩溃**：单个插件连续崩溃 5 次后停止看护并显示 `lastError`；其他插件不受影响。
- **日志**：`plugins/<id>/plugin.log`，启动时超过 5MB 会轮转。
- **读路径超时**：`EntryProcessor` 由宿主按单个插件 2 秒超时注入 `ctx`；插件必须尊重 `ctx.Done()`，否则宿主仍可能被同步调用拖住。
- **依赖**：manifest `dependencies` 的必选依赖必须已安装、已启用且版本 ≥ `minVersion` 才能启用本插件；被其他已启用插件必选依赖时禁止停用 / 卸载（409）；启动按必选依赖拓扑序拉起，依赖未启用 / 成环时按 id 兜底启动。
- **生命周期钩子**：实现 `plugin.LifecycleHandler` 后，宿主在 install / upgrade / enable / disable / uninstall 时各回调一次（带超时与错误隔离，钩子出错只记日志、不阻断启停）。
- **事件**：manifest `events` 声明订阅哪些事件后，宿主经 `EventHandler` 异步投递条目、订阅、文件夹、规则、刷新完成、规则命中及批量入库汇总（`entries.bulk_changed`，覆盖 OPML 导入、备份恢复与同步源拉取）等 18 类事件（含超时与 panic 隔离）。
- **数据目录**：外部插件的持久数据在 `<数据目录>/plugin-data/<id>/`（`0700`，经环境变量 `KRSS_PLUGIN_DATA_DIR` 注入，SDK 提供 `plugin.DataDir()`）；市场更新保留，卸载时清理。
- **诊断**：`GET /api/plugins/:id/diagnostics`（插件卡片的「诊断」）汇总宿主 / SDK 版本、兼容性、权限与依赖状态、存储占用与日志尾部；另带 `issues` 数组列出「为什么没显示 / 没生效」的判定线索（未知 / 丢弃贡献、缺授权、版本不兼容、依赖缺失、capabilities 不一致、icon 缺失等），不含设置值 / 凭证。`capability.mismatch` 区分 `missing`（声明了进程没自报）与 `extra`（进程自报了 manifest 没声明），两侧都空不记；插件未运行 / 无自报列表（cli-json 轨）跳过比对。cli-json 插件另在 `runtime.cliJson` 记录最近一次命令调用的契约 / 成败 / 原因（同源脱敏）与时间。
- **卸载**：外部插件目录改名为 `<id>.removed-<UTC>` 归档，同时清 `plugin_data`、`plugin.<id>.*` 设置和 `plugins` 行；编译进二进制的插件只能停用。

## 安全边界

- 外部插件 = 本机代码。只在信任来源时安装、启用。
- `permissions` 只控制宿主**给插件多少数据**（例如 `entries:read` / `entries:full` / `data` / `ui:custom`），不是进程隔离。
- `network.proxy` 控制代抓请求怎么出网（`inherit` / `direct` / `proxy` / `smart`），缺省 `inherit` 跟随域名规则与全局设置；插件不能指定具体节点。见 [manifest.md](manifest.md#network)。
- 插件界面跑在 `sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"` 的 iframe 里：拿不到宿主 DOM、cookie、localStorage，`connect-src 'none'` 禁止 fetch/XHR/WebSocket；与宿主只通过 `postMessage` bridge 通信，bridge 按 `permissions` 放行。
- 插件设置里 `type: "secret"` 的字段会从设置导出中排除，界面回显时掩码。
- `cli-json` 插件拉起的外部命令不经 shell、限插件目录内命令、最小环境变量、超时回收进程组；错误文本经兜底脱敏（首行、去控制字符、常见凭证形态替换、512 rune 截断，非完整扫描）；但 CLI 自己出网宿主拦不住，需声明 `network` + `network.hosts` 并授权（详见 [security.md](security.md)）。
- 进程 / 权限 / 资源隔离的具体措施、平台差异与残留边界见 [security.md](security.md)。

## 相关文档

- [manifest.md](manifest.md) —— `plugin.json` 每个字段
- [go-api.md](go-api.md) —— Go 接口、请求/响应结构、权限
- [protocol.md](protocol.md) —— 外部进程 Unix socket + JSON 协议
- [ui.md](ui.md) —— 界面贡献、挂点、沙箱 bridge v2
- [runtime-extensions.md](runtime-extensions.md) —— 异步任务 / Provider 注册表 / 流水线（P4-3/4/5）
- [sync-source.md](sync-source.md) —— 同步源（`sync.source`）契约与宿主语义
- [security.md](security.md) —— 进程 / 权限 / 资源隔离与残留边界
- [通用化-契约-v2.md](通用化-契约-v2.md) —— manifest v2 增量、area 贡献、扫码登录动作
- [凭证-e2e-烟测.md](凭证-e2e-烟测.md) —— 站点凭证层只读冒烟脚本、环境变量与本轮实测边界
- [../design/plugin-system-upgrade/DESIGN.md](../design/plugin-system-upgrade/DESIGN.md) —— 插件系统升级第一批范围、契约变化与后续路线（未实现项标注）
- 官方插件仓 <https://github.com/kue02/krss-plugins> —— 官方插件列表、插件包与参考实现
- 运行时 HTTP API 见 `GET /swagger/index.html` 的 `plugins` 分组
