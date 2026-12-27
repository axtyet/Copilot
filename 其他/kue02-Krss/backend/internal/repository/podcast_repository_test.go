package repository_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func ptr[T any](v T) *T { return &v }

func TestEntryRepository_PodcastMediaFieldsRoundTrip(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "播客", URL: "https://example.com/podcast-feed", Type: "podcast"})

	published := time.Now().UTC().Truncate(time.Second)
	entry := model.Entry{
		FeedID:          feedID,
		Hash:            "podcast-ep-1",
		Title:           ptr("第 42 期"),
		URL:             ptr("https://example.com/ep42"),
		Content:         ptr("简介"),
		PublishedAt:     &published,
		EnclosureURL:    ptr("https://cdn.example.com/ep42.mp3"),
		EnclosureType:   ptr("audio/mpeg"),
		DurationSeconds: ptr(2538),
	}
	inserted, err := repo.CreateOrUpdateSkippingTombstones(ctx, entry)
	require.NoError(t, err)
	require.True(t, inserted)

	stored, err := repo.GetExistingEntry(ctx, feedID, "podcast-ep-1", "")
	require.NoError(t, err)
	require.NotNil(t, stored)
	require.NotNil(t, stored.EnclosureURL)
	require.Equal(t, "https://cdn.example.com/ep42.mp3", *stored.EnclosureURL)
	require.NotNil(t, stored.EnclosureType)
	require.Equal(t, "audio/mpeg", *stored.EnclosureType)
	require.NotNil(t, stored.DurationSeconds)
	require.Equal(t, 2538, *stored.DurationSeconds)
}

func TestEntryRepository_PodcastProgressUpsertAndList(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "播客", URL: "https://example.com/podcast-progress", Type: "podcast"})
	entryID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: ptr("ep1"), URL: ptr("https://example.com/ep1")})

	err := repo.UpsertPodcastProgress(ctx, model.PodcastProgress{
		EntryID:  entryID,
		Position: 120.5,
		Duration: 2538,
		UpdatedAt: time.Now().UTC(),
	})
	require.NoError(t, err)

	// 再写一次：覆盖同一行
	err = repo.UpsertPodcastProgress(ctx, model.PodcastProgress{
		EntryID:  entryID,
		Position: 300,
		Duration: 2538,
		UpdatedAt: time.Now().UTC().Add(time.Second),
	})
	require.NoError(t, err)

	list, err := repo.ListPodcastProgress(ctx)
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.Equal(t, entryID, list[0].EntryID)
	require.InDelta(t, 300.0, list[0].Position, 0.001)
	require.InDelta(t, 2538.0, list[0].Duration, 0.001)
	require.False(t, list[0].UpdatedAt.IsZero())
}

func TestEntryRepository_PodcastProgressCascadeOnEntryDelete(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "播客", URL: "https://example.com/podcast-cascade", Type: "podcast"})
	old := time.Now().UTC().Add(-48 * time.Hour)
	entryID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: ptr("ep-old"), URL: ptr("https://example.com/ep-old"), PublishedAt: &old, Read: true})

	require.NoError(t, repo.UpsertPodcastProgress(ctx, model.PodcastProgress{
		EntryID: entryID, Position: 10, Duration: 100, UpdatedAt: time.Now().UTC(),
	}))

	cutoff := time.Now().UTC().Add(time.Hour)
	cutoffLater := cutoff.Add(time.Hour)
	_, err := repo.DeleteReadUnstarred(ctx, &cutoff, &cutoffLater)
	require.NoError(t, err)

	list, err := repo.ListPodcastProgress(ctx)
	require.NoError(t, err)
	require.Empty(t, list, "条目删除后进度应随外键级联清理")
}
