package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	repositorymock "krss/backend/internal/repository/mock"
	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

// entryBriefRepoStub 内存版一句话摘要仓储（只用于服务测试）。
type entryBriefRepoStub struct {
	mu          sync.Mutex
	rows        map[int64]map[string]model.EntryBrief
	saveCh      chan model.EntryBrief
	deleteAllEr error
}

func newEntryBriefRepoStub() *entryBriefRepoStub {
	return &entryBriefRepoStub{
		rows:   make(map[int64]map[string]model.EntryBrief),
		saveCh: make(chan model.EntryBrief, 8),
	}
}

func (s *entryBriefRepoStub) Get(ctx context.Context, entryID int64, language string) (*model.EntryBrief, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if byLang, ok := s.rows[entryID]; ok {
		if b, ok := byLang[language]; ok {
			cp := b
			return &cp, nil
		}
	}
	return nil, nil
}

func (s *entryBriefRepoStub) GetBatch(ctx context.Context, entryIDs []int64, language string) (map[int64]model.EntryBrief, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make(map[int64]model.EntryBrief)
	for _, id := range entryIDs {
		if byLang, ok := s.rows[id]; ok {
			if b, ok := byLang[language]; ok && b.Status == "ready" && b.Brief != "" {
				out[id] = b
			}
		}
	}
	return out, nil
}

func (s *entryBriefRepoStub) Save(ctx context.Context, entryID int64, language, brief, provider, modelName string) error {
	s.mu.Lock()
	if s.rows[entryID] == nil {
		s.rows[entryID] = make(map[string]model.EntryBrief)
	}
	b := model.EntryBrief{
		EntryID: entryID, Language: language, Brief: brief, Status: "ready",
		Provider: provider, Model: modelName, UpdatedAt: time.Now(),
	}
	s.rows[entryID][language] = b
	s.mu.Unlock()
	select {
	case s.saveCh <- b:
	default:
	}
	return nil
}

func (s *entryBriefRepoStub) UpsertStatus(ctx context.Context, entryID int64, language, status, errMsg, provider, modelName string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.rows[entryID] == nil {
		s.rows[entryID] = make(map[string]model.EntryBrief)
	}
	b := s.rows[entryID][language]
	b.EntryID, b.Language = entryID, language
	b.Status, b.Error, b.Provider, b.Model = status, errMsg, provider, modelName
	b.UpdatedAt = time.Now()
	s.rows[entryID][language] = b
	return nil
}

func (s *entryBriefRepoStub) DeleteByEntryID(ctx context.Context, entryID int64) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.rows, entryID)
	return nil
}

func (s *entryBriefRepoStub) DeleteAll(ctx context.Context) (int64, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.deleteAllEr != nil {
		return 0, s.deleteAllEr
	}
	n := int64(0)
	for _, byLang := range s.rows {
		n += int64(len(byLang))
	}
	s.rows = make(map[int64]map[string]model.EntryBrief)
	return n, nil
}

func (s *entryBriefRepoStub) statusOf(entryID int64, language string) (model.EntryBrief, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if byLang, ok := s.rows[entryID]; ok {
		b, ok := byLang[language]
		return b, ok
	}
	return model.EntryBrief{}, false
}

func newBriefTestServer(t *testing.T, content string) *httptest.Server {
	t.Helper()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if strings.HasSuffix(r.URL.Path, "/responses") {
			payload, _ := json.Marshal(content)
			_, _ = w.Write([]byte(`{"id":"resp_1","object":"response","status":"completed","output":[{"type":"message","id":"msg_1","status":"completed","role":"assistant","content":[{"type":"output_text","text":` + string(payload) + `,"annotations":[]}]}]}`))
			return
		}
		payload, _ := json.Marshal(content)
		_, _ = w.Write([]byte(`{"choices":[{"message":{"role":"assistant","content":` + string(payload) + `}}]}`))
	}))
	t.Cleanup(server.Close)
	return server
}

func newBriefTestSettings(server *httptest.Server) *settingsRepoStub {
	providers, _ := json.Marshal([]service.AIProviderConfig{
		{ID: "p1", Name: "我的中转", Provider: "openai", BaseURL: server.URL, Model: "m1", APIKey: "k"},
	})
	repo := newSettingsRepoStub()
	repo.data["ai.provider"] = "openai"
	repo.data["ai.api_key"] = "k"
	repo.data["ai.base_url"] = server.URL
	repo.data["ai.model"] = "m1"
	repo.data["ai.active_provider_id"] = "p1"
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.summary_language"] = "zh-CN"
	return repo
}

