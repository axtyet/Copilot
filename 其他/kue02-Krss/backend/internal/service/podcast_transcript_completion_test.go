package service

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/pkg/network"
)

func TestNormalizeTranscriptLanguage(t *testing.T) {
	cases := map[string]string{
		"":                 "auto",
		"auto":             "auto",
		"自动":               "auto",
		"English":          "en",
		"english":          "en",
		"中文":               "zh",
		"chinese":          "zh",
		"zh-CN":            "zh",
		"zh_Hans":          "zh",
		"粤语":               "yue",
		"Japanese":         "ja",
		"ko-KR":            "ko",
		"português":        "pt",
		"eng":              "en",
		"english language": "",
	}
	for raw, want := range cases {
		require.Equal(t, want, normalizeTranscriptLanguage(raw), "raw=%q", raw)
	}
}

func TestValidateLocalWhisperBinary(t *testing.T) {
	t.Setenv("KRSS_WHISPER_BIN", "")
	t.Setenv("WHISPER_CPP_BIN", "")
	dataDir := t.TempDir()
	binDir := filepath.Join(dataDir, "bin")
	require.NoError(t, os.MkdirAll(binDir, 0o755))
	allowed := filepath.Join(binDir, "whisper-cli")
	require.NoError(t, os.WriteFile(allowed, []byte("#!/bin/sh\n"), 0o755))

	got, err := validateLocalWhisperBinary(allowed, dataDir)
	require.NoError(t, err)
	require.Equal(t, allowed, got)

	// 任意目录下的同名二进制不允许。
	outsideDir := t.TempDir()
	outside := filepath.Join(outsideDir, "whisper-cli")
	require.NoError(t, os.WriteFile(outside, []byte("#!/bin/sh\n"), 0o755))
	_, err = validateLocalWhisperBinary(outside, dataDir)
	require.Error(t, err)

	// 受信任目录里也不能指向 sh 等任意程序。
	_, err = validateLocalWhisperBinary("/bin/sh", dataDir)
	require.Error(t, err)

	// 相对路径与不可执行文件拒绝。
	_, err = validateLocalWhisperBinary("bin/whisper-cli", dataDir)
	require.Error(t, err)
	notExec := filepath.Join(binDir, "whisper")
	require.NoError(t, os.WriteFile(notExec, []byte("x"), 0o644))
	_, err = validateLocalWhisperBinary(notExec, dataDir)
	require.Error(t, err)

	// 运维通过环境变量显式指定的路径放行（即使不在受信任目录/文件名不同）。
	t.Setenv("KRSS_WHISPER_BIN", outside)
	got, err = validateLocalWhisperBinary(outside, dataDir)
	require.NoError(t, err)
	require.Equal(t, outside, got)
}

func TestTranscribeCloudChunk_NonVerboseFallbackAndOffsets(t *testing.T) {
	audioPath := filepath.Join(t.TempDir(), "chunk.mp3")
	require.NoError(t, os.WriteFile(audioPath, []byte("fake-audio"), 0o644))

	var calls atomic.Int32
	var formats []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "/v1/audio/transcriptions", r.URL.Path)
		require.NoError(t, r.ParseMultipartForm(4<<20))
		format := r.FormValue("response_format")
		formats = append(formats, format)
		call := calls.Add(1)
		if format == "verbose_json" {
			w.WriteHeader(http.StatusBadRequest)
			_, _ = w.Write([]byte(`{"error":"response_format verbose_json is not supported"}`))
			return
		}
		require.Equal(t, int32(2), call)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"text":     "Fallback sentence one. Fallback sentence two.",
			"language": "en",
		})
	}))
	defer server.Close()

	svc := NewPodcastTranscriptService(nil, nil, nil, nil, network.NewClientFactoryForTest(server.Client()), t.TempDir()).(*podcastTranscriptService)
	segments, lang, err := svc.transcribeCloudChunk(context.Background(), resolvedASRConfig{
		BaseURL: server.URL + "/v1", APIKey: "test-key", Model: "whisper-1",
	}, audioChunk{
		path: audioPath, name: "chunk.mp3", offset: 600.25, duration: 10,
	}, "en", "prompt")
	require.NoError(t, err)
	require.Equal(t, "en", lang)
	require.Equal(t, []string{"verbose_json", "json"}, formats)
	require.NotEmpty(t, segments)
	require.InDelta(t, 600.25, segments[0].Start, 0.001)
	require.InDelta(t, 610.25, segments[len(segments)-1].End, 0.001)
	require.Contains(t, segments[0].Text, "Fallback")
}

