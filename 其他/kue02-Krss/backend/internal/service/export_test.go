package service

import (
	"context"
	"net/http"
	"net/url"
	"time"
)

// Export for testing
var IsValidURL = isValidURL
var HasDynamicTime = hasDynamicTime
var ExtractDateFromSummary = extractDateFromSummary
var ExtractPublishedAt = extractPublishedAt
var ExtractThumbnail = extractThumbnail
var ItemToEntry = itemToEntry
var ExtractAudioEnclosure = extractAudioEnclosure
var ExtractDurationSeconds = extractDurationSeconds
var SuggestFeedType = suggestFeedType
var ComputeEntryHash = computeEntryHash
var OptionalString = optionalString
var BuildPreviewEntries = buildPreviewEntries
var WalkTree = walkTree
var BuildReferer = buildReferer
var IsValidHost = isValidHost
var DefaultAppearanceContentTypes = defaultAppearanceContentTypes
var MaskAPIKey = maskAPIKey
var IsMaskedKey = isMaskedKey

const (
	KeyAISummaryLanguage        = keyAISummaryLanguage
	KeyUserUsername             = keyUserUsername
	KeyUserNickname             = keyUserNickname
	KeyUserEmail                = keyUserEmail
	KeyUserPasswordHash         = keyUserPasswordHash
	KeyUserJWTSecret            = keyUserJWTSecret
	KeyAIProvider               = keyAIProvider
	KeyAIProviders              = keyAIProviders
	KeyAIActiveProvider         = keyAIActiveProvider
	KeyAIAPIKey                 = keyAIAPIKey
	KeyAIBaseURL                = keyAIBaseURL
	KeyAIModel                  = keyAIModel
	KeyAIRequestOptions         = keyAIRequestOptions
	KeyAIAutoTranslate          = keyAIAutoTranslate
	KeyAIAutoSummary            = keyAIAutoSummary
	KeyAIRateLimit              = keyAIRateLimit
	KeyAITranslateChannel       = keyAITranslateChannel
	KeyAITranslateChannels      = keyAITranslateChannels
	KeyAITranslationDisplayMode = keyAITranslationDisplayMode
	KeyAIUseProxy               = keyAIUseProxy
	KeyMarkReadOnScroll         = keyMarkReadOnScroll
	KeyNetworkEnabled           = keyNetworkEnabled
	KeyNetworkType              = keyNetworkType
	KeyNetworkHost              = keyNetworkHost
	KeyNetworkPort              = keyNetworkPort
	KeyNetworkUsername          = keyNetworkUsername
	KeyNetworkPassword          = keyNetworkPassword
	KeyNetworkIPStack           = keyNetworkIPStack
	KeyFallbackUserAgent        = keyFallbackUserAgent
	// 21 批：界面设置整包（键名是对外契约，测试里钉死）
	KeyUISettings     = keyUISettings
	KeyUITheme        = keyUITheme
	KeyUILang         = keyUILang
	KeyUISidebarState = keyUISidebarState
	KeyUIThemeLibrary = keyUIThemeLibrary
	// 1123：缓存清理设置键（对外契约，测试里钉死）
	KeyCacheEntryRetentionDays     = keyCacheEntryRetentionDays
	KeyCacheTombstoneRetentionDays = keyCacheTombstoneRetentionDays
)

var (
	ErrUsernameRequiredHelper        = ErrUsernameRequired
	ErrInvalidUsernameHelper         = ErrInvalidUsername
	ErrEmailRequiredHelper           = ErrEmailRequired
	ErrPasswordRequiredHelper        = ErrPasswordRequired
	ErrPasswordTooShortHelper        = ErrPasswordTooShort
	ErrUserExistsHelper              = ErrUserExists
	ErrUserNotFoundHelper            = ErrUserNotFound
	ErrInvalidPasswordHelper         = ErrInvalidPassword
	ErrCurrentPasswordRequiredHelper = ErrCurrentPasswordRequired
	ErrSamePasswordHelper            = ErrSamePassword
	ErrInvalidTokenHelper            = ErrInvalidToken
)

// ProbeHTTPClientForTest exposes the settings probe client (nil = 直连) for tests.
func ProbeHTTPClientForTest(svc SettingsService, ctx context.Context, timeout time.Duration) *http.Client {
	if ss, ok := svc.(*settingsService); ok {
		return ss.probeHTTPClient(ctx, timeout)
	}
	return nil
}

// AIProxyEnabledForTest exposes aiService.aiProxyEnabled for tests.
func AIProxyEnabledForTest(svc AIService, ctx context.Context) bool {
	if s, ok := svc.(*aiService); ok {
		return s.aiProxyEnabled(ctx)
	}
	return false
}

// Refresh service helpers for tests.
func SetRefreshServiceRefreshing(s RefreshService, v bool) {
	if rs, ok := s.(*refreshService); ok {
		rs.isRefreshing = v
	}
}

func BuildAISummarizeSystemPromptForTest(s AIService, ctx context.Context, entryID int64, title string) string {
	if svc, ok := s.(*aiService); ok {
		return svc.buildSummarizeSystemPrompt(ctx, entryID, title)
	}
	return ""
}

// Range 校验/规范化（fix/video-proxy-stream 第三轮）：黑盒测试用。
var NormalizeProxyRange = normalizeProxyRange

// 第四轮：结构化 Range 与本地切片（兜底路径 / 磁盘缓存切片）的黑盒测试口。
type MediaRange = mediaRange

var (
	ParseMediaRange = parseMediaRange
	SliceMediaBytes = sliceMediaBytes
)

