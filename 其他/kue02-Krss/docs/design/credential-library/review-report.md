# 统一站点凭证库 + 评论插件内嵌登录验证 · 独立敌对代码审查与需求核对报告

- 审查日期：2026-12-28
- 审查对象：
  - 集合树 `/Users/huyan/Documents/Projests/krss/.agents/worktrees/credential-library-integration`（分支 `integration/credential-library`，`a61e6423` + merge `a55768f6`，基线 main `7bce2dfb`），52 文件 +4973/−509
  - 插件分支 `/Users/huyan/Documents/Projests/krss-plugins/.agents/worktrees/credential-login`（分支 `feat/credential-login`，`4cce8e0`），11 文件 +783/−54
- 审查方式：只读审查（未改动任何代码）；本地实跑门禁与针对性用例；逐文件核对后端代理/凭证存储/权限门/前端 iframe/postMessage/弹层/凭证字段/i18n/测试。
- 结论先行：**P0 = 0，P1 = 2，P2 = 8，P3 = 10 → 未清零，不可定稿、不可合并主树。**

---

## 一、门禁与实测结果（复现命令与输出）

| 项目 | 命令 | 结果 |
| --- | --- | --- |
| 后端全量测试 | `cd backend && go test ./...` | **PASS**（EXIT=0，无 FAIL/panic） |
| 后端 lint | `golangci-lint run ./internal/service/... ./internal/handler/... ./internal/http/...` | **FAIL**（EXIT=1，3 issues，见 P1-2） |
| SDK 测试 | `cd sdk && go test ./...` | **PASS** |
| 前端类型检查 | `cd frontend && bunx tsc -b` | **PASS**（EXIT=0） |
| 前端全量测试 | `cd frontend && bun run test` | **FAIL**（EXIT=1：`AISettings.test.tsx` 1 例失败，见 P3-1；单文件复跑 29/29 通过） |
| 插件测试（本地 go.work） | 插件 worktree 根：`go test ./plugins/bilicomments/... ./plugins/zhihucomments/...` | **PASS** |
| 插件测试（无 go.work，走发布版 SDK v0.1.3） | `cd plugins/zhihucomments && GOWORK=off go test ./...`（bilicomments 同） | **FAIL**：`TestPluginConformance` 报 `Meta.Permissions 里的 "credentials" 不是宿主能力词`（见 P1-1） |
| i18n 中英对称 | 脚本展开 `frontend/public/locales/{zh,en}/common.json` | 2787 / 2787，键集合完全一致 |
| gofmt | `gofmt -l` 变更文件 | 变更文件无未格式化项 |

> 说明：插件仓库根 `go test ./...` 因 go.work 多模块直接失败（`directory prefix . does not contain modules listed in go.work`），这属既有结构；但 `.github/workflows/ci.yml:35` 实际是按 `(cd "$d" && go test ./... && go build ./...)` 逐模块跑，会走 go.mod 的发布版 SDK。

---

## 二、原始 4 点需求核对

