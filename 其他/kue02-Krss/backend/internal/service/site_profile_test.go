package service_test

import (
	"context"
	"errors"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

type stubProfileResolver struct {
	mu       sync.Mutex
	calls    int
	profiles map[string]service.SiteProfile
	err      error
}

func (r *stubProfileResolver) Resolve(_ context.Context, site, cookie string) (service.SiteProfile, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.calls++
	if r.err != nil {
		return service.SiteProfile{}, r.err
	}
	return r.profiles[site+":"+cookie], nil
}

func newFavoriteServiceWithResolver(t *testing.T, resolver service.SiteProfileResolver) service.FavoriteService {
	t.Helper()
	db := testutil.NewTestDB(t)
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	creds := service.NewSiteCredentialService(settingsRepo)
	return service.NewFavoriteService(favRepo, settingsRepo, creds, nil).
		WithSiteProfileResolver(resolver)
}

func TestFavoriteAccounts_EnrichesProfileOnSave(t *testing.T) {
	ctx := context.Background()
	resolver := &stubProfileResolver{profiles: map[string]service.SiteProfile{
		"bilibili:SESSDATA=one": {Name: "阿B", Avatar: "http://i0.hdslb.com/face.jpg"},
	}}
	fav := newFavoriteServiceWithResolver(t, resolver)

	account, err := fav.SaveSiteCookie(ctx, "bilibili", "", "SESSDATA=one")
	require.NoError(t, err)
	require.Equal(t, "阿B", account.Name)
	require.Equal(t, "https://i0.hdslb.com/face.jpg", account.Avatar)

	view, err := fav.GetCredentialView(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, view.Accounts, 1)
	require.Equal(t, "阿B", view.Accounts[0].Name)
	require.Equal(t, 1, resolver.calls, "保存时查过资料后读取不应再次请求上游")
}

func TestFavoriteAccounts_ProfileFailureDoesNotRetryOnRead(t *testing.T) {
	ctx := context.Background()
	resolver := &stubProfileResolver{err: errors.New("cookie expired")}
	fav := newFavoriteServiceWithResolver(t, resolver)

	account, err := fav.SaveSiteCookie(ctx, "zhihu", "", "z_c0=legacy")
	require.NoError(t, err)
	require.Empty(t, account.Name)
	require.Equal(t, 1, resolver.calls)

	_, err = fav.GetCredentialView(ctx, "zhihu")
	require.NoError(t, err)
	require.Equal(t, 1, resolver.calls, "失败标记后不应每次读取都打上游")
}