func TestTranscribeCloudChunk_VerboseSegmentsApplyOffset(t *testing.T) {
	audioPath := filepath.Join(t.TempDir(), "chunk.mp3")
	require.NoError(t, os.WriteFile(audioPath, []byte("fake-audio"), 0o644))

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.NoError(t, r.ParseMultipartForm(4<<20))
		require.Equal(t, "verbose_json", r.FormValue("response_format"))
		_ = json.NewEncoder(w).Encode(map[string]any{
			"language": "en",
			"segments": []map[string]any{
				{"start": 1.0, "end": 2.5, "text": " hello chunk "},
			},
		})
	}))
	defer server.Close()

	svc := NewPodcastTranscriptService(nil, nil, nil, nil, network.NewClientFactoryForTest(server.Client()), t.TempDir()).(*podcastTranscriptService)
	segments, lang, err := svc.transcribeCloudChunk(context.Background(), resolvedASRConfig{
		BaseURL: server.URL, APIKey: "test-key", Model: "whisper-1",
	}, audioChunk{
		path: audioPath, name: "chunk.mp3", offset: 600, duration: 10,
	}, "en", "")
	require.NoError(t, err)
	require.Equal(t, "en", lang)
	require.Len(t, segments, 1)
	require.InDelta(t, 601, segments[0].Start, 0.001)
	require.InDelta(t, 602.5, segments[0].End, 0.001)
	require.Equal(t, "hello chunk", segments[0].Text)
}

func TestResolveCloudASRConfig_UsesASRProviderModelAsDefault(t *testing.T) {
	db := testutil.NewTestDB(t)
	settings := repository.NewSettingsRepository(db)
	ctx := context.Background()
	providers := []AIProviderConfig{
		{ID: "p1", Name: "Custom", Provider: "openai", BaseURL: "https://example.com/v1", APIKey: "k", Model: "whisper-large-v3"},
		{ID: "p2", Name: "Chat", Provider: "openai", BaseURL: "https://example.com/v1", APIKey: "k", Model: "gpt-4o-mini"},
	}
	raw, err := json.Marshal(providers)
	require.NoError(t, err)
	require.NoError(t, settings.Set(ctx, "ai.providers", string(raw)))
	require.NoError(t, settings.Set(ctx, "ai.active_provider_id", "p1"))

	svc := NewPodcastTranscriptService(nil, nil, nil, settings, nil, t.TempDir()).(*podcastTranscriptService)
	cfg, err := svc.resolveCloudASRConfig(ctx, "p1", "")
	require.NoError(t, err)
	require.Equal(t, "whisper-large-v3", cfg.Model)

	// 聊天模型仍回落到 whisper-1，避免把 gpt-4o-mini 发给 /audio/transcriptions。
	cfg, err = svc.resolveCloudASRConfig(ctx, "p2", "")
	require.NoError(t, err)
	require.Equal(t, defaultCloudASRModel, cfg.Model)

	// 显式模型 > 全局 ASR 设置 > provider 默认模型。
	require.NoError(t, settings.Set(ctx, "podcast.asr_cloud_model", "whisper-global"))
	cfg, err = svc.resolveCloudASRConfig(ctx, "p2", "")
	require.NoError(t, err)
	require.Equal(t, "whisper-global", cfg.Model)
	cfg, err = svc.resolveCloudASRConfig(ctx, "p2", "whisper-override")
	require.NoError(t, err)
	require.Equal(t, "whisper-override", cfg.Model)
}