func TestCleanEntryBrief(t *testing.T) {
	cases := []struct {
		name string
		raw  string
		lang string
		want string
	}{
		{
			name: "strips prefix quotes and newlines",
			raw:  "摘要：\n「推荐开源自托管 RSS 阅读器 FreshRSS：支持多账号与 Fever API。」",
			lang: "zh-CN",
			want: "推荐开源自托管 RSS 阅读器 FreshRSS：支持多账号与 Fever API。",
		},
		{
			name: "none means no brief",
			raw:  "NONE",
			lang: "zh-CN",
			want: "",
		},
		{
			name: "drops prompt scaffolding",
			raw:  "<article_title>x</article_title> 这是摘要",
			lang: "zh-CN",
			want: "",
		},
		{
			name: "truncates long zh at sentence boundary",
			raw:  strings.Repeat("这是一句很长的话。", 20),
			lang: "zh-CN",
			want: strings.Repeat("这是一句很长的话。", 6),
		},
		{
			name: "keeps english within limit",
			raw:  "FreshRSS is a self-hosted RSS reader with multi-account support and Fever API compatibility.",
			lang: "en-US",
			want: "FreshRSS is a self-hosted RSS reader with multi-account support and Fever API compatibility.",
		},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := service.CleanEntryBriefForTest(c.raw, c.lang)
			require.Equal(t, c.want, got)
			require.NotContains(t, got, "\n")
		})
	}
}

func TestEntryBrief_WarmGeneratesAndCaches(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	title := "推荐一个开源自托管 RSS 阅读器"
	content := "<p>今天推荐 FreshRSS，一个开源的 RSS 阅读器，支持多账号、Fever API，可以自托管替代 Google Reader。</p>"
	server := newBriefTestServer(t, "摘要：\n「推荐开源 RSS 阅读器 FreshRSS：支持多账号与 Fever API，可自托管替代 Google Reader。」")
	settings := newBriefTestSettings(server)

	entryRepo := repositorymock.NewMockEntryRepository(ctrl)
	entryRepo.EXPECT().GetByID(gomock.Any(), int64(42)).Return(model.Entry{
		ID: 42, Title: &title, Content: &content,
	}, nil).AnyTimes()

	briefRepo := newEntryBriefRepoStub()
	svc := service.NewAIServiceWithFeedContext(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		settings, ai.NewRateLimiter(100), entryRepo, nil,
	).WithEntryBriefRepository(briefRepo)

	ready, err := svc.WarmEntryBrief(context.Background(), 42)
	require.NoError(t, err)
	require.False(t, ready, "首次应起后台任务")

	select {
	case saved := <-briefRepo.saveCh:
		require.Equal(t, "ready", saved.Status)
		require.Contains(t, saved.Brief, "FreshRSS")
		require.NotContains(t, saved.Brief, "\n")
		require.NotContains(t, saved.Brief, "摘要：")
		require.LessOrEqual(t, len([]rune(saved.Brief)), 60)
		require.Equal(t, "我的中转", saved.Provider)
		require.Equal(t, "m1", saved.Model)
	case <-time.After(8 * time.Second):
		require.FailNow(t, "一句话摘要生成超时")
	}

	// 第二次命中缓存
	ready, err = svc.WarmEntryBrief(context.Background(), 42)
	require.NoError(t, err)
	require.True(t, ready)

	// 批量读
	batch, err := svc.GetEntryBriefs(context.Background(), []int64{42})
	require.NoError(t, err)
	require.Len(t, batch, 1)
	require.Contains(t, batch[42].Brief, "FreshRSS")

	// 重写：清缓存并重新入队
	queued, err := svc.RegenerateEntryBrief(context.Background(), 42)
	require.NoError(t, err)
	require.True(t, queued)
	select {
	case <-briefRepo.saveCh:
	case <-time.After(8 * time.Second):
		require.FailNow(t, "重写一句话摘要超时")
	}

	// 清空全部
	n, err := svc.ClearAllBriefs(context.Background())
	require.NoError(t, err)
	require.Equal(t, int64(1), n)
}

func TestEntryBrief_SkipsEntryWithoutText(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	entryRepo := repositorymock.NewMockEntryRepository(ctrl)
	entryRepo.EXPECT().GetByID(gomock.Any(), int64(7)).Return(model.Entry{ID: 7}, nil)

	briefRepo := newEntryBriefRepoStub()
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{}, newSettingsRepoStub(), ai.NewRateLimiter(100)).
		WithEntryBriefRepository(briefRepo)

	// 没有 entryRepo 时返回错误
	_, err := svc.WarmEntryBrief(context.Background(), 7)
	require.Error(t, err)

	// 带 entryRepo 但标题正文皆空 → 视为无需生成（alreadyReady=true）
	svc2 := service.NewAIServiceWithFeedContext(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		newSettingsRepoStub(), ai.NewRateLimiter(100), entryRepo, nil,
	).WithEntryBriefRepository(briefRepo)
	ready, err := svc2.WarmEntryBrief(context.Background(), 7)
	require.NoError(t, err)
	require.True(t, ready)
	_, ok := briefRepo.statusOf(7, "zh-CN")
	require.False(t, ok, "无文字条目不写任何状态")
}

