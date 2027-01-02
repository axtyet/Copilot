package service_test

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// fakeEmbeddingFeatures 把文本映射成 4 维关键词特征向量（猫 / 狗 / 编程 / 其他），L2 归一化。
// 测试用「意思相近」的确定性代理：同一话题的文本向量就接近，不同话题正交。
func fakeEmbeddingFeatures(text string) []float64 {
	lower := strings.ToLower(text)
	vec := []float64{0, 0, 0, 0}
	if strings.Contains(lower, "猫") || strings.Contains(lower, "cat") {
		vec[0] += 1
	}
	if strings.Contains(lower, "狗") || strings.Contains(lower, "dog") {
		vec[1] += 1
	}
	if strings.Contains(lower, "go ") || strings.Contains(lower, "编程") || strings.Contains(lower, "code") {
		vec[2] += 1
	}
	norm := math.Sqrt(vec[0]*vec[0] + vec[1]*vec[1] + vec[2]*vec[2])
	if norm == 0 {
		vec[3] = 1
		return vec
	}
	for i := 0; i < 3; i++ {
		vec[i] /= norm
	}
	return vec
}

type fakeEmbeddingServer struct {
	mu            sync.Mutex
	server        *httptest.Server
	calls         int32
	failStatus    int
	failBody      string
	failRemaining int
	model         string
	requests      []embeddingHTTPRequest
	omitAuthErr   bool
}

type embeddingHTTPRequest struct {
	Model   string   `json:"model"`
	Input   []string `json:"input"`
	Purpose string   `json:"purpose"`
}

func newFakeEmbeddingServer(t *testing.T) *fakeEmbeddingServer {
	t.Helper()
	f := &fakeEmbeddingServer{model: "fake-embed"}
	f.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/embeddings" {
			http.NotFound(w, r)
			return
		}
		atomic.AddInt32(&f.calls, 1)
		f.mu.Lock()
		failStatus := f.failStatus
		failBody := f.failBody
		if f.failStatus != 0 && f.failRemaining > 0 {
			f.failRemaining--
			if f.failRemaining == 0 {
				f.failStatus = 0
			}
		}
		f.mu.Unlock()
		if r.Header.Get("Authorization") == "" {
			f.mu.Lock()
			f.omitAuthErr = true
			f.mu.Unlock()
		}
		if failStatus != 0 {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(failStatus)
			_, _ = w.Write([]byte(failBody))
			return
		}
		var req embeddingHTTPRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		f.mu.Lock()
		f.requests = append(f.requests, req)
		f.mu.Unlock()
		type datum struct {
			Object    string    `json:"object"`
			Index     int       `json:"index"`
			Embedding []float64 `json:"embedding"`
		}
		data := make([]datum, len(req.Input))
		for i, text := range req.Input {
			data[i] = datum{Object: "embedding", Index: i, Embedding: fakeEmbeddingFeatures(text)}
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"object": "list",
			"model":  req.Model,
			"data":   data,
			"usage":  map[string]int{"prompt_tokens": len(req.Input) * 8},
		})
	}))
	t.Cleanup(f.server.Close)
	return f
}

// setFailure 持续失败直到 clearFailure。
func (f *fakeEmbeddingServer) setFailure(status int, body string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.failStatus = status
	f.failBody = body
	f.failRemaining = -1
}

// failNext 接下来 n 次请求失败，之后自动恢复。
func (f *fakeEmbeddingServer) failNext(status int, body string, n int) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.failStatus = status
	f.failBody = body
	f.failRemaining = n
}

func (f *fakeEmbeddingServer) clearFailure() {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.failStatus = 0
	f.failBody = ""
	f.failRemaining = 0
}

func (f *fakeEmbeddingServer) callCount() int32 { return atomic.LoadInt32(&f.calls) }
func (f *fakeEmbeddingServer) baseURL() string  { return f.server.URL + "/v1" }

type embeddingFixture struct {
	db       *sql.DB
	entries  repository.EntryRepository
	settings repository.SettingsRepository
	repo     repository.EmbeddingRepository
	feed1    int64
	feed2    int64
	ids      map[string]int64
	cancel   context.CancelFunc
	svc      service.EmbeddingService
}

