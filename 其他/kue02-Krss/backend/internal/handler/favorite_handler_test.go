package handler

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

type stubFavoriteService struct {
	service.FavoriteService
	list        func(ctx context.Context, params repository.FavoriteListParams) (service.FavoriteListResult, error)
	syncAccount func(ctx context.Context, source, accountID string) (service.FavoriteSyncResult, error)
	translate   func(ctx context.Context, favoriteID int64, force bool) (service.FavoriteAITranslationResult, error)
	summarize   func(ctx context.Context, favoriteID int64, force bool) (service.FavoriteAISummaryResult, error)
	favoriteAI  func(ctx context.Context, favoriteID int64) (service.FavoriteAIView, error)
}

func (s *stubFavoriteService) List(ctx context.Context, params repository.FavoriteListParams) (service.FavoriteListResult, error) {
	if s.list != nil {
		return s.list(ctx, params)
	}
	return service.FavoriteListResult{}, nil
}

func (s *stubFavoriteService) SyncAccount(ctx context.Context, source, accountID string) (service.FavoriteSyncResult, error) {
	return s.syncAccount(ctx, source, accountID)
}

func (s *stubFavoriteService) TranslateFavorite(ctx context.Context, favoriteID int64, force bool) (service.FavoriteAITranslationResult, error) {
	return s.translate(ctx, favoriteID, force)
}

func (s *stubFavoriteService) SummarizeFavorite(ctx context.Context, favoriteID int64, force bool) (service.FavoriteAISummaryResult, error) {
	return s.summarize(ctx, favoriteID, force)
}

func (s *stubFavoriteService) GetFavoriteAI(ctx context.Context, favoriteID int64) (service.FavoriteAIView, error) {
	return s.favoriteAI(ctx, favoriteID)
}

func TestFavoriteHandler_ListPassesFolderAndReturnsFolderFacets(t *testing.T) {
	var got repository.FavoriteListParams
	svc := &stubFavoriteService{
		list: func(ctx context.Context, params repository.FavoriteListParams) (service.FavoriteListResult, error) {
			got = params
			return service.FavoriteListResult{
				Items:      []model.Favorite{},
				Total:      0,
				Counts:     map[string]int64{},
				KindCounts: map[string]int64{},
				Folders:    []repository.FavoriteFolderCount{{Source: "bilibili", Folder: "猫猫", Count: 2}},
			}, nil
		},
	}
	e := echo.New()
	NewFavoriteHandler(svc).RegisterRoutes(e.Group("/api"))
	req := httptest.NewRequest(http.MethodGet, "/api/favorites?source=bilibili&account=acc1&folder=%E7%8C%AB%E7%8C%AB", nil)
	rec := httptest.NewRecorder()

	e.ServeHTTP(rec, req)

	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "bilibili", got.Source)
	require.Equal(t, "acc1", got.Account)
	require.Equal(t, "猫猫", got.Folder)
	require.Contains(t, rec.Body.String(), `"folders":[{"source":"bilibili","folder":"猫猫","count":2}]`)
}

