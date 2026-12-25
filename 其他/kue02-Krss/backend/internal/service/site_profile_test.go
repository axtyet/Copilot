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

func TestSiteCredential_EnrichesAccountProfileOnSave(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	settingsRepo := repository.NewSettingsRepository(db)
	resolver := &stubProfileResolver{profiles: map[string]service.SiteProfile{
		"bilibili:SESSDATA=one": {Name: "阿B", Avatar: "http://i0.hdslb.com/face.jpg"},
	}}
	cred := service.NewSiteCredentialService(settingsRepo, service.WithSiteProfileResolver(resolver))

	account, err := cred.AddCookie(ctx, "bilibili", "", "SESSDATA=one")
	require.NoError(t, err)
	require.Equal(t, "阿B", account.Name)
	require.Equal(t, "https://i0.hdslb.com/face.jpg", account.Avatar)

	got, err := cred.Get(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, got.Accounts, 1)
	require.Equal(t, "阿B", got.Accounts[0].Name)
	require.Equal(t, "https://i0.hdslb.com/face.jpg", got.Accounts[0].Avatar)
	require.Equal(t, 1, resolver.calls, "保存时查过资料后读取不应再次请求上游")
}

func TestSiteCredential_EnrichesLegacyAccountAndDoesNotRetryFailure(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	settingsRepo := repository.NewSettingsRepository(db)
	require.NoError(t, settingsRepo.Set(ctx, "site.zhihu.cookie", "z_c0=legacy"))
	resolver := &stubProfileResolver{err: errors.New("cookie expired")}
	cred := service.NewSiteCredentialService(settingsRepo, service.WithSiteProfileResolver(resolver))

	credential, err := cred.Get(ctx, "zhihu")
	require.NoError(t, err)
	require.Len(t, credential.Accounts, 1)
	require.Empty(t, credential.Accounts[0].Name)
	require.Equal(t, 1, resolver.calls)

	_, err = cred.Get(ctx, "zhihu")
	require.NoError(t, err)
	require.Equal(t, 1, resolver.calls, "失败标记后不应每次读取都打上游")
}