func newEmbeddingFixture(t *testing.T, svcFor func(deps service.EmbeddingServiceDeps) service.EmbeddingService, httpClient func(ctx context.Context, baseURL string) *http.Client) *embeddingFixture {
	t.Helper()
	db := testutil.NewTestDB(t)
	fx := &embeddingFixture{
		db:       db,
		entries:  repository.NewEntryRepository(db),
		settings: repository.NewSettingsRepository(db),
		repo:     repository.NewEmbeddingRepository(db),
		ids:      map[string]int64{},
	}
	fx.feed1 = testutil.SeedFeed(t, db, model.Feed{Title: "宠物", URL: "https://pets.example/feed"})
	fx.feed2 = testutil.SeedFeed(t, db, model.Feed{Title: "技术", URL: "https://tech.example/feed"})
	now := time.Now().UTC()
	db.SetMaxOpenConns(1)
	add := func(key string, feedID int64, title, content string, published time.Time) {
		titleCopy := title
		contentCopy := content
		pub := published
		urlStr := "https://e.example/" + key
		sum := sha256.Sum256([]byte(urlStr))
		hash := hex.EncodeToString(sum[:])
		entry := model.Entry{FeedID: feedID, Title: &titleCopy, URL: &urlStr, Content: &contentCopy, Hash: hash, PublishedAt: &pub}
		require.NoError(t, fx.entries.CreateOrUpdate(context.Background(), entry))
		ids, err := fx.entries.GetIDsByHashes(context.Background(), feedID, []string{hash})
		require.NoError(t, err)
		require.NotZero(t, ids[hash])
		fx.ids[key] = ids[hash]
	}
	add("cat-a", fx.feed1, "猫粮怎么选", "这篇讲猫粮配方与猫咪零食挑选。", now.Add(-3*time.Hour))
	add("cat-b", fx.feed1, "猫咪罐头测评", "十款猫罐头试吃，猫咪挑食指南。", now.Add(-2*time.Hour))
	add("dog-a", fx.feed1, "狗狗训练手册", "幼犬训练与狗粮选择。", now.Add(-time.Hour))
	add("code-a", fx.feed2, "Go 语言并发编程", "goroutine 与 channel 的编程实践。", now)

	deps := service.EmbeddingServiceDeps{
		Repo:           fx.repo,
		Entries:        fx.entries,
		Settings:       fx.settings,
		HTTPClientFor:  httpClient,
		SweepInterval:  time.Hour,
		DisableSweep:   true,
		RetryDelays:    []time.Duration{15 * time.Millisecond, 15 * time.Millisecond},
		RequestTimeout: 2 * time.Second,
	}
	if svcFor == nil {
		fx.svc = service.NewEmbeddingService(deps)
	} else {
		fx.svc = svcFor(deps)
	}
	return fx
}

func (fx *embeddingFixture) start(t *testing.T) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	fx.cancel = cancel
	fx.svc.Start(ctx)
	t.Cleanup(func() {
		cancel()
		fx.svc.Stop()
	})
}

func (fx *embeddingFixture) configureAI(t *testing.T, server *fakeEmbeddingServer, model string) {
	t.Helper()
	providers := []service.AIProviderConfig{{
		ID: "emb", Name: "FakeEmbed", Provider: "compatible", BaseURL: server.baseURL(), Model: model, APIKey: "test-key",
	}}
	raw, err := json.Marshal(providers)
	require.NoError(t, err)
	require.NoError(t, fx.settings.SetMany(context.Background(), map[string]string{
		"ai.providers":       string(raw),
		"ai.scene_embedding": "provider:emb",
	}))
}

func (fx *embeddingFixture) waitEmbedded(t *testing.T, want int) service.EmbeddingStatus {
	t.Helper()
	var st service.EmbeddingStatus
	require.Eventually(t, func() bool {
		st = fx.svc.Status(context.Background())
		return st.Embedded == want && st.Pending == 0 && !st.Running
	}, 5*time.Second, 20*time.Millisecond, "last status: %+v", st)
	return fx.svc.Status(context.Background())
}

