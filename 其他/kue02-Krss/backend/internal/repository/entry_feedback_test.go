package repository_test

import (
	"context"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"

	"github.com/stretchr/testify/require"
)

func newFeedbackEntry(t *testing.T, repo repository.EntryRepository, feedID int64, title, url string) model.Entry {
	t.Helper()
	entry := model.Entry{FeedID: feedID, Title: &title, URL: &url, Hash: hashString(url)}
	require.NoError(t, repo.CreateOrUpdate(context.Background(), entry))
	list, err := repo.List(context.Background(), repository.EntryListFilter{FeedID: &feedID})
	require.NoError(t, err)
	for _, e := range list {
		if *e.URL == url {
			return e
		}
	}
	require.Fail(t, "entry not found after create")
	return model.Entry{}
}

// hasSampleEntry 判断样本列表中是否存在指定条目；positive=true 查正例，false 查负例。
func hasSampleEntry(samples []repository.FeedbackSample, entryID int64, positive bool) bool {
	for _, s := range samples {
		if s.EntryID == entryID && s.Positive == positive {
			return true
		}
	}
	return false
}

// TestEntryRepository_MarkOpened 同一自然日内重复打开只计一次；跨天再次打开才 +1。
func TestEntryRepository_MarkOpened(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	entry := newFeedbackEntry(t, repo, feedID, "打开", "https://example.com/open")

	count, openedAt, err := repo.MarkOpened(ctx, entry.ID)
	require.NoError(t, err)
	require.Equal(t, 1, count)
	require.False(t, openedAt.IsZero())

	// 当天再开一次：open_count 不累加，只刷新 opened_at。
	count, openedAt, err = repo.MarkOpened(ctx, entry.ID)
	require.NoError(t, err)
	require.Equal(t, 1, count)
	require.NotNil(t, openedAt)

	fetched, err := repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.Equal(t, 1, fetched.OpenCount)
	require.NotNil(t, fetched.OpenedAt)

	// 把上次打开时间改到昨天，再开一次应跨天 +1。
	yesterday := time.Now().UTC().Add(-24 * time.Hour).Format(time.RFC3339Nano)
	_, err = db.ExecContext(ctx, `UPDATE entries SET opened_at = ? WHERE id = ?`, yesterday, entry.ID)
	require.NoError(t, err)
	count, _, err = repo.MarkOpened(ctx, entry.ID)
	require.NoError(t, err)
	require.Equal(t, 2, count)

	fetched, err = repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.Equal(t, 2, fetched.OpenCount)
}

// TestEntryRepository_MarkReadComplete 置读完并标已读（幂等）。
func TestEntryRepository_MarkReadComplete(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	entry := newFeedbackEntry(t, repo, feedID, "读完", "https://example.com/done")

	require.NoError(t, repo.MarkReadComplete(ctx, entry.ID))
	fetched, err := repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.True(t, fetched.ReadCompleted)
	require.True(t, fetched.Read)

	// 幂等：再调一次不回退。
	require.NoError(t, repo.MarkReadComplete(ctx, entry.ID))
	fetched, err = repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.True(t, fetched.ReadCompleted)
	require.True(t, fetched.Read)
}

// TestEntryRepository_SetNotInterested 置不感兴趣同时标已读；撤销只清标记、不删条目也不回退已读。
func TestEntryRepository_SetNotInterested(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	entry := newFeedbackEntry(t, repo, feedID, "不感兴趣", "https://example.com/meh")

	require.NoError(t, repo.SetNotInterested(ctx, entry.ID, true))
	fetched, err := repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.True(t, fetched.NotInterested)
	require.True(t, fetched.Read, "点不感兴趣应同时标已读")
	require.False(t, fetched.Interested)

	// 置不感兴趣后进入负例样本；撤销后按当前 flags 不再算负例。
	samples, err := repo.ListRecentFeedbackSamples(ctx, 20, 20)
	require.NoError(t, err)
	require.True(t, hasSampleEntry(samples, entry.ID, false), "置不感兴趣应进入负例样本")

	require.NoError(t, repo.SetNotInterested(ctx, entry.ID, false))
	fetched, err = repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.False(t, fetched.NotInterested)
	require.True(t, fetched.Read, "撤销不感兴趣保留已读")

	samples, err = repo.ListRecentFeedbackSamples(ctx, 20, 20)
	require.NoError(t, err)
	require.False(t, hasSampleEntry(samples, entry.ID, false), "撤销不感兴趣后应撤销负例")

	// 条目仍存在（不删条目）。
	require.NotZero(t, fetched.ID)
}

