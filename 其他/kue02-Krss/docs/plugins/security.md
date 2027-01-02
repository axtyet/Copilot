# 插件安全边界（P4 隔离 / 沙箱）

本文记录 Krss 外部进程插件在 **进程 / 权限 / 文件 / 令牌** 各层的隔离措施、平台差异、
已落地的 OS 级沙箱与强制资源限制，以及明确承认的残留边界。配套代码：
`backend/internal/service/plugin_host.go`、`plugin_proc_unix.go` / `plugin_proc_windows.go`、
`plugin_wrap.go`（re-exec 包装进程）、`plugin_limits*.go`（宿主侧 rlimit）、
`plugin_sandbox_darwin.go`（seatbelt profile）、`plugin_watchdog_darwin.go`（RSS 看门狗）、
`sdk/serve.go`、`sdk/limits_*.go`。

## 1. 信任模型（先说清楚：授权门不挡恶意插件）

- 外部插件与宿主是**同一个 OS 用户**运行。即便套了本节的进程 / 资源 / 文件缓解，恶意插件
  在未做独立用户 / 命名空间隔离的平台上，仍可能绕过这些缓解触及用户资源。
- 因此「声明 ≠ 授权」的授权门（能力词 / 逐域名授权 / 站点凭证白名单）防的是**诚实插件越界**
  和被攻陷的**渲染面**，不是恶意插件。信任模型等同于 VS Code 扩展：**安装外部插件 = 信任作者**。
- 本批落地的是「最小进程 / 权限 / 资源边界 + 宿主侧强制限制 + 最佳努力 OS 文件沙箱」，
  降低插件被攻陷后的逃逸面与横移面；不等于把插件关进了强沙箱。

## 2. 本轮落地的隔离措施

### 2.1 进程边界

| 措施 | 实现 | 平台 |
| --- | --- | --- |
| 独立进程组 | `Setpgid=true`（Pgid=0 ⇒ 进程组 ID = 子进程 pid），与宿主及其他插件不同组 | macOS / Linux（Unix） |
| 停用时杀整棵进程树 | 停用 / 崩溃重启 / 卸载 / 更新收尾时，按整组发 `SIGTERM` → 宽限后 `SIGKILL`；插件自己 fork 的孙进程随组一并退出，不残留逃逸 | macOS / Linux |
| Windows Job Object | 进程启动后 `AssignProcessToJobObject` 进带 `KILL_ON_JOB_CLOSE` 的 Job；关闭宿主持有的 Job 句柄时，Job 内所有派生进程一并终止。代码已落地，仅交叉编译验证、本机未实机断言（见 §4 第 4 条） | Windows |
| 可执行文件可信解析 | entrypoint 一律解析为**插件目录内的绝对路径**再 `exec`；解析后逃逸出插件目录（`..` / 拼接越界）直接拒收；不走宿主 PATH 查找，避免 PATH 劫持 | 全平台 |
| 最小 fd 继承 | Go `os/exec` 只把 stdin/stdout/stderr + `ExtraFiles` 传给子进程，宿主其余打开的文件描述符不下传给插件 | 全平台 |
| 进程存活探测 | Unix 用 `kill(pid, 0)`（ESRCH 视为已退出）；Windows 用 `OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION)` | 全平台 |

### 2.2 文件 / 目录 / socket

| 对象 | 权限 / 措施 |
| --- | --- |
| 插件目录 | 启动就绪后 `chmod 0700`（同机其他本地用户不可读） |
| Unix socket | SDK `listen` 后 `chmod 0600`，宿主侧就绪后再 `chmod 0600` 纵深兜底；只监听本机 Unix socket，不开 TCP / 局域网 |
| 插件日志 `plugin.log` | `0600`，按 5 MiB 轮转一代 |
| 工作目录 | `cmd.Dir = 插件目录`，插件相对路径解析都落在自己目录内 |
| 上传 zip 包 | 解压前拒绝绝对路径 / `..` 越界 / 符号链接；校验解压总量、单文件大小、文件数（防 zip 炸弹）；entrypoint 必须是目录内存在的普通文件 |
| macOS seatbelt 沙箱 | 见 §3：`sandbox-exec` 套受限 profile，拒绝宿主数据目录 / 用户敏感目录，重新放行插件自身目录 |

### 2.3 环境变量（可移植文件隔离）

- 子进程**不继承** `os.Environ()`，只走最小白名单：`PATH`、`LANG`、`LC_ALL`、`TZ`、
  `SSL_CERT_FILE`、`SSL_CERT_DIR`，以及代理变量（大小写两套）。
- `HOME` / `TMPDIR` / `TMP` / `TEMP` / `XDG_CONFIG_HOME` / `XDG_DATA_HOME` /
  `XDG_CACHE_HOME` **一律指到插件目录内的专属子目录**（`.home`、`tmp`，`0700`），
  不继承真实用户 HOME / 临时目录；插件凭环境变量定位到用户配置 / 缓存目录的路径被切断。
- 代理 URL 里内嵌的 `user:pass@` 会被**剥掉**再下发，避免把宿主代理凭据泄漏给插件。
- 宿主注入四个 `KRSS_PLUGIN_SOCKET / TOKEN / ID / API`，以及可选的 `KRSS_PLUGIN_DATA_DIR`（插件持久数据目录，见下条），其余宿主变量（数据库口令、第三方 key 等）不进插件环境。
- **持久数据目录**：宿主为每个外部插件准备 `<dataDir>/plugin-data/<id>/`（`0700`，spawn 前建好），经 `KRSS_PLUGIN_DATA_DIR` 注入（SDK `plugin.DataDir()`）。它位于插件安装目录之外，市场更新归档重装安装目录时原样保留，卸载时 `os.RemoveAll` best-effort 清理。Darwin 沙箱 profile 在拒绝数据目录 / 家目录后，只追加放行**本插件自己**的数据目录（`(allow file-read* file-write* (subpath ...))`），其他插件与宿主数据仍被拒。
- 仅 `KRSS_BILICOMMENTS_API_BASE` / `KRSS_ZHIHUCOMMENTS_API_BASE` / `KRSS_YOUTUBECOMMENTS_API_BASE` 三个**本地预览调试变量**按白名单透传（默认未设置；设置后评论插件直连该上游 base 替代官方地址，不携带任何宿主机密，正常生产链路不设置、仍走宿主 `/net` 代抓）。

