package handler

import (
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

// Request/Response types

type aiSettingsResponse struct {
	Provider          string         `json:"provider"`
	APIKey            string         `json:"apiKey"`
	BaseURL           string         `json:"baseUrl"`
	Model             string         `json:"model"`
	RequestOptions    map[string]any `json:"requestOptions"`
	SummaryLanguage   string         `json:"summaryLanguage"`
	AutoTranslate     bool           `json:"autoTranslate"`
	AutoSummary       bool           `json:"autoSummary"`
	EntryBriefEnabled bool           `json:"entryBriefEnabled"`
	RateLimit         int            `json:"rateLimit"`
	// TranslateChannel：旧的单值通道（兼容用，缺失时后端会从 TranslateChannels 推导）
	TranslateChannel string `json:"translateChannel"`
	// TranslateChannels：翻译通道轮询列表（插件通道，顺序即轮询顺序）；为空 = 翻译直接走模型
	TranslateChannels []string `json:"translateChannels"`
	// TranslationDisplayMode：译文展示方式 translated（仅译文，默认）| bilingual（双语对照）
	TranslationDisplayMode string `json:"translationDisplayMode"`
	// FallbackToModel：免费通道失败时是否自动切回模型
	FallbackToModel bool `json:"fallbackToModel"`
	// UseProxy：AI 调用是否走代理（含智能代理），默认 false（默认直连）
	UseProxy         bool                       `json:"useProxy"`
	Providers        []service.AIProviderConfig `json:"providers"`
	ActiveProviderID string                     `json:"activeProviderId"`
	// 分场景模型覆盖（50 批 1.2）：空 = 跟随当前使用；provider:<id> / free（翻译/摘要）/ local（仅摘要）
	SceneTranslate  string `json:"sceneTranslate"`
	SceneSummary    string `json:"sceneSummary"`
	SceneAutomation string `json:"sceneAutomation"`
	// SceneQuality：质量打分场景覆盖（issue #12）。空 = 跟随当前使用。
	SceneQuality string `json:"sceneQuality"`
	// SceneRecommendProfile：推荐 · 画像生成场景。普通聊天补全提供商；空 = 跟随当前使用。
	SceneRecommendProfile string `json:"sceneRecommendProfile"`
	// SceneRecommendJudge：推荐 · 阅读判定场景。仅 TypeSafe（jev）；空 = 不判定。
	SceneRecommendJudge string `json:"sceneRecommendJudge"`
	SceneEmbedding      string `json:"sceneEmbedding"`

	EmbeddingScopeDays     int     `json:"embeddingScopeDays"`
	EmbeddingMaxEntries    int     `json:"embeddingMaxEntries"`
	EmbeddingBatchSize     int     `json:"embeddingBatchSize"`
	EmbeddingTextChars     int     `json:"embeddingTextChars"`
	EmbeddingQueryPrefix   string  `json:"embeddingQueryPrefix"`
	EmbeddingDocPrefix     string  `json:"embeddingDocPrefix"`
	EmbeddingMinSimilarity float64 `json:"embeddingMinSimilarity"`
	// QualityRescoreOnFullText：获取全文后是否重打分（issue #12 阶段三），默认 true。
	QualityRescoreOnFullText bool `json:"qualityRescoreOnFullText"`
}

type aiSettingsRequest struct {
	Provider          string         `json:"provider"`
	APIKey            string         `json:"apiKey"`
	BaseURL           string         `json:"baseUrl"`
	Model             string         `json:"model"`
	RequestOptions    map[string]any `json:"requestOptions"`
	SummaryLanguage   string         `json:"summaryLanguage"`
	AutoTranslate     bool           `json:"autoTranslate"`
	AutoSummary       bool           `json:"autoSummary"`
	EntryBriefEnabled bool           `json:"entryBriefEnabled"`
	RateLimit         int            `json:"rateLimit"`
	// TranslateChannel：旧的单值通道（兼容用，缺失时后端会从 TranslateChannels 推导）
	TranslateChannel string `json:"translateChannel"`
	// TranslateChannels：翻译通道轮询列表（插件通道，顺序即轮询顺序）；为空 = 翻译直接走模型
	TranslateChannels []string `json:"translateChannels"`
	// TranslationDisplayMode：译文展示方式 translated（仅译文，默认）| bilingual（双语对照）
	TranslationDisplayMode string `json:"translationDisplayMode"`
	// FallbackToModel：免费通道失败时是否自动切回模型
	FallbackToModel bool `json:"fallbackToModel"`
	// UseProxy：AI 调用是否走代理（含智能代理），默认 false（默认直连）
	UseProxy         *bool                      `json:"useProxy"`
	Providers        []service.AIProviderConfig `json:"providers"`
	ActiveProviderID string                     `json:"activeProviderId"`
	// 分场景模型覆盖（50 批 1.2）：空 = 跟随当前使用；provider:<id> / free（翻译/摘要）/ local（仅摘要）
	SceneTranslate  string `json:"sceneTranslate"`
	SceneSummary    string `json:"sceneSummary"`
	SceneAutomation string `json:"sceneAutomation"`
	// SceneQuality：质量打分场景覆盖（issue #12）。空 = 跟随当前使用。
	SceneQuality string `json:"sceneQuality"`
	// SceneRecommendProfile：推荐 · 画像生成场景（普通聊天补全）；空 = 跟随当前使用。
	SceneRecommendProfile string `json:"sceneRecommendProfile"`
	// SceneRecommendJudge：推荐 · 阅读判定场景（仅 TypeSafe）；空 = 不判定。
	SceneRecommendJudge string `json:"sceneRecommendJudge"`
	SceneEmbedding      string `json:"sceneEmbedding"`

	EmbeddingScopeDays     *int     `json:"embeddingScopeDays"`
	EmbeddingMaxEntries    *int     `json:"embeddingMaxEntries"`
	EmbeddingBatchSize     *int     `json:"embeddingBatchSize"`
	EmbeddingTextChars     *int     `json:"embeddingTextChars"`
	EmbeddingQueryPrefix   string   `json:"embeddingQueryPrefix"`
	EmbeddingDocPrefix     string   `json:"embeddingDocPrefix"`
	EmbeddingMinSimilarity *float64 `json:"embeddingMinSimilarity"`
	// QualityRescoreOnFullText：获取全文后是否重打分（issue #12 阶段三），默认 true。
	QualityRescoreOnFullText bool `json:"qualityRescoreOnFullText"`
}

type aiTestRequest struct {
	Provider       string         `json:"provider"`
	APIKey         string         `json:"apiKey"`
	BaseURL        string         `json:"baseUrl"`
	Model          string         `json:"model"`
	RequestOptions map[string]any `json:"requestOptions"`
}

type aiTestResponse struct {
	Success bool   `json:"success"`
	Message string `json:"message,omitempty"`
	Error   string `json:"error,omitempty"`
}

type generalSettingsResponse struct {
	// ExportDir 插件导出落盘目录（空 = 浏览器下载）
	ExportDir         string `json:"exportDir"`
	FallbackUserAgent string `json:"fallbackUserAgent"`
	AutoReadability   bool   `json:"autoReadability"`
	MarkReadOnScroll  bool   `json:"markReadOnScroll"`
	// 55-18：RSSHub 实例设置在插件里（GET/PUT /api/plugins/rsshub/settings），不再是通用字段。
}

type generalSettingsRequest struct {
	FallbackUserAgent string `json:"fallbackUserAgent"`
	// ExportDir 插件导出的落盘目录（空 = 浏览器下载）。宿主校验目录存在性。
	ExportDir        string `json:"exportDir"`
	AutoReadability  bool   `json:"autoReadability"`
	MarkReadOnScroll bool   `json:"markReadOnScroll"`
}

type networkSettingsResponse struct {
	Enabled  bool   `json:"enabled"`
	Type     string `json:"type"`
	Host     string `json:"host"`
	Port     int    `json:"port"`
	Username string `json:"username"`
	Password string `json:"password"`
	IPStack  string `json:"ipStack"`
	// Mode 全局代理模式（50 批 2.2）：proxy（默认/旧行为）| smart（先直连不通再代理 + 按域记忆）
	Mode string `json:"mode"`
}

type networkSettingsRequest struct {
	Enabled  bool   `json:"enabled"`
	Type     string `json:"type"`
	Host     string `json:"host"`
	Port     int    `json:"port"`
	Username string `json:"username"`
	Password string `json:"password"`
	IPStack  string `json:"ipStack"`
	// Mode 全局代理模式（50 批 2.2）：proxy（默认/旧行为）| smart（先直连不通再代理 + 按域记忆）
	Mode string `json:"mode"`
}

type networkTestRequest struct {
	Enabled  bool   `json:"enabled"`
	Type     string `json:"type"`
	Host     string `json:"host"`
	Port     int    `json:"port"`
	Username string `json:"username"`
	Password string `json:"password"`
	// 14 批：按来源试 —— 传了 feedId / folderId 就忽略上面的手填配置，
	// 改成「先解析这个来源实际生效的代理，再拿它去试连通性」。
	FeedID   string `json:"feedId,omitempty"`
	FolderID string `json:"folderId,omitempty"`
}

type networkTestResponse struct {
	Success bool   `json:"success"`
	Message string `json:"message,omitempty"`
	Error   string `json:"error,omitempty"`
}

type appearanceSettingsResponse struct {
	ContentTypes []string `json:"contentTypes"`
}

type appearanceSettingsRequest struct {
	ContentTypes []string `json:"contentTypes"`
}

// ---------- 21 批：界面设置整包 + 设置导出/导入 ----------

// uiThemePayload 主题三件套（与前端 useTheme 的三项一一对应）。
type uiThemePayload struct {
	Mode       string `json:"mode"`
	LightTheme string `json:"lightTheme"`
	DarkTheme  string `json:"darkTheme"`
}

// uiSettingsResponse 界面设置整包。
// ui / sidebarState 是**原样透传**的 JSON（后端不给前端字段建模，避免 DTO 少字段导致设置静默失效）。
type uiSettingsResponse struct {
	UI           json.RawMessage `json:"ui"`
	Theme        uiThemePayload  `json:"theme"`
	Lang         string          `json:"lang"`
	SidebarState json.RawMessage `json:"sidebarState"`
	ThemeLibrary json.RawMessage `json:"themeLibrary"`
	UpdatedAt    string          `json:"updatedAt,omitempty"`
	// Empty：服务端一条都没存过（前端据此把本地那份当基线推上来）
	Empty bool `json:"empty"`
}

// uiSettingsRequest 只写传进来的项：theme / lang / sidebarState / ui 各自独立，缺省即不动。
type uiSettingsRequest struct {
	UI           json.RawMessage `json:"ui"`
	Theme        *uiThemePayload `json:"theme"`
	Lang         string          `json:"lang"`
	SidebarState json.RawMessage `json:"sidebarState"`
	ThemeLibrary json.RawMessage `json:"themeLibrary"`
}

// settingsImportResponse 导入结果（imported = 实际写入的键数）。
type settingsImportResponse struct {
	Imported int `json:"imported"`
}

type SettingsHandler struct {
	service       service.SettingsService
	clientFactory *network.ClientFactory
	// proxySources 解析「某个来源实际用哪套代理」（14 批）：按来源试连通性要用
	proxySources service.ProxySourceService
}

// isPluginTranslateChannel：插件翻译通道引用 plugin:<pluginId>.<providerId>（直接复用 service/ai
// 的通道清单，避免两份硬编码漂移）；内置免 key 裸名不再被接受。
func isPluginTranslateChannel(channel string) bool {
	return ai.IsTranslateChannel(channel)
}

func isBaseURLRequiredForProvider(provider string) bool {
	return provider == "openai" || provider == "compatible"
}

func NewSettingsHandler(service service.SettingsService, clientFactory *network.ClientFactory, proxySources ...service.ProxySourceService) *SettingsHandler {
	handler := &SettingsHandler{service: service, clientFactory: clientFactory}
	if len(proxySources) > 0 {
		handler.proxySources = proxySources[0]
	}
	return handler
}

type deletedCountResponse struct {
	Deleted int64 `json:"deleted"`
}

// writeSettingsSaveError 把「字段值不合法」和「真出错了」分开。
//
// 以前保存接口一律 500：用户填了个没协议头的地址（例如 `api.day.app/xxx`）时，
// 界面只会显示「保存失败/内部错误」，看不出到底哪里不对。校验本来就在 service 里做了
// （返回 ErrInvalid），这里把它翻成 400 + 一句可执行的提示。
func writeSettingsSaveError(c echo.Context, err error, action string) error {
	if errors.Is(err, service.ErrInvalid) {
		return c.JSON(http.StatusBadRequest, errorResponse{
			Error: "invalid settings value: check the provided fields (URLs must start with http:// or https://)",
		})
	}
	logger.Error("settings save failed", "module", "handler", "action", action, "resource", "settings", "result", "failed", "error", err)
	return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to save settings"})
}

func (h *SettingsHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/settings/ai", h.GetAISettings)
	g.PUT("/settings/ai", h.UpdateAISettings)
	g.POST("/settings/ai/test", h.TestAI)
	g.POST("/settings/ai/models", h.ListAIModels)
	g.GET("/settings/general", h.GetGeneralSettings)
	g.PUT("/settings/general", h.UpdateGeneralSettings)
	// 拉取（11-20）：定时频率 / 全局并发 / 同主机并发 / 单源超时
	g.GET("/settings/fetch", h.GetFetchSettings)
	g.PUT("/settings/fetch", h.UpdateFetchSettings)
	// 缓存清理（1123）：已读文章保留期 / 墓碑保留期（天，0 有特殊语义）
	g.GET("/settings/cache", h.GetCacheSettings)
	g.PUT("/settings/cache", h.UpdateCacheSettings)
	g.GET("/settings/network", h.GetNetworkSettings)
	g.PUT("/settings/network", h.UpdateNetworkSettings)
	g.POST("/settings/network/test", h.TestNetworkProxy)
	g.GET("/settings/appearance", h.GetAppearanceSettings)
	g.PUT("/settings/appearance", h.UpdateAppearanceSettings)
	// 推荐视图设置（迁移 95）：主题/订阅档位、探索槽、新源试用、回访槽、高产源上限、会话稳定时长。
	g.GET("/settings/recommend", h.GetRecommendPreferences)
	g.PUT("/settings/recommend", h.UpdateRecommendPreferences)
	// 界面设置整包（21 批）：跨设备/换浏览器/清缓存都不丢
	g.GET("/settings/ui", h.GetUISettings)
	g.PUT("/settings/ui", h.UpdateUISettings)
	// 设置导出/导入（21 批）：凭证类不导出，导入只认白名单键
	g.GET("/settings/export", h.ExportSettings)
	g.POST("/settings/import", h.ImportSettings)
	g.DELETE("/settings/anubis-cookies", h.ClearAnubisCookies)
}

// GetAISettings returns the AI configuration.
// @Summary Get AI settings
// @Description Get the AI provider configuration with masked API keys
// @Tags settings
// @Produce json
// @Success 200 {object} aiSettingsResponse
// @Failure 500 {object} errorResponse
// @Router /settings/ai [get]
func (h *SettingsHandler) GetAISettings(c echo.Context) error {
	settings, err := h.service.GetAISettings(c.Request().Context())
	if err != nil {
		logger.Error("ai settings get failed", "module", "handler", "action", "list", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to get settings"})
	}

	return c.JSON(http.StatusOK, aiSettingsResponse{
		Provider:               settings.Provider,
		APIKey:                 settings.APIKey,
		BaseURL:                settings.BaseURL,
		Model:                  settings.Model,
		RequestOptions:         settings.RequestOptions,
		SummaryLanguage:        settings.SummaryLanguage,
		AutoTranslate:          settings.AutoTranslate,
		AutoSummary:            settings.AutoSummary,
		EntryBriefEnabled:      settings.EntryBriefEnabled,
		RateLimit:              settings.RateLimit,
		TranslateChannel:       settings.TranslateChannel,
		TranslateChannels:      settings.TranslateChannels,
		TranslationDisplayMode: settings.TranslationDisplayMode,
		FallbackToModel:        settings.FallbackToModel,
		UseProxy:               settings.UseProxy,

		Providers:        settings.Providers,
		ActiveProviderID: settings.ActiveProviderID,

		SceneTranslate:        settings.SceneTranslate,
		SceneSummary:          settings.SceneSummary,
		SceneAutomation:       settings.SceneAutomation,
		SceneQuality:          settings.SceneQuality,
		SceneRecommendProfile: settings.SceneRecommendProfile,
		SceneRecommendJudge:   settings.SceneRecommendJudge,
		SceneEmbedding:        settings.SceneEmbedding,

		EmbeddingScopeDays:     settings.EmbeddingScopeDays,
		EmbeddingMaxEntries:    settings.EmbeddingMaxEntries,
		EmbeddingBatchSize:     settings.EmbeddingBatchSize,
		EmbeddingTextChars:     settings.EmbeddingTextChars,
		EmbeddingQueryPrefix:   settings.EmbeddingQueryPrefix,
		EmbeddingDocPrefix:     settings.EmbeddingDocPrefix,
		EmbeddingMinSimilarity: settings.EmbeddingMinSimilarity,

		QualityRescoreOnFullText: settings.QualityRescoreOnFullText,
	})
}

// UpdateAISettings updates the AI configuration.
// @Summary Update AI settings
// @Description Update the AI provider configuration. Empty apiKey keeps existing key.
// @Tags settings
// @Accept json
// @Produce json
// @Param settings body aiSettingsRequest true "AI settings"
// @Success 200 {object} aiSettingsResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /settings/ai [put]
func (h *SettingsHandler) UpdateAISettings(c echo.Context) error {
	var req aiSettingsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	// 选了插件翻译通道时，provider / model 都不是必填：
	// 翻译能用，摘要才需要模型。前端表单里的 provider 默认就是 openai（`settings_service.go`
	// 的默认值）且总是随包提交，所以这里**只看翻译通道**，不再要求 provider/model 同时为空
	// —— 原来的写法在前端永远不成立，表现成「选了免费翻译也存不上」（用户 2026-10-12 报 47-3）。
	// 51 批 A6：providers 剥掉占位后为空（用户删到 0 张，或零提供商态的整页快照）同样放行
	// —— 「没有提供商」就没有「当前使用」，model 必然为空，拦它等于删不掉最后一张卡。
	realProviderCount := 0
	for _, p := range req.Providers {
		if !p.Placeholder {
			realProviderCount++
		}
	}
	hasFreeChannels := isPluginTranslateChannel(req.TranslateChannel)
	for _, c := range req.TranslateChannels {
		if isPluginTranslateChannel(c) {
			hasFreeChannels = true
			break
		}
	}
	if !hasFreeChannels && realProviderCount > 0 {
		if req.Provider == "" {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "provider is required"})
		}
		if req.Model == "" {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "model is required"})
		}
		if isBaseURLRequiredForProvider(req.Provider) && req.BaseURL == "" {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "baseUrl is required"})
		}
	}

	// useProxy 用 *bool：请求没带这个字段（部分 PUT）时保留数据库现值，避免误改代理开关。
	useProxy := false
	if req.UseProxy != nil {
		useProxy = *req.UseProxy
	} else if cur, err := h.service.GetAISettings(c.Request().Context()); err == nil && cur != nil {
		useProxy = cur.UseProxy
	}

	settings := &service.AISettings{
		EmbeddingScopeDays:        intPtrValue(req.EmbeddingScopeDays),
		EmbeddingMaxEntries:       intPtrValue(req.EmbeddingMaxEntries),
		EmbeddingBatchSize:        intPtrValue(req.EmbeddingBatchSize),
		EmbeddingTextChars:        intPtrValue(req.EmbeddingTextChars),
		EmbeddingMinSimilarity:    floatPtrValue(req.EmbeddingMinSimilarity),
		Provider:                  req.Provider,
		APIKey:                    req.APIKey,
		BaseURL:                   req.BaseURL,
		Model:                     req.Model,
		RequestOptions:            req.RequestOptions,
		SummaryLanguage:           req.SummaryLanguage,
		AutoTranslate:             req.AutoTranslate,
		AutoSummary:               req.AutoSummary,
		EntryBriefEnabled:         req.EntryBriefEnabled,
		RateLimit:                 req.RateLimit,
		TranslateChannel:          req.TranslateChannel,
		TranslateChannels:         req.TranslateChannels,
		TranslationDisplayMode:    req.TranslationDisplayMode,
		SceneTranslate:            req.SceneTranslate,
		SceneSummary:              req.SceneSummary,
		SceneAutomation:           req.SceneAutomation,
		SceneQuality:              req.SceneQuality,
		SceneRecommendProfile:     req.SceneRecommendProfile,
		SceneRecommendJudge:       req.SceneRecommendJudge,
		SceneEmbedding:            req.SceneEmbedding,
		EmbeddingScopeDaysSet:     req.EmbeddingScopeDays != nil,
		EmbeddingMaxEntriesSet:    req.EmbeddingMaxEntries != nil,
		EmbeddingBatchSizeSet:     req.EmbeddingBatchSize != nil,
		EmbeddingTextCharsSet:     req.EmbeddingTextChars != nil,
		EmbeddingMinSimilaritySet: req.EmbeddingMinSimilarity != nil,
		EmbeddingQueryPrefix:      req.EmbeddingQueryPrefix,
		EmbeddingDocPrefix:        req.EmbeddingDocPrefix,
		QualityRescoreOnFullText:  req.QualityRescoreOnFullText,
		FallbackToModel:           req.FallbackToModel,
		UseProxy:                  useProxy,

		Providers:        req.Providers,
		ActiveProviderID: req.ActiveProviderID,
	}

	if err := h.service.SetAISettings(c.Request().Context(), settings); err != nil {
		return writeSettingsSaveError(c, err, "update")
	}

	logger.Info("ai settings updated", "module", "handler", "action", "update", "resource", "settings", "result", "ok", "provider", req.Provider)
	// Return updated settings (with masked keys)
	return h.GetAISettings(c)
}

