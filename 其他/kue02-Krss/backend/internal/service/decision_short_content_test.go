package service_test

import (
	"context"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// capturingDecisionAI 记录评分器实际送给模型的内容，用来证明短正文没被跳过。
type capturingDecisionAI struct {
	ready   bool
	calls   int32
	title   string
	content string
	score   *service.ReadingDecisionScore
}

func (c *capturingDecisionAI) ReadingDecisionSceneReady(context.Context) bool { return c.ready }

func (c *capturingDecisionAI) JudgeReadingDecision(_ context.Context, title, content, _ string) (*service.ReadingDecisionScore, error) {
	atomic.AddInt32(&c.calls, 1)
	c.title = title
	c.content = content
	return c.score, nil
}

// 阅读判定（decision）不套 400 字门槛：~200 字短正文也能正常出 want / skip 并落库。
func TestDecisionScorer_ShortContentStillScored(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	decisionRepo := repository.NewEntryAIDecisionRepository(fixture.db)

	profile := &service.ReadingProfile{Learned: "想看：\n- AI、编程与独立开发\n不想看：\n- 广告、促销、标题党"}
	ai := &capturingDecisionAI{ready: true, score: &service.ReadingDecisionScore{
		Want: 0.82, SkipProb: 0.12, Confidence: 0.9, Model: "jev-latest",
	}}
	scorer := service.NewReadingDecisionScorer(ai, decisionRepo, fixture.entries, fakeDecisionProfile{profile: profile}, fixture.entries)

	feed := fixture.seedFeed(t, "短讯源", "article")
	title := "独立开发周记：把阅读判定接进 RSS"
	// 约 200 字（< 400）：模拟社交/短讯/测试种子这类短条目
	body := "<p>这周把阅读判定接进了自己的 RSS 阅读器：入库后先让模型按阅读画像打 want 与 skip，再在列表里按值得读排序。" +
		"短讯内容只有两百字左右，过去会被字数护栏挡住，现在 Jev 路径只看标题与正文是否都为空，短条目也能正常拿到判定分。" +
		"实现上保留了画像 hash，画像一改旧记录自动过期重判，列表排序不需要额外迁移。写完顺手补了单测与实测。</p>"
	require.Less(t, len([]rune(body)), 400)
	now := time.Now()
	entry := model.Entry{
		FeedID:      feed.ID,
		Hash:        "hash-decision-short",
		Title:       &title,
		URL:         strPtr("https://example.com/hash-decision-short"),
		Content:     &body,
		PublishedAt: &now,
	}
	entry.ID = testutil.SeedEntry(t, fixture.db, entry)

	scorer.ScoreNewEntriesAsync(ctx, feed, []model.Entry{entry})
	d := waitDecision(t, decisionRepo, entry.ID)
	require.Equal(t, int32(1), atomic.LoadInt32(&ai.calls), "短正文应发起判定，不被跳过")
	require.Contains(t, ai.content, "阅读判定接进了自己的 RSS 阅读器")
	require.InDelta(t, 0.82, d.Want, 1e-9)
	require.InDelta(t, 0.12, d.SkipProb, 1e-9)
	require.Equal(t, "jev-latest", d.Model)
	require.Equal(t, service.HashReadingProfile(profile), d.ProfileHash)
}
