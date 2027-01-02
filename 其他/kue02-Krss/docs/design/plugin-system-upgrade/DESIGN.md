# 插件系统升级 · 设计与路线（2026-12-31）

本文件登记 Krss 插件系统升级各批工作（A–E 第一批、F–K 第二 / 三批）的已落地契约、边界与残留风险，以及后续未做项。代码已合并到集合树分支 `integration/plugin-upgrade-20261231`；**尚未合 main、未 push、未打 tag、未改 GitHub**。本文档不宣称已实测 / 全覆盖：独立审查与 ego-browser 实测结论、截图待验收后补到 `docs/dev/evidence/plugin-upgrade-20261231/`。

## 1. 背景与目标

- **开放扩展语法**：贡献图标支持插件包内资产；
- **消灭静默失效**：refresh 名单前后端同源、组件树归一化优雅降级、`manifest.capabilities` 定位澄清；
- **可解释诊断 + 结构化错误码**：诊断 issues 说明「为什么没显示 / 没生效」，动作结果带标准错误码与恢复引导；补批量入库汇总事件；
- **逃生舱与新形态**：沙箱自绘页写实为默认逃生舱；新增 cli-json 外部 CLI 运行时、自定义能力 key 与插件间互调、声明式数据契约加宽、作者工具链。

纪律：旧插件零改动、旧行为不变；运行期失败一律静默回退不拒装，conformance 开发期严格报错。

## 2. 第一批 A–E（已实现，待独立审查 + 实测）

> 下列条目代码已在集合树落地；勾选状态与实测证据见 `docs/dev/todo.md` 与证据目录。

### A. 贡献图标支持插件包内资产

- 贡献 `icon` 两种写法：内置 lucide 图标名（语法 `^[a-z0-9][a-z0-9-]*$`，仅 `frontend/src/plugins/icon-names.ts` 白名单内有效）；或插件包内相对路径（`.svg/.png/.jpg/.jpeg/.webp/.gif/.ico/.avif`，拒绝外链 URL、绝对路径、`..` 穿越、symlink）。
- 未知名 / 缺失 / 读取失败 / 非法名静默回退，不拒装、不阻塞其余贡献。
- 公开只读路由 `GET /api/plugin-icons/:id/assets/*path`：2MB 上限、nosniff、SVG CSP 禁脚本、404 不泄漏路径。
- 覆盖：area 贡献、modal 标题 / 底栏、RowAction、组件树（含空态图标）、DeclarativePanel / DeclarativeUI 动作、legacy `Contribution`、`manifest.icon`、`badges[].icon`。
- SDK：`plugin.IsIconAssetPath` / `plugin.IsBuiltinIconNameSyntax`；conformance 可选 `PluginDir` 校验资产存在。

### B1. refresh 名单同源

- 语义名固定 `entries` / `feeds` / `filters` / `views` / `decorations`；未知值运行期被前端静默忽略；SDK `plugin.RefreshTargets` / `plugin.ValidRefreshTarget`；conformance 对未知 refresh 值报错。

### B3. 组件树归一化优雅降级

- 运行期：未知组件节点跳过（保留合法节点）、超 8 层 / 超 200 节点截断并 warn；area 贡献不再整条丢弃。conformance 仍用严格 `ValidateComponentTree` 报错。

### B4. `manifest.capabilities` 定位澄清

- 仅 manifest 声明标签，已废弃、不参与 RPC 派发；真正能力看 `/meta.capabilities` 自报。不一致列 `capability.mismatch` issue，不构成 conformance 硬失败。

### C1. 诊断 issues

- `GET /api/plugins/:id/diagnostics` 新增 `issues: PluginDiagnosticIssue[]`（`{scope, subject?, code, severity, params?}`，空为 `[]`）。
- 覆盖：未知 / 非统一 area 贡献、归一丢弃原因、缺授权 / 未知权限词 / 缺失 host、未知 replaces、SDK / 宿主版本不兼容、依赖缺失 / 未启用、capabilities 不一致、icon 资产缺失。隐私红线：不含设置值 / 凭证。13 个 code 均有 emit 分支。
- `capability.mismatch`：`missing`=manifest 声明了但进程没自报，`extra`=进程自报了但 manifest 没声明；两侧都空不记；warning 级、`scope=capability`，params 只含能力名；插件未运行 / 适配器无自报列表（cli-json 轨）跳过比对、不造假；比对读上一次注册保留的 meta，非实时探针。
- `icon.missing`：覆盖 area / modal / RowAction / 组件树 / DeclarativePanel / legacy `contributions[].icon` / `manifest.icon` / `badges[].icon`，`where` 形如 `contributions.<id>.icon`；内置名 / 空值跳过。