### 2.4 资源限制（宿主侧强制，覆盖旧 SDK 插件）

> **背景变更**：Go 标准库 `exec.Cmd` 不提供子进程 rlimit 钩子，旧实现只能由 SDK 在插件进程
> 启动时自限——**用旧版 SDK 编译的插件不受限**。本批改为宿主侧强制：
>
> 1. 宿主把**自身可执行文件**作为极轻量包装进程 re-exec：
>    `宿主 spawn [包装二进制, --krss-plugin-wrap, <插件二进制>]`，并注入
>    `KRSS_PLUGIN_WRAP=1` / `KRSS_PLUGIN_TARGET=<entry>`；
> 2. 包装进程在 `cmd/server/main.go` 启动早期识别标记后调用 `service.RunPluginWrapper()`，
>    先 `applyHostProcessLimits()` 收紧**本进程** rlimit，再 `syscall.Exec` 替换成插件二进制；
> 3. rlimit / 进程组 / stdio / env / cwd 跨 exec 保留，Unix 上不残留额外父进程（包装进程即插件进程）。
>
> 于是**无论插件链接哪一版 SDK**，启动即受限；SDK 内自限作为纵深保留，两侧取值对齐。

| 资源 | 宿主侧上限 | macOS（Darwin） | Linux |
| --- | --- | --- | --- |
| 打开文件数 `RLIMIT_NOFILE` | 1024 | ✅ 可设且生效 | ✅ |
| 单文件大小 `RLIMIT_FSIZE` | 64 MiB | ✅ 可设且生效 | ✅ |
| CPU 累计时间 `RLIMIT_CPU` | 300 s | ✅ 可设且生效 | ✅ |
| 地址空间 `RLIMIT_AS`（内存） | 2 GiB | ❌ 见下「Darwin 实测」，由 RSS 看门狗兜底 | ✅ |
| 可派生进程数 `RLIMIT_NPROC` | 4096 | ❌ 见下「Darwin 实测」，跳过 | ⚠️ 4096 粗上限，见下「Linux 实测」 |

> **远程访问插件例外**：manifest 声明 `remote.access` 且已获授权的隧道插件（Cloudflare 隧道 /
> Tailscale），宿主包装进程跳过 `RLIMIT_CPU` 与 `RLIMIT_AS`（长驻隧道进程累计 CPU 300s 会被误杀、
> 2 GiB 地址空间也不够用）；`NOFILE` / `FSIZE` / `NPROC` 与 RSS 看门狗保留。放宽档与沙箱放宽走
> 同一份门禁判断（声明 + 授权），未授权 / 未启用的 `remote.access` 插件仍按普通插件受限启动。

#### Linux rlimit 实测结论（2026-12-27，GitHub Actions `ubuntu-latest` / Go 1.25）

- `RLIMIT_AS = 2 GiB` + `RLIMIT_NOFILE / FSIZE / CPU` 可设且 Go 插件能正常启动（Go 1.25 空程序在 2 GiB 地址空间内正常跑）。
- `RLIMIT_NPROC = 64` **误伤 Go 插件**：`RLIMIT_NPROC` 按**真实 UID 名下全部进程 / 线程**计费，CI runner / 桌面用户该 UID 已有上百线程，包装进程 exec 出来的 Go 插件启动建线程直接 `EAGAIN`（`runtime: failed to create new OS thread (have 2 already; errno=11)` / `fatal error: newosproc`），插件进程退出，后端 `TestPluginHost_*` / `TestPluginGrants_*` 等全挂。
- 处置：宿主侧与 SDK 侧 Linux `RLIMIT_NPROC` 均上调到 **4096**（保留 fork 炸弹粗上限，同时兼容 Go 运行时建线程与同 UID 现有进程）；精确进程数限制留给后续 cgroup `pids.max`，见 §4 第 7 条。

#### Darwin rlimit 实测结论（macOS 15.7.3 / arm64，本机实验 2026-12）

| rlimit | `Setrlimit` 行为 | 处置 |
| --- | --- | --- |
| `RLIMIT_AS(5)` | 返回 `EINVAL`，不可设 | 不在 Darwin 设；内存由 RSS 看门狗兜底 |
| `RLIMIT_DATA(2)` | 返回 `EINVAL`，不可设 | 同上 |
| `RLIMIT_RSS(6)` | 可设，但**内核不强制执行**：RSS 限到 16 MiB 后继续分配 64 MiB 不被杀 | 不作为限制项 |
| `RLIMIT_NPROC(7)` | 可设，但计数按**真实 UID 名下全部进程**系统统计：桌面用户已有数百上千进程，把 Cur 压到 64 后第一次 fork 即 `EAGAIN`，等于禁用插件派生子进程，误伤诚实插件 | 不在 Darwin 收紧进程数 |
| `RLIMIT_NOFILE / FSIZE / CPU` | 可设且生效 | 保留 |

#### Darwin 内存缓解：RSS 采样看门狗

- Darwin 上 rlimit 收不住地址空间，由宿主侧 `startMemoryWatchdog` 按**进程组**采样 RSS：
  拉 `ps -axo pid,pgid,rss=` 后在 Go 侧按 pgid 聚合（macOS 的 `-g` / `-G` 组筛选参数不稳，未采用）；
  超过软上限整组 `SIGKILL` 并记日志。
- 默认阈值 **2 GiB / 5 s 采样**，可经 `WithPluginMemoryWatchdog(bytes, interval)` 调整；`≤0` 关闭。
- 边界：看门狗是**采样式**（非内建硬限制），两次采样之间可能瞬时超限；RSS 不含已换出 / 缓存页等精确口径。

### 2.5 令牌 / 路由权限边界

