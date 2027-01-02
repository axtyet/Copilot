package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
)

func TestSettingsService_GetAISettings_Defaults(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	settings, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, ai.ProviderOpenAI, settings.Provider)
	require.Empty(t, settings.RequestOptions)
	require.Equal(t, "zh-CN", settings.SummaryLanguage)
	require.Equal(t, ai.DefaultRateLimit, settings.RateLimit)
	require.Equal(t, "translated", settings.TranslationDisplayMode, "译文展示方式默认仅译文")
}

func TestSettingsService_AISettings_TranslationDisplayModeRoundTrip(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	err := svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:               ai.ProviderOpenAI,
		Model:                  "gpt-4",
		TranslationDisplayMode: "bilingual",
	})
	require.NoError(t, err)
	require.Equal(t, "bilingual", repo.data[service.KeyAITranslationDisplayMode])

	got, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, "bilingual", got.TranslationDisplayMode)

	// 非法值保存时归一回默认 translated；手写脏数据读取时也归一。
	err = svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:               ai.ProviderOpenAI,
		Model:                  "gpt-4",
		TranslationDisplayMode: "side-by-side",
	})
	require.NoError(t, err)
	require.Equal(t, "translated", repo.data[service.KeyAITranslationDisplayMode])
	repo.data[service.KeyAITranslationDisplayMode] = "bogus"
	got, err = svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, "translated", got.TranslationDisplayMode)
}

func TestSettingsService_GetAISettings_MaskedKey(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data[service.KeyAIProvider] = ai.ProviderOpenAI
	repo.data[service.KeyAIAPIKey] = "sk-test-1234567890"
	repo.data[service.KeyAIBaseURL] = "https://api.example.com"
	repo.data[service.KeyAIModel] = "gpt-4"
	repo.data[service.KeyAIRequestOptions] = `{"temperature":0.2,"extra_body":{"trace":true},"stop":["END"]}`
	repo.data[service.KeyAISummaryLanguage] = "en-US"
	repo.data[service.KeyAIAutoTranslate] = "true"
	repo.data[service.KeyAIAutoSummary] = "true"
	repo.data[service.KeyAIRateLimit] = "5"

	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	settings, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.NotEqual(t, "sk-test-1234567890", settings.APIKey)
	require.NotEmpty(t, settings.APIKey)
	require.Equal(t, ai.ProviderOpenAI, settings.Provider)
	require.Equal(t, "gpt-4", settings.Model)
	require.Equal(t, map[string]any{"temperature": 0.2, "extra_body": map[string]any{"trace": true}, "stop": []any{"END"}}, settings.RequestOptions)
	require.Equal(t, 5, settings.RateLimit)
}

func TestSettingsService_GetAISettings_InvalidRequestOptions(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data[service.KeyAIRequestOptions] = `{invalid json`

	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	settings, err := svc.GetAISettings(context.Background())

	require.Nil(t, settings)
	require.ErrorContains(t, err, "unmarshal request options")
}

func TestSettingsService_SetAISettings_StoresAndUpdatesLimiter(t *testing.T) {
	repo := newSettingsRepoStub()
	limiter := ai.NewRateLimiter(1)
	svc := service.NewSettingsService(repo, limiter)

	settings := &service.AISettings{
		Provider:        ai.ProviderOpenAI,
		APIKey:          "sk-realkey-123",
		BaseURL:         "https://api.example.com",
		Model:           "gpt-4",
		RequestOptions:  map[string]any{"temperature": 0.2},
		SummaryLanguage: "en-US",
		AutoTranslate:   true,
		AutoSummary:     true,
		RateLimit:       20,
	}

	err := svc.SetAISettings(context.Background(), settings)
	require.NoError(t, err)
	require.Equal(t, "sk-realkey-123", repo.data[service.KeyAIAPIKey])
	require.Equal(t, 20, limiter.GetLimit())

	repo.data[service.KeyAIAPIKey] = "sk-existing"
	settings.APIKey = "***"
	settings.RateLimit = 0
	err = svc.SetAISettings(context.Background(), settings)
	require.NoError(t, err)
	require.Equal(t, "sk-existing", repo.data[service.KeyAIAPIKey])
	require.Equal(t, ai.DefaultRateLimit, limiter.GetLimit())
	require.JSONEq(t, `{"temperature":0.2}`, repo.data[service.KeyAIRequestOptions])
}