// TestEntryRepository_SetInterested 置感兴趣：标已读且清不感兴趣；撤销只清 interested；与不感兴趣互斥。
func TestEntryRepository_SetInterested(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	entry := newFeedbackEntry(t, repo, feedID, "感兴趣", "https://example.com/like")

	require.NoError(t, repo.SetInterested(ctx, entry.ID, true))
	fetched, err := repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.True(t, fetched.Interested)
	require.True(t, fetched.Read, "点感兴趣应同时标已读")
	require.False(t, fetched.NotInterested)

	// 再点不感兴趣：两标记互斥。
	require.NoError(t, repo.SetNotInterested(ctx, entry.ID, true))
	fetched, err = repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.True(t, fetched.NotInterested)
	require.False(t, fetched.Interested)

	// 再点感兴趣：清掉不感兴趣。
	require.NoError(t, repo.SetInterested(ctx, entry.ID, true))
	fetched, err = repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.True(t, fetched.Interested)
	require.False(t, fetched.NotInterested)

	// 撤销感兴趣：只清 interested，已读保持。
	require.NoError(t, repo.SetInterested(ctx, entry.ID, false))
	fetched, err = repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.False(t, fetched.Interested)
	require.True(t, fetched.Read)
}

// TestEntryRepository_ReadStatusClearsReadCompleted 标回未读清 read_completed；标已读保留。
func TestEntryRepository_ReadStatusClearsReadCompleted(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	entry := newFeedbackEntry(t, repo, feedID, "已读语义", "https://example.com/read")

	require.NoError(t, repo.MarkReadComplete(ctx, entry.ID))
	// 标回未读 → read_completed 清零。
	require.NoError(t, repo.UpdateReadStatus(ctx, entry.ID, false))
	fetched, err := repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.False(t, fetched.Read)
	require.False(t, fetched.ReadCompleted)

	// 标已读 → 不抹掉 read_completed（先置回读完再标已读）。
	require.NoError(t, repo.MarkReadComplete(ctx, entry.ID))
	require.NoError(t, repo.UpdateReadStatus(ctx, entry.ID, true))
	fetched, err = repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.True(t, fetched.Read)
	require.True(t, fetched.ReadCompleted)

	// 批量标回未读同样清零。
	require.NoError(t, repo.UpdateManyReadStatus(ctx, []int64{entry.ID}, false))
	fetched, err = repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.False(t, fetched.Read)
	require.False(t, fetched.ReadCompleted)
}

// TestEntryRepository_ListRecommendedCandidates 候选过滤：未读/未静音/未折叠/未不感兴趣 + 7 天内。
func TestEntryRepository_ListRecommendedCandidates(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})

	seed := func(url string, mutate func(*model.Entry)) model.Entry {
		e := newFeedbackEntry(t, repo, feedID, url, "https://example.com/"+url)
		mutate(&e)
		return e
	}
	clean := seed("clean", func(*model.Entry) {})
	read := seed("read", func(e *model.Entry) { e.Read = true })
	muted := seed("muted", func(e *model.Entry) { e.Muted = true })
	folded := seed("folded", func(e *model.Entry) { e.Folded = true })
	meh := seed("meh", func(e *model.Entry) { e.NotInterested = true })
	liked := seed("liked", func(e *model.Entry) { e.Interested = true })
	stale := seed("stale", func(*model.Entry) {})

	// 直接把标记写库（CreateOrUpdate 不接受这些反馈位）。
	for _, e := range []model.Entry{read, muted, folded, meh, liked} {
		_, err := db.ExecContext(ctx,
			`UPDATE entries SET read = ?, muted = ?, folded = ?, interested = ?, not_interested = ? WHERE id = ?`,
			boolToIntForTest(e.Read), boolToIntForTest(e.Muted), boolToIntForTest(e.Folded), boolToIntForTest(e.Interested), boolToIntForTest(e.NotInterested), e.ID)
		require.NoError(t, err)
	}

	// 超过 7 天窗：published_at 记为 10 天前，应被候选 SQL 排除。
	_, staleErr := db.ExecContext(ctx,
		`UPDATE entries SET published_at = ? WHERE id = ?`,
		time.Now().Add(-10*24*time.Hour).Format("2006-01-02 15:04:05"), stale.ID)
	require.NoError(t, staleErr)

	since := time.Now().Add(-7 * 24 * time.Hour)
	candidates, err := repo.ListRecommendedCandidates(ctx, since, 500)
	require.NoError(t, err)
	ids := make(map[int64]bool, len(candidates))
	for _, c := range candidates {
		ids[c.Entry.ID] = true
		require.NotEqual(t, read.ID, c.Entry.ID, "已读不进候选")
		require.NotEqual(t, muted.ID, c.Entry.ID, "静音不进候选")
		require.NotEqual(t, folded.ID, c.Entry.ID, "折叠不进候选")
		require.NotEqual(t, meh.ID, c.Entry.ID, "不感兴趣不进候选")
		require.NotEqual(t, liked.ID, c.Entry.ID, "感兴趣不进候选")
		require.NotEqual(t, stale.ID, c.Entry.ID, "超 7 天窗不进候选")
	}
	require.True(t, ids[clean.ID], "干净条目应进候选")
}