func TestPodcastTranscriptService_AutoBackfillOnFirstOpen(t *testing.T) {
	var feedHits atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/feed.xml" {
			http.NotFound(w, r)
			return
		}
		feedHits.Add(1)
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = fmt.Fprintf(w, `<?xml version="1.0"?>
<rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0">
<channel><title>Old Feed</title><item>
<title>Old Episode</title>
<link>http://%s/ep-old</link>
<enclosure url="http://%s/ep-old.mp3" type="audio/mpeg" length="1"/>
<podcast:transcript url="http://%s/ep-old.vtt" type="text/vtt" language="en"/>
</item><item>
<title>No Transcript Episode</title>
<link>http://%s/ep-none</link>
<enclosure url="http://%s/ep-none.mp3" type="audio/mpeg" length="1"/>
</item></channel></rss>`, r.Host, r.Host, r.Host, r.Host, r.Host)
	}))
	defer server.Close()

	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	transcriptRepo := repository.NewPodcastTranscriptRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Old Feed", URL: server.URL + "/feed.xml", Type: "podcast"})
	entry := model.Entry{
		FeedID:       feedID,
		Hash:         "old-entry-auto-backfill",
		Title:        strPtr("Old Episode"),
		URL:          strPtr(server.URL + "/ep-old"),
		EnclosureURL: strPtr(server.URL + "/ep-old.mp3"),
	}
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, entry))
	stored, err := entryRepo.GetExistingEntry(ctx, feedID, entry.Hash, "")
	require.NoError(t, err)
	require.NotNil(t, stored)

	svc := NewPodcastTranscriptService(transcriptRepo, entryRepo, feedRepo, settingsRepo,
		network.NewClientFactoryForTest(server.Client()), t.TempDir())
	status, err := svc.GetStatus(ctx, stored.ID)
	require.NoError(t, err)
	require.Empty(t, status.Transcript)
	require.Len(t, status.Sources, 1)
	require.Equal(t, server.URL+"/ep-old.vtt", status.Sources[0].URL)
	require.Equal(t, int32(1), feedHits.Load())

	// 没有字幕的老条目也只自动尝试一次：第一次拉 feed 确认没有字幕，之后不再重复拉。
	noTranscript := model.Entry{
		FeedID:       feedID,
		Hash:         "old-entry-no-transcript",
		Title:        strPtr("No Transcript Episode"),
		URL:          strPtr(server.URL + "/ep-none"),
		EnclosureURL: strPtr(server.URL + "/ep-none.mp3"),
	}
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, noTranscript))
	noTranscriptStored, err := entryRepo.GetExistingEntry(ctx, feedID, noTranscript.Hash, "")
	require.NoError(t, err)
	require.NotNil(t, noTranscriptStored)
	status, err = svc.GetStatus(ctx, noTranscriptStored.ID)
	require.NoError(t, err)
	require.Empty(t, status.Sources)
	require.Equal(t, int32(2), feedHits.Load())
	_, err = svc.GetStatus(ctx, noTranscriptStored.ID)
	require.NoError(t, err)
	require.Equal(t, int32(2), feedHits.Load())
}