- 插件进程没有登录态，凭 spawn 时新生成的随机 token（16 字节 hex）访问宿主。
- 中间件只在以下三条路径放行插件 token，且 token 换回的插件 id **必须等于路径里的 id**（一枚 token 只能碰自己）：
  - `GET/PUT/DELETE /api/plugins/<自己>/data/...`（插件专属 KV）
  - `POST /api/plugins/<自己>/net`（宿主代抓出网）
  - `/api/plugins/<自己>/host/{feeds,folders,filters,entries,credentials,themes,semantic-search,embedding-status}...`（宿主数据 / 凭证 / 写 API / 主题库 / 语义检索；首段为这些类别及其子路径，且按插件启用状态 + 用户已授予的对应权限逐项门禁：只读 `feeds:read` / `filters:read` / `entries:read` / `entries:full` / `theme:read`，写 `entries:write` / `feeds:write` / `folders:write` / `filters:write`，凭证 `credentials`，主题删除 `theme.write`（内置主题不可删）；不返回凭证 / 代理配置）
- 其余路由（`/settings`、`/net/audit`、`/interop/audit`、`/net/hosts`、`/entries`、市场 / 授权 / 前端登录态凭证接口 `/api/plugins/:id/credentials` 等）一律要登录态 JWT，插件 token 不认。
- 宿主写 API（条目状态、订阅 / 文件夹 / 规则增删改移）与插件 token 凭证读写走同一套启用 + 权限门禁：未声明或未授予对应权限返回 403，目标实体不存在返回 404；插件进程不会改动未授权的宿主数据。
- 用户显式放行主机的读写接口 `GET/POST/DELETE /api/plugins/:id/net/hosts` 挂在 JWT 登录态组里，只能由本机用户在插件页操作；插件进程自己不能调。
- socket 上每个请求都校验 `X-Krss-Plugin-Token`；token 每次 spawn 重新生成，停用 / 崩溃后旧 token 失效。

### 2.5.1 匿名公开只读路由（`public:http`）

- **声明 ≠ 授权**：manifest `publicRoutes` 只是申请；必须插件已启用且用户已授予 `public:http`，宿主才把匹配的匿名请求转给插件。未授权 403、插件停用 404；停用/崩溃后仍保留壳 manifest 参与前缀匹配，公开路径不会跌进 SPA 返回 200。
- **只读面**：仅放行 `GET` / `HEAD`（其它方法 405）；不携带登录态，也不向插件转发 Cookie / Authorization / X-Forwarded-*，只透传 `Accept` / `Accept-Language` / `User-Agent` / `If-None-Match` / `If-Modified-Since`。
- **宿主统一收口**：最长前缀匹配（按路径段边界，`/shares` 不命中 `/share`）；拒绝 `//`、`.`、`..`、NUL、反斜杠路径；固定覆盖 CSP（`default-src 'none'; style-src 'unsafe-inline'; img-src data:; ...`）、`nosniff`、`no-referrer`、`X-Robots-Tag: noindex, nofollow`、`Cache-Control: no-store`；不透传插件 Set-Cookie 等白名单外响应头。
- **资源上限**：单请求超时 10s；响应体上限 4 MiB；令牌桶按「插件 id + RemoteAddr」60 次/分钟、突发 20（不信任 X-Forwarded-For），超限 429 + `Retry-After`；经反向代理部署时所有匿名访客共享按代理地址计的一个桶。
- **公开链接基地址**：`baseUrl` 由宿主按 `X-Forwarded-Proto` / `X-Forwarded-Host`（仅语法校验）回退 `Host` 拼出，用于 Atom 自链接等；直连部署不要信任客户端传入的转发头，反向代理必须回写并剥离客户端伪造值。单个尾斜杠（`<prefix>/<path>/`）允许透传，双斜杠仍拒绝。
- **前缀冲突**：保留顶层段（`api` / `swagger` / `mcp` / `health` / `ws` / `pprof` / `icons` / `fonts` / `static` / `assets`）禁止声明；多插件前缀相等或互为嵌套时在安装校验与注册表注册两处直接拒绝，避免路由劫持 / 归属歧义。
- **插件侧责任**：公开 HTML 必须自行转义所有用户/订阅数据、不把 token 或设置写进页面；建议按 `Cache-Control: no-store` 语义处理撤销 / 过期（过期 410、撤销 / 目标缺失 404）。

### 2.5.2 收藏来源 / MCP 工具 / 搜索扩展 / 评论来源的授权与隔离

- **授权门在调用处生效**：宿主枚举与调用前都校验插件已启用且已授予对应权限词——收藏拉取 `favorites.sync`、取消收藏 `favorites.write`、MCP 工具 `mcp.tool`、搜索补充 `search.provider`、评论数据 `comments.provider`；主题库只读 `theme:read`、删除 `theme.write`。未授权不出现在清单里，直调对应能力 403。
- **停用即消失**：插件停用 / 卸载后，其收藏来源、MCP 工具、搜索来源、评论来源从宿主枚举移除；本地已落库的收藏条目不再由该来源刷新。
- **故障隔离**：MCP 工具按工具名路由；搜索 / 收藏拉取中单插件失败或超时只跳过该插件并记日志，不拖垮本地搜索与其它来源。搜索命中单独放在 `providerHits` 字段，不混入本地条目结果。评论拉取单插件失败 / 超时 / panic 归一成 `CommentError` 随 200 返回，不抛 5xx。
- **数据边界**：收藏条目投影只取标题 / 链接 / 作者 / 摘要 / 配图等展示字段；插件拿不到站点凭证、Cookie 或其它订阅私有字段。主题库只能读 / 删导入条目，内置主题受保护不可删。
- **评论渲染口径**：评论正文按**纯文本**渲染（换行保留），宿主不解析其中的 HTML / Markdown；头像与主页 URL 仅放行 http/https，`javascript:` / `data:` 等 scheme 一律清空；评论插件所需站点登录态走宿主站点凭证库（`credentials` 门），插件不直接接触 Cookie。

### 2.5.3 诊断数据（issues）隐私红线