| # | 需求 | 核对结论 | 证据 |
| --- | --- | --- | --- |
| ① | B站/知乎评论插件 Cookie 设置项恢复 1.4.8「设置项名称 + 说明」结构，不得只写「共用同一份站点 Cookie」 | **满足** | `plugins/bilicomments/plugin.json`：label=`B 站 Cookie（可选，解锁更高画质）`，help=`Cookie 只用来让应用内播放器拿到更高清晰度（匿名最高 720P）。可粘贴浏览器里的 B 站 Cookie（需包含 SESSDATA），只保存在本机设置，仅随请求发往 bilibili.com。`；`plugins/zhihucomments/plugin.json`：label=`知乎 Cookie（评论需要登录）`，help 与要求一致；section description 已删。链路：`plugin.SettingsSchema` Field.Help（sdk/plugin/settings_schema.go:29）→ `pluginManifest.Settings`（backend/internal/service/plugin_host.go:91）→ 前端 `settings-schema.ts:84/196` 保留 help → `CredentialField.tsx` 先渲染 label（14px 加粗）再渲染 `help` 小字，再「已保存账号」单选列表，最后粘贴框。测试 `SettingsSchemaForm.test.tsx` 用 `compareDocumentPosition` 断言 名称→说明→已保存账号→输入框 顺序，且断言不出现旧明文。 |
| ② | 知乎扫码风控安全验证改为弹窗内嵌 proxy iframe（不新开标签页），验证通过自动续扫新二维码、自动保存 Cookie、无需刷新 | **实现到位，但有一项现实页面加载风险（P2-4）与测试缺口（P2-5）** | 插件 `login.poll` 在 `risk_control` 返回 `verify` 描述（`zhihucomments/internal/zhihucomments/login_actions.go:136-140`）；前端 `QrLoginModal.tsx:388-451` 与插件自绘 UI `app.js:983-1160` 都用 `sandbox="allow-scripts allow-forms allow-popups"`（无 allow-same-origin）加载 `/api/plugin-login-verify/<token>`，不再渲染外链；成功后 `postMessage({type:"krss-login-verified", token})`，宿主仅认 `event.source === iframe.contentWindow` 且 token 匹配（`QrLoginModal.tsx:326-340`；`app.js:1029-1037`）；自动调 `login.resume` → `ResumeQRCode` 复用同一 cookie jar 重新拉码（`login.go:167-188`），新码扫码成功经 `savePluginCredential` 自动入凭证库。**无新标签页、无刷新。** |
| ③ | 统一凭证库按站点一对多存账号；收藏登录/评论插件/播放器/设置→凭证库共享；新增设置→凭证库页 | **满足** | 账号统一存 `favorite.cookie_accounts`（`site_credential_accounts.go:71`），`SaveAccount/DeleteAccount/SetPrimaryAccount/ClearAccounts` 维护默认账号与共享 cookie 联动；`favoriteService` 改为适配层（`favorite_accounts.go:20`）；`GetFields` 始终以站点默认账号的 cookie 为准（`site_credential_service.go:188-199`），评论插件/播放器/收藏读同一份；新增 `GET /api/credential-library`、`PUT /api/site-credentials/:site/accounts/:accountId/primary`；前端 `SettingsModal` 新增 `credentials` tab（`credentials: "凭证库"`），`CredentialsSettings.tsx` 按 B站→知乎→X→其余字母序分区、默认徽标/设为默认/删除确认；API 不回明文 cookie。 |
| ④ | 插件必须申请并获授 credentials 能力；插件调用凭证时宿主弹层选账号；评论插件可自行登录也可用已有账号 | **基本满足，但发布链路被 SDK 版本卡住（P1-1）** | 两插件 manifest 与 `Meta().Permissions` 均声明 `credentials`；后端 `requireCredentialAccess`（`plugin_credential_accounts.go:18-29`）：非内置插件须声明 + 已授权，否则 403 `ErrPluginCredentialPermissionUndeclared` / `ErrPluginCapabilityNotGranted`，应用在 `PluginCredentials`/`PutPluginCredentials`/`SetPluginCredentialAccount`/`PluginCredentialAccounts`/`CreateLoginVerifySession`/`ProxyLoginVerify`/`ResumeLoginVerify`；前端 bridge 门禁改为 `can("credentials")`（`bridge.ts:643,731`）；bridge `credentials.get` 在多账号且未选时经 `pickCredentialAccount` 弹 HeroUI Modal 选择并持久化插件选择（`SandboxFrame.tsx:294-406`、`bridge.ts:655-681`）；插件设置页 `CredentialField` 展示已保存账号可切换，并保留粘贴新 Cookie 入口（加入凭证库并成为该插件使用账号）。 |

---

## 三、问题清单

### P0（阻断，必须修）— 无

未发现可被未授权第三方直接利用的漏洞、明文凭证泄漏到前端/日志响应正文、绕过 `credentials` 权限门读写凭证的路径，或 iframe `allow-same-origin` 导致的宿主存储暴露。已核实：
- 验证代理路径 `..` / `//` / `\` / `%2e` `%2f` `%5c`（大小写）/ 控制字符均拒绝（`service/plugin_login_verify.go:210-228`），`verifyPathPrefixAllowed` 按「等于前缀去尾 / 前缀+`/`」匹配，不误放行 `/accountXYZ`；Echo v4.15.3 已解码 `URL.Path`，编码穿越最终仍表现为 `..` 被拒；`%252e` 二次编码在一次解码后命中 `%2e` 被拒。
- 会话创建在 JWT 组内，校验插件存在/启用/credentials 能力/动作可调用（`plugin_login_verify.go:92-116`）；代理每请求重查 credentials 授权（:258-265），`InvokeHostAction` 再查插件 Enabled（`plugin_service.go`），停用/撤权即刻失效；token 为 24 字节随机 hex，TTL 15 分钟、上限 64；`ResumeLoginVerify` 校验 `session.pluginID == meta.ID` 且仅用会话里固定动作 id/参数，不接受客户端指定 actionId，成功后消费会话。
- 代理不转发浏览器 `Cookie`/`Authorization` 到插件（服务层清洗，测试覆盖），上游 `Set-Cookie` 由插件 jar 吸收，host 响应不回 `Set-Cookie`；`Location` 站外一律阻断（`rewriteVerifyLocation`），`https://host.evil.com` 因余串不以 `/` 开头被拒。
- 注入脚本用 `json.Marshal` 序列化 token/origin/文案（`<` `>` `&` 转义为 `\u003c` 等），不存在 `</script>` 逃逸；`injectPluginVerifyScript` 在 `<head>` 注入，host 不透传上游 CSP。
- 设置页凭证输入框永不回显明文；`GET /api/credential-library`、插件 `accounts`/`selection` 均不含 cookie 字段。
- `secret` 字段只在 `GET /api/plugins/:id/credentials` 的 `sites` 中返回（插件已声明站点 + 已获 credentials 权限才可读），与既有契约一致。

---

### P1（阻断合入/发版）