issue code 表：

| code | 含义 |
| --- | --- |
| `area.unsupported` | 声明了宿主不支持的 area / 表面 |
| `area.not_unified` | 非统一形态的 area 贡献，未走统一归一 |
| `area.dropped` | 归一化丢弃 / 降级的贡献及原因 |
| `permission.missing` | 贡献 / 能力所需权限未授权 |
| `permission.unknown` | 声明了未知权限词 |
| `permission.host_missing` | 授权对照缺少宿主侧必要项 |
| `replaces.unknown` | 声明了未知 replaces 目标 |
| `compatibility.sdk_newer` | 插件 SDK 版本新于宿主可兼容范围 |
| `compatibility.host_older` | 宿主版本低于 `minHostVersion` |
| `dependency.missing` | 必选依赖未安装 |
| `dependency.disabled` | 依赖已安装但未启用 |
| `capability.mismatch` | manifest 标签与运行态自报不一致（missing / extra，两侧都空不记；未运行跳过） |
| `icon.missing` | 图标资产文件缺失 / 不可读（含 legacy `contributions[].icon`） |

### C2. 结构化错误码

- `InvokeResult.errorCode`（omitempty）：`not_configured` / `auth_expired` / `rate_limited` / `upstream_error`；SDK `plugin.ErrorCode*` / `ErrorCodes` / `ValidErrorCode`。前端按码给恢复引导；未知 code 忽略、保持原 message；旧插件无 errorCode 行为不变。

### D. 批量入库汇总事件

- `entries.bulk_changed`，载荷 `{op, count, source?}`：已覆盖 OPML 导入（`op=opml_import`）、备份恢复（`op=backup_restore`）、同步源拉取（`op=sync_source_pull`，`source=sync_source`，`count` 为本轮新增 + 更新条目数），完成后各发一次；同步源拉取路径不逐条投递 `entry.created` / `entry.updated`。
- **未覆盖 / 未改动**：规则引擎派生、MCP、收藏来源等其它路径不产生新条目，仍不逐条发 `entry.created`，也暂不发汇总事件。`refresh_service.saveEntries()` 与 `feed_service.Add()` 的逐条 `entry.created` 保留。

## 3. 契约变化对照

| 位置 | 旧口径（基线） | 新口径 |
| --- | --- | --- |
| 贡献 `icon` | 仅宿主图标白名单名，未知名不渲染 | 内置名或包内资产路径；缺失 / 非法静默回退，不拒装 |
| `refresh` | 五个值前端隐式消费，文档未列名单，未知名静默忽略 | 名单同源收敛到 SDK；conformance 校验未知值报错 |
| 组件树归一化 | 校验失败整条 area 贡献丢弃 | 未知节点跳过、超限截断 warn；conformance 仍严格报错 |
| `manifest.capabilities` | 文档标注「宿主不读」，易被误以为生效 | 明确废弃、不参与派发；不一致列诊断 issue |
| 诊断响应 | 版本 / 兼容性 / 权限 / 依赖 / 占用 / 日志尾部 | 另增 `issues` 数组（不含敏感值） |
| 动作结果 | `message` / `level` 文案 | 另增可选 `errorCode` 标准码与恢复引导 |
| 事件 | 18 类，批量路径不逐条发事件 | 增 `entries.bulk_changed`（OPML 导入 / 备份恢复 / 同步源拉取） |
| 运行时 | 常驻 Go 二进制 + Unix socket HTTP | 新增 `cli-json` 外部 CLI 运行时（`translate` / `favorite` / `sync` 三契约） |
| 能力派发 | 只认内置能力词；插件不能互调 | 支持 `<pluginId>.<name>` 自定义 key 与 `/host/invoke` 互调通道 |
| 声明式数据 | 既有 query / 行动作 / 三态 | 增 filters / sortOptions / pageSize / 按需详情 / 禁用态 / 加载更多 |