func TestSettingsService_GeneralSettings(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	err := svc.SetGeneralSettings(context.Background(), &service.GeneralSettings{
		FallbackUserAgent: "UA-Test",
		AutoReadability:   true,
		MarkReadOnScroll:  true,
	})
	require.NoError(t, err)

	settings, err := svc.GetGeneralSettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, "UA-Test", settings.FallbackUserAgent)
	require.True(t, settings.AutoReadability)
	require.True(t, settings.MarkReadOnScroll)
	require.Equal(t, "true", repo.data[service.KeyMarkReadOnScroll])

	ua := svc.GetFallbackUserAgent(context.Background())
	require.Equal(t, "UA-Test", ua)
}

func TestSettingsService_GeneralSettings_SetManyErrorIsAtomic(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	repo.setErr[service.KeyMarkReadOnScroll] = errors.New("write failed")

	err := svc.SetGeneralSettings(context.Background(), &service.GeneralSettings{
		FallbackUserAgent: "UA-Test",
		AutoReadability:   true,
		MarkReadOnScroll:  true,
	})
	require.Error(t, err)
	require.Empty(t, repo.data)
}

func TestSettingsService_ClearAnubisCookies(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data["anubis.cookie.example.com"] = "cookie"
	repo.data["anubis.cookie.test.com"] = "cookie"
	repo.data["other.key"] = "value"

	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	deleted, err := svc.ClearAnubisCookies(context.Background())
	require.NoError(t, err)
	require.Equal(t, int64(2), deleted)
	require.Contains(t, repo.data, "other.key")
}

func TestSettingsService_TestAI_InvalidConfig(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	_, err := svc.TestAI(context.Background(), ai.ProviderOpenAI, "", "", "", nil)
	require.Error(t, err)

	repo.data[service.KeyAIAPIKey] = ""
	_, err = svc.TestAI(context.Background(), ai.ProviderOpenAI, "***", "", "gpt-4", nil)
	require.ErrorIs(t, err, ai.ErrMissingAPIKey)
}

func TestMaskAPIKey(t *testing.T) {
	require.Empty(t, service.MaskAPIKey(""))
	require.Equal(t, "***", service.MaskAPIKey("short"))
	masked := service.MaskAPIKey("sk-test-1234567890")
	require.NotEqual(t, "sk-test-1234567890", masked)
	require.NotEmpty(t, masked)
	require.True(t, service.IsMaskedKey(masked))
}

func TestSettingsService_GetNetworkSettings_Defaults(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	settings, err := svc.GetNetworkSettings(context.Background())
	require.NoError(t, err)
	require.False(t, settings.Enabled)
	require.Equal(t, "http", settings.Type)
	require.Empty(t, settings.Host)
	require.Zero(t, settings.Port)
}

func TestSettingsService_AppearanceSettings_Defaults(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	settings, err := svc.GetAppearanceSettings(context.Background())
	require.NoError(t, err)
	require.Len(t, settings.ContentTypes, len(service.DefaultAppearanceContentTypes))
	require.Equal(t, service.DefaultAppearanceContentTypes[0], settings.ContentTypes[0])

	// 新增一级视图 allview：默认可选，且排在 favorites 正上方（与迁移补入位置一致）。
	allviewIndex, favoritesIndex := -1, -1
	for i, ct := range settings.ContentTypes {
		switch ct {
		case "allview":
			allviewIndex = i
		case "favorites":
			favoritesIndex = i
		}
	}
	require.NotEqual(t, -1, allviewIndex, "default appearance types should include allview")
	require.Equal(t, favoritesIndex-1, allviewIndex, "allview should sit right above favorites")
}

