package handler_test

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"krss/backend/internal/handler"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

func TestAIHandler_SynthesizeSpeech_EmptyText(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/tts", map[string]any{"text": "   "})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.SynthesizeSpeech(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_SynthesizeSpeech_TextTooLong(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/tts", map[string]any{"text": strings.Repeat("a", 4097)})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.SynthesizeSpeech(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_SynthesizeSpeech_ProxiesAudio(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	audio := []byte("ID3-fake-mp3-bytes")
	var gotPath, gotAuth string
	var gotBody map[string]any

	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		gotAuth = r.Header.Get("Authorization")
		raw, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(raw, &gotBody)
		w.Header().Set("Content-Type", "audio/mpeg")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(audio)
	}))
	defer upstream.Close()

	mockService := mock.NewMockAIService(ctrl)
	mockService.EXPECT().
		GetTTSConfig(gomock.Any(), gomock.Any()).
		Return(service.TTSConfig{BaseURL: upstream.URL, APIKey: "sk-test", Model: "tts-1", Voice: "alloy"}, nil)

	h := handler.NewAIHandlerHelper(mockService)
	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/tts", map[string]any{
		"text":   "hello world",
		"voice":  "nova",
		"model":  "tts-1-hd",
		"speed":  1.5,
		"format": "mp3",
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.SynthesizeSpeech(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "audio/mpeg", rec.Header().Get("Content-Type"))
	require.Equal(t, audio, rec.Body.Bytes())

	require.Equal(t, "/audio/speech", gotPath)
	require.Equal(t, "Bearer sk-test", gotAuth)
	require.Equal(t, "tts-1-hd", gotBody["model"])
	require.Equal(t, "nova", gotBody["voice"])
	require.Equal(t, "hello world", gotBody["input"])
	require.Equal(t, "mp3", gotBody["response_format"])
	require.Equal(t, 1.5, gotBody["speed"])
}

func TestAIHandler_SynthesizeSpeech_UsesConfigDefaults(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	var gotBody map[string]any
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(raw, &gotBody)
		w.Header().Set("Content-Type", "audio/mpeg")
		_, _ = w.Write([]byte("audio"))
	}))
	defer upstream.Close()

	mockService := mock.NewMockAIService(ctrl)
	mockService.EXPECT().
		GetTTSConfig(gomock.Any(), gomock.Any()).
		Return(service.TTSConfig{BaseURL: upstream.URL, APIKey: "sk-test", Model: "tts-1", Voice: "alloy"}, nil)

	h := handler.NewAIHandlerHelper(mockService)
	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/tts", map[string]any{"text": "hi"})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.SynthesizeSpeech(c))
	require.Equal(t, http.StatusOK, rec.Code)

	require.Equal(t, "tts-1", gotBody["model"])
	require.Equal(t, "alloy", gotBody["voice"])
	require.Equal(t, "mp3", gotBody["response_format"])
	_, hasSpeed := gotBody["speed"]
	require.False(t, hasSpeed, "speed should be omitted when not provided")
}

func TestAIHandler_SynthesizeSpeech_UpstreamError(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
		_, _ = w.Write([]byte("upstream boom"))
	}))
	defer upstream.Close()

	mockService := mock.NewMockAIService(ctrl)
	mockService.EXPECT().
		GetTTSConfig(gomock.Any(), gomock.Any()).
		Return(service.TTSConfig{BaseURL: upstream.URL, APIKey: "sk-test", Model: "tts-1", Voice: "alloy"}, nil)

	h := handler.NewAIHandlerHelper(mockService)
	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/tts", map[string]any{"text": "hello"})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.SynthesizeSpeech(c))
	require.Equal(t, http.StatusBadGateway, rec.Code)
	require.Contains(t, rec.Body.String(), "500")
	require.Contains(t, rec.Body.String(), "upstream boom")
}

func TestAIHandler_SynthesizeSpeech_NotConfigured(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	mockService.EXPECT().
		GetTTSConfig(gomock.Any(), gomock.Any()).
		Return(service.TTSConfig{}, errTTSNotConfigured)

	h := handler.NewAIHandlerHelper(mockService)
	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/tts", map[string]any{"text": "hello"})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.SynthesizeSpeech(c))
	require.Equal(t, http.StatusNotImplemented, rec.Code)
}

// errTTSNotConfigured 模拟「AI 未配置」——handler 应映射为 501。
var errTTSNotConfigured = errStub("AI API key is not configured")

type errStub string

func (e errStub) Error() string { return string(e) }

func TestAIHandler_SynthesizeSpeech_CachesAudio(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	audio := []byte("ID3-cached-mp3-bytes")
	var hits int
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits++
		w.Header().Set("Content-Type", "audio/mpeg")
		_, _ = w.Write(audio)
	}))
	defer upstream.Close()

	mockService := mock.NewMockAIService(ctrl)
	mockService.EXPECT().GetTTSConfig(gomock.Any(), gomock.Any()).Return(service.TTSConfig{
		BaseURL: upstream.URL,
		APIKey:  "sk-test",
		Model:   "tts-1",
		Voice:   "alloy",
	}, nil).AnyTimes()

	h := handler.NewAIHandlerHelper(mockService)
	e := newTestEcho()
	body := map[string]any{"text": "缓存这段文本"}

	// 第一次：未命中，回源一次。
	req1 := newJSONRequest(http.MethodPost, "/tts", body)
	c1, rec1 := newTestContext(e, req1)
	require.NoError(t, h.SynthesizeSpeech(c1))
	require.Equal(t, http.StatusOK, rec1.Code)
	require.Equal(t, "false", rec1.Header().Get("X-TTS-Cached"))
	require.Equal(t, audio, rec1.Body.Bytes())
	require.Equal(t, 1, hits)

	// 第二次（同文本/同音色/同参数）：命中缓存，不再回源。
	req2 := newJSONRequest(http.MethodPost, "/tts", body)
	c2, rec2 := newTestContext(e, req2)
	require.NoError(t, h.SynthesizeSpeech(c2))
	require.Equal(t, http.StatusOK, rec2.Code)
	require.Equal(t, "true", rec2.Header().Get("X-TTS-Cached"))
	require.Equal(t, audio, rec2.Body.Bytes())
	require.Equal(t, 1, hits, "命中缓存时不应再请求上游")

	// 换文本：key 变化，重新回源。
	req3 := newJSONRequest(http.MethodPost, "/tts", map[string]any{"text": "另一段文本"})
	c3, rec3 := newTestContext(e, req3)
	require.NoError(t, h.SynthesizeSpeech(c3))
	require.Equal(t, "false", rec3.Header().Get("X-TTS-Cached"))
	require.Equal(t, 2, hits)
}