func TestFavoriteHandler_RefreshAccount(t *testing.T) {
	newServer := func(svc service.FavoriteService) *echo.Echo {
		e := echo.New()
		h := NewFavoriteHandler(svc)
		h.RegisterRoutes(e.Group("/api"))
		return e
	}

	t.Run("200 刷新成功返回结果", func(t *testing.T) {
		svc := &stubFavoriteService{
			syncAccount: func(ctx context.Context, source, accountID string) (service.FavoriteSyncResult, error) {
				require.Equal(t, "bilibili", source)
				require.Equal(t, "pub_1", accountID)
				return service.FavoriteSyncResult{Source: source, Added: 2, Total: 2}, nil
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodPost, "/api/favorites/accounts/pub_1/refresh", strings.NewReader(`{"source":"bilibili"}`))
		req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusOK, rec.Code)
		require.Contains(t, rec.Body.String(), `"added":2`)
		require.Contains(t, rec.Body.String(), `"total":2`)
	})

	t.Run("400 请求体不是合法 JSON", func(t *testing.T) {
		svc := &stubFavoriteService{
			syncAccount: func(ctx context.Context, source, accountID string) (service.FavoriteSyncResult, error) {
				t.Fatal("请求格式错误时不应调用 service")
				return service.FavoriteSyncResult{}, nil
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodPost, "/api/favorites/accounts/pub_1/refresh", strings.NewReader(`{bad`))
		req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusBadRequest, rec.Code)
	})

	t.Run("400 空白账号 id", func(t *testing.T) {
		svc := &stubFavoriteService{
			syncAccount: func(ctx context.Context, source, accountID string) (service.FavoriteSyncResult, error) {
				t.Fatal("空白账号 id 不应调用 service")
				return service.FavoriteSyncResult{}, nil
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodPost, "/api/favorites/accounts/%20%20/refresh", strings.NewReader(`{"source":"bilibili"}`))
		req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusBadRequest, rec.Code)
	})

	t.Run("404 账号不存在", func(t *testing.T) {
		svc := &stubFavoriteService{
			syncAccount: func(ctx context.Context, source, accountID string) (service.FavoriteSyncResult, error) {
				return service.FavoriteSyncResult{}, service.ErrFavoriteAccountNotFound
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodPost, "/api/favorites/accounts/ck_missing/refresh", strings.NewReader(`{"source":"bilibili"}`))
		req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusNotFound, rec.Code)
	})

	t.Run("404 公开账号不存在", func(t *testing.T) {
		svc := &stubFavoriteService{
			syncAccount: func(ctx context.Context, source, accountID string) (service.FavoriteSyncResult, error) {
				return service.FavoriteSyncResult{}, service.ErrFavoritePublicAccountNotFound
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodPost, "/api/favorites/accounts/pub_missing/refresh", strings.NewReader(`{"source":"zhihu"}`))
		req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusNotFound, rec.Code)
	})

	t.Run("502 适配器/外部错误透传", func(t *testing.T) {
		svc := &stubFavoriteService{
			syncAccount: func(ctx context.Context, source, accountID string) (service.FavoriteSyncResult, error) {
				return service.FavoriteSyncResult{}, errors.New("平台登录已过期")
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodPost, "/api/favorites/accounts/ck_1/refresh", strings.NewReader(`{"source":"bilibili"}`))
		req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusBadGateway, rec.Code)
		require.Contains(t, rec.Body.String(), "平台登录已过期")
	})
}