func TestSettingsService_AppearanceSettings_Validate(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	err := svc.SetAppearanceSettings(context.Background(), &service.AppearanceSettings{ContentTypes: []string{}})
	require.Error(t, err)

	// 用户 2026-11-30：外观可选内容类型新增 video，去重后应保留在合规值里。
	err = svc.SetAppearanceSettings(context.Background(), &service.AppearanceSettings{ContentTypes: []string{"picture", "picture", "invalid", "article", "video"}})
	require.NoError(t, err)

	settings, err := svc.GetAppearanceSettings(context.Background())
	require.NoError(t, err)
	// GET 不再自动补回 podcast / recommended：按 PUT 的去重顺序原样返回。
	require.Len(t, settings.ContentTypes, 3)
	require.Equal(t, "picture", settings.ContentTypes[0])
	require.Equal(t, "article", settings.ContentTypes[1])
	require.Equal(t, "video", settings.ContentTypes[2])
}

func TestSettingsService_AppearanceSettings_PreservesOrder(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	// 含 podcast / recommended 时保持用户保存的顺序，不被重排；隐藏后 GET 也不会补回。
	require.NoError(t, svc.SetAppearanceSettings(context.Background(), &service.AppearanceSettings{
		ContentTypes: []string{"recommended", "video", "podcast", "article"},
	}))
	settings, err := svc.GetAppearanceSettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, []string{"recommended", "video", "podcast", "article"}, settings.ContentTypes)

	require.NoError(t, svc.SetAppearanceSettings(context.Background(), &service.AppearanceSettings{
		ContentTypes: []string{"video", "article"},
	}))
	settings, err = svc.GetAppearanceSettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, []string{"video", "article"}, settings.ContentTypes)
}

func TestSettingsService_GetNetworkSettings_StoredValues(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data[service.KeyNetworkEnabled] = "true"
	repo.data[service.KeyNetworkType] = "socks5"
	repo.data[service.KeyNetworkHost] = "127.0.0.1"
	repo.data[service.KeyNetworkPort] = "7890"
	repo.data[service.KeyNetworkUsername] = "user"
	repo.data[service.KeyNetworkPassword] = "secret123"

	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	settings, err := svc.GetNetworkSettings(context.Background())
	require.NoError(t, err)
	require.True(t, settings.Enabled)
	require.Equal(t, "socks5", settings.Type)
	require.Equal(t, "127.0.0.1", settings.Host)
	require.Equal(t, 7890, settings.Port)
	require.Equal(t, "user", settings.Username)
	require.NotEqual(t, "secret123", settings.Password)
	require.NotEmpty(t, settings.Password)
}

func TestSettingsService_SetNetworkSettings(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	settings := &service.NetworkSettings{
		Enabled:  true,
		Type:     "socks5",
		Host:     "proxy.example.com",
		Port:     1080,
		Username: "admin",
		Password: "password123",
	}

	err := svc.SetNetworkSettings(context.Background(), settings)
	require.NoError(t, err)
	require.Equal(t, "true", repo.data[service.KeyNetworkEnabled])
	require.Equal(t, "socks5", repo.data[service.KeyNetworkType])
	require.Equal(t, "proxy.example.com", repo.data[service.KeyNetworkHost])
	require.Equal(t, "1080", repo.data[service.KeyNetworkPort])
	require.Equal(t, "password123", repo.data[service.KeyNetworkPassword])
}

func TestSettingsService_GetIPStack(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	require.Equal(t, "default", svc.GetIPStack(context.Background()))

	repo.data[service.KeyNetworkIPStack] = "ipv6"
	require.Equal(t, "ipv6", svc.GetIPStack(context.Background()))
}

func TestSettingsService_SetNetworkSettings_MaskedPassword(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data[service.KeyNetworkPassword] = "existing-password"

	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	settings := &service.NetworkSettings{
		Enabled:  true,
		Type:     "http",
		Host:     "proxy.example.com",
		Port:     8080,
		Password: "***", // masked password
	}

	err := svc.SetNetworkSettings(context.Background(), settings)
	require.NoError(t, err)
	require.Equal(t, "existing-password", repo.data[service.KeyNetworkPassword])
}

