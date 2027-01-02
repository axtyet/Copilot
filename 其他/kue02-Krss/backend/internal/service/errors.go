package service

import (
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
)

var (
	ErrNotFound  = errors.New("not found")
	ErrConflict  = errors.New("conflict")
	ErrInvalid   = errors.New("invalid")
	ErrFeedFetch = errors.New("feed fetch failed")
	// ErrEntryContentUnavailable 条目正文为空或明显是错误页/验证页，跳过 AI 质量 / 判定 / 标签，避免误标。
	ErrEntryContentUnavailable = errors.New("entry content unavailable or error page")
	// ErrUpdateCheckFailed 检查自身更新时请求 GitHub 失败（网络/限流/响应异常）—— handler 回 502。
	ErrUpdateCheckFailed = errors.New("update check failed")
	// ErrUpdateRateLimited GitHub 限流（匿名接口每小时 60 次）—— handler 回 429，
	// 前端据此提示「稍后再试」而不是「连不上 GitHub」（后者会让人一直重试）。
	ErrUpdateRateLimited = fmt.Errorf("%w: rate limited", ErrUpdateCheckFailed)
	// ErrUpdateReleaseNotFound 仓库或 Release 不存在（GitHub 404）—— handler 回 502 但文案不同。
	ErrUpdateReleaseNotFound = fmt.Errorf("%w: release not found", ErrUpdateCheckFailed)
	// ErrUpdateNotManaged 进程不是容器引导器拉起的（裸机 go run）—— 不允许软件内自更新，handler 回 409。
	ErrUpdateNotManaged = errors.New("update not managed")
	// ErrUpdateInProgress 已有更新在执行 —— handler 回 409。
	ErrUpdateInProgress = errors.New("update in progress")
	// ErrUpdateNotInProgress 当前没有进行中的更新下载（取消失败）—— handler 回 409。
	ErrUpdateNotInProgress = errors.New("no update in progress")
	// ErrUpdateCancelTooLate 更新已进入切换/重启阶段，不能再取消 —— handler 回 409。
	ErrUpdateCancelTooLate = errors.New("update cancel too late")
	// ErrUpdateBlocked 目标版本当前不可安装（schema / 资产 / 通道限制）—— handler 回 409，
	// 文案带原因码（如 update blocked: schema_too_new），前端按原因码出 i18n 提示。
	ErrUpdateBlocked = errors.New("update blocked")
	// ErrUnknownSettingKey 导入设置时出现白名单以外的键（21 批）——
	// 单独一个错误是为了给前端一句能看懂的话（列出到底哪个键不认），而不是笼统的 400。
	ErrUnknownSettingKey = errors.New("unknown setting key")
)

