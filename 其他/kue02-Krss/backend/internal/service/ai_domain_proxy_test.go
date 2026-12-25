package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"sync"
	"testing"

	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"
	"krss/backend/pkg/network"

	"github.com/stretchr/testify/require"
)

// domainRouteStub 同时实现 network.ProxyProvider / IPStackProvider / SourceProxyProvider /
// RouteProvider，模拟 ProxySourceService 的「域名规则 > 全局」解析。
// byHost 命中即返回其值（"" = 该域显式直连）；未命中时回落到 globalURL（可为空）。
type domainRouteStub struct {
	globalURL string
	byHost    map[string]string
}

func (p *domainRouteStub) GetProxyURL(ctx context.Context) string { return p.globalURL }

func (p *domainRouteStub) GetIPStack(ctx context.Context) string { return "default" }

func (p *domainRouteStub) ProxyURLForFeed(ctx context.Context, feedID int64) (string, bool) {
	return p.globalURL, p.globalURL != ""
}

func (p *domainRouteStub) ProxyURLForHost(ctx context.Context, host string, feedID int64) (string, bool) {
	if p.byHost != nil {
		if u, ok := p.byHost[host]; ok {
			return u, true
		}
	}
	if p.globalURL != "" {
		return p.globalURL, true
	}
	return "", true
}

// proxyHitRecorder 线程安全地记录某服务端被请求的次数与 Host（供 -race 下断言）。
type proxyHitRecorder struct {
	mu    sync.Mutex
	hits  int
	hosts []string
}

func (r *proxyHitRecorder) record(host string) {
	r.mu.Lock()
	r.hits++
	r.hosts = append(r.hosts, host)
	r.mu.Unlock()
}

func (r *proxyHitRecorder) snapshot() (int, []string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.hits, append([]string(nil), r.hosts...)
}

func newTypeSafeQualityRepo(t *testing.T, baseURL string) *settingsRepoStub {
	t.Helper()
	providers, err := json.Marshal([]service.AIProviderConfig{{
		ID:       "p1",
		Name:     "TS",
		Provider: "typesafe",
		BaseURL:  baseURL,
		Model:    "jev-latest",
		APIKey:   "k",
	}})
	require.NoError(t, err)
	repo := newSettingsRepoStub()
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.scene_quality"] = "provider:p1"
	return repo
}

func newQualityService(repo *settingsRepoStub, route *domainRouteStub) service.AIService {
	factory := network.NewClientFactory(route, route).WithSourceProxy(route)
	return service.NewAIService(
		&summaryRepoStub{},
		&translationRepoStub{},
		&listTranslationRepoStub{},
		repo,
		ai.NewRateLimiter(100),
	).WithRouteResolver(route).SetClientFactory(factory)
}

// TestAIService_JudgeQualityUsesDomainRuleProxy：ai.use_proxy=false 时，命中
// *.typesafe.ai 的域名代理规则仍要生效 —— 请求经规则指定的代理出去并成功。
func TestAIService_JudgeQualityUsesDomainRuleProxy(t *testing.T) {
	var proxyRec proxyHitRecorder
	proxySrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		proxyRec.record(r.Host)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"answers":{
			"quality":{"type":"score","score":3,"confidence":0.9},
			"value":{"type":"score","score":3},
			"originality":{"type":"score","score":3},
			"readability":{"type":"score","score":3},
			"relevance":{"type":"score","score":3},
			"promotion":{"type":"score","score":3},
			"category":{"type":"choice","choice":"教程"},
			"is_ad":{"type":"noul","noul":0.05},
			"is_clickbait":{"type":"noul","noul":0.1}
		}}`))
	}))
	defer proxySrv.Close()

	const targetBase = "http://api.typesafe.ai"
	repo := newTypeSafeQualityRepo(t, targetBase)
	repo.data["ai.use_proxy"] = "false" // 关键：AI 走代理开关是关的，域名规则仍须生效

	route := &domainRouteStub{byHost: map[string]string{"api.typesafe.ai": proxySrv.URL}}
	svc := newQualityService(repo, route)

	score, err := svc.JudgeQuality(context.Background(), "标题", "正文内容")
	require.NoError(t, err)
	require.NotNil(t, score)

	hits, hosts := proxyRec.snapshot()
	require.Equal(t, 1, hits, "请求应经域名规则指定的代理出网")
	require.Equal(t, []string{"api.typesafe.ai"}, hosts)
	// rubric 口径：5 维全 3/4 → weighted = (0.35+0.20+0.15+0.15)×75 + 0.15×(1-3/4)×100 = 67.5；
	// overall = 3/5×100 = 60；final = round((67.5+60)/2) = 64。
	require.Equal(t, 64, score.Quality)
	require.Equal(t, "教程", score.Category)
}

// TestAIService_JudgeQualityRuleDirectBypassesGlobalProxy：ai.use_proxy=true 且有全局代理，
// 但域名规则对该域显式声明直连 → 必须绕过全局代理直达目标。
func TestAIService_JudgeQualityRuleDirectBypassesGlobalProxy(t *testing.T) {
	var tsRec, globalRec proxyHitRecorder
	tsSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tsRec.record(r.Host)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"answers":{
			"quality":{"type":"score","score":3,"confidence":0.8},
			"category":{"type":"choice","choice":"教程"}
		}}`))
	}))
	defer tsSrv.Close()

	globalSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		globalRec.record(r.Host)
		w.WriteHeader(http.StatusBadGateway)
		_, _ = w.Write([]byte("should not be used"))
	}))
	defer globalSrv.Close()

	repo := newTypeSafeQualityRepo(t, tsSrv.URL)
	repo.data["ai.use_proxy"] = "true"

	route := &domainRouteStub{
		globalURL: globalSrv.URL,
		byHost:    map[string]string{"127.0.0.1": ""}, // 该域显式直连
	}
	svc := newQualityService(repo, route)

	score, err := svc.JudgeQuality(context.Background(), "标题", "正文")
	require.NoError(t, err)
	require.NotNil(t, score)

	tsHits, _ := tsRec.snapshot()
	globalHits, _ := globalRec.snapshot()
	require.Equal(t, 1, tsHits, "规则直连：请求应直达目标")
	require.Equal(t, 0, globalHits, "规则直连：不应经全局代理")
}