func TestSettingsService_GetProxyURL(t *testing.T) {
	tests := []struct {
		name      string
		enabled   string
		proxyType string
		host      string
		port      string
		username  string
		password  string
		expected  string
	}{
		{
			name:     "disabled proxy",
			enabled:  "false",
			expected: "",
		},
		{
			name:     "empty host",
			enabled:  "true",
			host:     "",
			expected: "",
		},
		{
			name:      "http proxy without auth",
			enabled:   "true",
			proxyType: "http",
			host:      "127.0.0.1",
			port:      "8080",
			expected:  "http://127.0.0.1:8080",
		},
		{
			name:      "socks5 proxy without auth",
			enabled:   "true",
			proxyType: "socks5",
			host:      "localhost",
			port:      "1080",
			expected:  "socks5://localhost:1080",
		},
		{
			name:      "http proxy with auth",
			enabled:   "true",
			proxyType: "http",
			host:      "proxy.example.com",
			port:      "3128",
			username:  "user",
			password:  "pass",
			expected:  "http://user:pass@proxy.example.com:3128",
		},
		{
			name:      "socks5 proxy with username only",
			enabled:   "true",
			proxyType: "socks5",
			host:      "socks.example.com",
			port:      "1080",
			username:  "user",
			expected:  "socks5://user@socks.example.com:1080",
		},
		{
			name:      "default type is http",
			enabled:   "true",
			proxyType: "",
			host:      "localhost",
			port:      "8080",
			expected:  "http://localhost:8080",
		},
		{
			name:      "port 0 returns empty",
			enabled:   "true",
			proxyType: "http",
			host:      "localhost",
			port:      "",
			expected:  "", // port <= 0 is invalid
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			repo := newSettingsRepoStub()
			if tt.enabled != "" {
				repo.data[service.KeyNetworkEnabled] = tt.enabled
			}
			if tt.proxyType != "" {
				repo.data[service.KeyNetworkType] = tt.proxyType
			}
			if tt.host != "" {
				repo.data[service.KeyNetworkHost] = tt.host
			}
			if tt.port != "" {
				repo.data[service.KeyNetworkPort] = tt.port
			}
			if tt.username != "" {
				repo.data[service.KeyNetworkUsername] = tt.username
			}
			if tt.password != "" {
				repo.data[service.KeyNetworkPassword] = tt.password
			}

			svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
			result := svc.GetProxyURL(context.Background())
			require.Equal(t, tt.expected, result)
		})
	}
}

// 51 批 A5：当前使用不可用（缺模型/指向不存在的卡）时归空 = 「无」
func TestSettingsService_ActiveProviderUsable(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	// 用户库里那条真空卡：有 provider/baseUrl、没 model，还是 active
	_ = svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:         "compatible",
		BaseURL:          "adad",
		Model:            "",
		ActiveProviderID: "p1",
		Providers: []service.AIProviderConfig{
			{ID: "p1", Name: "新提供商", Provider: "compatible", BaseURL: "adad", Model: ""},
		},
	})

	got, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Empty(t, got.ActiveProviderID, "缺模型的卡不能当当前使用")
	// 卡还在（可编辑），但当前使用=无
	require.Len(t, got.Providers, 1)

	// 补上模型 → 立刻恢复为可用当前使用
	_ = svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:         "compatible",
		BaseURL:          "adad",
		Model:            "openai/gpt-4o-mini",
		ActiveProviderID: "p1",
		Providers: []service.AIProviderConfig{
			{ID: "p1", Name: "新提供商", Provider: "compatible", BaseURL: "adad", Model: "openai/gpt-4o-mini"},
		},
	})
	got2, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, "p1", got2.ActiveProviderID)

	// activeId 指向不存在的卡 → 无
	_ = svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:         "compatible",
		Model:            "x",
		ActiveProviderID: "ghost",
		Providers: []service.AIProviderConfig{
			{ID: "p1", Model: "openai/gpt-4o-mini"},
		},
	})
	got3, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Empty(t, got3.ActiveProviderID, "指向不存在的卡 = 无")
}

func TestSettingsService_TranslateChannelsRoundTrip(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	require.NoError(t, svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:          "openai",
		Model:             "gpt-4",
		TranslateChannels: []string{"plugin:youdao-translate.youdao", "plugin:google-translate.google"},
	}))
	got, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, []string{"plugin:youdao-translate.youdao", "plugin:google-translate.google"}, got.TranslateChannels)
	require.Equal(t, "plugin:youdao-translate.youdao", got.TranslateChannel, "旧键应等于轮询列表的第一个通道")

	// 空列表 = 不走插件通道，翻译直接用模型
	require.NoError(t, svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:          "openai",
		Model:             "gpt-4",
		TranslateChannels: []string{},
	}))
	got2, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Empty(t, got2.TranslateChannels)
	require.Empty(t, got2.TranslateChannel)
}

