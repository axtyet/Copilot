package service

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func TestNextAutoBackfillScopePrefersOpenedScope(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	svc := NewFavoriteService(favRepo, settingsRepo, nil, nil)
	now := time.Now().UTC()

	first, err := favRepo.UpsertScope(ctx, model.FavoriteScope{
		ScopeKey:   "bilibili:pub:folder:1",
		Source:     "bilibili",
		AccountKey: "pub",
		Kind:       model.FavoriteScopeKindBilibiliPublic,
		Folder:     "a",
		Title:      "a",
		Total:      100,
		Loaded:     20,
		HasMore:    true,
		UpdatedAt:  now,
	})
	require.NoError(t, err)
	second, err := favRepo.UpsertScope(ctx, model.FavoriteScope{
		ScopeKey:   "bilibili:pub:folder:2",
		Source:     "bilibili",
		AccountKey: "pub",
		Kind:       model.FavoriteScopeKindBilibiliPublic,
		Folder:     "b",
		Title:      "b",
		Total:      100,
		Loaded:     20,
		HasMore:    true,
		UpdatedAt:  now,
	})
	require.NoError(t, err)

	// 默认按范围顺序从第一个待补齐范围开始。
	id, wait, ok, err := svc.nextAutoBackfillScope(ctx, map[int64]bool{})
	require.NoError(t, err)
	require.True(t, ok)
	require.Zero(t, wait)
	require.Equal(t, first.ID, id)

	// 用户点开第二个收藏夹后，后台下一轮优先补齐它。
	svc.setPriorityScope(second.ID)
	id, wait, ok, err = svc.nextAutoBackfillScope(ctx, map[int64]bool{})
	require.NoError(t, err)
	require.True(t, ok)
	require.Zero(t, wait)
	require.Equal(t, second.ID, id)

	// 优先范围本轮被跳过（例如本轮刚失败）时回退到普通顺序，不会反复卡在坏范围上。
	id, _, ok, err = svc.nextAutoBackfillScope(ctx, map[int64]bool{second.ID: true})
	require.NoError(t, err)
	require.True(t, ok)
	require.Equal(t, first.ID, id)
	require.Equal(t, second.ID, svc.getPriorityScope())

	// 优先范围补齐完成后清除优先标记，后续任务按普通顺序推进。
	second.HasMore = false
	_, err = favRepo.UpsertScope(ctx, second)
	require.NoError(t, err)
	id, _, ok, err = svc.nextAutoBackfillScope(ctx, map[int64]bool{})
	require.NoError(t, err)
	require.True(t, ok)
	require.Equal(t, first.ID, id)
	require.Zero(t, svc.getPriorityScope())
}

func TestNextAutoBackfillScopeWaitsForCooldown(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	svc := NewFavoriteService(favRepo, settingsRepo, nil, nil)
	now := time.Now().UTC()

	_, err := favRepo.UpsertScope(ctx, model.FavoriteScope{
		ScopeKey:   "bilibili:pub:folder:1",
		Source:     "bilibili",
		AccountKey: "pub",
		Kind:       model.FavoriteScopeKindBilibiliPublic,
		Folder:     "a",
		Title:      "a",
		Total:      100,
		Loaded:     20,
		HasMore:    true,
		UpdatedAt:  now,
	})
	require.NoError(t, err)
	until := now.Add(2 * time.Minute)
	svc.saveSyncState(ctx, "bilibili", favoriteSyncState{
		LastSyncAt:    &now,
		CooldownUntil: &until,
	})
	svc.now = func() time.Time { return now }

	id, wait, ok, err := svc.nextAutoBackfillScope(ctx, map[int64]bool{})
	require.NoError(t, err)
	require.False(t, ok)
	require.Zero(t, id)
	require.GreaterOrEqual(t, wait, time.Minute)
	require.LessOrEqual(t, wait, 2*time.Minute)
}

func TestPersistUnsyncedScopesKeepsCompleteScopeProgressAndMeta(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	svc := NewFavoriteService(favRepo, settingsRepo, nil, nil)
	now := time.Now().UTC().Truncate(time.Second)
	oldSynced := now.Add(-time.Hour)
	oldMeta := `{"folderId":101,"parentFolderIds":[101,102]}`
	prev, err := favRepo.UpsertScope(ctx, model.FavoriteScope{
		ScopeKey:    "pub|bilibili_public_folder|folder:0:101",
		Source:      "bilibili",
		AccountKey:  "pub",
		Kind:        model.FavoriteScopeKindBilibiliPublic,
		ExternalKey: "folder:0:101",
		Folder:      "甲",
		Title:       "甲",
		Total:       25,
		Loaded:      25,
		HasMore:     false,
		Meta:        oldMeta,
		SyncedAt:    &oldSynced,
		LoadedAt:    &oldSynced,
		UpdatedAt:   oldSynced,
	})
	require.NoError(t, err)

	seen := map[string]bool{}
	prevByKey := map[string]model.FavoriteScope{prev.ScopeKey: prev}
	listed := []model.FavoriteScope{
		{
			Kind:        model.FavoriteScopeKindBilibiliPublic,
			ExternalKey: "folder:0:101",
			Folder:      "甲",
			Title:       "甲",
			Total:       26, // 平台总数已变化，但本轮风控没轮到该范围
			Meta:        `{"folderId":101,"newFlag":true}`,
		},
	}
	svc.persistUnsyncedScopes(ctx, "bilibili", "pub", listed, seen, prevByKey, now)
	require.True(t, seen[prev.ScopeKey])

	got, err := favRepo.GetScopeByID(ctx, prev.ID)
	require.NoError(t, err)
	require.Equal(t, 25, got.Total, "未同步的范围不能提前写入平台新 Total，否则下次增量检测不到变化")
	require.Equal(t, 25, got.Loaded)
	require.False(t, got.HasMore)
	require.Equal(t, oldMeta, got.Meta, "未同步的范围不能覆盖 Meta，避免丢失父夹信息")
	require.NotNil(t, got.SyncedAt)
	require.WithinDuration(t, oldSynced, *got.SyncedAt, time.Millisecond)

	// 平台新出现但本轮还没拉取的范围仍要落库并标成待后台补齐。
	newSeen := map[string]bool{}
	svc.persistUnsyncedScopes(ctx, "bilibili", "pub", []model.FavoriteScope{
		{
			Kind:        model.FavoriteScopeKindBilibiliPublic,
			ExternalKey: "folder:0:102",
			Folder:      "乙",
			Title:       "乙",
		},
	}, newSeen, map[string]model.FavoriteScope{}, now)
	scopes, err := favRepo.ListScopes(ctx, "bilibili", "pub")
	require.NoError(t, err)
	require.Len(t, scopes, 2)
	var created *model.FavoriteScope
	for i := range scopes {
		if scopes[i].Folder == "乙" {
			created = &scopes[i]
		}
	}
	require.NotNil(t, created)
	require.Equal(t, 0, created.Loaded)
	require.True(t, created.HasMore)
}

