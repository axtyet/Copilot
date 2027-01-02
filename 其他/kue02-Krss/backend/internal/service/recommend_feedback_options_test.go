package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"github.com/stretchr/testify/require"
)

type optsEntryRepo struct{ entry model.Entry }

func (r optsEntryRepo) GetByID(_ context.Context, _ int64) (model.Entry, error) {
	return r.entry, nil
}

type optsFeedRepo struct{}

func (optsFeedRepo) GetByID(_ context.Context, _ int64) (model.Feed, error) {
	return model.Feed{}, sql.ErrNoRows
}

// 无标签时 feedback-options 的 tags 必须序列化为 []，而不是 null。
func TestFeedbackOptions_EmptyTagsIsEmptyArray(t *testing.T) {
	ctx := context.Background()
	title := "反馈选项条目"
	entry := model.Entry{ID: 1, FeedID: 3, Title: &title}

	svc := NewRecommendConstraintsService(nil, optsEntryRepo{entry: entry}, optsFeedRepo{}, nil)
	opts, err := svc.FeedbackOptions(ctx, 1)
	require.NoError(t, err)
	require.NotNil(t, opts.Tags)
	require.Empty(t, opts.Tags)

	raw, err := json.Marshal(opts)
	require.NoError(t, err)
	var body map[string]any
	require.NoError(t, json.Unmarshal(raw, &body))
	tags, ok := body["tags"]
	require.True(t, ok)
	require.NotNil(t, tags)
	require.Empty(t, tags.([]any))
}