// 老库只有旧单值 google → 读取时映射为固定插件通道引用，不再扩容。
func TestSettingsService_TranslateChannelsLegacyDerived(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data[service.KeyAITranslateChannel] = "google"
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	got, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, []string{"plugin:google-translate.google"}, got.TranslateChannels)
}

// 全新安装（两个通道键都不存在）且目录未装配 → 空列表（不给默认通道）。
func TestSettingsService_FreshInstallDefaultsEmptyWithoutCatalog(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	got, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, []string{}, got.TranslateChannels)
}

// 全新安装且目录已装配 → 默认勾选目录里全部可用插件翻译通道。
func TestSettingsService_FreshInstallDefaultsCatalogChannels(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	service.SetPluginTranslateCatalog(fakeTranslateCatalog{
		providers: []service.PluginTranslateProvider{
			{PluginID: "deepl", ProviderID: "deepl", Label: "DeepL", Channel: "plugin:deepl.deepl"},
			{PluginID: "google-translate", ProviderID: "google", Label: "Google", Channel: "plugin:google-translate.google"},
		},
	})
	t.Cleanup(func() { service.SetPluginTranslateCatalog(nil) })

	got, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, []string{"plugin:deepl.deepl", "plugin:google-translate.google"}, got.TranslateChannels)
}

// fakeTranslateCatalog 测试用的翻译通道目录。
type fakeTranslateCatalog struct {
	providers []service.PluginTranslateProvider
}

func (f fakeTranslateCatalog) PluginTranslateProviders(_ context.Context) []service.PluginTranslateProvider {
	return f.providers
}

// 切换「当前使用」不能把旧 active 的真实 key 套到新 active 上，且平铺 ai.api_key 要跟到新 active。
func TestSettingsService_SwitchActiveKeepsProviderKeys(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	require.NoError(t, svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:         "compatible",
		APIKey:           "key-A-real",
		BaseURL:          "https://a.test/v1",
		Model:            "model-a",
		ActiveProviderID: "p1",
		Providers: []service.AIProviderConfig{
			{ID: "p1", Name: "A", Provider: "compatible", BaseURL: "https://a.test/v1", Model: "model-a", APIKey: "key-A-real"},
			{ID: "p2", Name: "B", Provider: "openai", BaseURL: "https://b.test/v1", Model: "model-b", APIKey: "key-B-real"},
		},
	}))

	// 模拟前端切换当前使用到 p2：列表里 key 是打码的，平铺 key 也是打码的。
	require.NoError(t, svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:         "openai",
		APIKey:           "sk-***-B",
		BaseURL:          "https://b.test/v1",
		Model:            "model-b",
		ActiveProviderID: "p2",
		Providers: []service.AIProviderConfig{
			{ID: "p1", Name: "A", Provider: "compatible", BaseURL: "https://a.test/v1", Model: "model-a", APIKey: "sk-***-A"},
			{ID: "p2", Name: "B", Provider: "openai", BaseURL: "https://b.test/v1", Model: "model-b", APIKey: "sk-***-B"},
		},
	}))

	var saved []service.AIProviderConfig
	require.NoError(t, json.Unmarshal([]byte(repo.data[service.KeyAIProviders]), &saved))
	keys := map[string]string{}
	for _, p := range saved {
		keys[p.ID] = p.APIKey
	}
	require.Equal(t, "key-A-real", keys["p1"], "切走后旧 provider 的 key 不能被覆盖")
	require.Equal(t, "key-B-real", keys["p2"], "新 active 的 key 必须还是自己的")
	require.Equal(t, "key-B-real", repo.data[service.KeyAIAPIKey], "平铺 ai.api_key 要跟到新 active")
}