// TestEntryRepository_ListRecommendedFoldedCandidates 推荐折叠页脚：7 天窗内、未静音、未标 interested/not_interested、
// 且 folded=1 的条目（fold 会把 read 置 1，不能要求 read=0）。
func TestEntryRepository_ListRecommendedFoldedCandidates(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})

	seed := func(url string, mutate func(*model.Entry)) model.Entry {
		e := newFeedbackEntry(t, repo, feedID, url, "https://example.com/"+url)
		mutate(&e)
		_, err := db.ExecContext(ctx,
			`UPDATE entries SET read = ?, muted = ?, folded = ?, interested = ?, not_interested = ? WHERE id = ?`,
			boolToIntForTest(e.Read), boolToIntForTest(e.Muted), boolToIntForTest(e.Folded),
			boolToIntForTest(e.Interested), boolToIntForTest(e.NotInterested), e.ID)
		require.NoError(t, err)
		return e
	}
	validRead1 := seed("valid-read1", func(e *model.Entry) { e.Read = true; e.Folded = true })
	validRead0 := seed("valid-read0", func(e *model.Entry) { e.Folded = true })
	muted := seed("muted", func(e *model.Entry) { e.Read = true; e.Folded = true; e.Muted = true })
	interested := seed("interested", func(e *model.Entry) { e.Read = true; e.Folded = true; e.Interested = true })
	notInterested := seed("not-interested", func(e *model.Entry) { e.Read = true; e.Folded = true; e.NotInterested = true })
	unfolded := seed("unfolded", func(e *model.Entry) { e.Read = true })
	stale := seed("stale", func(e *model.Entry) { e.Read = true; e.Folded = true })

	// 显式写发布时间：validRead1 最新、validRead0 第二新，stale 超出 7 天窗。
	now := time.Now()
	for id, ts := range map[int64]time.Time{
		validRead1.ID:    now.Add(-1 * time.Hour),
		validRead0.ID:    now.Add(-2 * time.Hour),
		muted.ID:         now.Add(-3 * time.Hour),
		interested.ID:    now.Add(-4 * time.Hour),
		notInterested.ID: now.Add(-5 * time.Hour),
		unfolded.ID:      now.Add(-6 * time.Hour),
		stale.ID:         now.Add(-10 * 24 * time.Hour),
	} {
		_, err := db.ExecContext(ctx, `UPDATE entries SET published_at = ? WHERE id = ?`, ts.Format("2006-01-02 15:04:05"), id)
		require.NoError(t, err)
	}

	since := now.Add(-7 * 24 * time.Hour)
	candidates, err := repo.ListRecommendedFoldedCandidates(ctx, since, 500)
	require.NoError(t, err)
	require.Len(t, candidates, 2, "只应包含 7 天窗内未静音/未反馈的折叠条目")
	require.Equal(t, validRead1.ID, candidates[0].Entry.ID, "应按发布时间倒序")
	require.Equal(t, validRead0.ID, candidates[1].Entry.ID)
	require.True(t, candidates[0].Entry.Folded)
	require.True(t, candidates[0].Entry.Read, "fold 动作已把 read 置 1，仍应计入")
	require.Equal(t, "F", candidates[0].FeedTitle)

	// limit 生效。
	limited, err := repo.ListRecommendedFoldedCandidates(ctx, since, 1)
	require.NoError(t, err)
	require.Len(t, limited, 1)
	require.Equal(t, validRead1.ID, limited[0].Entry.ID)
}