`GET /api/plugins/:id/diagnostics` 新增的 `issues` 数组（结构 `{scope, subject?, code, severity, params?}` 与 code 表见 [../design/plugin-system-upgrade/DESIGN.md](../design/plugin-system-upgrade/DESIGN.md) §2 C1）只记录「为什么没显示 / 没生效」的判定线索：未知 / 非统一 area 贡献、归一丢弃原因、缺授权 / 未知权限词 / 缺失 host、未知 replaces、SDK / 宿主版本不兼容、依赖缺失 / 未启用、capabilities 不一致（`missing` / `extra`，未运行跳过）、icon 资产缺失（含 legacy `contributions[].icon`）等。

- **不下发敏感值**：issues 与诊断结构化字段一律不含插件设置值、站点凭证、Cookie、Token、代理配置、MCP 配置、同步字段或插件动作私有配置；`subject` 等标识字段只用插件 id、贡献 id、权限词、能力 key 等公开标识。
- 日志尾部仍是插件原始输出（既有口径），复制 / 下载前需人工检查；issues JSON 随诊断「复制 / 下载 JSON」一并导出，但不携带上面的敏感值。

### 2.5.4 插件间互调门禁（`/host/invoke`）

- **调用方门**：发起互调的插件必须声明并授权 `plugin.invoke`；未声明 / 未授权一律 403，不进目标插件。
- **目标门**：目标插件必须存在且已启用；目标 key 必须在目标 `provides`（兜底 `/meta` 自报）内；宿主再复用目标能力自己的声明 / 授权门禁，互调不放大任一插件的既有数据面。
- **链状态防伪造**：链状态随每跳请求体 `chain`（`depth` / `seen`）跨跳传递；宿主 handler 校验 `depth` 0–5、`seen` 每项非空 ≤64 字符且为合法插件 id、去重后 ≤6 条，伪造 / 非法链按 400 拒绝；旧插件不带 `chain` 按单跳处理。
- **链路上限**：最多 5 跳、成环（含自调用）即拒（409）；单跳 15s 超时；目标不可达 502；错误链原样回传。
- **互调审计（已落地）**：每跳互调记录一条审计，字段 `time` / `caller` / `target` / `key` / `depth` / `outcome`（`ok` / `rejected` / `error`）/ `reason?` / `payloadBytes?` / `elapsedMs`。审计先入内存环缓冲（最近 200 条，重启清空），再打结构化 slog 到 stdout；**不进 DB 表**。
- **脱敏口径**：审计不落 payload 内容、headers、token、设置值；错误摘要只取按哨兵归类的稳定原因码（`caller_not_found` / `caller_disabled` / `caller_forbidden` / `depth_exceeded` / `cycle` / `target_not_found` / `target_disabled` / `capability_unknown` / `capability_undeclared` / `target_not_granted` / `unreachable` / `timeout` / `canceled` / `target_error`），不读取插件回传的原始错误消息文本，避免夹带请求 / 载荷里的敏感串。
- **查询端点**：`GET /api/plugins/:id/interop/audit`（登录态 JWT，鉴权同 `/net/audit`）；可选 `caller`（缺省取路径 `:id`，即本插件作为调用方）、`target`、`limit`（默认 50，最大 200，与环缓冲容量一致）；响应 `200 {"entries": [...]}`，空集为 `[]`，未知插件返回空数组，service 不支持审计查询时 503。只回结构化元数据，仍不落 payload / headers / token / 设置值。
- **残留边界**：环缓冲重启即失；互调发生在已授权插件之间，宿主不区分调用方与目标的信任层级。

### 2.6 包签名与本地上传确认

**签名策略**（设置项 `plugin.signing_policy` / 环境变量 `KRSS_PLUGIN_SIGN_POLICY`）：

- `off`：不要求签名，有无签名都放行；
- `warn`：未签名放行并记一条 warn；签名存在但不可信 / 不通过一律拒绝；
- `enforce`：未签名也拒绝；签名不可信 / 不通过同样拒绝。
- 非官方市场包（`tier=community`：多源配置的非官方源 / GitHub topic `krss-plugin` 社区仓；`local` / `builtin` 同口径）不要求官方内置公钥签名：未签名或作者自带未信任 `keyId` 按未签名放行，仍校验 `sha256`；若签名命中宿主信任的公钥但验不过仍拒绝。
- **审核徽章 ≠ 信任边界**：`reviewed`（已审核）标记来自官方仓 `reviewed.json` 清单，仅作展示，不影响签名门禁、权限授权或沙箱放行；宿主也不读取插件 / registry 自报的审核状态。清单地址默认由第一个官方 registry 源同目录推导，部署者可用环境变量 `KRSS_PLUGIN_REVIEWED_URL` 显式覆盖（与 `KRSS_PLUGIN_MARKET_URL` 同级信任：只有本机环境变量 / 部署配置能改，远端插件 / registry 无法自报）。
- **缺省推导**：未显式配置策略时，配了任一可信公钥（内置 / 设置 / 环境变量）自动收紧到 `enforce`；没有任何可信公钥维持 `warn` 并记告警。显式配置的 `off` / `warn` / `enforce` 一律优先，不被缺省推导覆盖。

**可信公钥**三源合并，优先级：内置 < 设置项 < 环境变量，同名 `keyId` 后者覆盖前者：

- **内置官方公钥**：发布构建经 ldflags `-X github.com/kue02/krss/backend/internal/service.builtinOfficialSigningKeysJSON=<JSON>` 注入，格式 `{ "<keyId>": "<base64url 32 字节 ed25519 公钥>" }`。仓库默认留空——不在缺少真实官方私钥的条件下内置任何「官方公钥」，避免伪造身份；测试经 `service.RegisterBuiltinTrustedSigningKey` 注入测试密钥验机制。
- 设置项 `plugin.signing_keys` / 环境变量 `KRSS_PLUGIN_SIGN_KEYS`：同格式 JSON 对象。

**本地上传确认**：本地 zip 不携带 detached 签名，一律按未签名包处理，不再被自动视为显式信任。`enforce` 策略下未签名上传直接拒绝；`off` 策略显式不要求签名、不卡确认；`warn` 策略下必须由用户在前端确认弹窗里显式同意，请求带 `acknowledgeUnsigned=true`（表单字段）才放行，缺确认回 400（`code=plugin_upload_unsigned_ack_required`）。装上后仍默认停用，需用户再手动启用。