// 老实例只有平铺 ai.api_key、providers 里是打码/空 key：首次落库要把平铺 key 补给该卡，不能丢。
func TestSettingsService_LegacyFlatKeySeedsProvider(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	repo.data[service.KeyAIAPIKey] = "legacy-key-real"

	require.NoError(t, svc.SetAISettings(context.Background(), &service.AISettings{
		Provider: "compatible",
		APIKey:   "sk-***-L",
		BaseURL:  "https://legacy.test/v1",
		Model:    "legacy-model",
		Providers: []service.AIProviderConfig{
			{ID: "default", Name: "compatible", Provider: "compatible", BaseURL: "https://legacy.test/v1", Model: "legacy-model", APIKey: "sk-***-L"},
		},
	}))

	var saved []service.AIProviderConfig
	require.NoError(t, json.Unmarshal([]byte(repo.data[service.KeyAIProviders]), &saved))
	require.Len(t, saved, 1)
	require.Equal(t, "legacy-key-real", saved[0].APIKey, "老实例平铺 key 要补给 default 卡")
	require.Equal(t, "legacy-key-real", repo.data[service.KeyAIAPIKey])
}

// ---------- 1123：缓存清理设置（保留期） ----------

func TestSettingsService_GetCacheSettings_Defaults(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	got, err := svc.GetCacheSettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, service.DefaultCacheEntryRetentionDays, got.EntryRetentionDays)
	require.Equal(t, service.DefaultCacheTombstoneRetentionDays, got.TombstoneRetentionDays)
}

// 显式 0 是合法值，不能被「没配置」的默认值吞掉。
func TestSettingsService_GetCacheSettings_ExplicitZero(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data[service.KeyCacheEntryRetentionDays] = "0"
	repo.data[service.KeyCacheTombstoneRetentionDays] = "0"
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	got, err := svc.GetCacheSettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, 0, got.EntryRetentionDays)
	require.Equal(t, 0, got.TombstoneRetentionDays)
}

// 解析失败回默认；负数按 0。
func TestSettingsService_GetCacheSettings_ParseFailureAndNegative(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data[service.KeyCacheEntryRetentionDays] = "not-a-number"
	repo.data[service.KeyCacheTombstoneRetentionDays] = "-5"
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	got, err := svc.GetCacheSettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, service.DefaultCacheEntryRetentionDays, got.EntryRetentionDays, "解析失败回默认")
	require.Equal(t, 0, got.TombstoneRetentionDays, "负数按 0")
}

// 写入夹紧到合法区间，并能原样读回（含 0）。
func TestSettingsService_SetCacheSettings_ClampsAndRoundTrips(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	require.NoError(t, svc.SetCacheSettings(context.Background(), &service.CacheSettings{
		EntryRetentionDays:     5000,
		TombstoneRetentionDays: -3,
	}))
	got, err := svc.GetCacheSettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, 3650, got.EntryRetentionDays, "超上限夹到 3650")
	require.Equal(t, 0, got.TombstoneRetentionDays, "负数按 0")

	require.NoError(t, svc.SetCacheSettings(context.Background(), &service.CacheSettings{
		EntryRetentionDays:     40000,
		TombstoneRetentionDays: 40000,
	}))
	got, err = svc.GetCacheSettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, 3650, got.EntryRetentionDays)
	require.Equal(t, 36500, got.TombstoneRetentionDays)

	require.NoError(t, svc.SetCacheSettings(context.Background(), &service.CacheSettings{
		EntryRetentionDays:     0,
		TombstoneRetentionDays: 0,
	}))
	got, err = svc.GetCacheSettings(context.Background())
	require.NoError(t, err)
	require.Equal(t, 0, got.EntryRetentionDays)
	require.Equal(t, 0, got.TombstoneRetentionDays)
}

func TestSettingsService_SetCacheSettings_Nil(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	require.ErrorIs(t, svc.SetCacheSettings(context.Background(), nil), service.ErrInvalid)
}

// ai.use_proxy 默认 false（默认直连）；保存 true/false 后都能原样读回。
func TestSettingsService_UseProxyDefaultAndRoundTrip(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	settings, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.False(t, settings.UseProxy, "键不存在时应默认 false（直连）")

	require.NoError(t, svc.SetAISettings(context.Background(), &service.AISettings{
		Provider: ai.ProviderOpenAI,
		BaseURL:  "https://api.example.com",
		Model:    "gpt-4",
		UseProxy: false,
	}))
	require.Equal(t, "false", repo.data[service.KeyAIUseProxy])
	got, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.False(t, got.UseProxy)

	require.NoError(t, svc.SetAISettings(context.Background(), &service.AISettings{
		Provider: ai.ProviderOpenAI,
		BaseURL:  "https://api.example.com",
		Model:    "gpt-4",
		UseProxy: true,
	}))
	require.Equal(t, "true", repo.data[service.KeyAIUseProxy])
	got, err = svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.True(t, got.UseProxy)
}