// TestAI tests the AI connection.
// @Summary Test AI connection
// @Description Test the AI provider connection with a "Hello world" message
// @Tags settings
// @Accept json
// @Produce json
// @Param config body aiTestRequest true "AI test configuration"
// @Success 200 {object} aiTestResponse
// @Failure 400 {object} errorResponse
// @Router /settings/ai/test [post]
func (h *SettingsHandler) TestAI(c echo.Context) error {
	var req aiTestRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	if req.Provider == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "provider is required"})
	}
	if req.Model == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "model is required"})
	}
	if isBaseURLRequiredForProvider(req.Provider) && req.BaseURL == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "baseUrl is required"})
	}
	response, err := h.service.TestAI(c.Request().Context(), req.Provider, req.APIKey, req.BaseURL, req.Model, req.RequestOptions)
	if err != nil {
		logger.Warn("ai settings test failed", "module", "handler", "action", "test", "resource", "settings", "result", "failed", "provider", req.Provider, "error", err)
		return c.JSON(http.StatusOK, aiTestResponse{
			Success: false,
			Error:   err.Error(),
		})
	}

	logger.Info("ai settings test ok", "module", "handler", "action", "test", "resource", "settings", "result", "ok", "provider", req.Provider)
	return c.JSON(http.StatusOK, aiTestResponse{
		Success: true,
		Message: response,
	})
}

