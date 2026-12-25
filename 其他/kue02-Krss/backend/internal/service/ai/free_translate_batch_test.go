package ai

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestTranslateFreeTextsChannelsWithChannel_MicrosoftBatch(t *testing.T) {
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		body, _ := io.ReadAll(r.Body)
		var inputs []string
		if err := json.Unmarshal(body, &inputs); err != nil {
			t.Fatalf("unmarshal request: %v", err)
		}
		if len(inputs) != 3 {
			t.Fatalf("batch size = %d, want 3", len(inputs))
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`[{"translations":[{"text":"你好"}]},{"translations":[{"text":"世界"}]},{"translations":[{"text":"第三句"}]}]`))
	}))
	defer server.Close()

	original := microsoftTranslateEndpoint
	microsoftTranslateEndpoint = server.URL
	defer func() { microsoftTranslateEndpoint = original }()

	got, channel, err := TranslateFreeTextsChannelsWithChannel(
		context.Background(),
		server.Client(),
		[]string{FreeChannelYoudao, FreeChannelMicrosoft},
		[]string{"Hello", "World", "Third"},
		"zh-CN",
	)
	if err != nil {
		t.Fatalf("TranslateFreeTextsChannelsWithChannel: %v", err)
	}
	if channel != FreeChannelMicrosoft {
		t.Fatalf("channel = %q, want microsoft", channel)
	}
	if strings.Join(got, "|") != "你好|世界|第三句" {
		t.Fatalf("got = %v", got)
	}
	if requests.Load() != 1 {
		t.Fatalf("requests = %d, want 1", requests.Load())
	}
}

func TestTranslateFreeTextsChannelsWithChannel_BilibiliBatch(t *testing.T) {
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		body, _ := io.ReadAll(r.Body)
		var req struct {
			Messages []struct {
				Role    string `json:"role"`
				Content string `json:"content"`
			} `json:"messages"`
		}
		if err := json.Unmarshal(body, &req); err != nil {
			t.Fatalf("unmarshal request: %v", err)
		}
		if len(req.Messages) != 2 || !strings.Contains(req.Messages[1].Content, `"Hello"`) {
			t.Fatalf("unexpected messages: %+v", req.Messages)
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"content":"{\"translations\":[\"你好\",\"世界\"]}"},"finish_reason":"stop"}]}`))
	}))
	defer server.Close()

	original := bilibiliTranslateEndpoint
	bilibiliTranslateEndpoint = server.URL
	defer func() { bilibiliTranslateEndpoint = original }()

	got, channel, err := TranslateFreeTextsChannelsWithChannel(
		context.Background(),
		server.Client(),
		[]string{FreeChannelBilibili},
		[]string{"Hello", "World"},
		"zh-CN",
	)
	if err != nil {
		t.Fatalf("TranslateFreeTextsChannelsWithChannel: %v", err)
	}
	if channel != FreeChannelBilibili {
		t.Fatalf("channel = %q", channel)
	}
	if strings.Join(got, "|") != "你好|世界" {
		t.Fatalf("got = %v", got)
	}
	if requests.Load() != 1 {
		t.Fatalf("requests = %d, want 1", requests.Load())
	}
}

func TestTranslateFreeTextsChannelsWithChannel_GoogleBatchAnchors(t *testing.T) {
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		q := r.URL.Query().Get("q")
		if !strings.Contains(q, "[0] Hello") || !strings.Contains(q, "[1] World") {
			t.Fatalf("q = %q", q)
		}
		// 模拟翻译器合并换行并使用全角括号。
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`[[["【0】 你好 【1】 世界","x",null,null,10]],null,"en"]`))
	}))
	defer server.Close()

	original := googleTranslateEndpoint
	googleTranslateEndpoint = server.URL
	defer func() { googleTranslateEndpoint = original }()

	got, channel, err := TranslateFreeTextsChannelsWithChannel(
		context.Background(),
		server.Client(),
		[]string{FreeChannelGoogle},
		[]string{"Hello", "World"},
		"zh-CN",
	)
	if err != nil {
		t.Fatalf("TranslateFreeTextsChannelsWithChannel: %v", err)
	}
	if channel != FreeChannelGoogle {
		t.Fatalf("channel = %q", channel)
	}
	if strings.Join(got, "|") != "你好|世界" {
		t.Fatalf("got = %v", got)
	}
	if requests.Load() != 1 {
		t.Fatalf("requests = %d, want 1", requests.Load())
	}
}

func TestParseAnchoredTranslations(t *testing.T) {
	got, ok := parseAnchoredTranslations("[0] one line\nstill one\n[1] second", 2)
	if !ok {
		t.Fatal("expected anchored parse success")
	}
	if got[0] != "one line still one" || got[1] != "second" {
		t.Fatalf("got = %v", got)
	}
	if _, ok := parseAnchoredTranslations("[0] only one", 2); ok {
		t.Fatal("expected mismatch to fail")
	}
}

func TestTranslateFreeTextsChannelsWithChannel_PrefersWaitingForPrimary(t *testing.T) {
	oldGap := freeChannelMinGap
	freeChannelMinGap = 50 * time.Millisecond
	defer func() { freeChannelMinGap = oldGap }()

	originalMS := microsoftTranslateEndpoint
	originalBili := bilibiliTranslateEndpoint
	defer func() {
		microsoftTranslateEndpoint = originalMS
		bilibiliTranslateEndpoint = originalBili
	}()

	var msRequests, biliRequests atomic.Int32
	msServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		msRequests.Add(1)
		time.Sleep(10 * time.Millisecond)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`[{"translations":[{"text":"你好"}]}]`))
	}))
	defer msServer.Close()
	biliServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		biliRequests.Add(1)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"content":"{\"translations\":[\"你好\"]}"},"finish_reason":"stop"}]}`))
	}))
	defer biliServer.Close()
	microsoftTranslateEndpoint = msServer.URL
	bilibiliTranslateEndpoint = biliServer.URL

	defaultFreeScheduler.reset()
	defer defaultFreeScheduler.reset()

	type result struct {
		channel string
		err     error
	}
	done := make(chan result, 2)
	for i := 0; i < 2; i++ {
		go func() {
			_, channel, err := TranslateFreeTextsChannelsWithChannel(
				context.Background(), msServer.Client(),
				[]string{FreeChannelYoudao, FreeChannelMicrosoft, FreeChannelBilibili},
				[]string{"Hello"}, "zh-CN",
			)
			done <- result{channel: channel, err: err}
		}()
	}
	for i := 0; i < 2; i++ {
		got := <-done
		if got.err != nil {
			t.Fatalf("translate err: %v", got.err)
		}
		if got.channel != FreeChannelMicrosoft {
			t.Fatalf("channel = %q, want microsoft (should wait for primary instead of falling back)", got.channel)
		}
	}
	if msRequests.Load() != 2 {
		t.Fatalf("microsoft requests = %d, want 2", msRequests.Load())
	}
	if biliRequests.Load() != 0 {
		t.Fatalf("bilibili requests = %d, want 0", biliRequests.Load())
	}
}