// countingTransport 记一次请求并交给默认 transport，便于断言「是否用了注入的代理客户端」。
type countingTransport struct{ n *int32 }

func (t countingTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	atomic.AddInt32(t.n, 1)
	return http.DefaultTransport.RoundTrip(r)
}

// probeServer 同时服务 Responses API 与 /models。
func newProbeTestServer(t *testing.T) (*httptest.Server, *int32) {
	t.Helper()
	var hits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch {
		case strings.HasSuffix(r.URL.Path, "/models"):
			_, _ = w.Write([]byte(`{"object":"list","data":[{"id":"gpt-4","object":"model"}]}`))
		case strings.HasSuffix(r.URL.Path, "/responses"):
			_, _ = w.Write([]byte(`{"id":"resp_1","object":"response","created_at":0,"status":"completed","model":"gpt-4","output":[{"id":"msg_1","type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"ok","annotations":[]}]}],"parallel_tool_calls":true,"tool_choice":"auto","tools":[]}`))
		default:
			_, _ = w.Write([]byte(`{}`))
		}
	}))
	t.Cleanup(srv.Close)
	return srv, &hits
}

// 默认（键不存在）探测走直连：即便注入了代理工厂，probeHTTPClient 也返回 nil。
func TestSettingsService_ProbeHTTPClient_DefaultDirectEnabledProxy(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	var n int32
	injected := &http.Client{Transport: countingTransport{&n}}
	svc.SetClientFactory(network.NewClientFactoryForTest(injected))

	require.Nil(t, service.ProbeHTTPClientForTest(svc, context.Background(), time.Second), "默认应直连（nil）")

	repo.data[service.KeyAIUseProxy] = "true"
	require.Same(t, injected, service.ProbeHTTPClientForTest(svc, context.Background(), time.Second), "开启后应返回注入的代理客户端")

	repo.data[service.KeyAIUseProxy] = "false"
	require.Nil(t, service.ProbeHTTPClientForTest(svc, context.Background(), time.Second), "显式 false 应直连")
}

// TestAI / ListAIModels 两条路径：默认关闭走直连（不经过注入客户端），开启后走代理客户端。
func TestSettingsService_TestAIAndListModels_FollowUseProxy(t *testing.T) {
	srv, hits := newProbeTestServer(t)
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	proxyClient := &http.Client{Transport: countingTransport{hits}}
	svc.SetClientFactory(network.NewClientFactoryForTest(proxyClient))

	ctx := context.Background()

	// 默认关闭：TestAI 走直连，注入的代理客户端零命中。
	atomic.StoreInt32(hits, 0)
	_, err := svc.TestAI(ctx, ai.ProviderOpenAI, "sk-test", srv.URL, "gpt-4", nil)
	require.NoError(t, err)
	require.Equal(t, int32(0), atomic.LoadInt32(hits), "默认关闭时 TestAI 应直连")

	// 默认关闭：ListAIModels 走直连。
	atomic.StoreInt32(hits, 0)
	models, err := svc.ListAIModels(ctx, ai.ProviderOpenAI, "sk-test", srv.URL)
	require.NoError(t, err)
	require.Equal(t, []string{"gpt-4"}, models)
	require.Equal(t, int32(0), atomic.LoadInt32(hits), "默认关闭时 ListAIModels 应直连")

	// 开启后：两条路径都经过注入的代理客户端。
	repo.data[service.KeyAIUseProxy] = "true"

	atomic.StoreInt32(hits, 0)
	_, err = svc.TestAI(ctx, ai.ProviderOpenAI, "sk-test", srv.URL, "gpt-4", nil)
	require.NoError(t, err)
	require.Greater(t, atomic.LoadInt32(hits), int32(0), "开启后 TestAI 应走代理客户端")

	atomic.StoreInt32(hits, 0)
	models, err = svc.ListAIModels(ctx, ai.ProviderOpenAI, "sk-test", srv.URL)
	require.NoError(t, err)
	require.Equal(t, []string{"gpt-4"}, models)
	require.Greater(t, atomic.LoadInt32(hits), int32(0), "开启后 ListAIModels 应走代理客户端")
}