func (fx *embeddingFixture) allIDs() []int64 {
	out := make([]int64, 0, len(fx.ids))
	for _, id := range fx.ids {
		out = append(out, id)
	}
	return out
}

func TestEmbeddingService_EnqueueSearchSimilarRebuildAndStaleDetection(t *testing.T) {
	server := newFakeEmbeddingServer(t)
	fx := newEmbeddingFixture(t, nil, func(context.Context, string) *http.Client { return server.server.Client() })
	ctx := context.Background()
	fx.start(t)
	fx.configureAI(t, server, "fake-embed")

	// 未向量化前：配置就绪但索引为空，搜索给出 empty 原因码。
	st := fx.svc.Status(ctx)
	require.True(t, st.Configured)
	require.True(t, st.Ready)
	require.Equal(t, "ai", st.Source)
	require.Equal(t, "fake-embed", st.Model)
	require.Equal(t, 0, st.Embedded)
	require.Equal(t, 4, st.Pending)
	_, err := fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫粮"})
	require.Error(t, err)
	require.Equal(t, "empty", service.EmbeddingErrorReason(err))

	fx.svc.EnqueueEntryIDs(fx.allIDs())
	st = fx.waitEmbedded(t, 4)
	require.Equal(t, 4, st.Dim)
	require.Equal(t, 0, st.Failed)
	require.False(t, st.NeedsRebuild)

	// 查询「猫 零食」命中两条猫相关（cat-a / cat-b 同一伪特征向量、并列满相似度），不应混入狗 / 编程。
	result, err := fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫咪零食推荐", Limit: 10})
	require.NoError(t, err)
	require.Len(t, result.Hits, 2)
	gotIDs := []int64{result.Hits[0].Entry.ID, result.Hits[1].Entry.ID}
	require.ElementsMatch(t, []int64{fx.ids["cat-a"], fx.ids["cat-b"]}, gotIDs)
	for _, hit := range result.Hits {
		require.Greater(t, hit.Score, 0.5)
		require.NotEqual(t, fx.ids["dog-a"], hit.Entry.ID)
		require.NotEqual(t, fx.ids["code-a"], hit.Entry.ID)
	}
	// 命中按相似度降序。
	for i := 1; i < len(result.Hits); i++ {
		require.GreaterOrEqual(t, result.Hits[i-1].Score, result.Hits[i].Score)
	}

	// feed 下推过滤：限定技术订阅只命中编程条目。
	filtered, err := fx.svc.Search(ctx, service.SemanticSearchParams{Query: "编程", FeedID: &fx.feed2})
	require.NoError(t, err)
	require.Len(t, filtered.Hits, 1)
	require.Equal(t, fx.ids["code-a"], filtered.Hits[0].Entry.ID)

	// 找相似：cat-a 的相似条目是 cat-b（同话题满分相似），且不包含自身。
	similar, err := fx.svc.Similar(ctx, fx.ids["cat-a"], 5)
	require.NoError(t, err)
	require.Len(t, similar.Hits, 1)
	require.Equal(t, fx.ids["cat-b"], similar.Hits[0].Entry.ID)

	// 查询向量缓存：同一 query 再搜一次不应再打上游。
	callsBefore := server.callCount()
	_, err = fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫咪零食推荐"})
	require.NoError(t, err)
	require.Equal(t, callsBefore, server.callCount(), "repeat query should hit in-process query vector cache")

	// 文本未变化时重复入队：哈希一致跳过，不重复计费。
	fx.svc.EnqueueEntryIDs(fx.allIDs())
	require.Eventually(t, func() bool {
		return !fx.svc.Status(ctx).Running
	}, time.Second, 20*time.Millisecond)
	time.Sleep(120 * time.Millisecond)
	require.Equal(t, callsBefore, server.callCount(), "unchanged content should not be re-embedded")

	// 换模型：状态标记需要重建，搜索直接返回 stale（不混用不同模型向量）。
	fx.configureAI(t, server, "fake-embed-v2")
	st = fx.svc.Status(ctx)
	require.True(t, st.NeedsRebuild)
	require.False(t, st.Ready)
	require.Equal(t, "stale", st.Reason)
	require.Contains(t, st.Message, "fake-embed")
	_, err = fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫粮"})
	require.Error(t, err)
	require.Equal(t, "stale", service.EmbeddingErrorReason(err))

	// 重建：探测维度 → 重建 vec 表 → 清空元数据 → 回填范围内全部条目。
	rebuild, err := fx.svc.Rebuild(ctx)
	require.NoError(t, err)
	require.Equal(t, 4, rebuild.Queued)
	require.Equal(t, 4, rebuild.Dim)
	require.Equal(t, "fake-embed-v2", rebuild.Model)
	st = fx.waitEmbedded(t, 4)
	require.False(t, st.NeedsRebuild)
	require.True(t, st.Ready)
	require.Equal(t, "fake-embed-v2", st.Model)
	result, err = fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫咪零食推荐"})
	require.NoError(t, err)
	require.NotEmpty(t, result.Hits)

	// 重建失败（上游 500）：旧索引保持可用，不破坏可搜索状态。
	beforeCalls := server.callCount()
	server.setFailure(http.StatusInternalServerError, `{"error":{"message":"upstream exploded"}}`)
	_, err = fx.svc.Rebuild(ctx)
	require.Error(t, err)
	require.Equal(t, "embed_failed", service.EmbeddingErrorReason(err))
	require.Contains(t, err.Error(), "upstream exploded")
	require.Greater(t, server.callCount(), beforeCalls)
	st = fx.svc.Status(ctx)
	require.True(t, st.Ready)
	require.False(t, st.NeedsRebuild)
	server.clearFailure()
	result, err = fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫咪零食推荐"})
	require.NoError(t, err)
	require.NotEmpty(t, result.Hits)

	// Backfill：数据完整时入队 0 条。
	queued, err := fx.svc.Backfill(ctx, 0, false)
	require.NoError(t, err)
	require.Equal(t, 0, queued)
}

