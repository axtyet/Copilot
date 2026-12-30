package handler_test

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/handler"
	"krss/backend/internal/service/mock"
)

func TestFeedHandler_UpdateIconBadgeOverrides(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefresh := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefresh)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPatch, "/feeds/1/icon-badge-overrides", map[string]any{
		"overrides": map[string]any{
			"enabled":    false,
			"scope":      "entries",
			"visibility": map[string]string{"sync:miniflux": "hide"},
		},
	})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "1"})

	mockService.EXPECT().
		UpdateIconBadgeOverrides(gomock.Any(), int64(1), gomock.Any()).
		DoAndReturn(func(_ context.Context, _ int64, ov *model.FeedIconBadgeOverrides) (model.Feed, error) {
			require.NotNil(t, ov)
			require.NotNil(t, ov.Enabled)
			require.False(t, *ov.Enabled)
			require.NotNil(t, ov.Scope)
			require.Equal(t, "entries", *ov.Scope)
			require.Equal(t, map[string]string{"sync:miniflux": "hide"}, ov.Visibility)
			return model.Feed{ID: 1, IconBadgeOverrides: ov, PluginBadges: []string{"gh:repo"}, BadgeStates: map[string]model.FeedBadgeState{"gh:repo": {Label: "仓库有更新", Revision: "r1", ChangedAt: "2026-12-29T12:00:00Z"}}}, nil
		})

	require.NoError(t, h.UpdateIconBadgeOverrides(c))
	require.Equal(t, http.StatusOK, rec.Code)
	var resp map[string]any
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	ov, ok := resp["iconBadgeOverrides"].(map[string]any)
	require.True(t, ok)
	require.Equal(t, false, ov["enabled"])
	require.Equal(t, "entries", ov["scope"])
	require.Equal(t, []any{"gh:repo"}, resp["pluginBadges"])
	states, ok := resp["badgeStates"].(map[string]any)
	require.True(t, ok, "响应必须带出 badgeStates")
	repoState, ok := states["gh:repo"].(map[string]any)
	require.True(t, ok)
	require.Equal(t, "仓库有更新", repoState["label"])
	require.Equal(t, "r1", repoState["revision"])
	require.Equal(t, "2026-12-29T12:00:00Z", repoState["changedAt"])
}

func TestFeedHandler_UpdateIconBadgeOverrides_ClearWithNull(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockFeedService(ctrl)
	mockRefresh := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefresh)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPatch, "/feeds/1/icon-badge-overrides", map[string]any{"overrides": nil})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "1"})

	mockService.EXPECT().
		UpdateIconBadgeOverrides(gomock.Any(), int64(1), (*model.FeedIconBadgeOverrides)(nil)).
		Return(model.Feed{ID: 1}, nil)
	require.NoError(t, h.UpdateIconBadgeOverrides(c))
	require.Equal(t, http.StatusOK, rec.Code)
}

func TestFeedHandler_UpdateIconBadgeOverrides_Invalid(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockFeedService(ctrl)
	mockRefresh := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefresh)

	cases := []map[string]any{
		{},
		{"overrides": map[string]any{"scope": "all"}},
		{"overrides": map[string]any{"visibility": map[string]string{"view": "maybe"}}},
	}
	for _, body := range cases {
		e := newTestEcho()
		req := newJSONRequest(http.MethodPatch, "/feeds/1/icon-badge-overrides", body)
		c, rec := newTestContext(e, req)
		setPathParams(c, map[string]string{"id": "1"})
		require.NoError(t, h.UpdateIconBadgeOverrides(c))
		require.Equal(t, http.StatusBadRequest, rec.Code)
	}
}