func TestSettingsService_SetAISettings_EmbeddingExplicitZeroHonored(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	ctx := context.Background()

	// 显式传 0：scope_days=0（不限时间）与 min_similarity=0（不过滤）必须落库为 0，而不是回落默认 90 / 0.30。
	err := svc.SetAISettings(ctx, &service.AISettings{
		Provider:                  ai.ProviderOpenAI,
		BaseURL:                   "https://api.example.com",
		Model:                     "embed-1",
		SceneEmbedding:            "provider:p1#embed-1",
		Providers:                 []service.AIProviderConfig{{ID: "p1", Provider: ai.ProviderOpenAI, BaseURL: "https://api.example.com", Model: "embed-1"}},
		EmbeddingScopeDaysSet:     true,
		EmbeddingScopeDays:        0,
		EmbeddingMinSimilaritySet: true,
		EmbeddingMinSimilarity:    0,
	})
	require.NoError(t, err)
	got, err := svc.GetAISettings(ctx)
	require.NoError(t, err)
	require.Equal(t, 0, got.EmbeddingScopeDays)
	require.Equal(t, 0.0, got.EmbeddingMinSimilarity)
	// 未传的其它参数仍用默认值。
	require.Equal(t, service.DefaultEmbeddingMaxEntries, got.EmbeddingMaxEntries)
	require.Equal(t, service.DefaultEmbeddingBatchSize, got.EmbeddingBatchSize)
	require.Equal(t, service.DefaultEmbeddingTextChars, got.EmbeddingTextChars)

	// 负值仍夹回默认 / 0；不传整组仍回到全套默认。
	err = svc.SetAISettings(ctx, &service.AISettings{Provider: ai.ProviderOpenAI, Model: "gpt-4"})
	require.NoError(t, err)
	got, err = svc.GetAISettings(ctx)
	require.NoError(t, err)
	require.Equal(t, service.DefaultEmbeddingScopeDays, got.EmbeddingScopeDays)
	require.Equal(t, service.DefaultEmbeddingMinSimilarity, got.EmbeddingMinSimilarity)
}

func TestSettingsService_ExplorationLevelPersistence(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))
	ctx := context.Background()

	def, err := svc.GetRecommendPreferences(ctx)
	require.NoError(t, err)
	require.Equal(t, service.ExplorationLevelStandard, def.ExplorationLevel)

	require.NoError(t, svc.SetRecommendPreferences(ctx, &service.RecommendPreferences{ExplorationLevel: service.ExplorationLevelMore}))
	got, err := svc.GetRecommendPreferences(ctx)
	require.NoError(t, err)
	require.Equal(t, service.ExplorationLevelMore, got.ExplorationLevel)

	require.NoError(t, svc.SetRecommendPreferences(ctx, &service.RecommendPreferences{ExplorationLevel: service.ExplorationLevelLess}))
	got, err = svc.GetRecommendPreferences(ctx)
	require.NoError(t, err)
	require.Equal(t, service.ExplorationLevelLess, got.ExplorationLevel)

	// 只改其它字段不丢探索程度。
	require.NoError(t, svc.SetRecommendPreferences(ctx, &service.RecommendPreferences{
		ExplorationLevel: got.ExplorationLevel,
		DailySourceCap:   12,
	}))
	got, err = svc.GetRecommendPreferences(ctx)
	require.NoError(t, err)
	require.Equal(t, service.ExplorationLevelLess, got.ExplorationLevel)
	require.Equal(t, 12, got.DailySourceCap)

	// 非法值回落 standard。
	require.NoError(t, svc.SetRecommendPreferences(ctx, &service.RecommendPreferences{ExplorationLevel: "bogus"}))
	got, err = svc.GetRecommendPreferences(ctx)
	require.NoError(t, err)
	require.Equal(t, service.ExplorationLevelStandard, got.ExplorationLevel)
}