// MediaKindFromURLForTest 暴露媒体类型判定（N5：先按扩展名认图片）。
func MediaKindFromURLForTest(rawURL string) string {
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return ""
	}
	return mediaKindFromURL(parsed)
}

// SetProxyServiceFallbackForTest 注入兜底取整段函数（模拟 azuretls 兜底）。
func SetProxyServiceFallbackForTest(svc ProxyService, fn func(ctx context.Context, mediaURL, refererURL string) (*ProxyResult, error)) {
	if ps, ok := svc.(*proxyService); ok {
		ps.fallbackMedia = fn
	}
}

// 插件运行时安全（fix/plugin-runtime）：黑盒测试用的窄口。
var PluginChildEnv = pluginChildEnv
var OpenPluginLog = openPluginLog
var ResolvePluginEntry = resolvePluginEntry

// SandboxExecAvailable 导出 sandbox-exec 可用性探测（Darwin 沙箱测试用）。
var SandboxExecAvailable = sandboxExecAvailable

// WriteSandboxProfileForTest 生成插件沙箱 profile（测试 seam：直接给插件目录与数据目录；
// remoteAccess 控制是否走远程访问放宽档，可选 apiBase 用于验证宿主回环 API 端口精确放行）。
func WriteSandboxProfileForTest(pluginDir, dataDir string, remoteAccess bool, apiBase ...string) (string, error) {
	h := &PluginHost{dataDir: dataDir}
	if len(apiBase) > 0 {
		h.apiBase = apiBase[0]
	}
	return h.writeSandboxProfile(pluginDir, remoteAccess, false)
}

// WriteSandboxProfileLocalNetworkForTest 生成带 local.network 放行的沙箱 profile（测试 seam）。
func WriteSandboxProfileLocalNetworkForTest(pluginDir, dataDir string, localNetwork bool) (string, error) {
	h := &PluginHost{dataDir: dataDir}
	return h.writeSandboxProfile(pluginDir, false, localNetwork)
}

// RemoteAccessCallTimeoutForTest 读当前远程访问状态调用超时（测试用）。
func RemoteAccessCallTimeoutForTest() time.Duration { return remoteAccessCallTimeout }

// SetRemoteAccessCallTimeoutForTest 收窄远程访问状态调用超时（测试用，返回还原函数）。
func SetRemoteAccessCallTimeoutForTest(d time.Duration) { remoteAccessCallTimeout = d }

// RemoteAccessFromEnvForTest 暴露包装进程远程访问标记判定（测试用）。
func RemoteAccessFromEnvForTest() bool { return remoteAccessFromEnv() }

// PluginLogMaxBytesForTest 读当前 plugin.log 轮转阈值。
func PluginLogMaxBytesForTest() int64 { return pluginLogMaxBytes }

// SetPluginLogMaxBytesForTest 改 plugin.log 轮转阈值（返回还原函数，测试结束调）。
func SetPluginLogMaxBytesForTest(n int64) (restore func()) {
	old := pluginLogMaxBytes
	pluginLogMaxBytes = n
	return func() { pluginLogMaxBytes = old }
}

// ExcludedSettingKeysForTest 导出排除名单（55-22 守门测试：插件 secret 键必须都在里面）。
func ExcludedSettingKeysForTest() []string { return excludedSettingKeys() }

// FreeTranslateChannelsForTest exposes aiService.getFreeTranslateChannels for tests.
func FreeTranslateChannelsForTest(svc AIService, ctx context.Context) []string {
	if s, ok := svc.(*aiService); ok {
		return s.getFreeTranslateChannels(ctx)
	}
	return nil
}

// CleanEntryBriefForTest 暴露一句话摘要输出清洗（单测用）。
func CleanEntryBriefForTest(raw, language string) string {
	return cleanEntryBrief(raw, language)
}

// SetFreeTranslateTextFuncForTest 让外部测试包（service_test）替换摘要免费翻译用的通道翻译函数。
// 返回的 restore 必须在测试结束时调用。
func SetFreeTranslateTextFuncForTest(fn func(context.Context, *http.Client, []string, string, string) (string, string, error)) func() {
	freeTranslateStubMu.Lock()
	previous := translateFreeTextChannelsWithChannel
	translateFreeTextChannelsWithChannel = fn
	freeTranslateStubMu.Unlock()
	return func() {
		freeTranslateStubMu.Lock()
		translateFreeTextChannelsWithChannel = previous
		freeTranslateStubMu.Unlock()
	}
}

// TranslatePlainTextFreeForTest 暴露内部纯文本分块免费翻译，供外部测试包验证分块拼接/失败/空译文。
func TranslatePlainTextFreeForTest(ctx context.Context, client *http.Client, channels []string, text, targetLang string) (string, error) {
	return translatePlainTextFree(ctx, client, channels, text, targetLang)
}

// TruncateFreeSummaryBodyForTest 暴露摘要免费翻译正文截断逻辑供外部测试包验证。
func TruncateFreeSummaryBodyForTest(text string) (string, bool) {
	return truncateFreeSummaryBody(text)
}

// SetFreeTranslateTextsFuncForTest 替换批量免费翻译函数（播客 fast 批量路径用）。
// 返回的 restore 必须在测试结束时调用。
func SetFreeTranslateTextsFuncForTest(fn func(context.Context, *http.Client, []string, []string, string) ([]string, string, error)) func() {
	freeTranslateStubMu.Lock()
	previous := translateFreeTextsChannelsWithChannel
	translateFreeTextsChannelsWithChannel = fn
	freeTranslateStubMu.Unlock()
	return func() {
		freeTranslateStubMu.Lock()
		translateFreeTextsChannelsWithChannel = previous
		freeTranslateStubMu.Unlock()
	}
}