// TestEntryRepository_ListRecommendedAll 全部过滤（unreadOnly=false）：7 天窗内未读+已读全部条目，
// 仅排除 muted/folded；interested / not_interested 只是标记仍保留，与列表「全部」语义一致。
func TestEntryRepository_ListRecommendedAll(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})

	seed := func(url string, mutate func(*model.Entry)) model.Entry {
		e := newFeedbackEntry(t, repo, feedID, url, "https://example.com/"+url)
		mutate(&e)
		_, err := db.ExecContext(ctx,
			`UPDATE entries SET read = ?, muted = ?, folded = ?, interested = ?, not_interested = ? WHERE id = ?`,
			boolToIntForTest(e.Read), boolToIntForTest(e.Muted), boolToIntForTest(e.Folded), boolToIntForTest(e.Interested), boolToIntForTest(e.NotInterested), e.ID)
		require.NoError(t, err)
		return e
	}
	unread := seed("unread", func(*model.Entry) {})
	read := seed("read", func(e *model.Entry) { e.Read = true })
	interested := seed("interested", func(e *model.Entry) { e.Read = true; e.Interested = true })
	meh := seed("meh", func(e *model.Entry) { e.Read = true; e.NotInterested = true })
	muted := seed("muted", func(e *model.Entry) { e.Read = true; e.Muted = true })
	folded := seed("folded", func(e *model.Entry) { e.Read = true; e.Folded = true })
	stale := seed("stale", func(e *model.Entry) { e.Read = true })
	_, err := db.ExecContext(ctx,
		`UPDATE entries SET published_at = ? WHERE id = ?`,
		time.Now().Add(-10*24*time.Hour).Format("2006-01-02 15:04:05"), stale.ID)
	require.NoError(t, err)

	entries, err := repo.ListRecommendedAll(ctx, time.Now().Add(-7*24*time.Hour), 500)
	require.NoError(t, err)
	ids := make(map[int64]bool, len(entries))
	for _, c := range entries {
		ids[c.Entry.ID] = true
	}
	require.True(t, ids[unread.ID], "未读条目应返回")
	require.True(t, ids[read.ID], "已读条目应返回")
	require.True(t, ids[interested.ID], "感兴趣只是标记，应保留")
	require.True(t, ids[meh.ID], "不感兴趣只是标记，应保留")
	require.False(t, ids[muted.ID], "静音不返回")
	require.False(t, ids[folded.ID], "折叠不返回")
	require.False(t, ids[stale.ID], "超 7 天窗不返回")
}

// TestEntryRepository_FeedFeedbackStats 近 30 天订阅反馈聚合。
func TestEntryRepository_FeedFeedbackStats(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedA := testutil.SeedFeed(t, db, model.Feed{Title: "A", URL: "a"})
	feedB := testutil.SeedFeed(t, db, model.Feed{Title: "B", URL: "b"})

	add := func(feedID int64, url string, starred, readCompleted, muted, folded, interested, notInterested bool) int64 {
		e := newFeedbackEntry(t, repo, feedID, url, "https://example.com/"+url)
		_, err := db.ExecContext(ctx,
			`UPDATE entries SET starred = ?, read_completed = ?, muted = ?, folded = ?, interested = ?, not_interested = ? WHERE id = ?`,
			boolToIntForTest(starred), boolToIntForTest(readCompleted), boolToIntForTest(muted), boolToIntForTest(folded), boolToIntForTest(interested), boolToIntForTest(notInterested), e.ID)
		require.NoError(t, err)
		return e.ID
	}
	s1 := add(feedA, "s1", true, false, false, false, false, false)
	s2 := add(feedA, "s2", true, true, false, false, false, false)
	add(feedA, "m1", false, false, true, false, false, false)
	x1 := add(feedB, "x1", false, false, false, false, false, true)
	add(feedB, "like1", false, false, false, false, true, false)
	// opened_at 非空 或 open_count > 0 都计入 Opened（近 30 天弱正信号）。
	_, err := db.ExecContext(ctx, `UPDATE entries SET opened_at = ? WHERE id = ?`, time.Now().Format("2006-01-02 15:04:05"), s1)
	require.NoError(t, err)
	_, err = db.ExecContext(ctx, `UPDATE entries SET open_count = 1 WHERE id = ?`, s2)
	require.NoError(t, err)
	_, err = db.ExecContext(ctx, `UPDATE entries SET open_count = 2 WHERE id = ?`, x1)
	require.NoError(t, err)

	stats, err := repo.FeedFeedbackStats(ctx, time.Now().Add(-30*24*time.Hour))
	require.NoError(t, err)
	require.Equal(t, repository.FeedFeedbackStat{Starred: 2, ReadCompleted: 1, Muted: 1, Folded: 0, Interested: 0, NotInterested: 0, Opened: 2}, stats[feedA])
	require.Equal(t, repository.FeedFeedbackStat{Starred: 0, ReadCompleted: 0, Muted: 0, Folded: 0, Interested: 1, NotInterested: 1, Opened: 1}, stats[feedB])
}