#### P1-1 插件分支在发布版 SDK 下契约自检必红，CI 无法通过；本地靠未跟踪 go.work 掩盖
- 文件/位置：
  - `/Users/huyan/Documents/Projests/krss-plugins/.agents/worktrees/credential-login/plugins/zhihucomments/internal/zhihucomments/zhihucomments.go:47`
  - `.../plugins/bilicomments/internal/bilicomments/bilicomments.go:48`
  - `.../plugins/{zhihu, bili}comments/go.mod`（仍 `require github.com/kue02/krss/sdk v0.1.3`）
  - 插件 worktree 根 `go.work`（`-rw-------`，指向 `/Users/huyan/Documents/Projests/krss/.agents/worktrees/credential-library/sdk`，未纳入版本控制）
- 复现/依据：
  ```
  cd plugins/zhihucomments && GOWORK=off go test ./...
  → TestPluginConformance FAIL: Meta.Permissions 里的 "credentials" 不是宿主能力词
    （词表：data / entries:full / entries:read / export / feeds:read / feeds:write / filters:read / network / theme.write / ui:custom）
  ```
  bilicommments 同样失败。模块缓存里的 v0.1.3 与 v0.1.6 都没有 `PermissionCredentials`（仅本仓库 `sdk/plugin/permissions.go:31` 工作树里有）；`.github/workflows/ci.yml:35` 与 `release.yml:37` 都是逐模块 `go test ./...`（无 go.work），所以当前插件分支 CI 必红、不可发版。
- 修复建议：先发包含 `PermissionCredentials` 的 SDK（bump 版本），插件 `go.mod` 升到该版本、代码用 `plugin.PermissionCredentials` 常量并同步 `plugin.json.sdkVersion`；把临时 `go.work` 换成不指向另一 worktree 绝对路径的方式（或明确只在本地用、不入 CI 依据）。

#### P1-2 后端 `make lint` 门禁失败（3 issues，全部为本批新增代码）
- 文件/位置：
  - `backend/internal/service/plugin_credential_accounts.go:179` `func sortedCredentialSites` 未使用（unused）
  - `backend/internal/service/site_credential_accounts.go:74` `const favoriteCookieAccountsKey` 未使用（unused）
  - `backend/internal/service/plugin_login_verify_test.go:110` `resp, err = verifySvc.ProxyLoginVerify(...)` 赋值后未使用（staticcheck SA4006）
- 复现：`cd backend && golangci-lint run ./internal/service/... ./internal/handler/... ./internal/http/...` → `3 issues: * staticcheck: 1 * unused: 2`，EXIT=1。
- 依据：AGENTS.md 质量门明确要求「后端 `cd backend && make test && make lint`」，0 issues 才算过。
- 修复建议：删除两个死代码（或真正使用），修掉测试赋值。

---

### P2（定稿前应清零）

#### P2-1 评论插件「清除 Cookie」会清空整个站点的凭证库账号（含收藏登录/其他插件账号），确认文案未说明
- 文件/位置：
  - `frontend/src/plugins/SettingsSchemaForm.tsx:281-293`（`action.clearsCredential` → `savePluginCredential(plugin.id, site, {cookie:""})`）
  - `backend/internal/service/plugin_service.go:401` → `site_credential_service.go:306-348`（`SetFields`：`cookie` 空串 → `ClearAccounts(ctx, site)`）
  - `backend/internal/service/site_credential_accounts.go:378-402`（`ClearAccounts`：删该站点全部账号）
  - 两份 `plugin.json` 的 `cookie.clear` 确认文案：`清除后评论面板与播放器都会回到未登录状态。`
- 复现/依据：站点存有 2 个 B 站账号（收藏登录 + 插件登录）时，在插件设置点「清除 Cookie」并确认 → `favorite.cookie_accounts` 中该站点 2 个账号全部被删，凭证库页与收藏登录一起消失；而确认框只说「评论面板与播放器会回到未登录状态」。`SetFields` 注释也自认「显式清空 cookie：连同站点全部账号一起清掉」。与凭证库页的「逐账号删除」语义冲突，易造成数据丢失意外。
- 修复建议：插件 `clearsCredential` 只清该插件选择/退到默认，或由宿主按「清空该站点全部 N 个账号」显式二次确认并列出影响；至少在确认文案里写明会删除凭证库中该站点全部已保存账号。

#### P2-2 新增 UI 手搓单选列表与头像，未优先用 HeroUI v3（仓库已有现成用法）
- 文件/位置：
  - `frontend/src/plugins/CredentialField.tsx:94-172`（`role="radiogroup"` + 手写 `<button role="radio">` + `<img>` 头像）
  - `frontend/src/plugins/SandboxFrame.tsx:313-384`（同上）
  - `frontend/src/components/settings/tabs/CredentialsSettings.tsx:179-243`（手写行 + `<img>` 头像）
  - 仓库既有 HeroUI 用法：`frontend/src/plugins/ComponentTree.tsx:9-10,430-443`（`RadioGroup`/`Radio`）、`:202-204,260-262`（`Avatar`）；`@heroui/react` 导出 `radio-group`/`radio`/`avatar`。