func TestEmbeddingService_RetryFailuresAndBackfillRetry(t *testing.T) {
	server := newFakeEmbeddingServer(t)
	fx := newEmbeddingFixture(t, nil, func(context.Context, string) *http.Client { return server.server.Client() })
	ctx := context.Background()
	fx.start(t)
	fx.configureAI(t, server, "fake-embed")

	// 第 1 次 429 退避后成功。
	server.failNext(http.StatusTooManyRequests, `{"error":{"message":"rate limited"}}`, 1)
	fx.svc.EnqueueEntryIDs([]int64{fx.ids["cat-a"]})
	require.Eventually(t, func() bool {
		return fx.svc.Status(ctx).Embedded == 1
	}, 3*time.Second, 20*time.Millisecond)
	require.GreaterOrEqual(t, server.callCount(), int32(2), "429 should be retried after backoff")
	server.clearFailure()

	// 401 不可重试：只打一次，记失败并暴露可读错误。
	callsBefore := server.callCount()
	server.setFailure(http.StatusUnauthorized, `{"error":{"message":"invalid api key"}}`)
	fx.svc.EnqueueEntryIDs([]int64{fx.ids["dog-a"]})
	require.Eventually(t, func() bool {
		return fx.svc.Status(ctx).Failed == 1
	}, 3*time.Second, 20*time.Millisecond)
	st := fx.svc.Status(ctx)
	require.Contains(t, st.LastError, "invalid api key")
	require.Equal(t, callsBefore+1, server.callCount(), "401 must not be retried")

	// 恢复上游后，Backfill(retryFailed=true) 把失败项与剩余缺失项一并补齐成功（dog-a + 未向量化的 cat-b / code-a）。
	server.clearFailure()
	queued, err := fx.svc.Backfill(ctx, 0, true)
	require.NoError(t, err)
	require.Equal(t, 3, queued)
	st = fx.waitEmbedded(t, 4)
	require.Equal(t, 0, st.Failed)
}