## 4. 第二 / 三批 F–K 落地情况与边界

### F. 沙箱自绘页扶正为默认逃生舱（已实现）

- **bridge 新增能力**：`krss.entries.setRead(entryId, read)` / `krss.entries.setStarred(entryId, starred)`，权限门 `entries:write`，复用宿主 `/host/entries/:id/read|starred`；`krss.navigate({settings:true})` 打开设置弹窗插件标签页。
- **导航透传**：custom 视图、`PluginPanel` 富面板、`pageModal` 页面模态框均已透传 `onNavigate`（共享导航工厂 `frontend/src/plugins/plugin-navigate.ts`）；`entryId` / `viewId` 在无列表 / 视图上下文的入口静默忽略。
- **示例与模板**：`examples/plugin-sandbox-view/`（Go 侧 Meta / UIAssets、沙箱页面、契约自检测试，README 含选型原则 / 能力表 / 接入步骤）；`krss-plugin init --kind sandbox-view` 生成同形态骨架。
- **已知限制（如实记录）**：
  - 内嵌沙箱 `onNavigate` 已全覆盖：`PluginsSettings` / `EditFeedDialog` 复用 `createPluginNavigate({})` 接入，仅 `settings:true` 生效，`entryId` / `viewId` 静默忽略；`modal` 原生声明式弹框由宿主原生控件渲染、无 iframe，不走 bridge 导航。
  - `entries.query` 回执已带 `read` / `starred` 已读 / 星标状态；无条目批量写、订阅 / 文件夹写的 bridge 通道。
  - 无跨插件导航 / 跨插件调用；宿主主动事件目前只推主题 / 语言变化，selection 等仍是预留。

### G. cli-json 外部 CLI 运行时（已实现，`translate` / `favorite` / `sync` 三契约）

- `transport: "cli-json"` + manifest `cli` 段：`contract` / `command` / `interpreter` / `args`（占位符 `{{targetLang}}` `{{sourceLang}}` `{{providerId}}` `{{text}}` `{{texts}}` `{{request}}`）/ `timeoutMs`（100–30000，缺省 8000）/ `maxOutputBytes`（1KiB–10MiB，缺省 256KiB）/ `provider`。
- 契约 ↔ 权限词同源：`translate` → `translate.text`；`favorite` → `favorites.sync` + `favorites.write`；`sync` → `sync.source`（`plugin.CliJSONContractPermissions`）。
- stdin 信封 `{request, settings}`；stdout 成功按契约映射 `TranslateResponse` / 收藏列表或空对象 / `SyncResponse`，失败为各契约自有错误形状；每次调用短生命周期拉起、非 shell argv、命令限插件目录内普通文件（非 symlink、真实路径仍在目录内）、最小环境变量、超时 kill 进程组、stderr 截断 4KiB。
- 解释器白名单已落地：`python3` / `node` / `nodejs`，刻意不含 bash / sh / zsh 等 shell；解释器名经 `exec.LookPath` 沿宿主 `PATH` 解析，白名单只约束名字，实际二进制受部署环境 `PATH` 影响（不等于完全隔离，解析路径不回传插件）；缺省 `command` 为可执行文件本体（保留可执行位校验），声明解释器后 `command` 为脚本文件（普通文件、非 symlink，不强求可执行位）。
- 错误码：stdout `errorCode` 经 `plugin.ValidErrorCode` 校验后包装为宿主侧结构化错误 `cliJSONError{Code, Message}`（可 `errors.As`；非法 / 空 code 不落 Code，退化为纯文本）；动作四码同时挂到 `CapabilityResult.ErrorCode` 作为派发链附加引导码，不替代契约自身错误对象（`TranslateResponse` 无错误码字段，`FavoriteError` / `SyncError` 自带 Code）。收藏五码（`login_required` / `risk_control` / `rate_limited` / `not_found` / `other`，SDK `plugin.FavoriteErrorCodes` / `ValidFavoriteErrorCode`）是另一套名单，外部轨自报未知 / 非法收藏码归一 `other`，不冒充动作四码。cli-json **不经过 `InvokeResult.errorCode`**，前端四码引导对该通道不适用。
- 错误文本脱敏（兜底非完整扫描）：只留首个非空行、去控制字符、对 Bearer/Basic、api_key、access_token、secret、token、password 等形态替换 `<redacted>`，截断 512 rune；诊断 `lastError` 同源脱敏；命令不得在 stderr / stdout 回显凭证。
- 诊断字段 `runtime.cliJson = {contract, command, lastOk, lastError, lastInvokedAt}`；conformance 校验 cli 段合法与所需权限词。示例 `examples/cli-translate-demo/`（翻译，`--texts {{texts}}` 按输入条数逐条返回；逗号计数文本条数属示例局限）、`examples/cli-sync-demo/`（同步源 `feeds` 快照，含成功 / 失败报文形状）。
- **未做 / 残留**：
  - `favorite` cli-json 仅实现基础 `pull` / `remove`；范围分页 / 正文解析 / 公开账号刷新与拉取等可选 op 未实现。
  - 出网残留：CLI 自己发起的连接宿主拦不住（`network` + `hosts` 只是声明与授权口径），必须声明 `network` 权限与 `network.hosts` 并授权；诊断 `permission.network_without_hosts`（warning）/ `permission.cli_child_unmanaged`（info，仅 cli-json 轨）如实提示。
  - cli-json 错误码仍不透传前端四码引导通道（见上）。
  - Windows Job Object 代码已落地，但仅经 `GOOS=windows GOARCH=amd64 go build` / vet 交叉编译验证，本机未实机跑进程树回收 / 内存上限断言（见 §4 第 4 条）。