// PluginModuleError plugin 模块（55 批）。
var (
	// ErrPluginFeedManaged 同步源插件托管的订阅（source_type='plugin'）是只读的：
	// 删除订阅 / 改 URL / 删除含它的文件夹一律拒绝（请在同步源中管理）。
	ErrPluginFeedManaged       = errors.New("同步源订阅请在同步源中管理")
	ErrPluginNotFound          = errors.New("plugin not found")
	ErrPluginDisabled          = errors.New("plugin disabled")
	ErrPluginActionNotTestable = errors.New("plugin action not testable")
	// 56-5 界面直调：动作没装 / 没实现 Invoker / 这个 surface 没声明它，三种错要让前端能分辨。
	ErrPluginActionNotFound     = errors.New("plugin action not found")
	ErrPluginActionNotInvokable = errors.New("plugin action is not invokable")
	ErrPluginSurfaceUndeclared  = errors.New("plugin action is not declared for this surface")
	// ErrPluginHostOpsForbidden 插件动作返回 hostOps，但命中动作未声明 feeds:write —— 403（v2 §4.3.1 权限门）。
	ErrPluginHostOpsForbidden = errors.New("plugin host ops forbidden")
	// ErrPluginHostOpsUnavailable 该部署未接 feed 写能力，无法执行 hostOps —— 500。
	ErrPluginHostOpsUnavailable = errors.New("plugin host ops unavailable")
	// 插件专属数据（56-19）：这个部署没挂数据仓储（plugin_data 表在、但没接进 service）。
	// 单独一个错是为了让 500 日志一眼看出是装配漏了，而不是被当成插件的问题。
	ErrPluginDataUnavailable = errors.New("plugin data storage is not available")
	// ErrPluginDataQuota 该插件的数据键已到上限（每插件 10 万键）—— 409，让插件自己清理。
	ErrPluginDataQuota = errors.New("plugin data key quota exceeded")
	// ErrPluginUnreachable 联系不上插件进程（没起 / 已退出 / 超时）—— handler 回 502。
	ErrPluginUnreachable = errors.New("plugin is unreachable")
	// 沙箱 UI 资源（56-24）：没声明 ui:custom / 声明了却没给资源，两种错要分开报
	// （前者是权限问题=403，后者是插件自己装漏了=404）。
	ErrPluginUIUndeclared  = errors.New("plugin has not declared ui:custom")
	ErrPluginUIUnavailable = errors.New("plugin ui assets unavailable")
	// ErrPluginBuiltinCannotUninstall 内置插件不可卸载（只能停用）—— 卸载走 409。
	ErrPluginBuiltinCannotUninstall = errors.New("内置插件不可卸载，只能停用")
	// ErrPluginConsentRequired 非内置插件还没确认过当前声明的权限（首次启用 / 市场更新新增权限）——
	// 启用门禁回 409；前端据此先弹权限确认，允许后全量授权再启用。
	ErrPluginConsentRequired = errors.New("需要先确认插件权限")
	// ErrPluginCapabilityNotGranted 插件声明了这个能力，但用户没授权（403）。
	ErrPluginCapabilityNotGranted = errors.New("插件未获授权该能力")
	// ErrPluginPublicHTTPUnsupported 插件声明了 publicRoutes 却没实现 PublicHTTPProvider。
	ErrPluginPublicHTTPUnsupported = errors.New("插件未实现公开只读路由")
	// ErrPluginPublicHTTPResponseTooLarge 公开路由响应体超过宿主上限（4MiB）。
	ErrPluginPublicHTTPResponseTooLarge = errors.New("插件公开路由响应过大")
	// ErrPluginAPIHTTPUnsupported 插件声明了 apiRoutes 却没实现 APIHTTPProvider。
	ErrPluginAPIHTTPUnsupported = errors.New("插件未实现需鉴权 API 路由")
	// ErrPluginAPIHTTPResponseTooLarge 需鉴权 API 路由响应体超过宿主上限（16MiB）。
	ErrPluginAPIHTTPResponseTooLarge = errors.New("插件 API 路由响应过大")
	// ErrPluginHostDataUnavailable 宿主只读数据 API 未装配（部署未接数据服务）。
	ErrPluginHostDataUnavailable = errors.New("插件宿主数据接口不可用")
	// ErrPluginHostDataRecommendUnavailable 推荐服务未装配（recommended 视图明确 503，不兜底空列表）。
	ErrPluginHostDataRecommendUnavailable = errors.New("推荐服务不可用")
	// ErrPluginHostWriteUnavailable 宿主写 API 未装配（部署未接对应业务服务）。
	ErrPluginHostWriteUnavailable = errors.New("插件宿主写接口不可用")
	// ErrPluginHostNotGranted 插件声明了这个域名，但用户没授权（403）。
	ErrPluginHostNotGranted = errors.New("插件未获授权访问该域名")
	// ErrPluginCapabilityUnknown 插件没有注册这个能力（404）。
	ErrPluginCapabilityUnknown = errors.New("插件没有这个能力")
	// ErrPluginCapabilityUndeclared 能力已在注册表登记，但目标插件 manifest 没声明（登记 ≠ 声明）。
	ErrPluginCapabilityUndeclared = errors.New("能力未在插件声明中登记")
	// ErrPluginInteropForbidden 跨插件调用：调用方没有 plugin.invoke 权限（403）。
	ErrPluginInteropForbidden = errors.New("无权调用其他插件能力")
	// ErrPluginInteropCycle 跨插件调用成环（含自调用）（409）。
	ErrPluginInteropCycle = errors.New("插件调用成环")
	// ErrPluginInteropDepthExceeded 跨插件调用链深度超限（409）。
	ErrPluginInteropDepthExceeded = errors.New("插件调用链深度超限")
	// 插件包上传（56-36）：zip 结构 / manifest / entrypoint 不合法、目标 id 已存在。
	ErrPluginPackageInvalid = errors.New("插件包不合法")
	ErrPluginPackageExists  = errors.New("插件已存在")
	// ErrPluginUploadNeedsAck 本地上传的包未经过宿主签名校验，需要用户显式确认后才安装。
	// 强制（enforce）策略下未签名包直接拒；warn/off 策略下缺确认回此哨兵（400，code=plugin_upload_unsigned_ack_required）。
	ErrPluginUploadNeedsAck = errors.New("本地上传的插件包未经过签名校验，需要显式确认后安装")
	// ErrPluginProtocolIncompatible 外部插件自报的协议版本与宿主不一致 —— 永久错误，不重试。
	// 单独一个哨兵让 startLocked 能 fail-fast，而不是当成普通崩溃看护 5 轮。
	ErrPluginProtocolIncompatible = errors.New("插件协议版本不兼容")
	// 插件网络代抓（POST /api/plugins/:id/net，视频评论插件的地基）。
	//   ErrPluginNoNetworkPermission 插件没声明 network 权限 —— 403；
	//   ErrPluginNetHostsRequired   插件没声明 network.hosts（空 = 不能代抓）—— 400；
	//   ErrPluginNetBlocked         目标解析到私网 / loopback / link-local / ULA —— 400（SSRF 拦截）；
	//   ErrPluginNetUnsupportedContentType 只回文本类，二进制回 400；
	//   ErrPluginNetFetchFailed     联系不上目标 / 超时 / 重定向过多 —— 502（网关类故障）。
	ErrPluginNoNetworkPermission = errors.New("plugin has no network permission")
	ErrPluginNetHostsRequired    = errors.New("plugin net hosts required")
	ErrPluginNetBlocked          = errors.New("plugin net target blocked")
	// ErrPluginNetHostQuota 该插件的用户显式放行主机已到上限（每插件 50 条）—— 409。
	ErrPluginNetHostQuota = errors.New("plugin net user hosts quota exceeded")
	// ErrPluginNetHostStoreUnavailable 该部署没接用户主机仓储（迁移 82 表）—— 500。
	ErrPluginNetHostStoreUnavailable   = errors.New("plugin net user hosts store is not available")
	ErrPluginNetUnsupportedContentType = errors.New("unsupported content-type")
	ErrPluginNetFetchFailed            = errors.New("plugin net fetch failed")
	// 站点共享凭证（契约 v2，/api/plugins/:id/credentials）：
	//   ErrPluginCredentialSiteUndeclared   想读/写的站点不在插件 manifest.credentialSites —— 403；
	//   ErrPluginCredentialStoreUnavailable 该部署没接站点凭证存储 —— 500。
	ErrPluginCredentialSiteUndeclared   = errors.New("plugin credential site not declared")
	ErrPluginCredentialStoreUnavailable = errors.New("plugin credential store unavailable")
	// ErrPluginCredentialPermissionUndeclared 插件 manifest 没有申请 credentials 能力 —— 403。
	ErrPluginCredentialPermissionUndeclared = errors.New("plugin has not declared credentials permission")
	// ErrPluginCredentialAccountNotFound 指定的凭据库账号不存在 / 不属于该站点 —— 404。
	ErrPluginCredentialAccountNotFound = errors.New("plugin credential account not found")
	// 异步任务（P4-3）：
	//   ErrTaskNotFound        任务不存在 / 不属于该插件；
	//   ErrTaskHandlerNotFound 插件没有注册这个任务处理器；
	//   ErrTaskAlreadyFinished 任务已终态，不能再取消 / 重跑；
	//   ErrTaskStorageUnavailable 该部署没接任务仓储 —— 500。
	ErrTaskNotFound           = errors.New("task not found")
	ErrTaskHandlerNotFound    = errors.New("task handler not found")
	ErrTaskAlreadyFinished    = errors.New("task already finished")
	ErrTaskStorageUnavailable = errors.New("task storage is not available")
)

