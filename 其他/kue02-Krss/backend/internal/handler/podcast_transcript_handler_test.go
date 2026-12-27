package handler_test

import (
	"encoding/json"
	"errors"
	"net/http"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"krss/backend/internal/handler"
	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

func TestPodcastTranscriptHandler_GetStatus(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc := mock.NewMockPodcastTranscriptService(ctrl)
	h := handler.NewPodcastTranscriptHandler(svc)
	updated := time.Date(2026, 12, 23, 9, 0, 0, 0, time.UTC)
	svc.EXPECT().GetStatus(gomock.Any(), int64(42)).Return(&service.PodcastTranscriptStatus{
		EntryID: 42,
		Transcript: &model.PodcastTranscript{
			EntryID: 42, Source: "feed", Format: "vtt", Language: "en", Text: "hello",
			Segments: []model.PodcastTranscriptSegment{{Start: 0, End: 1.5, Text: "hello"}}, UpdatedAt: updated,
		},
		Sources: []model.PodcastTranscriptSource{{URL: "https://example.com/ep.vtt", Type: "text/vtt"}},
	}, nil)

	e := newTestEcho()
	c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/podcast/entries/42/transcript", nil))
	c.SetParamNames("entryId")
	c.SetParamValues("42")
	require.NoError(t, h.GetStatus(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp map[string]any
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Equal(t, "42", resp["entryId"])
	transcript := resp["transcript"].(map[string]any)
	require.Equal(t, "feed", transcript["source"])
	require.Equal(t, "2026-12-23T09:00:00Z", transcript["updatedAt"])
	require.Len(t, transcript["segments"].([]any), 1)
}

func TestPodcastTranscriptHandler_ErrorMapping(t *testing.T) {
	cases := []struct {
		name string
		err  error
		code int
	}{
		{"busy", service.ErrTranscriptBusy, http.StatusConflict},
		{"unavailable", service.ErrTranscriptUnavailable, http.StatusUnprocessableEntity},
		{"not found", service.ErrNotFound, http.StatusNotFound},
		{"invalid", service.ErrInvalid, http.StatusBadRequest},
		{"internal", errors.New("boom"), http.StatusInternalServerError},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			ctrl := gomock.NewController(t)
			defer ctrl.Finish()
			svc := mock.NewMockPodcastTranscriptService(ctrl)
			h := handler.NewPodcastTranscriptHandler(svc)
			svc.EXPECT().StartGeneration(gomock.Any(), int64(7), gomock.Any()).Return(nil, tc.err)

			e := newTestEcho()
			c, rec := newTestContext(e, newJSONRequest(http.MethodPost, "/podcast/entries/7/transcript/generate", map[string]any{"engine": "cloud"}))
			c.SetParamNames("entryId")
			c.SetParamValues("7")
			require.NoError(t, h.Generate(c))
			require.Equal(t, tc.code, rec.Code)
		})
	}
}

func TestPodcastTranscriptHandler_FetchAndOptions(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc := mock.NewMockPodcastTranscriptService(ctrl)
	h := handler.NewPodcastTranscriptHandler(svc)
	now := time.Now().UTC()
	svc.EXPECT().StartFeedFetch(gomock.Any(), int64(9), "https://example.com/ep.srt").Return(&model.PodcastTranscriptJob{
		EntryID: 9, Status: "processing", Engine: "feed", Step: "download", Progress: 5, StartedAt: now, UpdatedAt: now,
	}, nil)
	svc.EXPECT().GetOptions(gomock.Any()).Return(service.PodcastTranscriptOptions{
		CloudReady: true, DefaultCloudModel: "whisper-1", Providers: []service.PodcastTranscriptProviderOption{},
	}, nil)

	e := newTestEcho()
	c, rec := newTestContext(e, newJSONRequest(http.MethodPost, "/podcast/entries/9/transcript/fetch", map[string]any{"sourceUrl": "https://example.com/ep.srt"}))
	c.SetParamNames("entryId")
	c.SetParamValues("9")
	require.NoError(t, h.Fetch(c))
	require.Equal(t, http.StatusAccepted, rec.Code)

	svc.EXPECT().StartFeedFetch(gomock.Any(), int64(9), "").Return(nil, errors.Join(service.ErrNoFeedTranscript, service.ErrInvalid))
	c3, rec3 := newTestContext(e, newJSONRequest(http.MethodPost, "/podcast/entries/9/transcript/fetch", map[string]any{}))
	c3.SetParamNames("entryId")
	c3.SetParamValues("9")
	require.NoError(t, h.Fetch(c3))
	require.Equal(t, http.StatusNoContent, rec3.Code)

	c2, rec2 := newTestContext(e, newJSONRequest(http.MethodGet, "/podcast/transcript/options", nil))
	require.NoError(t, h.GetOptions(c2))
	require.Equal(t, http.StatusOK, rec2.Code)
	var opts map[string]any
	require.NoError(t, json.Unmarshal(rec2.Body.Bytes(), &opts))
	require.Equal(t, true, opts["cloudReady"])
	require.Equal(t, "whisper-1", opts["defaultCloudModel"])
}

func TestPodcastTranscriptHandler_CancelAndSelect(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc := mock.NewMockPodcastTranscriptService(ctrl)
	h := handler.NewPodcastTranscriptHandler(svc)
	now := time.Date(2026, 12, 23, 10, 0, 0, 0, time.UTC)
	status := &service.PodcastTranscriptStatus{
		EntryID: 12,
		Transcript: &model.PodcastTranscript{
			EntryID: 12, Source: "generated", Format: "asr", Language: "en", Text: "hello", UpdatedAt: now,
			Segments: []model.PodcastTranscriptSegment{{Start: 0, End: 1, Text: "hello"}},
		},
		Variants: []service.PodcastTranscriptVariant{
			{Source: "feed", Format: "vtt", Language: "en", SegmentCount: 1, UpdatedAt: now},
			{Source: "generated", Format: "asr", Language: "en", SegmentCount: 1, UpdatedAt: now},
		},
		Sources: []model.PodcastTranscriptSource{{URL: "https://example.com/ep.vtt", Type: "text/vtt"}},
	}
	svc.EXPECT().CancelJob(gomock.Any(), int64(12)).Return(status, nil)
	svc.EXPECT().SelectTranscriptSource(gomock.Any(), int64(12), "feed").Return(status, nil)

	e := newTestEcho()
	c, rec := newTestContext(e, newJSONRequest(http.MethodPost, "/podcast/entries/12/transcript/cancel", nil))
	c.SetParamNames("entryId")
	c.SetParamValues("12")
	require.NoError(t, h.Cancel(c))
	require.Equal(t, http.StatusOK, rec.Code)
	var resp map[string]any
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Len(t, resp["variants"].([]any), 2)

	c2, rec2 := newTestContext(e, newJSONRequest(http.MethodPost, "/podcast/entries/12/transcript/select", map[string]any{"source": "feed"}))
	c2.SetParamNames("entryId")
	c2.SetParamValues("12")
	require.NoError(t, h.Select(c2))
	require.Equal(t, http.StatusOK, rec2.Code)
}
