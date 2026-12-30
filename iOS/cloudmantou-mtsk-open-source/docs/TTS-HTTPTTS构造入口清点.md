# TTS HTTP 语音包构造入口清点（R2 / PR-11）

> 基线：`a0a9e29`（#218）。本文件只做清点与基线记录，不改生产行为。
> 对应实施方案 R2a / R2b 与验收项 H05；后续 PR-13（工厂参数）、PR-14（逐入口迁移）、PR-15（移除 `AppEnvironment` 直接读取）以此为准。

## 1. 环境来源与明文许可现状

- `HTTPTTSProvider.init(profile:secureStore:urlSession:cookieManager:rateLimiter:environment:)` 的 `environment` 默认值是 `AppEnvironment.current`；所有调用点目前都没有显式传入。
- `AppEnvironment.current.buildFlavor`：`DEBUG` 为 `.capability`，`Release` 为 `.public`；`allowsInsecureHTTP == (buildFlavor == .capability)`。
- `HTTPTTSProvider.makeURLRequest` 有三处按 `environment.buildFlavor == .capability` 计算明文许可：
  - `SourceCookiePolicy.allowsAccess`（`declaredOriginKey` 与 `descriptor.sourceConcurrencyKey` 两次判断）；
  - `SourceCredentialPolicy.sanitizedHeaders`。
- `getJSRuntime()` 把同一个 `environment` 传给 `JSRuntime`：
  - `requestTimeout`：`java.ajax` / `java.getResponse` 等脚本网络请求的默认超时（`performJSHTTP` 中 `descriptor.timeout ?? environment.requestTimeout`）；
  - `javaScriptTimeout`：脚本执行超时；
  - `buildFlavor`：脚本侧 `cookie.getCookie/setCookie` 等明文源 Cookie 读写许可（`JSRuntime` 的 `currentSourceMayReadCookies/MayWriteCookies/currentSourceAllowsCredentialAccess`）。
- 现状行为（已由 `HTTPTTSInsecureHTTPPolicyTests` 锁定）：
  - `.public`：明文 `http://` 请求仍会发出，但 `Authorization`、`Cookie` 等敏感头被剥离，Cookie 不写入请求；脚本 `java.ajax` 同样剥离敏感头；脚本对明文源 Cookie 读写被拒绝。
  - `.capability`：上述敏感头、Cookie 与脚本 Cookie 读写放行。
- 硬约束：`HTTPTTSProvider.swift` 中 `loginCheckJs` 兼容包装内的 `java.webSocket` → `_nativeJavaWebSocket`（`TTSWebSocketBridge`）是大声朗读源的出声路径，后续 PR 不得改动；改完该文件必须真机听一遍“大声朗读”确认仍能出声。

## 2. 构造入口清点

### 2.1 工厂与共用入口（经 `TTSProviderFactory`）

| 入口 | 位置 | 触发动作 | 脚本 / 网络 | 环境来源 |
| --- | --- | --- | --- | --- |
| 服务工厂 | `mtsk/Core/Speech/TTSProviderFactory.swift:44` | `makeUncheckedProvider` 构造 `HTTPTTSProvider(profile:secureStore:urlSession:)`；云端同意由外层 `ConsentCheckingTTSProvider` 包装 | 取决于调用方 | 默认 `.current` |
| 主播放 / 预取按段解析 | `mtsk/Core/Speech/ReadAloudCoordinator.swift:410` | 同服务复用，否则 `TTSProviderFactory.makeProvider(for:)` 后合成 | 脚本 + 网络（合成） | 默认 `.current` |
| 会话默认工厂 | `mtsk/Core/Speech/ReadAloudSessionStore.swift:926` | `providerFactory` 默认闭包 | 同上 | 默认 `.current` |
| 能力查询 | `mtsk/Core/Speech/ReadAloudSessionStore.swift:1405` | 非同服务时取 `capabilities` | 无 | 默认 `.current` |
| 朗读设置-音色目录 | `mtsk/Presentation/Speech/SpeechListeningSetupView.swift:1057` | `voices()` | 本地元数据（loginUi 预设） | 默认 `.current` |
| 角色设置-音色目录 | `mtsk/Presentation/Speech/SpeechRoleSettingsView.swift:812` | `voices()` | 本地元数据 | 默认 `.current` |
| 试听 | `mtsk/Presentation/Speech/SpeechVoiceAudition.swift:50` | `synthesize(sample)` | 脚本 + 网络 | 默认 `.current` |
| 语音包管理-查询/测试 | `mtsk/Presentation/Speech/VoicePackManagerView.swift:622` | `makeProvider(for:consent:)` 后查询/连接测试 | 脚本 + 网络 | 默认 `.current` |