- 依据：AGENTS.md 硬规则 1「界面、动画、动效、样式优先用 HeroUI v3（https://heroui.com/），HeroUI 没有的照 Nextflux 的既有实现补，不手搓复刻、不自创风格……这条不满足 = 直接不合格」。
- 修复建议：账号单选改 `RadioGroup/Radio`（或 HeroUI 列表组件），头像改 `Avatar/Avatar.Image/Avatar.Fallback`；保留既有设计稿的间距与样式通过 className 覆盖。

#### P2-3 凭证输入框永远为空且空值不提交，插件设置页无法清除已保存凭证字段（无 `clearsCredential` 动作的字段彻底无出口）
- 文件/位置：
  - `frontend/src/plugins/SettingsSchemaForm.tsx:138-150`（加载时 `setCredentials({})`，不回显）、`:187-196`（保存只提交 `value.trim() !== ""` 的字段）
  - `frontend/src/plugins/CredentialField.tsx:176-195`（textarea/input 初值恒空、无清除按钮）
  - 后端 `plugin_service.go:391-397` 对空值字段只会走 `SetFields` 删字段，但前端从不发空值（除非动作声明 `clearsCredential`）。
- 依据：1.4.8 里用户把 Cookie 清空再保存即可删除该字段；现在 B站/知乎评论靠 `cookie.clear` 动作兜底，但通用契约（`docs/plugins/manifest.md` 仍写「空值=删该字段」）下的任意 `apiKey`/`token` 等凭证字段在设置页没有任何清除入口，只能改 `site.<site>.credentials` 或清整个站点账号。
- 修复建议：为 credential 字段提供显式「清除此字段」按钮（提交 `{field:""}`）或在文案/契约里说明清除方式；至少不要与 manifest 文档语义矛盾。

#### P2-4 注入脚本只改写 fetch/XHR/beacon/history/a-click/form，原生子资源相对路径未改写，真实知乎验证页可能加载不出 CSS/JS
- 文件/位置：`backend/internal/handler/plugin_login_verify.go:216`（`injectPluginVerifyScript` 的 `M()` 只应用于 fetch/XHR/sendBeacon/history/a[href]/form[action]）
- 依据：代理响应把知乎 HTML 挂在宿主路径 `/api/plugin-login-verify/<token>` 下；`<script src="/static/...">`、`<link href="/...">`、`<img src="/...">`、CSS 内 `url(...)`、`iframe src`、`window.location` 赋值、`EventSource`/`WebSocket` 均未经 `M()` 改写，root-relative 请求会落到宿主 origin（404/静态兜底）或 `/api/plugin-login-verify/<token>/...` 但前缀被宿主 `verifyPathPrefixAllowed`（zhihu 允许前缀：`/account/`、`/api/`、`/antispam/`、`/zbst/`、`/udid`、`/sc-profiler`、`/favicon.ico`）拒绝。若知乎 `/account/unhuman` 页面主 bundle 是 `/xxx.js` 而非 `//static.zhihu.com/...` 绝对地址，验证页将无法渲染/交互，安全验证实际走不通。
- 修复建议：改用 `Response` 级 HTML `<base>` 重写 + 对所有 `src/href/action` 属性做代理前缀改写（或在服务端重写 HTML/抽离验证页为宿主自绘），并用真实知乎风控页面在 ego-browser 里实测通过后再定稿；仓库里目前没有实现后的实测证据（只有设计草图 `docs/design/credential-library/index.html` + `desktop-overview.png`）。

#### P2-5 测试覆盖缺口（handler 层与关键状态未覆盖，存在靠 mock 单测假绿风险）
- 文件/位置：
  - `backend/internal/handler/plugin_login_verify.go`（262 行）**没有任何 `_test.go`**：`RegisterVerifyPublicRoutes` 路由匹配、`LoginVerifyProxy` 拼接 `"/"+c.Param("*")` 与 rawQuery、`OPTIONS`/CORS 头、`410` 过期映射、`rewriteVerifyLocation`（同源绝对/协议相对/站外/`host.evil.com`）、`injectPluginVerifyScript` 的 JSON 转义与 `<head>` 注入位置全未覆盖。
  - `backend/internal/service/plugin_login_verify_test.go` 未覆盖：会话 15 分钟过期、64 上限淘汰、`ResumeLoginVerify` 成功后 token 被消费（应再取报过期）、停用插件/撤销 credentials 授权后 `ProxyLoginVerify` 失败、`Location` 重定向阻断。
  - `backend/internal/service/plugin_login_verify_test.go:110` 的 `resp` 未断言（即 P1-2 的 SA4006）。
  - 插件 `app.js` 的验证 UI 流程（nested iframe、postMessage、`doResume`、手动续扫失败可重试）无自动化测试；`zhihucomments/internal/zhihucomments/login_actions_test.go` 只测了 verify 描述生成，无 `login.verify`/`login.resume` 端到端动作测试。
  - 前端 `QrLoginModal.test.tsx` / `SandboxFrame.test.tsx` / `SettingsSchemaForm.test.tsx` / `CredentialsSettings.test.tsx` 断言扎实（有反例：伪造 source/错 token 被忽略、不渲染外链、不回显明文），但这些全是 jsdom + mock，无法替代真实验证页实测（见 P2-4）。