> 剩余边界：内置官方公钥要在真正发布签名体系落地后，由发布流水线把对应公钥经 ldflags 注入发布构建；仓库内不存放官方私钥，也不伪造测试签名冒充生产签名。

### 2.7 外部图标拉取（manifest `icon` / 市场 `iconUrl`）

插件 manifest 的外部 `https://` 图标与发现页 registry 的 `iconUrl`，都由宿主代理拉取并按 URL 内存缓存，**不 302 跳转**——避免把用户 IP / 网络环境暴露给第三方站点。

- **Scheme / 形态**：仅 `https://`；拒绝 `http` / `data` / `file` / `javascript` / `ftp` 等 scheme，拒绝含 userinfo（`user:pass@`）、空白、超长与非法 host 的地址。
- **SSRF 防护**：出网前用主机守卫校验目标地址，解析后拒绝回环 / 私网 / ULA / 链路本地 / 保留段；每条重定向逐跳复核，跳到非 https 或私网地址即拒绝；拨号阶段复用出网客户端的 `GuardedDialContext`（校验后 IP 直连），堵住预检查与真正拨号两次解析之间的 DNS rebinding 窗口。
- **资源上限**：单次超时 10 秒；响应体上限 2MB；仅接受 `image/*` 图片类型，缺省 / octet-stream 时按内容嗅探 SVG，其它类型（`text/plain`、HTML 等）拒绝。
- **缓存**：成功结果缓存 10 分钟，失败结果短缓存 30 秒（避免刷新即回源打第三方）；插件被卸载 / 停用后对应本机图标直接 404，外部缓存条目随 TTL 自然过期。
- **响应头**：与包内图标一致——`X-Content-Type-Options: nosniff`、`Cache-Control: no-cache`；SVG 额外挂 `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'`，防止直接打开 SVG 文档时跑脚本 / 偷登录态。
- **失败口径**：未配置地址、拉取失败、类型 / 大小不合规一律 404，前端回落统一默认图标，不阻断插件安装或市场展示。

### 2.7.1 包内图标资产路由（`GET /api/plugin-icons/:id/assets/*path`）