func TestPodcastTranscriptService_SwitchVariantsAndCancel(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	transcriptRepo := repository.NewPodcastTranscriptRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Switch", URL: "https://example.com/switch-feed", Type: "podcast"})
	entryID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("ep"), URL: strPtr("https://example.com/ep")})

	// 直接通过仓库写入两版字幕（不走网络）：feed + generated 共存。
	claim := model.PodcastTranscriptJob{EntryID: entryID, Status: "processing", Engine: "feed", Token: "switch-feed"}
	claimed, err := transcriptRepo.ClaimTranscriptJob(ctx, claim)
	require.NoError(t, err)
	require.True(t, claimed)
	require.NoError(t, transcriptRepo.CompleteTranscriptJob(ctx, model.PodcastTranscript{
		EntryID: entryID, Source: "feed", Format: "vtt", Language: "en", Text: "feed text",
		Segments: []model.PodcastTranscriptSegment{{Start: 0, End: 1, Text: "feed text"}}, UpdatedAt: time.Now().UTC(),
	}, "switch-feed"))

	claim.Token = "switch-generated"
	claim.Engine = "cloud"
	claimed, err = transcriptRepo.ClaimTranscriptJob(ctx, claim)
	require.NoError(t, err)
	require.True(t, claimed)
	require.NoError(t, transcriptRepo.CompleteTranscriptJob(ctx, model.PodcastTranscript{
		EntryID: entryID, Source: "generated", Format: "asr", Language: "en", Text: "generated text",
		Segments: []model.PodcastTranscriptSegment{{Start: 0, End: 1, Text: "generated text"}}, UpdatedAt: time.Now().UTC(),
	}, "switch-generated"))

	svc := NewPodcastTranscriptService(transcriptRepo, entryRepo, feedRepo, settingsRepo,
		network.NewClientFactoryForTest(nil), t.TempDir())
	status, err := svc.GetStatus(ctx, entryID)
	require.NoError(t, err)
	require.NotNil(t, status.Transcript)
	require.Equal(t, "generated", status.Transcript.Source)
	require.Len(t, status.Variants, 2)

	status, err = svc.SelectTranscriptSource(ctx, entryID, "feed")
	require.NoError(t, err)
	require.Equal(t, "feed", status.Transcript.Source)
	require.Equal(t, "feed text", status.Transcript.Text)

	status, err = svc.SelectTranscriptSource(ctx, entryID, "generated")
	require.NoError(t, err)
	require.Equal(t, "generated", status.Transcript.Source)

	_, err = svc.SelectTranscriptSource(ctx, entryID, "missing")
	require.ErrorIs(t, err, ErrInvalid)

	// 取消运行中的 feed 拉取：下载请求被中止、任务对外消失、不会生成半截字幕。
	slowStarted := make(chan struct{}, 1)
	slowServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/slow.vtt" {
			select {
			case slowStarted <- struct{}{}:
			default:
			}
			<-r.Context().Done()
			return
		}
		http.NotFound(w, r)
	}))
	defer slowServer.Close()

	slowFeedID := testutil.SeedFeed(t, db, model.Feed{Title: "Slow", URL: "https://example.com/slow-feed", Type: "podcast"})
	slowEntry := model.Entry{
		FeedID:       slowFeedID,
		Hash:         "slow-cancel",
		Title:        strPtr("Slow Episode"),
		URL:          strPtr("https://example.com/slow-ep"),
		EnclosureURL: strPtr("https://example.com/slow-ep.mp3"),
		TranscriptSources: []model.PodcastTranscriptSource{
			{URL: slowServer.URL + "/slow.vtt", Type: "text/vtt", Language: "en"},
		},
	}
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, slowEntry))
	slowStored, err := entryRepo.GetExistingEntry(ctx, slowFeedID, slowEntry.Hash, "")
	require.NoError(t, err)
	require.NotNil(t, slowStored)
	slowSvc := NewPodcastTranscriptService(transcriptRepo, entryRepo, feedRepo, settingsRepo,
		network.NewClientFactoryForTest(slowServer.Client()), t.TempDir())

	_, err = slowSvc.StartFeedFetch(ctx, slowStored.ID, "")
	require.NoError(t, err)
	select {
	case <-slowStarted:
	case <-time.After(3 * time.Second):
		t.Fatal("slow transcript fetch did not start")
	}
	cancelled, err := slowSvc.CancelJob(ctx, slowStored.ID)
	require.NoError(t, err)
	require.Nil(t, cancelled.Job)
	require.Nil(t, cancelled.Transcript)
	time.Sleep(120 * time.Millisecond)
	finalStatus, err := slowSvc.GetStatus(ctx, slowStored.ID)
	require.NoError(t, err)
	require.Nil(t, finalStatus.Job)
	require.Nil(t, finalStatus.Transcript)
	require.True(t, strings.HasPrefix(slowServer.URL, "http://"))
}
func TestResolveCloudASRConfig_IndependentConfigAndProtocols(t *testing.T) {
	db := testutil.NewTestDB(t)
	settings := repository.NewSettingsRepository(db)
	ctx := context.Background()
	require.NoError(t, settings.Set(ctx, "ai.base_url", "https://chat.example.com/v1"))
	require.NoError(t, settings.Set(ctx, "ai.api_key", "chat-key"))
	svc := NewPodcastTranscriptService(nil, nil, nil, settings, nil, t.TempDir()).(*podcastTranscriptService)

	// 独立配置优先，不依赖当前 AI 服务商；豆包用自己协议与切块时长。
	require.NoError(t, svc.persistCloudASRConfig(ctx, TranscriptGenerationRequest{
		CloudProvider: "doubao", CloudAPIKey: "doubao-key", CloudModel: "bigmodel",
	}))
	cfg, err := svc.resolveCloudASRConfig(ctx, "", "")
	require.NoError(t, err)
	require.Equal(t, "doubao", cfg.ProviderID)
	require.Equal(t, "doubao", cfg.Protocol)
	require.Equal(t, "https://openspeech.bytedance.com/api/v3", cfg.BaseURL)
	require.Equal(t, "doubao-key", cfg.APIKey)
	require.Equal(t, 300, cfg.ChunkSeconds)

	// 同一服务留空 Key：沿用已保存的 Key，不因重新打开设置而要求重填。
	require.NoError(t, svc.persistCloudASRConfig(ctx, TranscriptGenerationRequest{CloudProvider: "doubao"}))
	cfg, err = svc.resolveCloudASRConfig(ctx, "", "")
	require.NoError(t, err)
	require.Equal(t, "doubao-key", cfg.APIKey)

	// 切换服务但没填新 Key：必须报错，避免拿旧服务的 Key 去请求新服务。
	err = svc.persistCloudASRConfig(ctx, TranscriptGenerationRequest{CloudProvider: "groq"})
	require.ErrorContains(t, err, "API key is required")

	// 自定义 OpenAI 兼容服务：填地址和模型即可，不强制 Key。
	require.NoError(t, svc.persistCloudASRConfig(ctx, TranscriptGenerationRequest{
		CloudProvider: "custom", CloudBaseURL: "http://127.0.0.1:8765/v1", CloudModel: "whisper-1",
	}))
	cfg, err = svc.resolveCloudASRConfig(ctx, "", "")
	require.NoError(t, err)
	require.Equal(t, "openai", cfg.Protocol)
	require.Equal(t, "http://127.0.0.1:8765/v1", cfg.BaseURL)
	require.Equal(t, "whisper-1", cfg.Model)
	require.Equal(t, defaultCloudChunkSeconds, cfg.ChunkSeconds)

	// forceFollow 强制忽略独立配置，回到当前 AI 服务商。
	followCfg, err := svc.resolveCloudASRConfigWithMode(ctx, "", "", true)
	require.NoError(t, err)
	require.Equal(t, "https://chat.example.com/v1", followCfg.BaseURL)
	require.Equal(t, "chat-key", followCfg.APIKey)
	require.Equal(t, "openai", followCfg.Protocol)

	opts, err := svc.GetOptions(ctx)
	require.NoError(t, err)
	require.NotEmpty(t, opts.Presets)
	require.Equal(t, "custom", opts.CloudConfig.Provider)
	require.False(t, opts.CloudConfig.HasAPIKey)
	require.True(t, opts.CloudReady)
	raw, err := json.Marshal(opts)
	require.NoError(t, err)
	require.NotContains(t, string(raw), "doubao-key")
}