func TestEntryBrief_MissingConfigFallsBackToLocal(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	title := "Photo Breakout 是款跑在浏览器里的本地抠像与破框网格编辑器"
	content := "<p>Photo Breakout 是款跑在浏览器里的本地抠像与破框网格编辑器，自动识别人像并让主体跃出九宫格。</p><p>所有处理都在本地完成，不需要上传图片，支持导出 PNG 与 WebP。</p>"
	entryRepo := repositorymock.NewMockEntryRepository(ctrl)
	entryRepo.EXPECT().GetByID(gomock.Any(), int64(9)).Return(model.Entry{
		ID: 9, Title: &title, Content: &content,
	}, nil).AnyTimes()

	briefRepo := newEntryBriefRepoStub()
	settings := newSettingsRepoStub()
	settings.data["ai.summary_language"] = "zh-CN"
	svc := service.NewAIServiceWithFeedContext(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		settings, ai.NewRateLimiter(100), entryRepo, nil,
	).WithEntryBriefRepository(briefRepo)

	ready, err := svc.WarmEntryBrief(context.Background(), 9)
	require.NoError(t, err)
	require.False(t, ready)
	select {
	case st := <-briefRepo.saveCh:
		require.Equal(t, "ready", st.Status)
		require.Contains(t, st.Brief, "Photo Breakout")
		require.Equal(t, service.LocalSummaryProvider, st.Provider)
		require.Equal(t, service.LocalBriefModel, st.Model)
	case <-time.After(8 * time.Second):
		require.FailNow(t, "本地兜底一句话摘要超时")
	}
}

// transitioningTranslationRepoStub 模拟「翻译还在进行中」：前几次查询状态为
// translating，达到次数后切换为 done 并返回译文。
type transitioningTranslationRepoStub struct {
	*translationRepoStub
	mu         sync.Mutex
	statusIdx  int
	untilDone  int
	translated string
}

func (s *transitioningTranslationRepoStub) Get(ctx context.Context, entryID int64, isReadability bool, language string) (*model.AITranslation, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.statusIdx < s.untilDone {
		return nil, nil
	}
	return &model.AITranslation{EntryID: entryID, IsReadability: isReadability, Language: language, Content: s.translated}, nil
}

func (s *transitioningTranslationRepoStub) GetStatusBatch(ctx context.Context, entryIDs []int64, isReadability bool, language string) (map[int64]model.AITranslationStatus, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.statusIdx < s.untilDone {
		s.statusIdx++
		return map[int64]model.AITranslationStatus{entryIDs[0]: {Status: "translating"}}, nil
	}
	return map[int64]model.AITranslationStatus{entryIDs[0]: {Status: "done"}}, nil
}

func TestEntryBrief_PrefersTranslationOverReadableSource(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	title := "FreshRSS release"
	content := "<p>FreshRSS is a self-hosted RSS reader with multi-account support.</p>"
	readable := "<p>FreshRSS is a self-hosted RSS reader with multi-account support and Fever API, plus more original English details.</p>"
	translated := "<p>FreshRSS 是一款开源自托管的 RSS 阅读器，支持多账号与 Fever API。</p>"
	entryRepo := repositorymock.NewMockEntryRepository(ctrl)
	entryRepo.EXPECT().GetByID(gomock.Any(), int64(18)).Return(model.Entry{
		ID: 18, Title: &title, Content: &content, ReadableContent: &readable,
	}, nil).AnyTimes()

	briefRepo := newEntryBriefRepoStub()
	settings := newSettingsRepoStub()
	settings.data["ai.summary_language"] = "zh-CN"
	translationRepo := &translationRepoStub{getResult: &model.AITranslation{
		EntryID: 18, IsReadability: true, Language: "zh-CN", Content: translated,
	}}
	listRepo := &listTranslationRepoStub{getResult: &model.AIListTranslation{
		EntryID: 18, Language: "zh-CN", Title: "FreshRSS 发布：开源自托管 RSS 阅读器",
	}}
	svc := service.NewAIServiceWithFeedContext(
		&summaryRepoStub{}, translationRepo, listRepo,
		settings, ai.NewRateLimiter(100), entryRepo, nil,
	).WithEntryBriefRepository(briefRepo)

	ready, err := svc.WarmEntryBrief(context.Background(), 18)
	require.NoError(t, err)
	require.False(t, ready)
	select {
	case saved := <-briefRepo.saveCh:
		require.Equal(t, "ready", saved.Status)
		require.Contains(t, saved.Brief, "FreshRSS")
		require.Contains(t, saved.Brief, "RSS")
		// 用中文译文生成，一句话摘要直接是目标语言，而不是英文原文。
		require.NotContains(t, saved.Brief, "self-hosted")
		require.NotContains(t, saved.Brief, "reader")
	case <-time.After(8 * time.Second):
		require.FailNow(t, "使用译文的一句话摘要超时")
	}
}