func TestFavoriteHandler_AI(t *testing.T) {
	newServer := func(svc service.FavoriteService) *echo.Echo {
		e := echo.New()
		NewFavoriteHandler(svc).RegisterRoutes(e.Group("/api"))
		return e
	}

	t.Run("翻译 200 透传 force", func(t *testing.T) {
		var gotForce bool
		svc := &stubFavoriteService{
			translate: func(_ context.Context, _ int64, force bool) (service.FavoriteAITranslationResult, error) {
				gotForce = force
				return service.FavoriteAITranslationResult{TranslatedTitle: "题", TranslatedSummary: "摘", TranslatedContent: "文"}, nil
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodPost, "/api/favorites/42/translate", strings.NewReader(`{"force":true}`))
		req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusOK, rec.Code)
		require.True(t, gotForce)
		require.Contains(t, rec.Body.String(), `"translatedTitle":"题"`)
	})

	t.Run("总结 200", func(t *testing.T) {
		svc := &stubFavoriteService{
			summarize: func(_ context.Context, _ int64, _ bool) (service.FavoriteAISummaryResult, error) {
				return service.FavoriteAISummaryResult{Summary: "一段总结"}, nil
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodPost, "/api/favorites/42/summarize", strings.NewReader(`{}`))
		req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusOK, rec.Code)
		require.Contains(t, rec.Body.String(), `"summary":"一段总结"`)
	})

	t.Run("GET AI 只读缓存不触发生成", func(t *testing.T) {
		svc := &stubFavoriteService{
			favoriteAI: func(_ context.Context, _ int64) (service.FavoriteAIView, error) {
				return service.FavoriteAIView{TranslatedTitle: "题", Summary: "总结", SourceHash: "h1"}, nil
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodGet, "/api/favorites/42/ai", nil)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusOK, rec.Code)
		require.Contains(t, rec.Body.String(), `"translatedTitle":"题"`)
		require.Contains(t, rec.Body.String(), `"summary":"总结"`)
		require.Contains(t, rec.Body.String(), `"sourceHash":"h1"`)
	})

	t.Run("404 收藏不存在", func(t *testing.T) {
		svc := &stubFavoriteService{
			translate: func(_ context.Context, _ int64, _ bool) (service.FavoriteAITranslationResult, error) {
				return service.FavoriteAITranslationResult{}, service.ErrFavoriteNotFound
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodPost, "/api/favorites/999/translate", strings.NewReader(`{}`))
		req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusNotFound, rec.Code)
	})

	t.Run("400 未配置 AI", func(t *testing.T) {
		svc := &stubFavoriteService{
			summarize: func(_ context.Context, _ int64, _ bool) (service.FavoriteAISummaryResult, error) {
				return service.FavoriteAISummaryResult{}, service.ErrFavoriteAINotConfigured
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodPost, "/api/favorites/42/summarize", strings.NewReader(`{}`))
		req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusBadRequest, rec.Code)
	})

	t.Run("502 AI 上游失败", func(t *testing.T) {
		svc := &stubFavoriteService{
			favoriteAI: func(_ context.Context, _ int64) (service.FavoriteAIView, error) {
				return service.FavoriteAIView{}, service.ErrFavoriteAIUpstream
			},
		}
		e := newServer(svc)
		req := httptest.NewRequest(http.MethodGet, "/api/favorites/42/ai", nil)
		rec := httptest.NewRecorder()

		e.ServeHTTP(rec, req)

		require.Equal(t, http.StatusBadGateway, rec.Code)
	})
}

func TestFavoriteToResponse_IncludesStatsAndDropsInvalidJSON(t *testing.T) {
	item := model.Favorite{
		ID:     1,
		Source: "githubstars.stars",
		Title:  "longbridge/gpui-kit",
		Stats:  `{"language":"Rust","hasStars":true,"stars":42,"license":"MIT","latestRelease":"v1.2.3"}`,
	}
	resp := favoriteToResponse(item)
	require.JSONEq(t, item.Stats, string(resp.Stats))

	item.Stats = "{not-json"
	require.Nil(t, favoriteToResponse(item).Stats)
}

func TestFavoriteToResponse_SavedAtFallback(t *testing.T) {
	published := time.Date(2026, 3, 4, 5, 6, 7, 0, time.UTC)
	updated := time.Date(2026, 5, 6, 7, 8, 9, 0, time.UTC)
	created := time.Date(2026, 2, 3, 4, 5, 6, 0, time.UTC)

	// 零值 savedAt + publishedAt：回退 publishedAt，绝不输出 0001-01-01。
	resp := favoriteToResponse(model.Favorite{ID: 1, Source: "githubstars.stars", PublishedAt: &published})
	require.Equal(t, "2026-03-04T05:06:07Z", resp.SavedAt)

	// 无 publishedAt：回退 updatedAt。
	resp = favoriteToResponse(model.Favorite{ID: 1, Source: "githubstars.stars", UpdatedAt: updated})
	require.Equal(t, "2026-05-06T07:08:09Z", resp.SavedAt)

	// 无 updatedAt：回退 createdAt。
	resp = favoriteToResponse(model.Favorite{ID: 1, Source: "githubstars.stars", CreatedAt: created})
	require.Equal(t, "2026-02-03T04:05:06Z", resp.SavedAt)

	// 有 savedAt：原样使用。
	saved := time.Date(2025, 12, 31, 23, 59, 58, 0, time.UTC)
	resp = favoriteToResponse(model.Favorite{ID: 1, Source: "githubstars.stars", SavedAt: saved, CreatedAt: created})
	require.Equal(t, "2025-12-31T23:59:58Z", resp.SavedAt)
}