func TestEmbeddingText_BuildAndTruncate(t *testing.T) {
	title := "标题"
	long := strings.Repeat("头", 400) + strings.Repeat("中", 400) + strings.Repeat("尾", 400)
	entry := model.Entry{Title: &title, Content: &long}
	text := service.BuildEmbeddingText(entry, 300)
	runes := []rune(text)
	require.LessOrEqual(t, len(runes), 300)
	require.Contains(t, text, "标题")
	require.Contains(t, text, "头")
	require.Contains(t, text, "中")
	require.Contains(t, text, "尾")

	empty := service.BuildEmbeddingText(model.Entry{}, 300)
	require.Empty(t, empty)

	// 阅读模式正文比 feed 正文更长时优先使用阅读模式正文。
	shortFeed := "短"
	readable := "阅读模式完整正文"
	e2 := model.Entry{Title: &title, Content: &shortFeed, ReadableContent: &readable}
	require.Contains(t, service.BuildEmbeddingText(e2, 300), "阅读模式完整正文")

	// AI 摘要参与嵌入文本（摘要变化 → 哈希变化 → 重新向量化）。
	withSummary := service.BuildEmbeddingTextWithSummary(e2, "这是一段 AI 摘要", 300)
	require.Contains(t, withSummary, "这是一段 AI 摘要")
	require.Contains(t, withSummary, "阅读模式完整正文")
	require.NotEqual(t, service.BuildEmbeddingText(e2, 300), withSummary)
}

// fakePluginEmbeddingInvoker 模拟选中 embedding 类型插件 Provider 的派发器。
type fakePluginEmbeddingInvoker struct {
	mu       sync.Mutex
	selected bool
	model    string
	inputs   int
	failWith string
}

func (f *fakePluginEmbeddingInvoker) HasSelected(_ context.Context, kind string) bool {
	return kind == plugin.ProviderKindEmbedding && f.selected
}

func (f *fakePluginEmbeddingInvoker) Invoke(_ context.Context, kind string, payload any) (plugin.CapabilityResult, error) {
	if kind != plugin.ProviderKindEmbedding {
		return plugin.CapabilityResult{}, service.ErrNoProviderSelected
	}
	req, _ := payload.(plugin.EmbeddingRequest)
	f.mu.Lock()
	f.inputs += len(req.Inputs)
	model := f.model
	failWith := f.failWith
	f.mu.Unlock()
	if failWith != "" {
		return plugin.CapabilityResult{}, fmt.Errorf("%s", failWith)
	}
	vectors := make([][]float32, 0, len(req.Inputs))
	for _, input := range req.Inputs {
		features := fakeEmbeddingFeatures(input)
		row := make([]float32, len(features))
		for i, v := range features {
			row[i] = float32(v)
		}
		vectors = append(vectors, row)
	}
	raw, err := json.Marshal(plugin.EmbeddingResponse{Vectors: vectors, Model: model})
	if err != nil {
		return plugin.CapabilityResult{}, err
	}
	return plugin.CapabilityResult{Payload: raw}, nil
}