### H. 能力派发正式化 + 插件间互调（已实现）

- 自定义 key：`<pluginId>.<localName>`，两段 `[A-Za-z0-9][A-Za-z0-9._-]*`，总长 ≤ 64，拒冒号 / 斜杠 / 空白 / 控制字符；内置 13 词与内部时机 key 走内置轨。SDK `sdk/plugin/capability_keys.go`（`IsBuiltinCapabilityKey` / `IsCustomCapabilityKey` / `ParseCustomCapabilityKey` / `CustomCapabilityOwnedBy`）。
- manifest `provides` 声明对外 key；加载期校验自定义 key 必须归属本插件命名空间。
- 互调：外部插件 SDK `Host.InvokePluginCapability(ctx, target, key, payload)` → `POST /api/plugins/<self>/host/invoke`（插件 token 白名单 `invoke`）；内置插件直接调 service 层。
- 链状态跨跳传递：请求体可选 `chain: {depth, seen}`（SDK `plugin.InteropChain`；socket 派发随 `CapabilityRequest.Chain` 同构透传），深度与成环检测在整条链上累积。宿主 handler `InteropChainContext` 校验：depth 0–5；seen 每项 trim 非空 ≤64 字符且匹配插件 id 语法，去重后 ≤6 条；伪造 / 非法链 400；旧插件不带 chain 按单跳处理。
- 门禁与限制：调用方需启用并声明 / 授权 `plugin.invoke`；目标存在且启用、key 在目标 `provides`（兜底 `/meta`）；目标复用既有全部门禁；链 ≤ 5 跳（第 6 跳 `ErrPluginInteropDepthExceeded`）、成环含自调用（`ErrPluginInteropCycle`）409；单跳 15s 超时；错误链保留；不可达 502。旧插件零改动。
- **互调审计（已落地）**：每跳记录一条审计，字段 `time` / `caller` / `target` / `key` / `depth` / `outcome`（`ok` / `rejected` / `error`）/ `reason?` / `payloadBytes?` / `elapsedMs`；内存环缓冲最近 200 条（重启清空）+ 结构化 slog 落 stdout，不进 DB 表。脱敏口径：不落 payload 内容、headers、token、设置值；错误摘要只取稳定原因码（哨兵归类，不读插件原始错误消息文本）。
- **查询端点（已落地）**：`GET /api/plugins/:id/interop/audit`（登录态 JWT，鉴权同 `/net/audit`）；可选 `caller`（缺省取路径 `:id`，即本插件作为调用方）、`target`、`limit`（默认 50，受环缓冲 200 条封顶）；`200 {"entries": [...]}`，空集为 `[]`，未知插件返回空数组，service 不支持审计查询时 503。只回结构化元数据，仍不落 payload / headers / token / 设置值。
- **残留**：环缓冲重启即失；互调发生在已授权插件之间，宿主不区分调用方与目标的信任层级。