type aiModelsRequest struct {
	Provider string `json:"provider"`
	APIKey   string `json:"apiKey"`
	BaseURL  string `json:"baseUrl"`
}

type aiModelsResponse struct {
	Models []string `json:"models"`
}

// ListAIModels 查询提供商可用模型（用于设置页的「探测模型」）。
//
// @Summary List provider models
// @Description Fetch the model list from an OpenAI-compatible / Anthropic endpoint
// @Tags settings
// @Accept json
// @Produce json
// @Param config body aiModelsRequest true "Provider credentials"
// @Success 200 {object} aiModelsResponse
// @Failure 400 {object} errorResponse
// @Router /settings/ai/models [post]
func (h *SettingsHandler) ListAIModels(c echo.Context) error {
	var req aiModelsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	if req.Provider == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "provider is required"})
	}

	models, err := h.service.ListAIModels(c.Request().Context(), req.Provider, req.APIKey, req.BaseURL)
	if err != nil {
		logger.Warn("ai models probe failed", "module", "handler", "action", "list", "resource", "settings", "result", "failed", "provider", req.Provider, "error", err)
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	}

	logger.Info("ai models probed", "module", "handler", "action", "list", "resource", "settings", "result", "ok", "provider", req.Provider, "count", len(models))
	return c.JSON(http.StatusOK, aiModelsResponse{Models: models})
}