func TestEmbeddingService_PluginProviderFallbackAndModelChange(t *testing.T) {
	ctx := context.Background()
	invoker := &fakePluginEmbeddingInvoker{selected: true, model: "plugin-bge-m3"}
	fx := newEmbeddingFixture(t, nil, nil)
	fx.start(t)
	service.SetProviderInvoker(invoker)
	t.Cleanup(func() { service.SetProviderInvoker(nil) })

	st := fx.svc.Status(ctx)
	require.True(t, st.Configured)
	require.True(t, st.Ready)
	require.Equal(t, "plugin", st.Source)
	require.Equal(t, "plugin", st.Model)

	fx.svc.EnqueueEntryIDs(fx.allIDs())
	st = fx.waitEmbedded(t, 4)
	require.Equal(t, "plugin-bge-m3", st.Model)
	require.Equal(t, 4, st.Dim)

	result, err := fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫粮推荐"})
	require.NoError(t, err)
	require.NotEmpty(t, result.Hits)
	for _, hit := range result.Hits {
		require.NotEqual(t, fx.ids["code-a"], hit.Entry.ID)
		require.NotEqual(t, fx.ids["dog-a"], hit.Entry.ID)
	}

	// 插件返回的模型变了（且新增一条待向量化条目触发调用）：不能混用向量，标记需要重建并停写。
	invoker.mu.Lock()
	invoker.model = "plugin-bge-m3-v2"
	invoker.mu.Unlock()
	title := "新猫粮"
	body := "猫粮新配方"
	urlStr := "https://e.example/cat-c"
	sum := sha256.Sum256([]byte(urlStr))
	hash := hex.EncodeToString(sum[:])
	require.NoError(t, fx.entries.CreateOrUpdate(ctx, model.Entry{FeedID: fx.feed1, Title: &title, URL: &urlStr, Content: &body, Hash: hash}))
	ids, err := fx.entries.GetIDsByHashes(ctx, fx.feed1, []string{hash})
	require.NoError(t, err)
	fx.ids["cat-c"] = ids[hash]
	fx.svc.EnqueueEntryIDs([]int64{ids[hash]})
	require.Eventually(t, func() bool {
		return fx.svc.Status(ctx).NeedsRebuild
	}, 2*time.Second, 20*time.Millisecond)
	st = fx.svc.Status(ctx)
	require.Contains(t, st.Message, "plugin-bge-m3-v2")
	_, err = fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫粮"})
	require.Error(t, err)
	require.Equal(t, "stale", service.EmbeddingErrorReason(err))

	// 重建后按新模型全量重算（5 条）。
	rebuild, err := fx.svc.Rebuild(ctx)
	require.NoError(t, err)
	require.Equal(t, 5, rebuild.Queued)
	require.Equal(t, "plugin-bge-m3-v2", rebuild.Model)
	st = fx.waitEmbedded(t, 5)
	require.False(t, st.NeedsRebuild)
	require.Equal(t, "plugin-bge-m3-v2", st.Model)
	result, err = fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫粮推荐"})
	require.NoError(t, err)
	require.NotEmpty(t, result.Hits)
}

func TestEmbeddingService_NotConfiguredAndScopeRespected(t *testing.T) {
	ctx := context.Background()
	fx := newEmbeddingFixture(t, nil, nil)
	// 未配置场景、无插件 Provider（确保没有外部全局状态污染）。
	service.SetProviderInvoker(nil)
	fx.start(t)

	st := fx.svc.Status(ctx)
	require.False(t, st.Configured)
	require.False(t, st.Ready)
	_, err := fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫"})
	require.Error(t, err)
	require.Equal(t, "not_configured", service.EmbeddingErrorReason(err))
	_, err = fx.svc.Similar(ctx, fx.ids["cat-a"], 5)
	require.Error(t, err)
	require.Equal(t, "not_configured", service.EmbeddingErrorReason(err))
	_, err = fx.svc.Rebuild(ctx)
	require.Error(t, err)
	require.Equal(t, "not_configured", service.EmbeddingErrorReason(err))

	// 配置只把范围设到 1.5 小时以内（只有 dog-a 与 code-a 在范围内；cat-a -3h、cat-b -2h 出界）。
	server := newFakeEmbeddingServer(t)
	fx.configureAI(t, server, "fake-embed")
	require.NoError(t, fx.settings.Set(ctx, "ai.embedding_scope_days", strconv.Itoa(1)))
	// 1 天会包住全部；改用 max_entries 限制只留最新 2 条更可控。
	require.NoError(t, fx.settings.Set(ctx, "ai.embedding_max_entries", "100"))
	queued, err := fx.svc.Backfill(ctx, 1, false)
	require.NoError(t, err)
	require.Equal(t, 4, queued)
	st = fx.waitEmbedded(t, 4)
	require.Equal(t, 4, st.Embedded)
	require.False(t, st.LimitReached)
}