// TestEntryRepository_LatestFeedbackSignalAt 最近反馈信号时间。
func TestEntryRepository_LatestFeedbackSignalAt(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()

	latest, err := repo.LatestFeedbackSignalAt(ctx)
	require.NoError(t, err)
	require.Nil(t, latest, "无信号时返回 nil")

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	e := newFeedbackEntry(t, repo, feedID, "signal", "https://example.com/signal")
	_, err = db.ExecContext(ctx, `UPDATE entries SET starred = 1 WHERE id = ?`, e.ID)
	require.NoError(t, err)

	latest, err = repo.LatestFeedbackSignalAt(ctx)
	require.NoError(t, err)
	require.NotNil(t, latest)
}

// TestEntryRepository_MarkAllAsRead_Recommended 推荐视图全部标已读只标候选（7 天内、未隐藏），不碰隐藏/过期条。
func TestEntryRepository_MarkAllAsRead_Recommended(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})

	clean := newFeedbackEntry(t, repo, feedID, "clean", "https://example.com/mar-clean")
	muted := newFeedbackEntry(t, repo, feedID, "muted", "https://example.com/mar-muted")
	folded := newFeedbackEntry(t, repo, feedID, "folded", "https://example.com/mar-folded")
	meh := newFeedbackEntry(t, repo, feedID, "meh", "https://example.com/mar-meh")
	stale := newFeedbackEntry(t, repo, feedID, "stale", "https://example.com/mar-stale")
	_, err := db.ExecContext(ctx, `UPDATE entries SET muted = 1 WHERE id = ?`, muted.ID)
	require.NoError(t, err)
	_, err = db.ExecContext(ctx, `UPDATE entries SET folded = 1 WHERE id = ?`, folded.ID)
	require.NoError(t, err)
	_, err = db.ExecContext(ctx, `UPDATE entries SET not_interested = 1 WHERE id = ?`, meh.ID)
	require.NoError(t, err)
	old := time.Now().Add(-10 * 24 * time.Hour).Format(time.RFC3339)
	_, err = db.ExecContext(ctx, `UPDATE entries SET published_at = ? WHERE id = ?`, old, stale.ID)
	require.NoError(t, err)

	ct := "recommended"
	require.NoError(t, repo.MarkAllAsRead(ctx, nil, nil, &ct))

	get := func(id int64) model.Entry {
		e, err := repo.GetByID(ctx, id)
		require.NoError(t, err)
		return e
	}
	require.True(t, get(clean.ID).Read, "候选应标已读")
	require.False(t, get(muted.ID).Read, "静音不标")
	require.False(t, get(folded.ID).Read, "折叠不标")
	require.False(t, get(meh.ID).Read, "不感兴趣不标")
	require.False(t, get(stale.ID).Read, "超 7 天窗不标")
}