func TestTranscribeCloudChunk_DoubaoProtocol(t *testing.T) {
	var gotPath, gotKey, gotResource string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		gotKey = r.Header.Get("X-Api-Key")
		gotResource = r.Header.Get("X-Api-Resource-Id")
		var payload struct {
			Audio struct {
				Data string `json:"data"`
			} `json:"audio"`
			Request struct {
				Model string `json:"model_name"`
			} `json:"request"`
		}
		require.NoError(t, json.NewDecoder(r.Body).Decode(&payload))
		require.NotEmpty(t, payload.Audio.Data)
		require.Equal(t, "bigmodel", payload.Request.Model)
		w.Header().Set("X-Api-Status-Code", "20000000")
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"result":{"utterances":[{"text":"豆包第一句。","start_time":1000,"end_time":2500}]}}`))
	}))
	defer server.Close()

	dir := t.TempDir()
	chunkPath := filepath.Join(dir, "chunk.wav")
	require.NoError(t, os.WriteFile(chunkPath, []byte("RIFFfakewav"), 0o600))
	svc := NewPodcastTranscriptService(nil, nil, nil, nil, network.NewClientFactoryForTest(server.Client()), dir).(*podcastTranscriptService)
	cfg := resolvedASRConfig{ProviderID: "doubao", Protocol: "doubao", BaseURL: server.URL, APIKey: "k", Model: "bigmodel"}
	segs, _, err := svc.transcribeCloudChunk(context.Background(), cfg, audioChunk{path: chunkPath, name: "chunk.wav", offset: 60, duration: 5}, "auto", "")
	require.NoError(t, err)
	require.Equal(t, "/auc/bigmodel/recognize/flash", gotPath)
	require.Equal(t, "k", gotKey)
	require.Equal(t, "volc.bigasr.auc_turbo", gotResource)
	require.Len(t, segs, 1)
	require.InDelta(t, 61, segs[0].Start, 0.001)
	require.InDelta(t, 62.5, segs[0].End, 0.001)
	require.Equal(t, "豆包第一句。", segs[0].Text)
}

func TestTranscribeCloudChunk_DeepSeekProtocol(t *testing.T) {
	var gotPath, gotAuth, gotFile string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		gotAuth = r.Header.Get("Authorization")
		require.NoError(t, r.ParseMultipartForm(8<<20))
		f, _, err := r.FormFile("file")
		require.NoError(t, err)
		defer f.Close()
		buf := make([]byte, 16)
		n, _ := f.Read(buf)
		gotFile = string(buf[:n])
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"text":"DeepSeek 第一句。DeepSeek 第二句。"}`))
	}))
	defer server.Close()

	dir := t.TempDir()
	chunkPath := filepath.Join(dir, "chunk.wav")
	require.NoError(t, os.WriteFile(chunkPath, []byte("RIFFdeepseek"), 0o600))
	svc := NewPodcastTranscriptService(nil, nil, nil, nil, network.NewClientFactoryForTest(server.Client()), dir).(*podcastTranscriptService)
	cfg := resolvedASRConfig{ProviderID: "deepseek", Protocol: "deepseek", BaseURL: server.URL, APIKey: "dsk", Model: "asr"}
	segs, _, err := svc.transcribeCloudChunk(context.Background(), cfg, audioChunk{path: chunkPath, name: "chunk.wav", offset: 60, duration: 8}, "auto", "")
	require.NoError(t, err)
	require.Equal(t, "/v1/tools/asr", gotPath)
	require.Equal(t, "Bearer dsk", gotAuth)
	require.Equal(t, "RIFFdeepseek", gotFile)
	require.NotEmpty(t, segs)
	require.GreaterOrEqual(t, segs[0].Start, 60.0)
	require.Contains(t, segs[len(segs)-1].Text, "第二句")
}