### I. 声明式数据契约加宽（已实现，navigate 回执通道已落地）

- SDK `area.go` query 新增 `filters`（key / label / `type=select|radio` / `options` / `default` / `help`，单选）、`sortOptions`（key / label / `direction=asc|desc`）、`pageSize`（0–100，`>0` 时并入查询 params）、`detail: {action, label}`；列表查询 params 带回 `{filters, sort, pageSize, cursor?}`；数据载荷 `nextCursor` / `hasMore`。
- 按需详情：`query.detail.action` 点行才二次请求，列表不 N+1；详情动作 params 带当前 filters / sort / pageSize，不带 cursor，行数据留在 payload；结果复用既有 `data` ResultKind 进详情层；动作 `ActionSpec.Disabled` 渲染禁用防误触；整页错误态「重试」、列表底部「加载更多」。
- 全部新字段可选，旧插件零改动；不重复造既有能力（刷新走结果 `refresh`，复制走 linkResult / info `copyable`）。
- **声明式动作 `navigate` 已落地**：`InvokeResult.navigate` 带 `{viewId, entryId, settings}`（SDK `plugin.NavigateTarget` / `NormalizeNavigateTarget`），无 iframe、不经 bridge `plugin:navigate` 报文。后端 `sanitizeNavigate` 做归一化 + 视图归属校验：`viewId` 必须是本插件在注册表里声明过的视图，越权 / 未知视图丢弃该项；`entryId` 不做归属校验，按存在性回落；`settings: true` 打开设置弹窗插件标签页。前端按贡献归属插件补 owner 前缀（`<plugin>:<viewId>`）并在已注册视图清单复核归属。
- **残留**：bridge 沙箱页的跨插件导航 / 跨插件调用仍未接；`entry.list.actions` 已挂文章 rows / plain、通知卡、条目卡、推荐壳链路（`VideoCard` / `PodcastEpisodeRow` / `RecommendedPictureCard` 经 `RecommendAvatarCard` → `RecommendSourceRow`）与移动面板，密集图片 / 视频墙与社媒画廊不挂行内动作（动作经长按 / 右键菜单进入）。

### J. 作者工具链（已实现）

- `sdk/cmd/krss-plugin`（SDK module 内，`go run ./cmd/krss-plugin`）：`init <dir> --id --name [--kind basic|sandbox-view] [--description --version --force]`；`validate <dir>`（退出码 1 有错误；规则覆盖必填 / id 一致 / SemVer / 权限词 / 事件 / replaces / 图标写法与本地资产存在 / entrypoint / contributions / views / areas 复用 `NormalizeAreaContributions` + 严格组件树 / refresh / i18n / network / dependencies / routes / `provides` 归属校验）；`test <dir>`（go test 包装）。
- SDK 定位（`internal/sdkpath`）：`KRSS_SDK_PATH` → cwd 向上找 SDK go.mod → 可执行位置向上；`init` 生成 go.mod 注入本地 `replace github.com/kue02/krss/sdk => <abs path>` 并复制 SDK go.sum，两模板开箱 `validate` + `test` 离线通过；独立发版前删 replace + 注释再 `go mod tidy`。`test` 跑前自动补齐 replace / go.sum 并 tidy（失败不阻断，告警继续）。
- 契约断言 helper `sdk/plugin/conformance/assertions.go`：`AssertAction` / `AssertInvoker` / `AssertActionResult`（kind / level / refresh / errorCode 合法）。
- validate 的图标 / refresh 判定复用 SDK 同源函数（`plugin.IsIconAssetPath` / `plugin.IsBuiltinIconNameSyntax` / `plugin.ValidRefreshTarget` / `plugin.RefreshTargets`），非本地独立实现。