// TestEntryRepository_MarkAllAsRead_RecommendedScoped 推荐视图选中订阅/文件夹时只标该范围候选。
func TestEntryRepository_MarkAllAsRead_RecommendedScoped(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()

	root := testutil.SeedFolder(t, db, "Root", nil, "article")
	child := testutil.SeedFolder(t, db, "Child", &root, "article")
	feedOne := testutil.SeedFeed(t, db, model.Feed{Title: "F1", URL: "u1", FolderID: &child})
	feedTwo := testutil.SeedFeed(t, db, model.Feed{Title: "F2", URL: "u2"})

	e1 := newFeedbackEntry(t, repo, feedOne, "one", "https://example.com/scoped-one")
	e2 := newFeedbackEntry(t, repo, feedTwo, "two", "https://example.com/scoped-two")
	ct := "recommended"

	require.NoError(t, repo.MarkAllAsRead(ctx, &feedOne, nil, &ct))
	got1, err := repo.GetByID(ctx, e1.ID)
	require.NoError(t, err)
	got2, err := repo.GetByID(ctx, e2.ID)
	require.NoError(t, err)
	require.True(t, got1.Read, "选中订阅的候选应标已读")
	require.False(t, got2.Read, "其它订阅的候选不应被标")

	// 再按文件夹（含子文件夹里的订阅）标一次：只剩 feedTwo 仍保持已读状态不变。
	e3 := newFeedbackEntry(t, repo, feedOne, "three", "https://example.com/scoped-three")
	require.NoError(t, repo.MarkAllAsRead(ctx, nil, &root, &ct))
	got3, err := repo.GetByID(ctx, e3.ID)
	require.NoError(t, err)
	require.True(t, got3.Read, "文件夹子树里的候选应标已读")
	got2, err = repo.GetByID(ctx, e2.ID)
	require.NoError(t, err)
	require.False(t, got2.Read, "文件夹外订阅的候选不应被标")
}

func boolToIntForTest(v bool) int {
	if v {
		return 1
	}
	return 0
}

// TestEntryRepository_ListRecentFeedbackSamples_ImplicitSignalsAndTags 画像样本补齐长停留、
// 多次曝光未打开与受控标签，并排除显式反馈与已打开条目的误归类。
func TestEntryRepository_ListRecentFeedbackSamples_ImplicitSignalsAndTags(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	tagRepo := repository.NewTagRepository(db)
	recRepo := repository.NewRecommendationRepository(db)
	ctx := context.Background()
	now := time.Now()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "技术周刊", URL: "u"})

	tagAI, err := tagRepo.CreateTag(ctx, repository.Tag{Name: "AI", Slug: "ai", Type: "topic", Status: "active"})
	require.NoError(t, err)
	tagRust, err := tagRepo.CreateTag(ctx, repository.Tag{Name: "Rust", Slug: "rust", Type: "topic", Status: "candidate"})
	require.NoError(t, err)

	starred := newFeedbackEntry(t, entryRepo, feedID, "星标文章", "https://example.com/s1")
	_, err = db.ExecContext(ctx, `UPDATE entries SET starred = 1 WHERE id = ?`, starred.ID)
	require.NoError(t, err)
	_, err = tagRepo.AttachEntryTag(ctx, starred.ID, tagAI.ID, "jev", 1)
	require.NoError(t, err)

	longDwell := newFeedbackEntry(t, entryRepo, feedID, "长停留文章", "https://example.com/s2")
	require.NoError(t, recRepo.AddDwell(ctx, longDwell.ID, 45000, now))
	_, err = tagRepo.AttachEntryTag(ctx, longDwell.ID, tagRust.ID, "jev", 0.8)
	require.NoError(t, err)

	shortDwell := newFeedbackEntry(t, entryRepo, feedID, "短停留文章", "https://example.com/s3")
	require.NoError(t, recRepo.AddDwell(ctx, shortDwell.ID, 5000, now))

	ignored := newFeedbackEntry(t, entryRepo, feedID, "刷屏未点开", "https://example.com/s4")
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{ignored.ID}, now))
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{ignored.ID}, now))

	openedRepeat := newFeedbackEntry(t, entryRepo, feedID, "曝光但已打开", "https://example.com/s5")
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{openedRepeat.ID}, now))
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{openedRepeat.ID}, now))
	_, _, err = entryRepo.MarkOpened(ctx, openedRepeat.ID)
	require.NoError(t, err)

	starredShown := newFeedbackEntry(t, entryRepo, feedID, "星标但没点开", "https://example.com/s6")
	_, err = db.ExecContext(ctx, `UPDATE entries SET starred = 1 WHERE id = ?`, starredShown.ID)
	require.NoError(t, err)
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{starredShown.ID}, now))
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{starredShown.ID}, now))

	muted := newFeedbackEntry(t, entryRepo, feedID, "静音文章", "https://example.com/s7")
	_, err = db.ExecContext(ctx, `UPDATE entries SET muted = 1 WHERE id = ?`, muted.ID)
	require.NoError(t, err)

	markedRead := newFeedbackEntry(t, entryRepo, feedID, "手动标已读但没点开", "https://example.com/s8")
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{markedRead.ID}, now))
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{markedRead.ID}, now))
	_, err = db.ExecContext(ctx, `UPDATE entries SET read = 1 WHERE id = ?`, markedRead.ID)
	require.NoError(t, err)

	socialFeedID := testutil.SeedFeed(t, db, model.Feed{Title: "社交媒体", URL: "social", Type: "social"})
	socialShown := newFeedbackEntry(t, entryRepo, socialFeedID, "社媒全文直读未点开", "https://example.com/s9")
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{socialShown.ID}, now))
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{socialShown.ID}, now))

	samples, err := entryRepo.ListRecentFeedbackSamples(ctx, 20, 20)
	require.NoError(t, err)
	positives := map[int64]repository.FeedbackSample{}
	negatives := map[int64]repository.FeedbackSample{}
	for _, sample := range samples {
		if sample.Positive {
			positives[sample.EntryID] = sample
		} else {
			negatives[sample.EntryID] = sample
		}
	}
	require.Equal(t, repository.FeedbackKindStarred, positives[starred.ID].Kind)
	require.Contains(t, positives[starred.ID].Tags, "AI")
	require.Equal(t, repository.FeedbackKindLongDwell, positives[longDwell.ID].Kind)
	require.Equal(t, int64(45000), positives[longDwell.ID].DwellMs)
	require.Contains(t, positives[longDwell.ID].Tags, "Rust")
	require.Contains(t, positives, starredShown.ID, "显式星标优先于隐式负例")
	require.NotContains(t, positives, shortDwell.ID, "短停留不补成正例")
	require.NotContains(t, negatives, starredShown.ID)

	require.Equal(t, repository.FeedbackKindMuted, negatives[muted.ID].Kind)
	require.Equal(t, repository.FeedbackKindShownUnopened, negatives[ignored.ID].Kind)
	require.Equal(t, 2, negatives[ignored.ID].ShownCount)
	require.NotContains(t, negatives, openedRepeat.ID, "打开过的条目不算曝光未点")
	require.NotContains(t, negatives, markedRead.ID, "手动标已读的条目不算曝光未点")
	require.NotContains(t, negatives, socialShown.ID, "社交媒体条目不算曝光未点负例（可展开全文直读）")
	require.NotContains(t, negatives, shortDwell.ID)
}

