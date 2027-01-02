package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// 公开账号由插件来源解析并持久化；宿主只做存取与桥接派发。
func TestFavoritePublicAccount_AddViaPluginBridge(t *testing.T) {
	ctx := context.Background()
	svc, _, _ := newFavoritePluginService(t)
	bridge := &fakeFavoriteBridge{
		parsePub: func(_ context.Context, sourceKey, input, label string) (plugin.FavoritePublicAccountSpec, error) {
			return plugin.FavoritePublicAccountSpec{
				ID:     "acct-1",
				Source: sourceKey,
				Input:  input,
				Label:  label,
				Name:   "展示昵称",
				Avatar: "https://example.com/a.png",
				UID:    "12345",
				Routes: []string{"route-a"},
			}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	account, err := svc.AddPublicAccount(ctx, "xfavorites.x", "https://x.com/agentes_chat", "agentes")
	require.NoError(t, err)
	require.Equal(t, "acct-1", account.ID)
	require.Equal(t, "xfavorites.x", account.Source)
	require.Equal(t, "展示昵称", account.Name)
	require.Equal(t, "12345", account.UID)

	accounts, err := svc.ListPublicAccounts(ctx)
	require.NoError(t, err)
	require.Len(t, accounts, 1)
}

// 非插件来源（旧内置 / 未知键）不允许添加公开主页，返回可读错误。
func TestFavoritePublicAccount_NonPluginSourceRejected(t *testing.T) {
	ctx := context.Background()
	svc, _, _ := newFavoritePluginService(t)
	bridge := &fakeFavoriteBridge{}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	_, err := svc.AddPublicAccount(ctx, "bilibili", "https://space.bilibili.com/1", "up")
	require.Error(t, err)
	require.ErrorIs(t, err, service.ErrFavoritePublicInvalidInput)
}

// 删除公开账号：摘本地记录并清理名下收藏数据。
func TestFavoritePublicAccount_DeleteRemovesRecord(t *testing.T) {
	ctx := context.Background()
	svc, _, _ := newFavoritePluginService(t)
	bridge := &fakeFavoriteBridge{
		parsePub: func(_ context.Context, sourceKey, _, _ string) (plugin.FavoritePublicAccountSpec, error) {
			return plugin.FavoritePublicAccountSpec{ID: "acct-9", Source: sourceKey}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	_, err := svc.AddPublicAccount(ctx, "xfavorites.x", "https://x.com/agentes_chat", "agentes")
	require.NoError(t, err)

	require.NoError(t, svc.DeletePublicAccount(ctx, "acct-9"))
	accounts, err := svc.ListPublicAccounts(ctx)
	require.NoError(t, err)
	require.Empty(t, accounts)

	err = svc.DeletePublicAccount(ctx, "acct-9")
	require.Error(t, err)
	require.ErrorIs(t, err, service.ErrFavoritePublicAccountNotFound)
}