// UpdateRateLimitedError 一次 GitHub 限流响应（403/429 且响应头能解析出重置时间）。
// ResetAt 为零值表示 GitHub 没给出可用的重置时间，前端退回「稍后再试」的通用文案。
type UpdateRateLimitedError struct {
	StatusCode int
	Body       string
	ResetAt    time.Time
}

func (e *UpdateRateLimitedError) Error() string {
	msg := fmt.Sprintf("%v: github status %d", ErrUpdateRateLimited, e.StatusCode)
	if body := strings.TrimSpace(e.Body); body != "" {
		msg += ": " + body
	}
	return msg
}

// Unwrap 让 errors.Is(err, ErrUpdateRateLimited) 与 ErrUpdateCheckFailed 都成立。
func (e *UpdateRateLimitedError) Unwrap() error { return ErrUpdateRateLimited }

// FeedConflictError is returned when a feed URL already exists.
type FeedConflictError struct {
	ExistingFeed model.Feed
}

func (e *FeedConflictError) Error() string {
	return "feed already exists"
}

func (e *FeedConflictError) Is(target error) bool {
	return target == ErrConflict
}

// PluginActionError 插件**正常回话但报了错**（「先选中文字」「地址没填」这类）。
// 与 ErrPluginUnreachable 分开：这个给 4xx + 插件原话，用户改一下就能过；
// 那个是网关故障（502），改参数没用。
type PluginActionError struct {
	Reason string
}