// TestEntryRepository_ListRecentFeedbackSamples_DwellP75 20 条以上有效停留样本时按 P75 取长停留正例。
func TestEntryRepository_ListRecentFeedbackSamples_DwellP75(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	recRepo := repository.NewRecommendationRepository(db)
	ctx := context.Background()
	now := time.Now()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	for i := 0; i < 20; i++ {
		entry := newFeedbackEntry(t, entryRepo, feedID, "文章", "https://example.com/p75-"+time.Duration(i).String())
		require.NoError(t, recRepo.AddDwell(ctx, entry.ID, int64(3000+i*1000), now))
	}
	samples, err := entryRepo.ListRecentFeedbackSamples(ctx, 20, 0)
	require.NoError(t, err)
	require.Len(t, samples, 6, "20 条样本 P75 最近秩为 17000ms，>= 17000 的有 6 条")
	for _, sample := range samples {
		require.True(t, sample.Positive)
		require.Equal(t, repository.FeedbackKindLongDwell, sample.Kind)
		require.GreaterOrEqual(t, sample.DwellMs, int64(17000))
	}
}

// TestEntryRepository_LatestFeedbackSignalAt_IncludesImplicitSignals 长停留与多次曝光未打开也算新信号。
func TestEntryRepository_LatestFeedbackSignalAt_IncludesImplicitSignals(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	recRepo := repository.NewRecommendationRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})

	latest, err := entryRepo.LatestFeedbackSignalAt(ctx)
	require.NoError(t, err)
	require.Nil(t, latest)

	shortDwell := newFeedbackEntry(t, entryRepo, feedID, "短停留", "https://example.com/latest-short")
	require.NoError(t, recRepo.AddDwell(ctx, shortDwell.ID, 2999, time.Now().Add(-time.Minute).UTC()))
	latest, err = entryRepo.LatestFeedbackSignalAt(ctx)
	require.NoError(t, err)
	require.Nil(t, latest, "不足 3s 的停留不构成新信号")

	dwellEntry := newFeedbackEntry(t, entryRepo, feedID, "长停留", "https://example.com/latest-dwell")
	dwellAt := time.Now().Add(2 * time.Second).Truncate(time.Millisecond).UTC()
	require.NoError(t, recRepo.AddDwell(ctx, dwellEntry.ID, 45000, dwellAt))
	latest, err = entryRepo.LatestFeedbackSignalAt(ctx)
	require.NoError(t, err)
	require.NotNil(t, latest)
	require.True(t, latest.Equal(dwellAt), "latest=%v want=%v", latest, dwellAt)

	shownEntry := newFeedbackEntry(t, entryRepo, feedID, "重复曝光", "https://example.com/latest-shown")
	shownAt := dwellAt.Add(2 * time.Second).Truncate(time.Millisecond)
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{shownEntry.ID}, shownAt))
	latest, err = entryRepo.LatestFeedbackSignalAt(ctx)
	require.NoError(t, err)
	require.NotNil(t, latest)
	require.True(t, latest.Equal(dwellAt), "仅 1 次曝光不构成新信号")

	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{shownEntry.ID}, shownAt))
	latest, err = entryRepo.LatestFeedbackSignalAt(ctx)
	require.NoError(t, err)
	require.NotNil(t, latest)
	require.True(t, latest.Equal(shownAt), "latest=%v want=%v", latest, shownAt)

	// 社交媒体条目的多次曝光未打开不算负反馈信号，不触发画像重学。
	socialFeedID := testutil.SeedFeed(t, db, model.Feed{Title: "社媒", URL: "social-latest", Type: "social"})
	socialShown := newFeedbackEntry(t, entryRepo, socialFeedID, "社媒曝光", "https://example.com/latest-social-shown")
	socialAt := shownAt.Add(time.Second)
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{socialShown.ID}, socialAt))
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{socialShown.ID}, socialAt))
	latest, err = entryRepo.LatestFeedbackSignalAt(ctx)
	require.NoError(t, err)
	require.NotNil(t, latest)
	require.True(t, latest.Equal(shownAt), "social shown latest=%v want=%v", latest, shownAt)

	// 单条新信号时间以最近一次为准；显式反馈即使没有隐式信号也进入结果（毫秒级归一）。
	explicitAt := shownAt.Add(3 * time.Second)
	_, err = db.ExecContext(ctx, `UPDATE entries SET updated_at = ? WHERE id = ?`, explicitAt.Format(time.RFC3339Nano), dwellEntry.ID)
	require.NoError(t, err)
	_, err = db.ExecContext(ctx, `UPDATE entries SET starred = 1 WHERE id = ?`, dwellEntry.ID)
	require.NoError(t, err)
	latest, err = entryRepo.LatestFeedbackSignalAt(ctx)
	require.NoError(t, err)
	require.NotNil(t, latest)
	require.True(t, latest.Equal(explicitAt.Truncate(time.Millisecond)), "latest=%v want=%v", latest, explicitAt)
}

// TestEntryRepository_ListRecentFeedbackSamples_FallbackThreshold 不足 20 条有效停留样本退回 30s 阈值。
func TestEntryRepository_ListRecentFeedbackSamples_FallbackThreshold(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	recRepo := repository.NewRecommendationRepository(db)
	ctx := context.Background()
	now := time.Now()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	// 19 条：首条 40s 超过 30s，其余 3s..20s 都不足 30s。
	for i := 0; i < 19; i++ {
		entry := newFeedbackEntry(t, entryRepo, feedID, "文章", "https://example.com/fb-"+time.Duration(i).String())
		dwell := int64(3000 + i*1000)
		if i == 0 {
			dwell = 40000
		}
		require.NoError(t, recRepo.AddDwell(ctx, entry.ID, dwell, now))
	}
	samples, err := entryRepo.ListRecentFeedbackSamples(ctx, 20, 0)
	require.NoError(t, err)
	require.Len(t, samples, 1)
	require.Equal(t, repository.FeedbackKindLongDwell, samples[0].Kind)
	require.Equal(t, int64(40000), samples[0].DwellMs)
}
