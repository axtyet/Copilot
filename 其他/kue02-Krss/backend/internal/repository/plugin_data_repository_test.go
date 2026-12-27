package repository_test

import (
	"context"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

// TestPluginDataRepository_RoundTripAndOverwrite 往返 + 覆盖写：
// 同 (plugin, collection, key) 再 Put 是更新（值换、行数不变），别的插件/collection 互不干扰。
func TestPluginDataRepository_RoundTripAndOverwrite(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginDataRepository(db)
	ctx := context.Background()

	require.NoError(t, repo.Put(ctx, "rsshub", "kv", "probe", `{"ok":true}`, 0))

	value, err := repo.Get(ctx, "rsshub", "kv", "probe", 0)
	require.NoError(t, err)
	require.Equal(t, `{"ok":true}`, value)

	// 覆盖写：不是插新行。
	require.NoError(t, repo.Put(ctx, "rsshub", "kv", "probe", `{"ok":false}`, 0))
	value, err = repo.Get(ctx, "rsshub", "kv", "probe", 0)
	require.NoError(t, err)
	require.Equal(t, `{"ok":false}`, value)

	count, err := repo.Count(ctx, "rsshub")
	require.NoError(t, err)
	require.Equal(t, 1, count, "覆盖写不许变成两行")

	// 同名 collection / 同键名在不同插件里是两回事。
	require.NoError(t, repo.Put(ctx, "bark", "kv", "probe", `"bark"`, 0))
	value, err = repo.Get(ctx, "bark", "kv", "probe", 0)
	require.NoError(t, err)
	require.Equal(t, `"bark"`, value)

	// 不存在的键：仓储哨兵 ErrNotFound（service 靠它回 404）。
	_, err = repo.Get(ctx, "rsshub", "kv", "ghost", 0)
	require.ErrorIs(t, err, repository.ErrNotFound)

	// 删掉后再读也 404；重复删同一个键同样 404（要删的东西不在了）。
	require.NoError(t, repo.Delete(ctx, "rsshub", "kv", "probe", 0))
	_, err = repo.Get(ctx, "rsshub", "kv", "probe", 0)
	require.ErrorIs(t, err, repository.ErrNotFound)
	require.ErrorIs(t, repo.Delete(ctx, "rsshub", "kv", "probe", 0), repository.ErrNotFound)
}

// TestPluginDataRepository_ListByPrefix 前缀列举：只要这个 collection 里以 prefix 开头的键，
// 按 key 升序、限条数；别的 collection 与别的插件不串味。
func TestPluginDataRepository_ListByPrefix(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginDataRepository(db)
	ctx := context.Background()

	for _, key := range []string{"feed:1", "feed:2", "feed:3", "other"} {
		require.NoError(t, repo.Put(ctx, "demo", "cache", key, `"`+key+`"`, 0))
	}
	require.NoError(t, repo.Put(ctx, "demo", "other-coll", "feed:9", `"x"`, 0))
	require.NoError(t, repo.Put(ctx, "bark", "cache", "feed:9", `"y"`, 0))

	got, err := repo.List(ctx, "demo", "cache", "feed:", 10, 0)
	require.NoError(t, err)
	require.Equal(t, map[string]string{
		"feed:1": `"feed:1"`,
		"feed:2": `"feed:2"`,
		"feed:3": `"feed:3"`,
	}, got)

	// 空 prefix = 整个 collection。
	got, err = repo.List(ctx, "demo", "cache", "", 10, 0)
	require.NoError(t, err)
	require.Len(t, got, 4)

	// limit 生效（按 key 升序取前 N 条）。
	got, err = repo.List(ctx, "demo", "cache", "", 2, 0)
	require.NoError(t, err)
	require.Equal(t, map[string]string{"feed:1": `"feed:1"`, "feed:2": `"feed:2"`}, got)

	// limit 缺省 / 超上限都收敛到边界值（默认 200、上限 1000），不报错。
	got, err = repo.List(ctx, "demo", "cache", "", 0, 0)
	require.NoError(t, err)
	require.Len(t, got, 4)
	got, err = repo.List(ctx, "demo", "cache", "", 99999, 0)
	require.NoError(t, err)
	require.Len(t, got, 4)
}

// TestPluginDataRepository_DeleteCollection 删整个 collection：只清这一个插件的这一个 collection，
// 别的 collection / 别的插件一条不动；空 collection 删了也不报错（幂等）。
func TestPluginDataRepository_DeleteCollection(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginDataRepository(db)
	ctx := context.Background()

	require.NoError(t, repo.Put(ctx, "demo", "cache", "a", `"1"`, 0))
	require.NoError(t, repo.Put(ctx, "demo", "cache", "b", `"2"`, 0))
	require.NoError(t, repo.Put(ctx, "demo", "keep", "a", `"3"`, 0))
	require.NoError(t, repo.Put(ctx, "bark", "cache", "a", `"4"`, 0))

	require.NoError(t, repo.DeleteCollection(ctx, "demo", "cache", 0))

	count, err := repo.Count(ctx, "demo")
	require.NoError(t, err)
	require.Equal(t, 1, count, "只清 demo 的 cache，keep 还在")

	value, err := repo.Get(ctx, "demo", "keep", "a", 0)
	require.NoError(t, err)
	require.Equal(t, `"3"`, value)

	value, err = repo.Get(ctx, "bark", "cache", "a", 0)
	require.NoError(t, err)
	require.Equal(t, `"4"`, value)

	// 再删一次（已经空了）不报错。
	require.NoError(t, repo.DeleteCollection(ctx, "demo", "cache", 0))

	// Count 按插件算全部 collection。
	require.NoError(t, repo.DeleteCollection(ctx, "demo", "keep", 0))
	count, err = repo.Count(ctx, "demo")
	require.NoError(t, err)
	require.Zero(t, count)
}

// TestPluginDataRepository_RejectsOversizedAndIllegal 仓储自己也挡脏数据（service 挡完还要挡一道：
// 插件 socket 通道、脚本直接调仓储的路径也灌不进去）。
func TestPluginDataRepository_RejectsOversizedAndIllegal(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginDataRepository(db)
	ctx := context.Background()

	// 单值上限 256KB（字节）。
	tooBig := strings.Repeat("a", repository.PluginDataMaxValueBytes+1)
	require.ErrorIs(t, repo.Put(ctx, "demo", "kv", "big", tooBig, 0), repository.ErrPluginDataValueTooLarge)
	// 正好到上限要能写。
	require.NoError(t, repo.Put(ctx, "demo", "kv", "edge", strings.Repeat("a", repository.PluginDataMaxValueBytes), 0))

	// collection 名：小写字母/数字/_/-，1..32 位。
	for _, bad := range []string{"", "Upper", "with space", "中文", "a/b", strings.Repeat("a", 33)} {
		require.ErrorIs(t, repo.Put(ctx, "demo", bad, "k", `"v"`, 0), repository.ErrPluginDataInvalidCollection, "collection=%q", bad)
		_, err := repo.Get(ctx, "demo", bad, "k", 0)
		require.ErrorIs(t, err, repository.ErrPluginDataInvalidCollection, "collection=%q", bad)
	}
	require.NoError(t, repo.Put(ctx, "demo", "ok-coll_1", "k", `"v"`, 0))

	// key：1..200 字节。
	require.ErrorIs(t, repo.Put(ctx, "demo", "kv", "", `"v"`, 0), repository.ErrPluginDataInvalidKey)
	require.ErrorIs(t, repo.Put(ctx, "demo", "kv", strings.Repeat("k", repository.PluginDataMaxKeyBytes+1), `"v"`, 0), repository.ErrPluginDataInvalidKey)
	require.NoError(t, repo.Put(ctx, "demo", "kv", strings.Repeat("k", repository.PluginDataMaxKeyBytes), `"v"`, 0))
}

// TestPluginDataRepository_DeleteAll 按插件删全部 collection（卸载清残留）：
// 只清这个插件的所有 collection，别的插件一条不动；返回受影响行数；空插件删了是 0,nil（幂等）。
func TestPluginDataRepository_DeleteAll(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginDataRepository(db)
	ctx := context.Background()

	require.NoError(t, repo.Put(ctx, "demo", "cache", "a", `"1"`, 0))
	require.NoError(t, repo.Put(ctx, "demo", "cache", "b", `"2"`, 0))
	require.NoError(t, repo.Put(ctx, "demo", "keep", "a", `"3"`, 0))
	require.NoError(t, repo.Put(ctx, "bark", "cache", "a", `"4"`, 0))

	n, err := repo.DeleteAll(ctx, "demo")
	require.NoError(t, err)
	require.EqualValues(t, 3, n, "demo 两个 collection 共 3 行全删")

	count, err := repo.Count(ctx, "demo")
	require.NoError(t, err)
	require.Zero(t, count)

	// 别的插件不受影响。
	value, err := repo.Get(ctx, "bark", "cache", "a", 0)
	require.NoError(t, err)
	require.Equal(t, `"4"`, value)

	// 再删一次（已经空了）：0 行、不报错。
	n, err = repo.DeleteAll(ctx, "demo")
	require.NoError(t, err)
	require.Zero(t, n)
}

// TestPluginDataRepository_EntryIsolation 条目级隔离（P4-1）：同插件同 collection 同键，
// 不同 entry_id 各存各的；跨条目读不到、列举不到、单删/删 collection 不牵连别的条目。
func TestPluginDataRepository_EntryIsolation(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginDataRepository(db)
	ctx := context.Background()

	const pluginID = "annotate"
	// 三个作用域：插件级（0）、条目 100、条目 200；同名键 "state"。
	require.NoError(t, repo.Put(ctx, pluginID, "annotations", "state", `"plugin"`, 0))
	require.NoError(t, repo.Put(ctx, pluginID, "annotations", "state", `"entry-100"`, 100))
	require.NoError(t, repo.Put(ctx, pluginID, "annotations", "state", `"entry-200"`, 200))

	// 跨条目读不到：条目 100 读条目 200 的键 ⇒ ErrNotFound。
	v, err := repo.Get(ctx, pluginID, "annotations", "state", 100)
	require.NoError(t, err)
	require.Equal(t, `"entry-100"`, v)
	v, err = repo.Get(ctx, pluginID, "annotations", "state", 200)
	require.NoError(t, err)
	require.Equal(t, `"entry-200"`, v)
	_, err = repo.Get(ctx, pluginID, "annotations", "other", 100)
	require.ErrorIs(t, err, repository.ErrNotFound)

	// 列举按作用域隔离：每个条目只看到自己的键。
	list100, err := repo.List(ctx, pluginID, "annotations", "", 100, 100)
	require.NoError(t, err)
	require.Equal(t, map[string]string{"state": `"entry-100"`}, list100)
	list0, err := repo.List(ctx, pluginID, "annotations", "", 100, 0)
	require.NoError(t, err)
	require.Equal(t, map[string]string{"state": `"plugin"`}, list0)

	// 单删条目 100 的键：条目 200 与插件级不受影响。
	require.NoError(t, repo.Delete(ctx, pluginID, "annotations", "state", 100))
	_, err = repo.Get(ctx, pluginID, "annotations", "state", 100)
	require.ErrorIs(t, err, repository.ErrNotFound)
	v, _ = repo.Get(ctx, pluginID, "annotations", "state", 200)
	require.Equal(t, `"entry-200"`, v)

	// 删条目 200 的 collection：只清 200，插件级留着。
	require.NoError(t, repo.DeleteCollection(ctx, pluginID, "annotations", 200))
	_, err = repo.Get(ctx, pluginID, "annotations", "state", 200)
	require.ErrorIs(t, err, repository.ErrNotFound)
	v, _ = repo.Get(ctx, pluginID, "annotations", "state", 0)
	require.Equal(t, `"plugin"`, v)

	// Count 跨作用域汇总（配额按插件算）。
	count, err := repo.Count(ctx, pluginID)
	require.NoError(t, err)
	require.Equal(t, 1, count)

	// 卸载清残留：DeleteAll 跨条目全清。
	require.NoError(t, repo.Put(ctx, pluginID, "cache", "a", `"x"`, 7))
	n, err := repo.DeleteAll(ctx, pluginID)
	require.NoError(t, err)
	require.EqualValues(t, 2, n)
	count, err = repo.Count(ctx, pluginID)
	require.NoError(t, err)
	require.Zero(t, count)
}

// TestPluginDataRepository_NegativeEntryIDNormalizesToPluginLevel 负数 entry_id 归一到插件级：
// 调用方传 -1 不能凭空造出一个隔离作用域。
func TestPluginDataRepository_NegativeEntryIDNormalizesToPluginLevel(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginDataRepository(db)
	ctx := context.Background()

	require.NoError(t, repo.Put(ctx, "demo", "kv", "k", `"v"`, -1))
	v, err := repo.Get(ctx, "demo", "kv", "k", 0)
	require.NoError(t, err)
	require.Equal(t, `"v"`, v)
}

// TestPluginDataRepository_DeleteOrphanEntries 批量删除/合并订阅后清残留：
// 条目已不在 entries 表里的条目级键才删；现存条目与插件级数据不动；重复删幂等。
func TestPluginDataRepository_DeleteOrphanEntries(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginDataRepository(db)
	ctx := context.Background()

	// 种子一条真实条目（entries 表里有行）。
	entryRepo := repository.NewEntryRepository(db)
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Orphan Feed", URL: "https://example.com/feed"})
	title := "Orphan Entry"
	url := "https://example.com/entry-orphan"
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, model.Entry{
		FeedID: feedID,
		Title:  &title,
		URL:    &url,
		Hash:   hashString(url),
	}))
	entries, err := entryRepo.List(ctx, repository.EntryListFilter{FeedID: &feedID})
	require.NoError(t, err)
	require.Len(t, entries, 1)
	realEntryID := entries[0].ID

	// 现存条目一行、孤儿条目一行、插件级一行。
	require.NoError(t, repo.Put(ctx, "annotate", "notes", "state", `"real"`, realEntryID))
	require.NoError(t, repo.Put(ctx, "annotate", "notes", "state", `"orphan"`, 99999))
	require.NoError(t, repo.Put(ctx, "annotate", "notes", "state", `"plugin"`, 0))

	n, err := repo.DeleteOrphanEntries(ctx)
	require.NoError(t, err)
	require.EqualValues(t, 1, n, "只清孤儿条目那一行")

	// 现存条目与插件级数据还在；孤儿没了。
	v, err := repo.Get(ctx, "annotate", "notes", "state", realEntryID)
	require.NoError(t, err)
	require.Equal(t, `"real"`, v)
	v, err = repo.Get(ctx, "annotate", "notes", "state", 0)
	require.NoError(t, err)
	require.Equal(t, `"plugin"`, v)
	_, err = repo.Get(ctx, "annotate", "notes", "state", 99999)
	require.ErrorIs(t, err, repository.ErrNotFound)

	// 重复删幂等。
	n, err = repo.DeleteOrphanEntries(ctx)
	require.NoError(t, err)
	require.Zero(t, n)
}