func TestEntryBrief_WaitsForInFlightTranslation(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	title := "FreshRSS release"
	content := "<p>FreshRSS is a self-hosted RSS reader.</p>"
	translated := "<p>FreshRSS 是一款开源自托管的 RSS 阅读器，支持多账号与 Fever API。</p>"
	entryRepo := repositorymock.NewMockEntryRepository(ctrl)
	entryRepo.EXPECT().GetByID(gomock.Any(), int64(19)).Return(model.Entry{
		ID: 19, Title: &title, Content: &content,
	}, nil).AnyTimes()

	briefRepo := newEntryBriefRepoStub()
	settings := newSettingsRepoStub()
	settings.data["ai.summary_language"] = "zh-CN"
	translationRepo := &transitioningTranslationRepoStub{
		translationRepoStub: &translationRepoStub{},
		untilDone:           3,
		translated:          translated,
	}
	svc := service.NewAIServiceWithFeedContext(
		&summaryRepoStub{}, translationRepo, &listTranslationRepoStub{},
		settings, ai.NewRateLimiter(100), entryRepo, nil,
	).WithEntryBriefRepository(briefRepo)

	ready, err := svc.WarmEntryBrief(context.Background(), 19)
	require.NoError(t, err)
	require.False(t, ready)
	select {
	case saved := <-briefRepo.saveCh:
		require.Equal(t, "ready", saved.Status)
		require.Contains(t, saved.Brief, "FreshRSS")
		require.NotContains(t, saved.Brief, "self-hosted")
		require.True(t, translationRepo.statusIdx >= translationRepo.untilDone, "应先等到翻译完成再生成摘要")
	case <-time.After(8 * time.Second):
		require.FailNow(t, "等待翻译后的一句话摘要超时")
	}
}

func TestEntryBrief_SummaryLocalModesSkipModel(t *testing.T) {
	for _, mode := range []string{"local", "free"} {
		t.Run(mode, func(t *testing.T) {
			ctrl := gomock.NewController(t)
			defer ctrl.Finish()

			var modelCalls atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				modelCalls.Add(1)
				w.Header().Set("Content-Type", "application/json")
				_, _ = w.Write([]byte(`{"choices":[{"message":{"role":"assistant","content":"模型不应该被调用"}}]}`))
			}))
			t.Cleanup(server.Close)
			settings := newBriefTestSettings(server)
			settings.data["ai.scene_summary"] = mode
			if mode == "free" {
				settings.data["ai.translate_channels"] = "[]"
			}
			title := "开源阅读器更新"
			content := "<p>这款开源阅读器新增离线摘要与本地规则整理，支持自托管部署。</p>"
			entryRepo := repositorymock.NewMockEntryRepository(ctrl)
			entryRepo.EXPECT().GetByID(gomock.Any(), int64(43)).Return(model.Entry{ID: 43, Title: &title, Content: &content}, nil).AnyTimes()
			briefRepo := newEntryBriefRepoStub()
			svc := service.NewAIServiceWithFeedContext(
				&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
				settings, ai.NewRateLimiter(100), entryRepo, nil,
			).WithEntryBriefRepository(briefRepo)

			ready, err := svc.WarmEntryBrief(context.Background(), 43)
			require.NoError(t, err)
			require.False(t, ready)
			select {
			case saved := <-briefRepo.saveCh:
				require.Equal(t, "ready", saved.Status)
				require.NotEmpty(t, saved.Brief)
				require.Equal(t, service.LocalSummaryProvider, saved.Provider)
				require.Equal(t, service.LocalBriefModel, saved.Model)
			case <-time.After(3 * time.Second):
				t.Fatal("entry brief was not saved")
			}
			require.Zero(t, modelCalls.Load(), "local summary modes must not call the AI model")
		})
	}
}