func (e PluginActionError) Error() string { return e.Reason }

// Unwrap 让 errors.Is(err, ErrPluginActionFailed) 成立。
func (e PluginActionError) Unwrap() error { return ErrPluginActionFailed }

// ErrPluginActionFailed 插件动作失败（总类；具体原因见 PluginActionError.Reason）。
var ErrPluginActionFailed = errors.New("plugin action failed")

// 插件依赖门禁（2026-12-30）：manifest.dependencies 的启用 / 停用 / 卸载拦截。
var (
	// ErrPluginDependencyUnsatisfied 必选依赖缺失 / 未启用 / 版本过低 → 409，文案列出缺失项。
	ErrPluginDependencyUnsatisfied = errors.New("plugin dependency unsatisfied")
	// ErrPluginDependencyCycle 依赖图成环 → 409。
	ErrPluginDependencyCycle = errors.New("plugin dependency cycle")
	// ErrPluginRequiredByDependents 插件被其他已启用插件必选依赖，拒绝停用 / 卸载 → 409。
	ErrPluginRequiredByDependents = errors.New("plugin required by enabled dependents")
)

// 收藏模块（来源逻辑已插件化；宿主只做存取与桥接派发）。
var (
	ErrFavoriteNotFound       = errors.New("收藏条目不存在")
	ErrFavoriteLoginRequired  = errors.New("未登录或登录已过期")
	ErrFavoriteInvalidKind    = errors.New("不支持的收藏类型")
	ErrFavoriteSourceUnknown  = errors.New("不支持的收藏来源")
	ErrFavoriteRiskControl    = errors.New("来源平台风控拦截")
)