### 2.2 直连构造入口（`HTTPTTSProvider(profile: ...)`，均未传 `environment`）

| 入口 | 位置 | 触发动作 | 脚本 / 网络 |
| --- | --- | --- | --- |
| 朗读设置-读取已落盘预设选中项 | `mtsk/Presentation/Speech/SpeechListeningSetupView.swift:1065` | `loginUIVoiceOptions` + `selectedLoginUIVoiceID(preferring:)` | 只读凭据，不触网、不执行脚本 |
| 朗读设置-预设下拉切换 | `mtsk/Presentation/Speech/SpeechListeningSetupView.swift:1081` | `selectLoginUIVoiceSerialized` 执行 `p1()/p2()` 并落盘源级变量 | 执行脚本，不触网 |
| 朗读设置-试听前补选预设 | `mtsk/Presentation/Speech/SpeechListeningSetupView.swift:1176` | 等待 `pendingVoiceSelection`、读取选中项 | 只读 |
| 朗读设置-试听前执行选择 | `mtsk/Presentation/Speech/SpeechListeningSetupView.swift:1183` | 选中项未落盘时执行 action 并落盘 | 执行脚本，不触网 |
| 角色设置-角色音色预设 | `mtsk/Presentation/Speech/SpeechRoleSettingsView.swift:828` | 角色音色命中 loginUi 预设时执行 action 落盘 | 执行脚本，不触网 |
| 服务设置-音色下拉读取 | `mtsk/Presentation/Speech/TTSConfigSettingsView.swift:484` | Picker `get` 读取选中项 | 只读凭据 |
| 服务设置-选择预设 | `mtsk/Presentation/Speech/TTSConfigSettingsView.swift:936` | `selectLoginUIVoiceSerialized` 执行 action 并更新 voice | 执行脚本，不触网 |
| 语音包登录-表单动作 | `mtsk/Presentation/Speech/VoicePackLoginSheet.swift:228` | `performFormAction(row, values:using:)`，写源级变量/Cookie | 执行脚本 + 网络 |
| 语音包管理-音色下拉读取 | `mtsk/Presentation/Speech/VoicePackManagerView.swift:567` | Picker `get` 读取选中项 | 只读凭据 |
| 语音包管理-选择预设 | `mtsk/Presentation/Speech/VoicePackManagerView.swift:584` | `selectLoginUIVoiceSerialized` 执行 action 并更新 voice | 执行脚本，不触网 |

## 3. 本 PR 新增的基线测试

`mtskTests/Speech/HTTPTTSInsecureHTTPPolicyTests.swift`（只加测试，不改生产代码）：

- `AppEnvironment` 的 `allowsInsecureHTTP` 与 `buildFlavor` 对应关系；
- 原生合成请求：明文 `http://` 端点在 `.public` 下剥离 `Authorization`/`Cookie` 且不附带 Cookie；`.capability` 下保留；
- 脚本运行时 `java.ajax`：`.public` 下剥离敏感头、`.capability` 下保留，且请求默认超时取 `environment.requestTimeout`；
- 脚本 `cookie.setCookie` / `cookie.getCookie`：明文源在 `.public` 下读写被拒绝，`.capability` 下可读写。

## 4. 后续批次

- PR-13：`TTSProviderFactory.makeProvider` 增加带默认值的参数（默认旧行为），装配处传入；
- PR-14：按上表逐入口迁移到装配注入，一个入口一个提交；
- PR-15：全部入口迁移且等价后，移除 `HTTPTTSProvider` 对 `AppEnvironment` 的直接读取（`makeURLRequest` 三处、`getJSRuntime()` 一处）；
- 上述涉及 `HTTPTTSProvider.swift` 的改动均须保持 `loginCheckJs` / `java.webSocket` 路径原样，并在真机确认“大声朗读”仍能出声。