// GetGeneralSettings returns the general settings.
// @Summary Get general settings
// @Description Get general application settings including fallback user agent, auto readability, and mark-read-on-scroll
// @Tags settings
// @Produce json
// @Success 200 {object} generalSettingsResponse
// @Failure 500 {object} errorResponse
// @Router /settings/general [get]
func (h *SettingsHandler) GetGeneralSettings(c echo.Context) error {
	settings, err := h.service.GetGeneralSettings(c.Request().Context())
	if err != nil {
		logger.Error("general settings get failed", "module", "handler", "action", "list", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to get settings"})
	}

	return c.JSON(http.StatusOK, generalSettingsResponse{
		FallbackUserAgent: settings.FallbackUserAgent,
		ExportDir:         settings.ExportDir,
		AutoReadability:   settings.AutoReadability,
		MarkReadOnScroll:  settings.MarkReadOnScroll,
	})
}

// UpdateGeneralSettings updates the general settings.
// @Summary Update general settings
// @Description Update general application settings
// @Tags settings
// @Accept json
// @Produce json
// @Param settings body generalSettingsRequest true "General settings"
// @Success 200 {object} generalSettingsResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /settings/general [put]
func (h *SettingsHandler) UpdateGeneralSettings(c echo.Context) error {
	var req generalSettingsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	settings := &service.GeneralSettings{
		FallbackUserAgent: req.FallbackUserAgent,
		ExportDir:         req.ExportDir,
		AutoReadability:   req.AutoReadability,
		MarkReadOnScroll:  req.MarkReadOnScroll,
	}

	if err := h.service.SetGeneralSettings(c.Request().Context(), settings); err != nil {
		// 导出目录非法是「用户填错」，不是服务器故障：原话回给界面
		if errors.Is(err, service.ErrInvalidExportDir) {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
		}
		return writeSettingsSaveError(c, err, "update")
	}

	logger.Info("general settings updated", "module", "handler", "action", "update", "resource", "settings", "result", "ok")
	return h.GetGeneralSettings(c)
}

// fetchSettingsResponse 拉取设置（11-20）。
type fetchSettingsResponse struct {
	IntervalMinutes    int `json:"intervalMinutes"`
	Concurrency        int `json:"concurrency"`
	PerHostConcurrency int `json:"perHostConcurrency"`
	TimeoutSeconds     int `json:"timeoutSeconds"`
}

// GetFetchSettings 读拉取设置（未配置的字段为默认值）。
// @Summary Get fetch settings
// @Description Refresh interval / concurrency / timeout. Values take effect on the next round.
// @Tags settings
// @Produce json
// @Success 200 {object} fetchSettingsResponse
// @Failure 500 {object} errorResponse
// @Router /settings/fetch [get]
func (h *SettingsHandler) GetFetchSettings(c echo.Context) error {
	settings, err := h.service.GetFetchSettings(c.Request().Context())
	if err != nil {
		logger.Error("fetch settings get failed", "module", "handler", "action", "list", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to get settings"})
	}
	return c.JSON(http.StatusOK, fetchSettingsResponse{
		IntervalMinutes:    settings.IntervalMinutes,
		Concurrency:        settings.Concurrency,
		PerHostConcurrency: settings.PerHostConcurrency,
		TimeoutSeconds:     settings.TimeoutSeconds,
	})
}

// UpdateFetchSettings 改拉取设置：只写传进来的字段（>0），越界会被夹到合法区间。
// @Summary Update fetch settings
// @Description Partial update: only fields > 0 are written. Applies from the next refresh round.
// @Tags settings
// @Accept json
// @Produce json
// @Param settings body fetchSettingsResponse true "Fetch settings"
// @Success 200 {object} fetchSettingsResponse
// @Failure 400 {object} errorResponse
// @Router /settings/fetch [put]
func (h *SettingsHandler) UpdateFetchSettings(c echo.Context) error {
	var req fetchSettingsResponse
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	if err := h.service.SetFetchSettings(c.Request().Context(), &service.FetchSettings{
		IntervalMinutes:    req.IntervalMinutes,
		Concurrency:        req.Concurrency,
		PerHostConcurrency: req.PerHostConcurrency,
		TimeoutSeconds:     req.TimeoutSeconds,
	}); err != nil {
		return writeSettingsSaveError(c, err, "update")
	}
	logger.Info("fetch settings updated", "module", "handler", "action", "update", "resource", "settings", "result", "ok")
	return h.GetFetchSettings(c)
}

// cacheSettingsResponse 缓存清理设置（1123）。
type cacheSettingsResponse struct {
	EntryRetentionDays     int `json:"entryRetentionDays"`
	TombstoneRetentionDays int `json:"tombstoneRetentionDays"`
}

// cacheSettingsRequest 写缓存清理设置的请求体：用指针区分「没传」与「显式传 0」。
type cacheSettingsRequest struct {
	EntryRetentionDays     *int `json:"entryRetentionDays"`
	TombstoneRetentionDays *int `json:"tombstoneRetentionDays"`
}

// GetCacheSettings 读缓存清理设置（未配置的字段为默认值 30/180）。
// @Summary Get cache cleanup settings
// @Description Retention windows for clearing article cache. entryRetentionDays: only delete read+unstarred entries idle longer than this, 0 = clear all. tombstoneRetentionDays: keep purged-article tombstones this long, 0 = keep forever. Default 30 / 180.
// @Tags settings
// @Produce json
// @Success 200 {object} cacheSettingsResponse
// @Failure 500 {object} errorResponse
// @Router /settings/cache [get]
func (h *SettingsHandler) GetCacheSettings(c echo.Context) error {
	settings, err := h.service.GetCacheSettings(c.Request().Context())
	if err != nil {
		logger.Error("cache settings get failed", "module", "handler", "action", "list", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to get settings"})
	}
	return c.JSON(http.StatusOK, cacheSettingsResponse{
		EntryRetentionDays:     settings.EntryRetentionDays,
		TombstoneRetentionDays: settings.TombstoneRetentionDays,
	})
}

// UpdateCacheSettings 改缓存清理设置：显式传 0 表示「全部清理 / 永久保留」，没传的字段保持原值。
// @Summary Update cache cleanup settings
// @Description Partial update. Explicit 0 is valid: entry 0 = clear all, tombstone 0 = keep forever. Out-of-range values are clamped (entry 0..3650, tombstone 0..36500).
// @Tags settings
// @Accept json
// @Produce json
// @Param settings body cacheSettingsRequest true "Cache settings"
// @Success 200 {object} cacheSettingsResponse
// @Failure 400 {object} errorResponse
// @Router /settings/cache [put]
func (h *SettingsHandler) UpdateCacheSettings(c echo.Context) error {
	var req cacheSettingsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	current, err := h.service.GetCacheSettings(c.Request().Context())
	if err != nil {
		return writeSettingsSaveError(c, err, "update")
	}
	next := *current
	if req.EntryRetentionDays != nil {
		next.EntryRetentionDays = *req.EntryRetentionDays
	}
	if req.TombstoneRetentionDays != nil {
		next.TombstoneRetentionDays = *req.TombstoneRetentionDays
	}
	if err := h.service.SetCacheSettings(c.Request().Context(), &next); err != nil {
		return writeSettingsSaveError(c, err, "update")
	}
	logger.Info("cache settings updated", "module", "handler", "action", "update", "resource", "settings", "result", "ok")
	return h.GetCacheSettings(c)
}

// ClearAnubisCookies deletes all Anubis cookies from settings.
// @Summary Clear Anubis cookies
// @Description Delete all Anubis challenge cookies used for bypassing protection
// @Tags settings
// @Produce json
// @Success 200 {object} deletedCountResponse
// @Failure 500 {object} errorResponse
// @Router /settings/anubis-cookies [delete]
func (h *SettingsHandler) ClearAnubisCookies(c echo.Context) error {
	deleted, err := h.service.ClearAnubisCookies(c.Request().Context())
	if err != nil {
		logger.Error("anubis cookies clear failed", "module", "handler", "action", "clear", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}

	logger.Info("anubis cookies cleared", "module", "handler", "action", "clear", "resource", "settings", "result", "ok", "count", deleted)
	return c.JSON(http.StatusOK, deletedCountResponse{Deleted: deleted})
}

// GetNetworkSettings returns the network proxy configuration.
// @Summary Get network settings
// @Description Get the network proxy configuration with masked password
// @Tags settings
// @Produce json
// @Success 200 {object} networkSettingsResponse
// @Failure 500 {object} errorResponse
// @Router /settings/network [get]
func (h *SettingsHandler) GetNetworkSettings(c echo.Context) error {
	settings, err := h.service.GetNetworkSettings(c.Request().Context())
	if err != nil {
		logger.Error("network settings get failed", "module", "handler", "action", "list", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to get settings"})
	}

	return c.JSON(http.StatusOK, networkSettingsResponse{
		Enabled:  settings.Enabled,
		Type:     settings.Type,
		Host:     settings.Host,
		Port:     settings.Port,
		Username: settings.Username,
		Password: settings.Password,
		IPStack:  settings.IPStack,
		Mode:     settings.Mode,
	})
}

// UpdateNetworkSettings updates the network proxy configuration.
// @Summary Update network settings
// @Description Update the network proxy configuration. Empty password keeps existing password.
// @Tags settings
// @Accept json
// @Produce json
// @Param settings body networkSettingsRequest true "Network settings"
// @Success 200 {object} networkSettingsResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /settings/network [put]
func (h *SettingsHandler) UpdateNetworkSettings(c echo.Context) error {
	var req networkSettingsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	settings := &service.NetworkSettings{
		Enabled:  req.Enabled,
		Type:     req.Type,
		Host:     req.Host,
		Port:     req.Port,
		Username: req.Username,
		Password: req.Password,
		IPStack:  req.IPStack,
		Mode:     req.Mode,
	}

	if err := h.service.SetNetworkSettings(c.Request().Context(), settings); err != nil {
		return writeSettingsSaveError(c, err, "update")
	}

	logger.Info("network settings updated", "module", "handler", "action", "update", "resource", "settings", "result", "ok", "enabled", req.Enabled, "type", req.Type)
	return h.GetNetworkSettings(c)
}

// GetAppearanceSettings returns the appearance settings.
// @Summary Get appearance settings
// @Description Get appearance settings including visible content types
// @Tags settings
// @Produce json
// @Success 200 {object} appearanceSettingsResponse
// @Failure 500 {object} errorResponse
// @Router /settings/appearance [get]
func (h *SettingsHandler) GetAppearanceSettings(c echo.Context) error {
	settings, err := h.service.GetAppearanceSettings(c.Request().Context())
	if err != nil {
		logger.Error("appearance settings get failed", "module", "handler", "action", "list", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to get settings"})
	}

	return c.JSON(http.StatusOK, appearanceSettingsResponse{ContentTypes: settings.ContentTypes})
}

// UpdateAppearanceSettings updates the appearance settings.
// @Summary Update appearance settings
// @Description Update appearance settings including visible content types
// @Tags settings
// @Accept json
// @Produce json
// @Param settings body appearanceSettingsRequest true "Appearance settings"
// @Success 200 {object} appearanceSettingsResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /settings/appearance [put]
func (h *SettingsHandler) UpdateAppearanceSettings(c echo.Context) error {
	var req appearanceSettingsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	settings := &service.AppearanceSettings{ContentTypes: req.ContentTypes}
	if err := h.service.SetAppearanceSettings(c.Request().Context(), settings); err != nil {
		logger.Error("appearance settings update failed", "module", "handler", "action", "update", "resource", "settings", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}

	logger.Info("appearance settings updated", "module", "handler", "action", "update", "resource", "settings", "result", "ok")
	return h.GetAppearanceSettings(c)
}

// TestNetworkProxy tests the network proxy connection.
// @Summary Test network proxy
// @Description Test the network proxy connection by accessing https://captive.apple.com/
// @Tags settings
// @Accept json
// @Produce json
// @Param config body networkTestRequest true "Network test configuration"
// @Success 200 {object} networkTestResponse
// @Failure 400 {object} errorResponse
// @Router /settings/network/test [post]
func (h *SettingsHandler) TestNetworkProxy(c echo.Context) error {
	var req networkTestRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	// 14 批：按来源试 —— 先解析这个来源实际生效的代理，再拿它去试。
	// 这样测试按钮回答的是「这个订阅/文件夹现在到底走不走代理」，而不是手填的那份配置。
	if req.FeedID != "" || req.FolderID != "" {
		return h.testProxyForSource(c, req)
	}

	if !req.Enabled {
		return c.JSON(http.StatusOK, networkTestResponse{
			Success: true,
			Message: "Proxy is disabled, direct connection will be used",
		})
	}

	if req.Host == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "host is required"})
	}
	if req.Port <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "valid port is required"})
	}

	// Build proxy URL from request
	proxyType := req.Type
	if proxyType == "" {
		proxyType = "http"
	}
	var proxyURL string
	if req.Username != "" && req.Password != "" {
		proxyURL = proxyType + "://" + req.Username + ":" + req.Password + "@" + req.Host + ":" + itoa(req.Port)
	} else {
		proxyURL = proxyType + "://" + req.Host + ":" + itoa(req.Port)
	}

	// Test proxy connection using https://captive.apple.com/
	const testURL = "https://captive.apple.com/"
	err := h.clientFactory.TestProxyWithConfig(c.Request().Context(), proxyURL, testURL)
	if err != nil {
		logger.Warn("network proxy test failed", "module", "handler", "action", "test", "resource", "settings", "result", "failed", "type", proxyType, "host", req.Host, "error", err)
		return c.JSON(http.StatusOK, networkTestResponse{
			Success: false,
			Error:   err.Error(),
		})
	}

	logger.Info("network proxy test ok", "module", "handler", "action", "test", "resource", "settings", "result", "ok", "type", proxyType, "host", req.Host)
	return c.JSON(http.StatusOK, networkTestResponse{
		Success: true,
		Message: "Proxy connection successful",
	})
}

// testProxyForSource 按来源试连通性（14 批）：先解析这个来源**实际生效**的代理，再拿它去试。
// 直连的来源直接回「当前直连」——这也是用户能看到「这个订阅到底走不走代理」的入口。
func (h *SettingsHandler) testProxyForSource(c echo.Context, req networkTestRequest) error {
	if h.proxySources == nil {
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "proxy resolver unavailable"})
	}
	ctx := c.Request().Context()

	var (
		effective service.ProxyEffective
		sourceID  int64
		err       error
	)
	if req.FeedID != "" {
		sourceID, err = strconv.ParseInt(req.FeedID, 10, 64)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid feed id"})
		}
		effective = h.proxySources.ResolveForFeedID(ctx, sourceID)
	} else {
		sourceID, err = strconv.ParseInt(req.FolderID, 10, 64)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid folder id"})
		}
		effective = h.proxySources.ResolveForFolder(ctx, sourceID)
	}

	if effective.Mode != "proxy" || effective.URL == "" {
		return c.JSON(http.StatusOK, networkTestResponse{
			Success: true,
			Message: "This source uses a direct connection (no proxy)",
		})
	}

	const testURL = "https://captive.apple.com/"
	if err := h.clientFactory.TestProxyWithConfig(ctx, effective.URL, testURL); err != nil {
		// 只记来源与档位：代理地址可能含密码
		logger.Warn("network proxy source test failed", "module", "handler", "action", "test", "resource", "proxy", "result", "failed", "source", effective.Source, "source_id", sourceID, "error", err)
		return c.JSON(http.StatusOK, networkTestResponse{Success: false, Error: err.Error()})
	}

	logger.Info("network proxy source test ok", "module", "handler", "action", "test", "resource", "proxy", "result", "ok", "source", effective.Source, "source_id", sourceID)
	return c.JSON(http.StatusOK, networkTestResponse{
		Success: true,
		Message: "Proxy connection successful",
	})
}