- 修复建议：补 handler 单测（含 `httptest` 走 Echo 真实路由）、补会话生命周期/撤权/停用用例、补插件动作与 UI 流程测试。

#### P2-6 代理响应缺少服务端 CSP sandbox 兜底：第三方 HTML 直接挂在宿主 origin
- 文件/位置：`backend/internal/handler/plugin_login_verify.go:121-145`（只设 `Cache-Control`/`X-Content-Type-Options`/`Referrer-Policy`，未设 `Content-Security-Policy`）
- 依据：隔离完全依赖前端 `<iframe sandbox>`（`QrLoginModal.tsx:409`、`app.js:985`）。若用户把会话 URL（在 DOM/浏览器 joint session history/开发者工具可见）在顶层标签页直接打开，或将来某处漏掉 sandbox 属性，知乎页面 JS 就在宿主 origin 下运行，可读宿主 `localStorage` 中的 JWT、调用所有 JWT 接口（`Referrer-Policy` 只防 Referer 泄漏）。纵深防御缺一层。
- 修复建议：对 `text/html` 代理响应加 `Content-Security-Policy: sandbox allow-scripts allow-forms allow-popups`（以及必要的 `frame-ancestors 'self'`），即使脱离 iframe 也保持 opaque origin。

#### P2-7 验证会话 token 泄漏进服务端请求日志
- 文件/位置：`backend/internal/http/middleware.go:48`（`"path", req.URL.Path`）与 `backend/internal/handler/plugin_login_verify.go:27-28`（公开路由 token 在路径中）
- 依据：验证页每加载一个子资源都会打一条 `http request` 日志，完整写入 `/api/plugin-login-verify/<token>/...`；token 在 15 分钟内是 bearer 能力，可用来以该插件 cookie jar 代理访问知乎允许前缀下的任意路径与任意方法（POST/DELETE）。日志虽为本机文件，仍属不回显原则违背面。
- 修复建议：中间件对 `/api/plugin-login-verify/` 前缀的 path 脱敏（只留 `/api/plugin-login-verify/***`），或该前缀跳过日志。

#### P2-8 批次未按 AGENTS 记入 `docs/dev/todo.md`，也无实现后实测证据入仓
- 文件/位置：`/Users/huyan/Documents/Projests/krss/docs/dev/todo.md`（grep `凭证库`/`credential-library` 无本批条目）、`docs/dev/变更记录.md`（同上）；本分支 `docs/design/credential-library/` 仅有草图 `index.html` + `desktop-overview.png`，无实现后 ego-browser 实测截图/数据。
- 依据：AGENTS.md 规则 2「任务先记进 `docs/dev/todo.md`，做一项勾一项」、规则 3「全部实测……没有实测证据不许勾」。
- 修复建议：补齐 todo/变更记录条目与 ego 实测记录（桌面+移动：凭证库页、插件设置页、选账号弹层、知乎内嵌安全验证真实流程）。

---

### P3（不阻断，建议清理/知悉）