func TestDeleteAccountDataWaitsForSourceSyncLock(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	svc := NewFavoriteService(favRepo, settingsRepo, nil, nil)
	now := time.Now().UTC()
	_, err := favRepo.UpsertScope(ctx, model.FavoriteScope{
		ScopeKey:    "pub|bilibili_public_folder|folder:0:101",
		Source:      "bilibili",
		AccountKey:  "pub",
		Kind:        model.FavoriteScopeKindBilibiliPublic,
		ExternalKey: "folder:0:101",
		Folder:      "甲",
		Title:       "甲",
		Total:       25,
		Loaded:      25,
		HasMore:     false,
		UpdatedAt:   now,
	})
	require.NoError(t, err)

	mu := svc.sourceSyncMutex("bilibili")
	mu.Lock()
	done := make(chan error, 1)
	go func() {
		_, deleteErr := svc.DeleteAccountData(ctx, "bilibili", "pub")
		done <- deleteErr
	}()
	select {
	case err := <-done:
		mu.Unlock()
		t.Fatalf("DeleteAccountData 不应在来源同步锁被占有时完成（避免与同步写入竞态）：%v", err)
	case <-time.After(60 * time.Millisecond):
	}
	// 同步/后台页还持有锁时，账号数据尚未被删。
	scopes, err := favRepo.ListScopes(ctx, "bilibili", "pub")
	require.NoError(t, err)
	require.Len(t, scopes, 1)
	mu.Unlock()
	select {
	case err := <-done:
		require.NoError(t, err)
	case <-time.After(2 * time.Second):
		t.Fatal("释放来源同步锁后 DeleteAccountData 应完成")
	}
	scopes, err = favRepo.ListScopes(ctx, "bilibili", "pub")
	require.NoError(t, err)
	require.Empty(t, scopes)
}

func TestScopePeriodicReconcileMetaHelpers(t *testing.T) {
	now := time.Date(2026, 12, 25, 8, 0, 0, 0, time.UTC)
	require.True(t, scopeNeedsPeriodicReconcile(model.FavoriteScopeKindZhihuVoted))
	require.True(t, scopeNeedsPeriodicReconcile(model.FavoriteScopeKindZhihuSegments))
	require.False(t, scopeNeedsPeriodicReconcile(model.FavoriteScopeKindZhihuCollection))
	require.False(t, scopeNeedsPeriodicReconcile(model.FavoriteScopeKindBilibiliPublic))

	raw := `{"urlToken":"u","votedEndpoint":"/api/v3/moments/u/activities"}`
	require.True(t, scopeMetaTime(raw, "lastFullScanAt").IsZero())
	marked := markScopeFullScan(model.FavoriteScope{Kind: model.FavoriteScopeKindZhihuVoted, Meta: raw}, now)
	require.WithinDuration(t, now, scopeMetaTime(marked, "lastFullScanAt"), time.Second)
	require.Equal(t, "u", scopeMetaString(marked, "urlToken"))

	later := now.Add(zhihuUntotaledReconcileInterval)
	markedLater := markScopeFullScan(model.FavoriteScope{Kind: model.FavoriteScopeKindZhihuVoted, Meta: marked}, later)
	require.WithinDuration(t, later, scopeMetaTime(markedLater, "lastFullScanAt"), time.Second)

	// 重扫后合成 Total>0 的赞同范围仍必须写核对时间，否则周期核对只生效一次。
	afterRescan := markScopeFullScan(model.FavoriteScope{Kind: model.FavoriteScopeKindZhihuVoted, Total: 12, Meta: marked}, later)
	require.WithinDuration(t, later, scopeMetaTime(afterRescan, "lastFullScanAt"), time.Second)

	// 有平台总数的普通收藏夹不需要周期标记。
	unchanged := markScopeFullScan(model.FavoriteScope{Kind: model.FavoriteScopeKindZhihuCollection, Total: 5, Meta: raw}, later)
	require.Equal(t, raw, unchanged)
}