界面贡献图标支持插件包内相对路径图片（见 [ui.md](ui.md#图标icon)），宿主经公开只读路由从**已安装插件目录**读图：

- **只读面**：只允许读取该插件安装目录内的文件；拒绝外链 URL、绝对路径、`..` 穿越与 symlink 解析逃逸；路径段按边界校验，不允许 NUL / 反斜杠。
- **类型与大小**：扩展名白名单 `.svg` `.png` `.jpg` `.jpeg` `.webp` `.gif` `.ico` `.avif`；单文件上限 2MB；超限 / 非图片类型按未提供图标处理。
- **响应头**：`X-Content-Type-Options: nosniff`；SVG 额外挂 `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'`，防止直接打开 SVG 文档时跑脚本 / 偷登录态。
- **不泄漏路径**：文件缺失、读取失败、非法路径统一 404，响应不返回插件目录结构或真实绝对路径；路由不下发任何插件设置值、凭证或插件数据。
- **生命周期**：插件停用 / 卸载后对应资产直接 404；前端加载失败回退默认图标，不阻塞其余贡献渲染。

### 2.7.2 cli-json 子进程边界（`transport: "cli-json"`）

cli-json 插件不起常驻进程，宿主每次调用短生命周期拉起外部命令（契约见 [manifest.md](manifest.md#cli-json-运行时)）：

- **无 shell 拼接**：命令与参数经 `exec.CommandContext` 逐元素传入 argv，参数数组里的空格 / 引号 / `;` / `|` 一律作为普通字符，不被二次解释；不做 shell 解析。
- **命令位置与解释器**：`command` 限定在插件安装目录内（相对路径）；拒绝绝对路径、`..` 穿越、`~` 开头、反斜杠分隔符与目录外路径；先 `lstat` 拒绝符号链接，再 `EvalSymlinks` 解析真实路径，真实路径必须仍落在插件目录内，且必须是普通文件；工作目录 = 插件目录。`interpreter` 白名单仅限 `python3` / `node` / `nodejs`（刻意不收录 bash / sh / zsh 等 shell）；缺省解释器时 `command` 为可执行文件本体（保留可执行位校验），声明解释器后 `command` 为脚本文件（普通文件、非 symlink，不强求可执行位）。
- **解释器解析的信任边界**：解释器名经 `exec.LookPath` 沿宿主 `PATH` 解析成绝对路径；白名单只约束解释器名，实际取到哪个解释器二进制受部署环境 `PATH` 影响（`PATH` 也在子进程环境白名单内），**不等于完全隔离**。解析后的解释器路径不回传插件；脚本 / 命令本体仍限插件目录、普通文件、非 symlink、无 shell、argv 逐元素传入。
- **环境变量**：最小白名单（`PATH` / `LANG` / `LC_ALL` / `TZ` / `SSL_CERT_*` / 代理系列），`HOME` / `TMPDIR` / `TMP` / `TEMP` / `XDG_*` 指到插件目录内专属子目录；不透传宿主 token、凭证与敏感 env；持久数据目录经 `KRSS_PLUGIN_DATA_DIR` 注入。
- **资源与回收**：stdout 上限 `maxOutputBytes`（缺省 256KiB，1KiB–10MiB）；stderr 保留前 4KiB 进错误信息；超时（缺省 8s，100–30000ms）按整棵进程组回收，避免派生孙进程残留。
- **错误文本脱敏（兜底，非完整扫描）**：stderr / stdout 错误文本只保留首个非空行、去除控制字符，对 `Authorization: Bearer/Basic`、`api_key`、`access_token`、`secret`、`token`、`password` 等常见形态把取值替换为 `<redacted>`，截断 512 rune；诊断 `LastError` 与回传错误同源脱敏。**这是尽力减少外泄面的兜底，不是完整凭证扫描**：命令把敏感信息拼进普通错误短语（如「登录用户 alice 的口令已失效」）不在覆盖范围内；命令不得在 stderr / stdout 回显凭证。
- **错误码边界**：stdout 报文的 `errorCode` 经 `plugin.ValidErrorCode` 校验后包装成结构化错误 `cliJSONError{Code, Message}`（宿主侧可 `errors.As` 识别；非法 / 空 code 不落 Code，退化为纯文本）。四码同时挂到 `CapabilityResult.ErrorCode` 随派发结果返回，作为派发链上的附加引导码，不替代契约自身的错误对象：`TranslateResponse` 无错误码字段，`FavoriteError` / `SyncError` 自带 Code。现有消费方不读取派发层 `ErrorCode`，**不经过 `InvokeResult.errorCode`**，前端四码引导（ActionErrorBanner）对该通道不适用。
- **收藏错误码白名单**：`FavoriteError.Code` 合法集合为 `login_required` / `risk_control` / `rate_limited` / `not_found` / `other`（SDK `plugin.FavoriteErrorCodes` / `ValidFavoriteErrorCode`）；SDK `NewFavoriteError` 构造器与 cli-json 外部轨命令自报的未知 / 非法 code 经白名单校验不通过时统一归一为 `other`，不冒充合法引导码。动作派发四码（`not_configured` / `auth_expired` / `rate_limited` / `upstream_error`）与收藏五码是两套互不混用的名单。
- **出网：声明 + 提示，不拦截**：CLI 自己发起的出网连接宿主拦不住（不经过代抓守卫）；`network` 权限与 `network.hosts` 只是声明与授权口径，宿主无法阻止子进程自行连接。诊断 `permission.cli_child_unmanaged`（info，仅 cli-json 轨）如实提示这一残留边界；声明了 `network` 却无 `network.hosts` 记 `permission.network_without_hosts`（warning）。
- **残留 / 未做项（如实记录）**：
  - 前端四码引导对 cli-json 通道仍不适用（错误码不透传到 ActionErrorBanner，见上）。
  - `favorite` cli-json 契约仅实现基础 `pull` / `remove`；范围分页 / 正文解析 / 公开账号刷新与拉取等可选 op 未实现。
  - Windows Job Object 代码已落地，但仅经 `GOOS=windows GOARCH=amd64 go build` / vet 交叉编译验证；本机未跑 Windows 单测，未做进程树回收 / 内存上限的实机行为断言（见 §4 第 4 条）。

### 2.8 插件包成员 registry 拉取

插件包成员以 `registry.json 地址#插件 id` 链接形态声明，宿主解析成员时按链接指向的 registry 基地址拉取清单，跨仓库（官方包引用第三方、第三方包引用官方）互相引用，不按当前市场清单猜来源。

- **Scheme / 形态**：成员链接必须是 http(s) 地址且带非空 fragment；`#` 后为插件 id。旧的裸 `{id}` 成员形态在清单解析时直接判非法，不回退到本地清单猜测。
- **SSRF 防护**：与 §2.7 同一套主机守卫——出网前校验目标地址，拒绝回环 / 私网 / ULA / 链路本地 / 保留段；每条重定向逐跳复核；拨号阶段复用 `GuardedDialContext` 校验后 IP 直连，堵住 DNS rebinding 窗口。
- **资源上限**：单次超时 ≤12 秒；响应体上限 4MB；同轮同 registry 复用结果。
- **缓存**：成功结果缓存 5 分钟，失败结果短缓存 2 分钟。
- **失败口径**：单个成员 registry 拉取失败、条目不存在只标记该成员 `plugin=null,error=...`，不影响同包其它成员，也不阻断市场展示；解析结果只用于响应，不写入本地安装快照。
- **来源感知安装**：`POST /api/plugins/market/install` 带可选 `source`（base registry URL）时，只从该 registry 定位条目；tier 仅当基地址精确命中第一个官方 registry 源时按 official 处理，其余按 community（豁免签名、仍校验 sha256）。

## 3. OS 级沙箱现状

| 方案 | 现状 | 本批决定 |
| --- | --- | --- |
| macOS `sandbox-exec`（seatbelt） | 本机 `/usr/bin/sandbox-exec` 存在且可执行。宿主在 spawn 时外层套受限 profile：`allow default` 打底（保证 Go / Node 运行库、动态链接器、证书读取不被误伤），再 deny 宿主数据目录（数据库 / 配置 / 其它插件目录）与**整个用户家目录**（`~/Library`、`~/Documents`、`~/Downloads`、`~/Desktop`、`~/Pictures` 等全部内容读写），最后 re-allow 插件自身目录；同时 `(deny network-outbound (remote ip "localhost:*"))` 封回环出站，但**普通插件精确放行宿主自身 HTTP API 的回环端口**（由 `KRSS_PLUGIN_API` 推导，仅 1–65535 数字端口，用于插件回调宿主 `/data`、`/net`，token 限制只能访问自己）；`(deny network-inbound)` 封 TCP 入站（只对插件自身 `plugin.sock` 一条 Unix socket 放行入站/出站）、`(deny process-fork)` 封子进程派生。公网直连保留：官方 bark 推送、B 站/知乎扫码登录直接用 `net/http`，不走宿主 `/net`；非回环私网地址的出站无法用 seatbelt 按网段过滤，是已承认的残留（见 §4）。路径经 `EvalSymlinks` 解析真实路径（`/tmp`→`/private/tmp`，否则 deny 不命中）；对数据目录与家目录放行 `file-read-metadata`（stat / 遍历），仅拒绝内容读写，避免 `getcwd` 解析父链 EPERM 导致脚本起不来。**远程访问插件例外**：声明 `remote.access` 且已授权的隧道插件，在文件隔离与 `(deny process-fork)` 全部保留的前提下，额外放行回环出站（连 `KRSS_PLUGIN_API` 与本地 metrics 监听）、回环网络入站与本地地址绑定（`network-inbound` / `network-bind`，`localhost:*`）；公网出站仍走 `allow default`，不额外放开。**本机服务插件例外**：声明 `local.network` 且已授权的外部插件仅额外放行回环出站（`(allow network-outbound (remote ip "localhost:*"))`），用于访问本机回环服务（如 Nowledge Mem、本地模型）；回环入站 / 绑定与 `(deny process-fork)` 仍按普通插件拒绝。未授权 / 未启用的 `remote.access`、`local.network` 插件仍按普通插件严格 profile 启动 | **已启用（best-effort）**：`sandbox-exec` 不存在 / profile 生成失败时退回 §2.3 环境隔离 + 无 OS 文件沙箱直启，记 warn，不阻断启动 |
| Windows Job Object | `CreateJobObject` + `SetInformationJobObject`（`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` \| `JOB_OBJECT_LIMIT_PROCESS_MEMORY`，单进程内存上限 2 GiB）+ `OpenProcess` 后 `AssignProcessToJobObject`；句柄存在 `externalPluginProcess.jobHandle`，`cleanupPluginProc` 关闭句柄触发残留进程回收 | **已落地**（仅 `GOOS=windows` 交叉编译验证；本机无法跑 Windows 测试，见 §5） |
| Linux Landlock / namespaces / bwrap | 需要内核 5.13+ 与 syscall / 挂载命名空间接线；隔离文件系统需部署模型配合 | **未做**；Linux 目前仅有 §2.3 环境变量隔离 + rlimit（`RLIMIT_AS` / `NPROC=4096` 粗上限） |
| Linux cgroup v2 | `SysProcAttr.CgroupFD` 可把进程放进 cgroup 做内存 / CPU 强限；需宿主创建 cgroup 并传 fd | 本轮不做；是 Linux 侧资源强限的后续方向 |
| 独立 OS 用户 / chroot / seccomp | 需要部署模型改造（容器内降权、独立用户、打包根文件系统） | 不在本轮范围 |

## 4. 残留边界（明确承认，不假装已防护）

1. **同用户文件系统访问（非 macOS 平台 / 沙箱退化路径）**：插件与宿主同 OS 用户。macOS 上若
   `sandbox-exec` 不可用，或在 Linux / Windows 上，只靠 §2.3 环境变量隔离切断 HOME / 临时目录定位，
   **未做路径级强制拒绝**；插件仍可凭绝对路径读宿主数据目录。要真正收口需要独立用户 / 命名空间 /
   容器降权，属后续批次。
2. **旧 SDK 插件资源限制**：已由宿主侧 re-exec 包装进程强制（§2.4），旧 SDK 不自限不再是缺口；
   唯一退化路径是包装二进制取不到时退回直启（已记 warn），此时旧插件不受 rlimit。
3. **macOS 资源上限缺口**：`RLIMIT_AS` / `DATA` 不可设、`RLIMIT_RSS` 不强制、`RLIMIT_NPROC`
   按系统 UID 计费不宜收紧；内存由采样式 RSS 看门狗兜底（有采样间隔与口径局限）。进程派生由 seatbelt
   `(deny process-fork)` 直接阻断（插件不能 fork / exec 子进程）；回环出站与 TCP 入站由 seatbelt 阻断，
   只留自身 `plugin.sock` 与宿主自身 HTTP API 的精确回环端口（普通插件：由 `KRSS_PLUGIN_API` 推导，
   用于插件回调宿主 `/data`、`/net`，token 限制只能访问自己），其它回环端口仍拒绝。
   唯一例外是声明 `remote.access` 且已授权的隧道插件（见 §3 表格）：回环出站 / 入站 / 本地绑定按 `localhost:*` 放行，
   但 fork 拒绝与文件隔离不变；声明 `local.network` 且已授权的插件只放行回环出站（入站 / 绑定仍拒绝）。
   公网直连保留（官方插件直接用 net/http）；**非回环私网地址的出站 seatbelt 无法按网段过滤**   （只支持 `*` 或 `localhost`），需要走 `/net` 的插件不能用沙箱强行封网，此残留见 §4 第 5 条。
   非 macOS 平台没有对应 OS 级网络 / 进程限制（见本节第 1 条）。
4. **Windows 测试覆盖**：Job Object 代码仅经 `GOOS=windows GOARCH=amd64 go build` / vet 编译验证，
   本机无法运行 Windows 单测；未做进程树回收 / 内存上限的实机行为断言。
5. **网络层**：插件出网优先走宿主 `/net` 代抓 + SSRF 拦截；macOS 沙箱另封死回环出站与 TCP 入站，但官方插件（bark 推送、扫码登录）直接使用 `net/http` 走公网，沙箱无法按网段过滤非回环私网地址，因此不能把「插件只能走 /net」当作强制边界。直连腿在拨号期由 ConnGuard 复核实际连接 IP；
   走 HTTP/SOCKS 代理时宿主只看到代理 IP、看不到代理最终连上的目标 IP，因此出网前由宿主对目标
   hostname 做本地 DNS 解析并逐个校验私网 / 回环 / 链路本地 / 元数据等地址，重定向每跳重复校验，
   解析失败按 fail-closed 拒绝。**残留边界**：代理侧自行解析、或前置解析与代理连接之间发生
   DNS rebinding，宿主都看不到代理最终连接的 IP，这一层窗口宿主无法闭环；见设计文档 §10.3。

   **受控私网信任模型（迁移 82）**：宿主允许把「用户显式新增的完整 origin」作为第二类放行主机，与
   manifest 声明的主机后缀并列，专门用于放行解析到 loopback / 私网 / 链路本地 / ULA 的自建实例
   （自建 RSSHub、Bark 等）。判定口径：
   - **云元数据地址永远拒绝**：`169.254.169.254`、`169.254.170.2`、`fd00:ec2::254` 即使出现在
     用户主机里仍按 SSRF 拦截，拨号期复核同样拒绝。
   - **其余受限地址仅用户 origin 精确命中才放行**：被 `IsBlockedIP` 判为回环 / 私网 / 链路本地 /
     ULA / 未指定 / 组播的 IP，仅当请求 URL 的规范 origin（scheme://host[:port]）精确命中该插件的
     用户主机列表才过；声明主机后缀不覆盖受限地址。
   - **多 IP 全部满足**：一个域名有多条 A/AAAA 记录时，逐条都要满足上述规则，混入一条内网地址即
     fail-closed 拒绝。
   - **重定向每跳同规则**：302 目标重新过授权门 + 白名单 + IP 校验，先公网后内网的跳转被拦。
   - **前置条件不变**：插件必须已启用、已授予 `network` 权限；用户主机按插件隔离，卸载插件时级联
     清理，每插件上限 50 条。审计记录区分本次放行走的是声明主机还是用户主机（`viaUserHost`）。
   - **边界**：受控私网放行只在宿主本地解析 + 直连腿拨号期复核两道有效；代理腿与 rebinding 窗口的
     残留边界同上一段。
6. **代理凭据**：虽已剥离 URL 内嵌 userinfo，但插件仍可读自己的环境变量；任何进环境变量的敏感值都不应视为对插件保密。
7. **Linux 进程数限制仅为粗上限**：`RLIMIT_NPROC = 4096` 按真实 UID 全量进程 / 线程计费，既包含同机其它进程，也无法阻止插件在限额内派生大量子进程；精确的每插件进程数强限需后续 cgroup v2 `pids.max`（当前未做）。

## 5. 实测证据

测试均在 macOS（本机 darwin/arm64）真拉起子进程跑通；Windows 仅交叉编译验证。

- `TestPluginWrapper_EnforcesLimitsOnLegacyPlugin`：把未链接新 SDK 的 probe 二进制经宿主包装进程
  re-exec，读回 `NOFILE` / `FSIZE` / `CPU` 被压到宿主常量以内（Linux 另验 `AS` ≤ 2 GiB）；
  证明旧 SDK 旧式插件也被宿主限制。
- `TestPluginSandbox_DeniesSensitiveAllowsOwn`：seatbelt profile 下读 `~/.ssh/authorized_keys`
  被拒（`operation not permitted`），读插件自身目录内 helper 成功放行。
- `TestPluginSandbox_BlocksHomeNetworkForkAllowsSocket`：整个家目录（Library / Documents / Downloads / Desktop）
  枚举与写入被拒；直连本地 TCP、fork 子进程均 `operation not permitted`；自身目录读写与自身 `plugin.sock` 放行。
- `TestPluginSandbox_AllowsHostAPILoopbackOnly`：传入 `KRSS_PLUGIN_API` 回环基址后，仅该精确端口可连，
  其它回环端口仍 `operation not permitted`；空 / 非回环 / 非 http / 非法端口不生成放行规则。
- `TestMemoryWatchdog_KillsOverLimit`：RSS 看门狗对超阈值进程组整组 `SIGKILL`，`Wait` 回收后退出。
- `TestPluginHost_ProcessGroupIsolated`：插件 pgid = 子进程 pid，且与宿主进程组不同。
- `TestPluginHost_StopKillsGrandchildren`：插件 fork 的 `sleep` 孙进程在停用后随整组被杀。
- `TestPluginHost_SocketFileMode0600`：socket 文件权限 `0600`。
- `TestPluginChildEnv_OnlyWhitelistedAndInjected`：宿主敏感变量不外泄；`HOME` / `TMPDIR` / `XDG_*`
  指到插件专属目录；代理 URL 内嵌口令被剥离。
- `TestPluginWrapper_RemoteAccessSkipsCPUAndAS`：`KRSS_PLUGIN_REMOTE_ACCESS=1` 的包装进程读回
  `NOFILE` / `FSIZE` 仍收紧，`CPU`（Linux 另验 `AS`）跳过自限。
- `TestSandboxProfile_StrictNetworkLocked`：普通插件 profile 封回环出站 / TCP 入站、无 `network-bind`
  放宽规则；`TestSandboxProfile_RemoteAccessRelaxedNetworkKeepsForkAndFileDeny`：远程访问插件 profile
  放行回环出站 / 入站 / 本地绑定，仍保留 `(deny process-fork)` 与数据目录 / 家目录读写拒绝。
- `TestResolvePluginEntry_RejectsEscape`：entrypoint 逃逸目录被拒收。
- `TestJWTAuthMiddleware_PluginDataToken`：跨插件 `/data`、跨插件 `/net`、`/net/audit`、非插件路由一律 401。
- `TestInstallPackage_UnsignedUploadNeedsAck` / `TestInstallPackage_EnforceRejectsUnsignedUpload`：未确认未签名本地上传被拒、enforce 策略下确认也不放行。
- `TestInstallFromMarket_DefaultEnforceWhenBuiltinKeyPresent` / `TestInstallFromMarket_ExplicitWarnOverridesBuiltinKey` / `TestInstallFromMarket_ExplicitOffAllowsMissingSignature`：有可信公钥缺省收紧、显式策略优先。
- `TestPluginNet_ProxyLegPrivateResolutionRejected` / `TestPluginNet_ProxyLegUnresolvableFailClosed`：代理腿前置解析命中私网被拦、代理未被打到；解析失败 fail-closed。
- `TestPluginNet_DeclaredRequestHeaderPassed` / `TestPluginNet_SensitiveAndInvalidDeclaredHeadersDropped` / `TestPluginNet_UndeclaredZhihuHeadersNotWhitelisted`：声明头透传、敏感 / 非法头剔除、未声明知乎头不再隐式放行。
- SDK 侧 `TestApplyProcessLimits_ConstrainsResources`：SDK 自限读回确认被收紧到常量以内（纵深）。

### 命令与门禁

- 后端：`cd backend && go build ./...`、`go vet ./internal/service/`、`go test ./internal/service/ -count=1`（通过）。
- SDK：`cd sdk && go test ./... -count=1`（通过）。
- Windows 交叉编译：`GOOS=windows GOARCH=amd64 go build ./...`（backend / sdk 均通过）。
- 备注：`GOOS=windows go vet ./internal/service/` 在测试包上因既有测试文件使用 `syscall.Kill`
  （Windows 未导出该符号）报错；该问题为基线既有，非本批引入，生产代码路径交叉编译通过。