1. **前端全量测试偶发红（非本批引入）**：`bun run test` 全量并行跑时 `src/components/settings/tabs/AISettings.test.tsx` 失败（`TypeError: Cannot read properties of undefined (reading 'trim')` at `AISettings.tsx:407`，`settings?.model.trim()`），单文件复跑 29/29 PASS。属并行下时序 flake，但「退出码必须 0」的闸门本次未复现通过，合并前需再跑确认。
2. **`Access-Control-Allow-Headers` 原样反射请求头**（`handler/plugin_login_verify.go:151-155`）：在 `Access-Control-Allow-Origin: *` 下把任意 `Access-Control-Request-Headers` 写回；无 credentials 所以危害低，建议改固定白名单（`Content-Type, Accept, Accept-Language, X-Zse-99/X-Zse-96/...` 前缀集合）+ `Vary: Origin` 概念对齐。
3. **成功文案判定过于朴素**（`handler/plugin_login_verify.go:216`）：`setInterval(check,300)` 对 `document.body.innerText` 做子串匹配且永不清理；页面任意位置出现「验证成功/验证通过」字样即触发续扫（可被提示文案/模板误触发），`login.resume` 一旦成功旧码即作废；建议同时校验页面状态或加去抖/最短停留，并在 `pagehide`/成功后 `clearInterval`。
4. **查询串校验过严**：`validVerifyPathAndQuery` 对 `pathAndQuery` 整体（含 query）拒绝 `..`、`%2e`、`%2f`、`%5c`（`service/plugin_login_verify.go:210-228`、handler 拼接 rawQuery 于 `:103-106`）；知乎验证接口若带百分号编码的 URL/JSON 查询参数会被 400 转 502。需真实页面验证是否有此类请求；如无，也建议把路径校验限定在 path 部分、query 只做控制字符与 `..` 检查。
5. **`ProxyLoginVerify` 不消费会话、`ResumeLoginVerify` 失败不消费**：验证通过后若客户端未调 resume，token 在 15 分钟内仍可代理访问允许前缀任意方法；失败可无限重试（无频率限制）。单用户本机风险低，可接受，但需知晓。
6. **`SaveAccount` 重存同 Cookie 会覆盖 `Source` 为空串**（`site_credential_accounts.go:239`）：旧账号 `source`（如 `plugin:xxx`）被抹掉；且当前所有调用方传 `source=""`（`plugin_service.go`→`SetFields`→`SaveAccount`、`favorite_service.go:270`），设计稿里的「来自评论插件登录/来自收藏登录」实际不会出现。
7. **账号存储读-改-写无锁**（`site_credential_accounts.go` 的 `loadAccounts/saveAccounts`）：并发保存/删除/设默认可能丢更新；本机单用户概率低，建议加互斥或在 service 层串行化。
8. **`loadFields` 在读取路径写规范存储**（`site_credential_service.go:188-199`）：每次 `GetFields` 都读 + 解析全量账号 JSON，并在不一致时写 `site.<site>.credentials`；纯读接口带副作用且放大读写。可接受但建议收敛到写路径。
9. **`SiteCredentialHandler` 把 service 内部错误原样回给前端**（`site_credential_handler.go:70,89,107`：`Error(c, 400, err.Error())`）：会把「解析站点凭证账号失败: …」等内部信息透出；建议统一成用户可读文案。
10. **小杂项**：`frontend/src/plugins/CredentialField.tsx`、`credential-display.ts`、`CredentialsSettings.test.tsx` 文件末尾缺换行；`CredentialField` 仍沿用裸 `<textarea>/<input>` 自定义类（既有约定，注释已说明，但与 HeroUI 优先规则同样存在口径差）；`QrLoginModal` 在无 `verify` 的旧插件 `risk_control` 下直接停止轮询改为只能重试（行为可接受，文案已提示升级）。

---

## 四、安全专项逐条核查表（摘要）

