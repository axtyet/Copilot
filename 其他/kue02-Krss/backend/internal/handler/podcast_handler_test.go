package handler_test

import (
	"encoding/json"
	"errors"
	"net/http"
	"testing"
	"time"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"krss/backend/internal/handler"
	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

func TestEntryHandler_ListPodcastProgress_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	updated := time.Date(2026, 12, 23, 8, 0, 0, 0, time.UTC)
	mockService.EXPECT().ListPodcastProgress(gomock.Any()).Return([]model.PodcastProgress{
		{EntryID: 42, Position: 12.5, Duration: 2538, UpdatedAt: updated},
	}, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/podcast/progress", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.ListPodcastProgress(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Progress map[string]struct {
			EntryID   string  `json:"entryId"`
			Position  float64 `json:"position"`
			Duration  float64 `json:"duration"`
			UpdatedAt string  `json:"updatedAt"`
		} `json:"progress"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	item, ok := resp.Progress["42"]
	require.True(t, ok)
	require.InDelta(t, 12.5, item.Position, 0.001)
	require.InDelta(t, 2538.0, item.Duration, 0.001)
	require.Equal(t, "2026-12-23T08:00:00Z", item.UpdatedAt)
}

func TestEntryHandler_ListPodcastProgress_Error(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)
	mockService.EXPECT().ListPodcastProgress(gomock.Any()).Return(nil, errors.New("boom"))

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/podcast/progress", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.ListPodcastProgress(c))
	require.Equal(t, http.StatusInternalServerError, rec.Code)
}

func TestEntryHandler_SavePodcastProgress_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)
	mockService.EXPECT().SavePodcastProgress(gomock.Any(), int64(99), 120.0, 2538.0).Return(nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPut, "/podcast/progress/99", map[string]any{"position": 120, "duration": 2538})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"entryId": "99"})

	require.NoError(t, h.SavePodcastProgress(c))
	require.Equal(t, http.StatusNoContent, rec.Code)
}

func TestEntryHandler_SavePodcastProgress_Invalid(t *testing.T) {
	cases := []struct {
		name    string
		entryID string
		body    any
		setup   func(*mock.MockEntryService)
		want    int
	}{
		{
			name:    "invalid entry id",
			entryID: "abc",
			body:    map[string]any{"position": 1, "duration": 2},
			want:    http.StatusBadRequest,
		},
		{
			name:    "service rejects negative progress",
			entryID: "7",
			body:    map[string]any{"position": -1, "duration": 2},
			setup: func(m *mock.MockEntryService) {
				m.EXPECT().SavePodcastProgress(gomock.Any(), int64(7), -1.0, 2.0).Return(service.ErrInvalid)
			},
			want: http.StatusBadRequest,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			ctrl := gomock.NewController(t)
			defer ctrl.Finish()
			mockService := mock.NewMockEntryService(ctrl)
			if tc.setup != nil {
				tc.setup(mockService)
			}
			h := handler.NewEntryHandlerHelper(mockService, nil)

			e := newTestEcho()
			req := newJSONRequest(http.MethodPut, "/podcast/progress/"+tc.entryID, tc.body)
			c, rec := newTestContext(e, req)
			c.SetParamNames("entryId")
			c.SetParamValues(tc.entryID)

			require.NoError(t, h.SavePodcastProgress(c))
			require.Equal(t, tc.want, rec.Code)
		})
	}
}

var _ = echo.NotFoundHandler