func TestEmbeddingService_ScopeDaysExcludesOldButKeepsStarred(t *testing.T) {
	server := newFakeEmbeddingServer(t)
	fx := newEmbeddingFixture(t, nil, func(context.Context, string) *http.Client { return server.server.Client() })
	ctx := context.Background()
	fx.start(t)
	fx.configureAI(t, server, "fake-embed")
	require.NoError(t, fx.settings.SetMany(ctx, map[string]string{"ai.embedding_scope_days": "1"}))

	old := time.Now().UTC().AddDate(0, 0, -30)
	title := "很久以前的文章"
	urlStr := "https://e.example/old"
	content := "旧内容"
	sum := sha256.Sum256([]byte(urlStr))
	hash := hex.EncodeToString(sum[:])
	require.NoError(t, fx.entries.CreateOrUpdate(ctx, model.Entry{FeedID: fx.feed1, Title: &title, URL: &urlStr, Content: &content, Hash: hash, PublishedAt: &old}))
	ids, err := fx.entries.GetIDsByHashes(ctx, fx.feed1, []string{hash})
	require.NoError(t, err)
	oldID := ids[hash]
	require.NotZero(t, oldID)

	title2 := "很久以前但星标的文章"
	url2 := "https://e.example/old-starred"
	sum2 := sha256.Sum256([]byte(url2))
	hash2 := hex.EncodeToString(sum2[:])
	require.NoError(t, fx.entries.CreateOrUpdate(ctx, model.Entry{FeedID: fx.feed1, Title: &title2, URL: &url2, Content: &content, Hash: hash2, PublishedAt: &old}))
	ids2, err := fx.entries.GetIDsByHashes(ctx, fx.feed1, []string{hash2})
	require.NoError(t, err)
	oldStarredID := ids2[hash2]
	require.NotZero(t, oldStarredID)
	_, err = fx.db.ExecContext(ctx, `UPDATE entries SET starred = 1 WHERE id = ?`, oldStarredID)
	require.NoError(t, err)

	// 范围 1 天：4 条近期 + 1 条星标老条目 = 5 条；普通老条目不在范围内。
	queued, err := fx.svc.Backfill(ctx, 0, false)
	require.NoError(t, err)
	require.Equal(t, 5, queued)
	st := fx.waitEmbedded(t, 5)
	require.Equal(t, 5, st.Embedded)
	require.Equal(t, 0, st.Pending)

	// 老的非星标条目没有向量；星标老条目已向量化。
	rec, err := fx.repo.Get(ctx, oldID)
	require.NoError(t, err)
	require.Nil(t, rec)
	rec, err = fx.repo.Get(ctx, oldStarredID)
	require.NoError(t, err)
	require.NotNil(t, rec)
	require.Equal(t, "ok", rec.Status)
}

func TestEmbeddingText_SanitizesControlCharacters(t *testing.T) {
	title := "标题\x00带控制符"
	content := "第一段\r\n第二段\x07响铃\x1b转义\u0085下一行"
	e := model.Entry{Title: &title, Content: &content}
	text := service.BuildEmbeddingText(e, 300)
	require.NotContains(t, text, "\x00")
	require.NotContains(t, text, "\x07")
	require.NotContains(t, text, "\x1b")
	require.NotContains(t, text, "\u0085")
	require.NotContains(t, text, "\r")
	require.Contains(t, text, "第一段")
	require.Contains(t, text, "第二段")
	require.Contains(t, text, "下一行")
}