// GetUISettings 读界面设置整包（21 批）。
// @Summary Get UI settings
// @Description Get the UI settings package (shared fields + per-device sizes)
// @Tags settings
// @Produce json
// @Success 200 {object} uiSettingsResponse
// @Failure 500 {object} errorResponse
// @Router /settings/ui [get]
func (h *SettingsHandler) GetUISettings(c echo.Context) error {
	settings, err := h.service.GetUISettings(c.Request().Context())
	if err != nil {
		logger.Error("ui settings get failed", "module", "handler", "action", "list", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to get settings"})
	}

	return c.JSON(http.StatusOK, uiSettingsToResponse(settings))
}

// UpdateUISettings 写界面设置整包（只写传进来的项）。
// @Summary Update UI settings
// @Description Update the UI settings package; omitted fields are left untouched
// @Tags settings
// @Accept json
// @Produce json
// @Param settings body uiSettingsRequest true "UI settings"
// @Success 200 {object} uiSettingsResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /settings/ui [put]
func (h *SettingsHandler) UpdateUISettings(c echo.Context) error {
	var req uiSettingsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	payload := &service.UISettings{
		UI:           req.UI,
		Lang:         req.Lang,
		SidebarState: req.SidebarState,
		ThemeLibrary: req.ThemeLibrary,
	}
	if req.Theme != nil {
		payload.Theme = service.UIThemeSettings{
			Mode:       req.Theme.Mode,
			LightTheme: req.Theme.LightTheme,
			DarkTheme:  req.Theme.DarkTheme,
		}
	}

	if err := h.service.SetUISettings(c.Request().Context(), payload); err != nil {
		if errors.Is(err, service.ErrInvalid) {
			// 这里不走 writeSettingsSaveError：那句话是给「URL 字段」写的，界面设置的错因不一样
			return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
		}
		logger.Error("ui settings save failed", "module", "handler", "action", "update", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to save settings"})
	}

	logger.Info("ui settings updated", "module", "handler", "action", "update", "resource", "settings", "result", "ok")
	return h.GetUISettings(c)
}

// ExportSettings 导出设置（凭证类排除，排除的键名写在文件里）。
// @Summary Export settings
// @Description Export settings as a readable JSON file; credential keys are excluded
// @Tags settings
// @Produce json
// @Success 200 {object} service.SettingsExport
// @Failure 500 {object} errorResponse
// @Router /settings/export [get]
func (h *SettingsHandler) ExportSettings(c echo.Context) error {
	payload, err := h.service.ExportSettings(c.Request().Context())
	if err != nil {
		logger.Error("settings export failed", "module", "handler", "action", "export", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to export settings"})
	}

	logger.Info("settings exported", "module", "handler", "action", "export", "resource", "settings", "result", "ok", "count", len(payload.Settings))
	// 直接命中这个地址时会存成文件（凭这个头），前端也用它做「导出文件名」
	c.Response().Header().Set("Content-Disposition", `attachment; filename="krss-settings.json"`)
	return c.JSON(http.StatusOK, payload)
}

// ImportSettings 导入设置：只接受白名单键，整体覆盖。
// @Summary Import settings
// @Description Import settings from a previously exported file; unknown keys are rejected
// @Tags settings
// @Accept json
// @Produce json
// @Param settings body service.SettingsExport true "Settings export payload"
// @Success 200 {object} settingsImportResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /settings/import [post]
func (h *SettingsHandler) ImportSettings(c echo.Context) error {
	var payload service.SettingsExport
	if err := c.Bind(&payload); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	if err := h.service.ImportSettings(c.Request().Context(), &payload); err != nil {
		switch {
		case errors.Is(err, service.ErrUnknownSettingKey):
			// 把「到底哪个键不认」说出来，别让用户猜
			return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
		case errors.Is(err, service.ErrInvalid):
			return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
		default:
			logger.Error("settings import failed", "module", "handler", "action", "import", "resource", "settings", "result", "failed", "error", err)
			return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to import settings"})
		}
	}

	logger.Info("settings imported", "module", "handler", "action", "import", "resource", "settings", "result", "ok", "count", len(payload.Settings))
	return c.JSON(http.StatusOK, settingsImportResponse{Imported: len(payload.Settings)})
}

func uiSettingsToResponse(settings *service.UISettings) uiSettingsResponse {
	if settings == nil {
		return uiSettingsResponse{UI: json.RawMessage("{}"), SidebarState: json.RawMessage("{}"), ThemeLibrary: json.RawMessage("{}"), Empty: true}
	}

	resp := uiSettingsResponse{
		UI:           settings.UI,
		Lang:         settings.Lang,
		SidebarState: settings.SidebarState,
		ThemeLibrary: settings.ThemeLibrary,
		Empty:        settings.Empty,
		Theme: uiThemePayload{
			Mode:       settings.Theme.Mode,
			LightTheme: settings.Theme.LightTheme,
			DarkTheme:  settings.Theme.DarkTheme,
		},
	}
	if !settings.UpdatedAt.IsZero() {
		resp.UpdatedAt = settings.UpdatedAt.UTC().Format(time.RFC3339)
	}
	if len(resp.UI) == 0 {
		resp.UI = json.RawMessage("{}")
	}
	if len(resp.SidebarState) == 0 {
		resp.SidebarState = json.RawMessage("{}")
	}
	if len(resp.ThemeLibrary) == 0 {
		resp.ThemeLibrary = json.RawMessage("{}")
	}
	return resp
}

func itoa(i int) string {
	return strconv.Itoa(i)
}

func intPtrValue(v *int) int {
	if v == nil {
		return 0
	}
	return *v
}

func floatPtrValue(v *float64) float64 {
	if v == nil {
		return 0
	}
	return *v
}

type recommendPreferencesRequest struct {
	TopicLevels         map[string]string `json:"topicLevels"`
	FeedLevels          map[string]string `json:"feedLevels"`
	AuthorLevels        map[string]string `json:"authorLevels"`
	DailySourceCap      *int              `json:"dailySourceCap"`
	ExplorationEnabled  *bool             `json:"explorationEnabled"`
	NewSourceEnabled    *bool             `json:"newSourceEnabled"`
	RevisitEnabled      *bool             `json:"revisitEnabled"`
	SessionStableMinute *int              `json:"sessionStableMinutes"`
	ExplorationLevel    *string           `json:"explorationLevel"`
}

// GetRecommendPreferences 返回推荐设置（未配置时返回默认值）。
func (h *SettingsHandler) GetRecommendPreferences(c echo.Context) error {
	prefs, err := h.service.GetRecommendPreferences(c.Request().Context())
	if err != nil {
		logger.Error("recommend preferences get failed", "module", "handler", "action", "get", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to get recommend preferences"})
	}
	return c.JSON(http.StatusOK, prefs)
}

// UpdateRecommendPreferences 校验并保存推荐设置；未传的字段保留当前已保存值（首次配置时用默认值）。
func (h *SettingsHandler) UpdateRecommendPreferences(c echo.Context) error {
	var req recommendPreferencesRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}
	current, err := h.service.GetRecommendPreferences(c.Request().Context())
	if err != nil {
		logger.Error("recommend preferences get failed", "module", "handler", "action", "update", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to get recommend preferences"})
	}
	prefs := &service.RecommendPreferences{
		TopicLevels:         map[string]string{},
		FeedLevels:          map[string]string{},
		AuthorLevels:        map[string]string{},
		DailySourceCap:      5,
		ExplorationEnabled:  true,
		NewSourceEnabled:    true,
		RevisitEnabled:      true,
		SessionStableMinute: 30,
		ExplorationLevel:    service.ExplorationLevelStandard,
	}
	if current != nil {
		for k, v := range current.TopicLevels {
			prefs.TopicLevels[k] = v
		}
		for k, v := range current.FeedLevels {
			prefs.FeedLevels[k] = v
		}
		for k, v := range current.AuthorLevels {
			prefs.AuthorLevels[k] = v
		}
		prefs.DailySourceCap = current.DailySourceCap
		prefs.ExplorationEnabled = current.ExplorationEnabled
		prefs.NewSourceEnabled = current.NewSourceEnabled
		prefs.RevisitEnabled = current.RevisitEnabled
		prefs.SessionStableMinute = current.SessionStableMinute
		prefs.ExplorationLevel = current.ExplorationLevel
	}
	if req.TopicLevels != nil {
		prefs.TopicLevels = req.TopicLevels
	}
	if req.FeedLevels != nil {
		prefs.FeedLevels = req.FeedLevels
	}
	if req.AuthorLevels != nil {
		prefs.AuthorLevels = req.AuthorLevels
	}
	if req.DailySourceCap != nil {
		prefs.DailySourceCap = *req.DailySourceCap
	}
	if req.ExplorationEnabled != nil {
		prefs.ExplorationEnabled = *req.ExplorationEnabled
	}
	if req.NewSourceEnabled != nil {
		prefs.NewSourceEnabled = *req.NewSourceEnabled
	}
	if req.RevisitEnabled != nil {
		prefs.RevisitEnabled = *req.RevisitEnabled
	}
	if req.SessionStableMinute != nil {
		prefs.SessionStableMinute = *req.SessionStableMinute
	}
	if req.ExplorationLevel != nil && strings.TrimSpace(*req.ExplorationLevel) != "" {
		prefs.ExplorationLevel = *req.ExplorationLevel
	}
	if err := h.service.SetRecommendPreferences(c.Request().Context(), prefs); err != nil {
		if errors.Is(err, service.ErrInvalid) {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
		}
		logger.Error("recommend preferences update failed", "module", "handler", "action", "update", "resource", "settings", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to update recommend preferences"})
	}
	saved, err := h.service.GetRecommendPreferences(c.Request().Context())
	if err != nil {
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to get recommend preferences"})
	}
	return c.JSON(http.StatusOK, saved)
}
