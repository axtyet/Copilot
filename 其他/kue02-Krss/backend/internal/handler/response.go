package handler

import (
	"context"
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// idToString converts an int64 ID to string for JSON serialization.
// This is necessary because JavaScript cannot safely handle integers
// larger than 2^53-1, and Snowflake IDs exceed this limit.
func idToString(id int64) string {
	return strconv.FormatInt(id, 10)
}

// idPtrToString converts a *int64 ID to *string for JSON serialization.
func idPtrToString(id *int64) *string {
	if id == nil {
		return nil
	}
	s := strconv.FormatInt(*id, 10)
	return &s
}

type errorResponse struct {
	Error string `json:"error"`
	// Code 机器可识别的错误标识（可选；前端优先按 code 判断，不匹配文案）。
	Code string `json:"code,omitempty"`
	// ResetAt GitHub 限流时配额重置时间（RFC3339 UTC，可能缺失）；前端据此显示「预计何时恢复」。
	ResetAt string `json:"resetAt,omitempty"`
}

type importStartedResponse struct {
	Status string `json:"status"`
}

type importCancelledResponse struct {
	Cancelled bool `json:"cancelled"`
}

type importIdleResponse struct {
	Status string `json:"status"`
}

func writeServiceError(c echo.Context, err error) error {
	// 同步源托管订阅变更错误：按 Code 映射 HTTP 状态，Message 原样透出，Code 前缀 sync_source_。
	var syncErr *service.SyncSourceError
	if errors.As(err, &syncErr) {
		code := syncErr.Code
		if code != "" {
			code = "sync_source_" + code
		}
		return c.JSON(syncSourceErrorStatus(syncErr.Code), errorResponse{Error: syncErr.Message, Code: code})
	}
	// 改地址撞上另一个订阅：409 带上冲突目标（PUT 统一编辑与 PATCH 改地址共用）。
	var urlConflict *service.FeedURLConflictError
	if errors.As(err, &urlConflict) {
		return c.JSON(http.StatusConflict, feedURLConflictResponse{
			Error: "feed url already exists",
			Conflict: &feedConflictDetail{
				ID:    idToString(urlConflict.Feed.ID),
				Title: urlConflict.Feed.Title,
			},
		})
	}
	switch {
	// 同步源：未配置 → 400；插件停用/未授权/缺能力 → 409；插件源订阅只读保护 → 409。
	// 文案直接透出中文原因（前端同步源区会把 msg 显示给用户）。
	case errors.Is(err, service.ErrSyncSourceNotConfigured):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrSyncSourceDisabled),
		errors.Is(err, service.ErrSyncSourceNotAuthorized),
		errors.Is(err, service.ErrSyncSourceCapabilityMissing),
		errors.Is(err, service.ErrPluginFeedManaged),
		errors.Is(err, service.ErrFeedNotManaged),
		errors.Is(err, service.ErrFeedManagedByOtherPlugin):
		return c.JSON(http.StatusConflict, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrInvalid):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	case errors.Is(err, service.ErrNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "resource not found"})
	case errors.Is(err, service.ErrConflict):
		return c.JSON(http.StatusConflict, errorResponse{Error: "conflict"})
	case errors.Is(err, service.ErrFeedFetch):
		return c.JSON(http.StatusBadGateway, errorResponse{Error: "feed fetch failed"})
	// 检查自身更新时请求 GitHub 失败（网络/限流/响应异常）—— 网关类故障，502。
	// 限流与「仓库/Release 不存在」要排在它前面：它们也 wrap 了 ErrUpdateCheckFailed，
	// 但给用户的排查方向完全不同（一个是等会儿再试，一个是仓库配错了）。
	case errors.Is(err, service.ErrUpdateRateLimited):
		resp := errorResponse{Error: "update check rate limited"}
		var rateLimited *service.UpdateRateLimitedError
		if errors.As(err, &rateLimited) && !rateLimited.ResetAt.IsZero() {
			resp.ResetAt = rateLimited.ResetAt.UTC().Format(time.RFC3339)
		}
		return c.JSON(http.StatusTooManyRequests, resp)
	// 仓库或 Release 不存在 → 404：前端按状态码就能分清「等会儿再试」和「配置有问题」，
	// 不必去匹配错误文案（文案一改，前端会静默退回通用提示且两边都不报错）。
	case errors.Is(err, service.ErrUpdateReleaseNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "update release not found"})
	// 容器内自更新：裸机/非托管拒绝、已有更新进行中、目标被 schema/资产拦截 —— 都是状态冲突 409。
	// ErrUpdateBlocked 带上原因码（如 "update blocked: schema_too_new"），前端按原因码出提示。
	case errors.Is(err, service.ErrUpdateNotManaged):
		return c.JSON(http.StatusConflict, errorResponse{Error: "update not managed"})
	case errors.Is(err, service.ErrUpdateInProgress):
		return c.JSON(http.StatusConflict, errorResponse{Error: "update in progress"})
	case errors.Is(err, service.ErrUpdateNotInProgress):
		return c.JSON(http.StatusConflict, errorResponse{Error: "no update in progress"})
	case errors.Is(err, service.ErrUpdateCancelTooLate):
		return c.JSON(http.StatusConflict, errorResponse{Error: "update cancel too late"})
	case errors.Is(err, service.ErrUpdateBlocked):
		return c.JSON(http.StatusConflict, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrUpdateCheckFailed):
		return c.JSON(http.StatusBadGateway, errorResponse{Error: "update check failed"})
	case errors.Is(err, service.ErrPluginNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin not found"})
	case errors.Is(err, service.ErrPluginDisabled):
		return c.JSON(http.StatusConflict, errorResponse{Error: "plugin disabled"})
	// 启用门禁：非内置插件还没确认当前声明的权限（首次启用 / 市场更新新增权限）→ 409，
	// code=plugin_consent_required，前端据此弹权限确认。
	case errors.Is(err, service.ErrPluginConsentRequired):
		return c.JSON(http.StatusConflict, errorResponse{Error: "plugin consent required", Code: "plugin_consent_required"})
	// 卸载内置插件：409 + 一句能给用户看的中文口径（只能停用）。
	case errors.Is(err, service.ErrPluginBuiltinCannotUninstall):
		return c.JSON(http.StatusConflict, errorResponse{Error: err.Error()})
	// 插件依赖门禁：缺必选依赖 / 依赖成环 / 仍被其它已启用插件依赖 → 409，透出中文原因。
	case errors.Is(err, service.ErrPluginDependencyUnsatisfied),
		errors.Is(err, service.ErrPluginDependencyCycle),
		errors.Is(err, service.ErrPluginRequiredByDependents):
		return c.JSON(http.StatusConflict, errorResponse{Error: err.Error()})
	// 插件包上传：包结构/manifest 不合法回 400，同名已安装回 409（透出具体原因，用户能照着改）。
	case errors.Is(err, service.ErrPluginPackageInvalid):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	// 本地上传未签名包缺用户确认：400，code=plugin_upload_unsigned_ack_required，前端据此弹确认。
	case errors.Is(err, service.ErrPluginUploadNeedsAck):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error(), Code: "plugin_upload_unsigned_ack_required"})
	case errors.Is(err, service.ErrPluginIncompatibleSDK),
		errors.Is(err, service.ErrPluginIncompatibleHost):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginPackageExists):
		return c.JSON(http.StatusConflict, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginMarketNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginMarketNoPlatform):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginMarketChecksum):
		return c.JSON(http.StatusBadGateway, errorResponse{Error: err.Error()})
	// 插件包签名：缺签名（强制策略）/ 签名不可信 / 签名不通过，与 sha256 校验同类 → 502。
	case errors.Is(err, service.ErrPluginSignatureMissing),
		errors.Is(err, service.ErrPluginSignatureInvalid),
		errors.Is(err, service.ErrPluginSignatureUnknownKey):
		return c.JSON(http.StatusBadGateway, errorResponse{Error: err.Error()})
	// 拒绝降级到更旧版本 → 409 状态冲突。
	case errors.Is(err, service.ErrPluginDowngradeBlocked):
		return c.JSON(http.StatusConflict, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginReadmeUnavailable):
		return c.JSON(http.StatusBadGateway, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginBundleInvalid):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginBundleUnavailable):
		return c.JSON(http.StatusBadGateway, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginBundleNotFound), errors.Is(err, service.ErrPluginBundleRecordNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: err.Error()})
	// 作者尚未发布这个版本：是请求目标不存在，不是网关故障，回 404（文案仍是可读原因）。
	case errors.Is(err, service.ErrPluginMarketNotPublished):
		return c.JSON(http.StatusNotFound, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginMarketUnavailable):
		return c.JSON(http.StatusBadGateway, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginActionNotTestable):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "plugin action not testable"})
	// 56-18 配额：每插件数据键到顶（10 万）。409 = 「状态冲突、需要你先清理」，不是请求格式错。
	case errors.Is(err, service.ErrPluginDataQuota):
		return c.JSON(http.StatusConflict, errorResponse{Error: "plugin data key quota exceeded"})
	// 插件网络代抓（评论插件）：没权限 403 / 被 SSRF 拦或非文本 400 / 抓取失败 502。
	case errors.Is(err, service.ErrPluginNoNetworkPermission):
		return c.JSON(http.StatusForbidden, errorResponse{Error: "plugin has no network permission"})
	case errors.Is(err, service.ErrPluginNetHostsRequired):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "plugin has not declared network hosts"})
	case errors.Is(err, service.ErrPluginNetBlocked):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "blocked target address"})
	case errors.Is(err, service.ErrPluginNetHostQuota):
		return c.JSON(http.StatusConflict, errorResponse{Error: "plugin net user hosts quota exceeded"})
	case errors.Is(err, service.ErrPluginNetHostStoreUnavailable):
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "plugin net user hosts store unavailable"})
	case errors.Is(err, service.ErrPluginNetUnsupportedContentType):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "unsupported content-type"})
	case errors.Is(err, service.ErrPluginNetFetchFailed):
		return c.JSON(http.StatusBadGateway, errorResponse{Error: "plugin net fetch failed"})
	// 站点共享凭证：读/写未声明的站点一律 403（插件不该碰别的站点登录态）。
	case errors.Is(err, service.ErrPluginCredentialSiteUndeclared):
		return c.JSON(http.StatusForbidden, errorResponse{Error: "plugin credential site not declared"})
	case errors.Is(err, service.ErrPluginCredentialPermissionUndeclared):
		return c.JSON(http.StatusForbidden, errorResponse{Error: "plugin has not declared credentials permission"})
	case errors.Is(err, service.ErrPluginCredentialAccountNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin credential account not found"})
	// 56-5/56-6 界面直调：动作没装 / 没实现 Invoker / 这个挂点没声明。
	case errors.Is(err, service.ErrPluginActionNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin action not found"})
	case errors.Is(err, service.ErrPluginActionNotInvokable):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "plugin action is not invokable"})
	case errors.Is(err, service.ErrPluginSurfaceUndeclared):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "plugin action is not declared for this surface"})
	// K0 · F3 声明 ≠ 授权：能力词 / 出网域名没在插件页授过 → 403；能力没注册 → 404。
	// 403 的语义是「插件声明了、但用户没给」——前端据此提示去插件页授权，而不是当成插件坏了。
	case errors.Is(err, service.ErrPluginCapabilityNotGranted):
		return c.JSON(http.StatusForbidden, errorResponse{Error: "plugin capability not granted"})
	case errors.Is(err, service.ErrPluginHostNotGranted):
		return c.JSON(http.StatusForbidden, errorResponse{Error: "plugin network host not granted"})
	case errors.Is(err, service.ErrPluginCapabilityUnknown):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin capability not registered"})
	case errors.Is(err, service.ErrPluginCapabilityUndeclared):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin capability not declared"})
	case errors.Is(err, service.ErrPluginInteropForbidden):
		return c.JSON(http.StatusForbidden, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginInteropCycle),
		errors.Is(err, service.ErrPluginInteropDepthExceeded):
		return c.JSON(http.StatusConflict, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginUnreachable),
		errors.Is(err, context.DeadlineExceeded):
		return c.JSON(http.StatusBadGateway, errorResponse{Error: "plugin is unreachable"})
	// K0 · F2 代抓：被限速 / 冷却 → 429；二进制响应超上限 → 413。
	case errors.Is(err, service.ErrPluginNetRateLimited):
		var limited service.PluginNetRateLimitError
		if errors.As(err, &limited) && limited.RetryAfter > 0 {
			seconds := int(limited.RetryAfter.Round(time.Second).Seconds())
			if seconds < 1 {
				seconds = 1
			}
			c.Response().Header().Set("Retry-After", strconv.Itoa(seconds))
		}
		return c.JSON(http.StatusTooManyRequests, errorResponse{Error: "plugin net rate limited"})
	case errors.Is(err, service.ErrPluginNetTooLarge):
		return c.JSON(http.StatusRequestEntityTooLarge, errorResponse{Error: "plugin net response too large"})
	// 异步任务（P4-3）：不存在 / 处理器缺失 → 404；已终态 → 409；存储未接 → 500。
	case errors.Is(err, service.ErrTaskNotFound), errors.Is(err, service.ErrTaskHandlerNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrTaskAlreadyFinished):
		return c.JSON(http.StatusConflict, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrTaskStorageUnavailable):
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "task storage unavailable"})
	default:
		logger.Error("handler internal error", "module", "handler", "action", "request", "resource", "http", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "internal error"})
	}
}

// Error returns a JSON error response with the given status and message
func Error(c echo.Context, status int, message string) error {
	return c.JSON(status, errorResponse{Error: message})
}

// syncSourceErrorStatus 把同步源错误码映射到 HTTP 状态；未知码兜底 502。
func syncSourceErrorStatus(code string) int {
	switch code {
	case "invalid", "not_configured", "unsupported":
		return http.StatusBadRequest
	case "conflict", "unauthorized", "disabled":
		return http.StatusConflict
	case "not_found":
		return http.StatusNotFound
	default:
		return http.StatusBadGateway
	}
}