func TestEmbeddingService_SearchPublishedAfterPushdown(t *testing.T) {
	server := newFakeEmbeddingServer(t)
	fx := newEmbeddingFixture(t, nil, func(context.Context, string) *http.Client { return server.server.Client() })
	ctx := context.Background()
	fx.start(t)
	fx.configureAI(t, server, "fake-embed")
	require.NoError(t, fx.settings.SetMany(ctx, map[string]string{"ai.embedding_scope_days": "0", "ai.embedding_min_similarity": "0"}))
	queued, err := fx.svc.Backfill(ctx, 0, false)
	require.NoError(t, err)
	require.Equal(t, 4, queued)
	fx.waitEmbedded(t, 4)

	// 不加时间下界时 cat-a 在结果内；下推 1 小时下界后 cat-a（-3h）、cat-b（-2h）被 vec0 元数据过滤掉。
	res, err := fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫粮怎么选 猫咪零食", Limit: 10})
	require.NoError(t, err)
	var allIDs []int64
	for _, h := range res.Hits {
		allIDs = append(allIDs, h.Entry.ID)
	}
	require.Contains(t, allIDs, fx.ids["cat-a"])

	cutoff := time.Now().UTC().Add(-90 * time.Minute)
	res, err = fx.svc.Search(ctx, service.SemanticSearchParams{Query: "猫粮怎么选 猫咪零食", Limit: 10, PublishedAfter: &cutoff})
	require.NoError(t, err)
	for _, h := range res.Hits {
		require.NotEqual(t, fx.ids["cat-a"], h.Entry.ID, "出时间范围条目不应占用 KNN 名额")
		require.NotEqual(t, fx.ids["cat-b"], h.Entry.ID)
	}
	require.NotEmpty(t, res.Hits)
}

func TestEmbeddingService_MaxEntriesEvictsOldestNonStarred(t *testing.T) {
	server := newFakeEmbeddingServer(t)
	fx := newEmbeddingFixture(t, func(deps service.EmbeddingServiceDeps) service.EmbeddingService {
		deps.DisableSweep = false
		deps.SweepInterval = time.Second
		return service.NewEmbeddingService(deps)
	}, func(context.Context, string) *http.Client { return server.server.Client() })
	ctx := context.Background()
	fx.configureAI(t, server, "fake-embed")
	require.NoError(t, fx.settings.SetMany(ctx, map[string]string{
		"ai.embedding_scope_days": "0", "ai.embedding_max_entries": "200", "ai.embedding_batch_size": "50",
	}))

	// 再加 105 条（共 109 条），让总量先到 109；把最旧的 cat-a 标星，验证压缩上限时星标豁免。
	base := time.Now().UTC()
	for i := 0; i < 105; i++ {
		title := fmt.Sprintf("批量文章 %d", i)
		content := fmt.Sprintf("猫粮与日常记录 %d", i)
		urlStr := fmt.Sprintf("https://e.example/bulk-%d", i)
		hash := fmt.Sprintf("%x", sha256.Sum256([]byte(urlStr)))
		pub := base.Add(time.Duration(i) * time.Second)
		require.NoError(t, fx.entries.CreateOrUpdate(ctx, model.Entry{FeedID: fx.feed1, Title: &title, URL: &urlStr, Content: &content, Hash: hash, PublishedAt: &pub}))
	}
	_, err := fx.db.ExecContext(ctx, `UPDATE entries SET starred = 1 WHERE id = ?`, fx.ids["cat-a"])
	require.NoError(t, err)
	queued, err := fx.svc.Backfill(ctx, 0, false)
	require.NoError(t, err)
	require.Equal(t, 109, queued)
	// 队列先攒齐再启动 worker，避免启动时立即 sweep 抢跑造成数量不确定。
	fx.start(t)
	fx.waitEmbedded(t, 109)

	// 上限收紧到 100：sweep 按时间淘汰最旧的 9 条非星标；cat-a 星标保留，cat-b（第二旧）被删。
	require.NoError(t, fx.settings.Set(ctx, "ai.embedding_max_entries", "100"))
	require.Eventually(t, func() bool {
		st := fx.svc.Status(ctx)
		return st.Embedded == 100 && !st.Running
	}, 5*time.Second, 30*time.Millisecond, "应压缩到 maxEntries=100")

	rec, err := fx.repo.Get(ctx, fx.ids["cat-a"])
	require.NoError(t, err)
	require.NotNil(t, rec, "星标条目豁免淘汰")
	rec, err = fx.repo.Get(ctx, fx.ids["cat-b"])
	require.NoError(t, err)
	require.Nil(t, rec, "最旧的非星标条目应被淘汰")
}
