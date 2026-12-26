package service

import (
	"errors"
	"fmt"
	"strings"
	"time"

	"krss/backend/internal/model"
)

var (
	ErrNotFound  = errors.New("not found")
	ErrConflict  = errors.New("conflict")
	ErrInvalid   = errors.New("invalid")
	ErrFeedFetch = errors.New("feed fetch failed")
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
	ErrPluginNotFound          = errors.New("plugin not found")
	ErrPluginDisabled          = errors.New("plugin disabled")
	ErrPluginActionNotTestable = errors.New("plugin action not testable")
	// 56-5 界面直调：动作没装 / 没实现 Invoker / 这个 surface 没声明它，三种错要让前端能分辨。
	ErrPluginActionNotFound     = errors.New("plugin action not found")
	ErrPluginActionNotInvokable = errors.New("plugin action is not invokable")
	ErrPluginSurfaceUndeclared  = errors.New("plugin action is not declared for this surface")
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
	// 插件包上传（56-36）：zip 结构 / manifest / entrypoint 不合法、目标 id 已存在。
	ErrPluginPackageInvalid = errors.New("插件包不合法")
	ErrPluginPackageExists  = errors.New("插件已存在")
	// ErrPluginProtocolIncompatible 外部插件自报的协议版本与宿主不一致 —— 永久错误，不重试。
	// 单独一个哨兵让 startLocked 能 fail-fast，而不是当成普通崩溃看护 5 轮。
	ErrPluginProtocolIncompatible = errors.New("插件协议版本不兼容")
	// 插件网络代抓（POST /api/plugins/:id/net，视频评论插件的地基）。
	//   ErrPluginNoNetworkPermission 插件没声明 network 权限 —— 403；
	//   ErrPluginNetBlocked         目标解析到私网 / loopback / link-local / ULA —— 400（SSRF 拦截）；
	//   ErrPluginNetUnsupportedContentType 只回文本类，二进制回 400；
	//   ErrPluginNetFetchFailed     联系不上目标 / 超时 / 重定向过多 —— 502（网关类故障）。
	ErrPluginNoNetworkPermission       = errors.New("plugin has no network permission")
	ErrPluginNetBlocked                = errors.New("plugin net target blocked")
	ErrPluginNetUnsupportedContentType = errors.New("unsupported content-type")
	ErrPluginNetFetchFailed            = errors.New("plugin net fetch failed")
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