### K. 权限逐项撤销 / 升级重批核查（本批已收口）

- 结论：授权行 / 同意快照 / 受控私网放行主机 / 撤销标记的清理与同步裁剪已落地，覆盖卸载清理、升级掉项裁剪与停用壳 Meta 刷新；测试含后端 service / repository / handler 与前端授权面板。
- 已修项：
  - **K1 卸载清理 + 升级掉项对账裁剪**：卸载删授权行与同意快照（`grants.DeleteAll`）、用户放行主机、撤销标记、异步任务记录与插件数据。安装 / 更新落位后由 `ReconcileDeclaredGrants` 对账：保留仍在新版声明内的能力词 / hosts / replaces 授权行，裁掉新版已删除声明项的残留行；同意快照与新声明取交集；单事务 `SyncWithConsent` 落库；不自动补授新声明项（市场更新不自动放权）；读不到声明 / 内置插件不动；对账失败仅 `slog.Warn` 不阻断安装。安装 / 迁移补授走 `grantDeclaredPluginGrants`（保留已授权、跳过用户撤销项）；面板保存走 `Sync`，卸载 `DeleteAll`；读路径门禁按当前声明 ∩ 已授权，不做事前裁剪。
  - **K2 停用壳 Meta 刷新**：停用占位壳在 Ensure 时按磁盘新 manifest 重刷注册表 Meta（版本 / 权限 / 域名 / 替换声明）；在跑的进程适配器、cli-json 适配器与判死占位保持不动。
  - **K3 事务一致性**：`SyncWithConsent` 在同一 SQLite 事务里同步授权行并写同意快照；`SetPluginGrants` 与旧内置插件播种两条写入路径都走原子方法，消除「授权已写、同意态未写」的中间态。
  - **K4 handler 测试**：GET/PUT grants 9 例行为测试（GET 成功 / 404 / 仓储不可用；PUT 成功 / 坏 JSON 400 / 越界 400 / 404 / 仓储失败 500 / 能力缺失 503），另有 repository / service 层回归测试。
  - **K5 注释已修**：同意快照形状补 `replaces`、PUT 内置插件口径为 400、授权弹窗说明补替换设施。
- 保留的真实边界：
  - grants 接口仅 GET / PUT，无 DELETE grants 端点；
  - 备份不含授权行 / 同意快照 / 放行主机，恢复后需重新授权；
  - 外部手工删除插件目录后宿主不主动 reconcile DB 残留行（下次安装 / 卸载再覆盖）。

## 5. 后续路线（未实现 / 待拍板）

- **cli-json 扩展**：`favorite` 可选 op（范围分页 / 正文解析 / 公开账号刷新与拉取）；stdout `errorCode` 映射到 `InvokeResult.errorCode` 并接通前端四码引导。
- **能力与互调深化**：bridge 层跨插件调用；自定义 key 的更细授权粒度。
- **声明式数据**：按需详情的更多形态；筛选 / 排序 / 分页在更多组件上复用。
- **沙箱逃生舱**：bridge 补齐条目批量写、订阅 / 文件夹写通道；selection 等宿主主动事件落地。
- **工具链**：`pack` / 发布辅助；更多脚手架模板；validate 规则与 conformance 的进一步对齐。
- **授权残留边界**：K 清单已收口（见 §4 K）；后续按需补 DELETE grants 端点、备份纳入授权态、手工删目录后的 reconcile 回收。

## 6. 边界与不做项

- 本批不改变进程 / 权限 / 沙箱隔离模型；不把外部插件升级成受信任代码。
- 事件不宣称全覆盖：除 OPML 导入 / 备份恢复 / 同步源拉取外的批量路径仍无逐条事件（见 §2 D）。
- 文档引用的 SDK 函数名、issue code、事件载荷以集合树最终实现为准；若实现侧命名调整，文档需同步修订。
- SDK 当前为 SemVer `0.2.0` 未发布阶段；发版前按 `docs/dev/发版规则.md` 核对版本线（SDK 在最新已发布 `sdk/v*` tag 上独立递增，不跟 Krss 应用版本）。
- SDK 改动与 krss-plugins 仓 SDK 副本的同步状态见最终交付报告；未经允许不动插件仓。