| 检查项 | 结论 | 依据 |
| --- | --- | --- |
| 公开路由 `/api/plugin-login-verify/:token*` 不走 JWT，靠 192-bit 随机 token | 通过 | `handler/plugin_login_verify.go:26-29`、`service/plugin_login_verify.go:117-121` |
| token 生成/熵/长度 | 通过（24 字节 crypto/rand hex） | `service/plugin_login_verify.go:117-121` |
| 会话 TTL 15min / 上限 64 / 过期清理 | 通过 | `service/plugin_login_verify.go:20-22,129-152` |
| 会话重放：resume 成功后消费；proxy 期间可重放 | 部分（P3-5） | `service/plugin_login_verify.go:392-397` |
| 插件停用 / credentials 撤权即时失效 | 通过 | `requireCredentialAccess` + `InvokeHostAction` Enabled 检查 |
| 路径穿越 / 编码 / 双编码 / `//` / `\` | 通过 | `validVerifyPathAndQuery`、`verifyPathPrefixAllowed`；测试 :124-128 |
| 站外重定向阻断（含 `host.evil.com` / `host@evil`） | 通过 | `handler/plugin_login_verify.go:169-201` |
| 上游 Header 透传（Cookie/Authorization 不转发；`x-forwarded-*`/`x-real-ip` 过滤） | 通过 | `service/plugin_login_verify.go:290-303`；测试 :84-107 |
| 响应头 `Set-Cookie` 不回写浏览器 | 通过 | `writeVerifyProxyResponse` 仅写自有头 |
| 会话 token 泄漏面（日志 / 注入到第三方 DOM / URL history） | 有（P2-6、P2-7，P3 级局部） | 见上 |
| iframe sandbox 无 `allow-same-origin`；无 `allow-top-navigation` | 通过 | `QrLoginModal.tsx:409`、`app.js:985` |
| postMessage 校验 source + token | 通过（含反例测试） | `QrLoginModal.tsx:326-340`、`app.js:1029-1037` |
| 凭证接口权限门：外部插件未声明/未授权 403 | 通过 | `plugin_credential_accounts.go:18-29`；测试 `plugin_credential_accounts_test.go:38-69` |
| 凭证库账号 API 不回明文 cookie | 通过 | `site_credential_accounts.go:49-57`、`favorite_accounts.go:62-84` |
| 凭证字段不回显明文 | 通过 | `SettingsSchemaForm.tsx:138-150`；测试 `SettingsSchemaForm.test.tsx` 断言 `not.toContain("old-cookie")` |
| 默认账号切换/删除顺延/共享 cookie 联动 | 通过（旧站数据兼容在 `loadFields` 兜底） | `site_credential_accounts.go:273-375`、`site_credential_service.go:188-199` |
| 插件「清除 Cookie」破坏面 | 有（P2-1） | 见上 |
| i18n 中英对称 | 通过（2787/2787） | 脚本核对 |
| 测试真覆盖（非假阳性） | 部分（P2-5；jsdom 为主，无真实页面实测） | 见上 |

---

## 五、最终结论与放行条件

- **P0 = 0**：未发现可直接利用的安全漏洞或越权读写凭证路径。
- **P1 = 2（未清零）**：插件分支 CI/契约在发布版 SDK 下必红（P1-1）；后端 `make lint` 3 issues（P1-2）。
- **P2 = 8（未清零）**：清除 Cookie 误删全站账号（P2-1）、HeroUI 手搓违规（P2-2）、凭证字段无法清除（P2-3）、验证页子资源未改写（P2-4）、handler/生命周期/插件 UI 测试缺口（P2-5）、代理缺 CSP sandbox（P2-6）、token 进日志（P2-7）、未记 todo/无实测证据（P2-8）。
- **结论：不可定稿、不可合并主树。**

清零路径（建议顺序）：
1. P1-1：SDK 发版（含 `PermissionCredentials`）+ 插件 `go.mod`/`sdkVersion` 升级、用常量替换字符串；确认插件 CI 无 go.work 也绿。
2. P1-2：删两处死代码、修 SA4006，`make lint` 0 issues。
3. P2-4 + P2-5：先补 HTML 子资源重写/或服务端渲染验证壳，再用真实知乎风控页在 ego-browser 做桌面+移动实测并留存证据；补 handler/service/插件 UI 测试。
4. P2-1 / P2-2 / P2-3 / P2-8：修清除 Cookie 语义与文案、换 HeroUI `RadioGroup/Radio/Avatar`、补凭证字段清除出口、补 `docs/dev/todo.md` 与 `变更记录.md` 实测记录。
5. P2-6 / P2-7：代理响应加 `CSP: sandbox ...`；请求日志对 token 路径脱敏。
6. 回归门禁：后端 `make test && make lint`、前端 `bun run test`（退出码 0，含 AISettings 复跑确认）+ `bunx tsc -b`、SDK `go test ./...`、插件无 go.work `go test ./...`。
---

## 六、修复闭环与复审结论（2026-12-29）

> 初版报告结论为审查当时状态；以下记录随后完成的修复与实测闭环。

- **P1-1（发布前置）**：SDK `SDKVersion` 与两插件 `go.mod`/`plugin.json` 已对齐 `0.1.7`。受 k「不推 GitHub」约束，`sdk/v0.1.7` tag 与插件发布产物未推送；插件 CI 无 `go.work` 需先推 tag 才绿，属发版顺序前置，不是代码缺陷。
- **P1-2（已清零）**：handler 死代码/SA4006 已清理；集合树 `make lint` → `0 issues`。
- **P2-1 / P2-2 / P2-3（已关闭）**：清除凭证语义与宿主动态警告、HeroUI `RadioGroup/Radio/Avatar`、Cookie 字段「清除此凭证」出口已修并真机实测（截图 13–17）。
- **P2-4（已关闭）**：真实知乎安全验证页在宿主内嵌沙箱 iframe 中可渲染网易易盾验证码弹层（`请完成安全验证` + 背景图/提示图加载、`display:block`）。修复链：沙箱 Storage/Cookie 兜底（`ca88cf0a`）、CORS `null` 预检（`6fdfcfbe`）、JSON redirect/绝对 URL 改写（`69459b42`/`ed459d41`）、Vite CORS 透传、入口路径还原（`42a3bf5c`）、`captcha.zhihu.com` 子域代理（`65557b4c`/`fccd80d`）、验证码脚本 `text/plain`→JS MIME 修正（`81e6360c`）、空白 iframe `contentWindow` 回退（`602af2e7`）。实测：内嵌 iframe 点击「开始验证」→ 验证码弹层显示；在 iframe 主世界写入「验证成功」触发注入脚本 `postMessage` → `QrLoginModal` 校验来源+token → `resumePluginLoginVerify` → 新二维码（256px）刷新、验证 iframe 移除（截图 35/40）。
- **P2-5（已关闭，保留 1 项非阻断）**：补 handler/service 与插件验证路径测试；`SandboxFrame` 多账号选账号弹层在预览真机触发，选择「知乎账号A」→「使用此账号」→ 保存 `credential.plugin_selection.zhihucomments=ck_d31933ac0a21`、弹层关闭（截图 41）。仍保留：插件 `app.js` 无自动化 UI 测试（已有 `node --check` + 真机实测），列非阻断待观察。
- **P2-6 / P2-7（已关闭）**：验证代理响应带 `CSP: sandbox allow-scripts allow-forms allow-popups; frame-ancestors 'self'`、`Referrer-Policy: no-referrer`、`X-Content-Type-Options: nosniff`、`Cache-Control: no-store`；请求日志 token 路径脱敏为 `/api/plugin-login-verify/***`。
- **P2-8（已关闭）**：`docs/dev/todo.md`、`docs/dev/变更记录.md` 已补本批记录与实测证据；设计稿与本报告入库。
- **P3（非阻断待观察）**：CORS 反射请求头、成功文案子串匹配、proxy 不消费会话、账号存储无锁、`Source` 未写、错误透出、`app.js` 自动 UI 测试等保留记录，不影响本批合并主树。
- **回归门禁（集合树 `7904bdb5` + 本报告提交）**：后端 `make test` EXIT=0、`make lint` `0 issues`；前端 `bunx tsc -b` EXIT=0、`bun run test` **363 文件 / 3831 用例通过**；SDK `go test ./...` EXIT=0；两插件 `go test` EXIT=0；`node --check app.js` 通过。

**修订结论：P0=0；代码侧 P1=0（仅剩 `sdk/v0.1.7` tag/插件发布顺序前置受「不推 GitHub」约束）；P2 阻断项全部关闭；可合并主树，等待 k 验收后执行合并与发版（本批未主动合 main、未 push）。**

---

## 七、独立复核整改（2026-12-30）

> 对应本轮独立复核提出的剩余项；两仓均只改本地分支/worktree，未合并主树、未 push、未发版。

- **P1 registry 生成器**：`krss-plugins/scripts/gen-registry.py` 输出 `credentialSiteFrom`；6 个受影响插件（bark/rsshub/miniflux/deepl/cloudflare-tunnel/tailscale）bump 版本并把 `minHostVersion` 对齐 `1.4.9`，Miniflux 二进制版本常量同步；本地重建 registry 后 `python3 scripts/gen-registry.py --check` 通过。注意：本地未签名的 6 个新版本 + githubavatar 0.1.0（其 manifest 版本原本就领先已发布 registry）只是本地校验产物，发版签名/标签仍按发布流程另行处理。
- **域名审计（新增）**：`krss-plugins/scripts/audit_hosts.py` 提供 `--check` 静态扫描（源码字符串字面量域名 vs `network.hosts`，白名单例外必须写原因）与 `--observe` 运行时观察代理（不解密 TLS，记录 CONNECT 主机/明文 Host；`--run` 可套在命令前，已用真实 curl HTTPS 请求验证）。`audit_hosts_exceptions.json` 记录不进插件进程的徽章/前端拼接域名；13 个插件静态审计全过，CI 加审计步骤，README 说明 Monitor→固化 allowlist 流程及 QUIC/UDP、tsnet/cloudflared 嵌入式栈、macOS 沙箱限制。方案参考 Figma `networkAccess.allowedDomains`（显式声明+理由）、Chrome/Firefox host permissions、GitHub Actions 2026 egress 防火墙思路与 Granite/Qpoint/capyshield 的观察/代理审计做法。
- **cloudflare-tunnel / tailscale 清单修正**：cloudflare-tunnel 按嵌入依赖源码补全 `network.hosts` 为 `cloudflare.com`/`trycloudflare.com`/`argotunnel.com`，显式 `credentialSites: ["cloudflare.com"]`；tailscale 显式 `credentialSites: ["tailscale.com"]`；两个 secret 字段写 `"site"`。宿主侧语义调整为**显式 `credentialSites` 优先，否则从 `network.hosts` / `credentialSiteFrom` 推导**，避免基础设施出口域名被当成共享凭证站点；`docs/plugins/manifest.md` 和 SDK 注释同步。
- **清空插件 Cookie 误删全站账号（语义修正）**：插件仅清空 Cookie 时不再调用凭证库 `ClearAccounts`/删账号，而是保存该插件站点选择哨兵 `__none__` 并反向清空自身设置；凭证库账号、共享 Cookie 和收藏来源均保留。哨兵状态下写入其它非 Cookie 字段会回落到站点默认账号，不产生重复账号。凭证库删除/清除仍保留确认，清空已保存 secret 前新增确认弹窗与中英文案。
- **收藏插件来源元数据**：后端 `FavoriteSourceStatus` 直接下发 `pluginId`/`sourceId`，前端不再靠拆 `source` 字符串猜插件 ID（helper 保留兼容回退并新增单测）；后端补充 `Status` 字段断言。
- **schema 默认值兜底**：`credentialSiteFrom` 设置未落盘时读取 schema `default`；补齐显式 `credentialSites` 优先级/多站点字段绑定/默认值/Catalog 首扫与清理等待测试。
- **测试与静态检查**：后端 `internal/service` 全量 `go test -race` 通过（1437 个顶层测试，820s）+ 其余全部后端包 `go test -race` 通过 + SDK `go test ./...` 通过，`golangci-lint run` 0 issues；前端 `tsc -b`、`bun run lint` 0 errors、全量 vitest 389 文件通过；插件仓全部插件 `go test ./...` 通过、`audit_hosts.py --check` 与 `gen-registry.py --check` 通过。
- **仍待观察（非本次阻断）**：SDK `0.1.7` tag 与插件仓库 SDK 副本 `0.1.9` 的发布顺序仍受「不推 GitHub / 暂缓发 SDK」约束；本轮未新增真实浏览器截图（新增行为由组件/服务测试与代理烟测覆盖）。
