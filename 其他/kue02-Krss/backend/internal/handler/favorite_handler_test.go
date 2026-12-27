package handler

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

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
