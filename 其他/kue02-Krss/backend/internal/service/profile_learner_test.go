package service

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"krss/backend/internal/repository"

	"github.com/stretchr/testify/require"
)

type fakeLearnerStore struct {
	profile          *ReadingProfile
	setLearnedCalled bool
	lastLearned      string
	lastLearnedAt    string
	setErr           error
}

func (s *fakeLearnerStore) GetReadingProfile(context.Context) (*ReadingProfile, error) {
	return s.profile, nil
}

func (s *fakeLearnerStore) SetReadingProfileLearned(_ context.Context, learned, learnedAt string) error {
	s.setLearnedCalled = true
	s.lastLearned = learned
	s.lastLearnedAt = learnedAt
	return s.setErr
}

type fakeLearnerEntries struct {
	samples []repository.FeedbackSample
	latest  *time.Time
}

func (e *fakeLearnerEntries) ListRecentFeedbackSamples(_ context.Context, _, _ int) ([]repository.FeedbackSample, error) {
	return e.samples, nil
}

func (e *fakeLearnerEntries) LatestFeedbackSignalAt(context.Context) (*time.Time, error) {
	return e.latest, nil
}

type fakeLearnerCompleter struct {
	out    string
	err    error
	called bool
}

func (c *fakeLearnerCompleter) CompleteRecommendProfile(context.Context, string, string) (string, error) {
	c.called = true
	return c.out, c.err
}

func TestProfileLearner_LearnSuccess(t *testing.T) {
	now := time.Now()
	latest := now.Add(-time.Hour)
	store := &fakeLearnerStore{profile: &ReadingProfile{}}
	entries := &fakeLearnerEntries{
		latest: &latest,
		samples: []repository.FeedbackSample{
			{EntryID: 1, FeedID: 1, Title: "编程入门", FeedTitle: "技术周刊", Positive: true},
			{EntryID: 2, FeedID: 1, Title: "量化交易", FeedTitle: "技术周刊", Positive: true},
			{EntryID: 3, FeedID: 2, Title: "营销广告", FeedTitle: "广告号", FilterName: "广告规则", Positive: false},
		},
	}
	completer := &fakeLearnerCompleter{out: "想看：\n- 喜欢编程\n- 关注交易\n不想看：\n- 营销广告\n"}
	svc := NewProfileLearner(store, entries, completer)

	result, err := svc.LearnReadingProfile(context.Background())
	require.NoError(t, err)
	require.True(t, completer.called)
	require.True(t, store.setLearnedCalled)
	require.Equal(t, "想看：\n- 喜欢编程\n- 关注交易\n不想看：\n- 营销广告", result.Learned)
	require.NotEmpty(t, result.LearnedAt)
	require.Equal(t, 2, result.Positive)
	require.Equal(t, 1, result.Negative)
	require.Equal(t, store.lastLearned, result.Learned)
}

func TestProfileLearner_NoSamplesReturnsInvalid(t *testing.T) {
	now := time.Now()
	latest := now.Add(-time.Hour)
	store := &fakeLearnerStore{profile: &ReadingProfile{}}
	entries := &fakeLearnerEntries{latest: &latest, samples: nil}
	completer := &fakeLearnerCompleter{}
	svc := NewProfileLearner(store, entries, completer)

	_, err := svc.LearnReadingProfile(context.Background())
	require.ErrorIs(t, err, ErrInvalid)
	require.False(t, store.setLearnedCalled, "无样本不落库")
	require.False(t, completer.called, "无样本不调模型")
}

func TestProfileLearner_ModelErrorKeepsOldValue(t *testing.T) {
	now := time.Now()
	latest := now.Add(-time.Hour)
	// learned_at 已超过 24h 且有更新信号 → 应触发归纳；模型失败不动旧值。
	store := &fakeLearnerStore{profile: &ReadingProfile{Learned: "旧偏好", LearnedAt: now.Add(-25 * time.Hour).Format(time.RFC3339)}}
	entries := &fakeLearnerEntries{latest: &latest, samples: []repository.FeedbackSample{
		{EntryID: 1, Positive: true},
	}}
	completer := &fakeLearnerCompleter{err: errors.New("model down")}
	svc := NewProfileLearner(store, entries, completer)

	_, err := svc.LearnReadingProfile(context.Background())
	require.Error(t, err)
	require.False(t, store.setLearnedCalled, "模型失败不动旧值")
}

func TestProfileLearner_SkipsWithinFreshness(t *testing.T) {
	now := time.Now()
	// learned_at 在 24h 内，最新信号也早于 learned_at → 不学、不调模型。
	learnedAt := now.Add(-time.Hour)
	latest := learnedAt.Add(-time.Hour)
	store := &fakeLearnerStore{profile: &ReadingProfile{Learned: "旧偏好", LearnedAt: learnedAt.Format(time.RFC3339)}}
	entries := &fakeLearnerEntries{latest: &latest, samples: []repository.FeedbackSample{
		{EntryID: 1, Positive: true},
	}}
	completer := &fakeLearnerCompleter{}
	svc := NewProfileLearner(store, entries, completer)

	result, err := svc.LearnReadingProfile(context.Background())
	require.NoError(t, err)
	require.False(t, completer.called)
	require.False(t, store.setLearnedCalled)
	require.Equal(t, "旧偏好", result.Learned)
}

func TestProfileLearner_SkipsStaleWhenSignalNotNewer(t *testing.T) {
	now := time.Now()
	// learned_at 已超过 24h，但最新信号早于 learned_at（没有新信号）→ 不学、不调模型。
	learnedAt := now.Add(-25 * time.Hour)
	latest := now.Add(-26 * time.Hour)
	store := &fakeLearnerStore{profile: &ReadingProfile{Learned: "旧偏好", LearnedAt: learnedAt.Format(time.RFC3339)}}
	entries := &fakeLearnerEntries{latest: &latest, samples: []repository.FeedbackSample{{EntryID: 1, Positive: true}}}
	completer := &fakeLearnerCompleter{}
	svc := NewProfileLearner(store, entries, completer)

	result, err := svc.LearnReadingProfile(context.Background())
	require.NoError(t, err)
	require.False(t, completer.called)
	require.False(t, store.setLearnedCalled)
	require.Equal(t, "旧偏好", result.Learned)
}

func TestProfileLearner_ReturnsCurrentWhenNoSignal(t *testing.T) {
	store := &fakeLearnerStore{profile: &ReadingProfile{Learned: "旧偏好"}}
	entries := &fakeLearnerEntries{latest: nil}
	completer := &fakeLearnerCompleter{}
	svc := NewProfileLearner(store, entries, completer)

	result, err := svc.LearnReadingProfile(context.Background())
	require.NoError(t, err)
	require.False(t, completer.called)
	require.Equal(t, "旧偏好", result.Learned)
}

func TestImportableSettingKeys_IncludesLearnedProfile(t *testing.T) {
	keys := strings.Join(importableSettingKeys(), ",")
	require.Contains(t, keys, readingProfileLearnedKey)
	require.Contains(t, keys, readingProfileLearnedAtKey)
}

func TestHashReadingProfile_LearnedOnly(t *testing.T) {
	a := &ReadingProfile{}
	b := &ReadingProfile{Learned: "想看：\n- 喜欢交易"}
	require.NotEqual(t, HashReadingProfile(a), HashReadingProfile(b), "learned 变了 hash 要变")

	c := &ReadingProfile{Learned: " 想看：\n- 喜欢交易 "}
	require.Equal(t, HashReadingProfile(b), HashReadingProfile(c), "learned trim 后同一 hash")

	require.True(t, a.IsEmpty())
	require.False(t, (&ReadingProfile{Learned: "x"}).IsEmpty(), "learned 非空不算空画像")
}

func TestNormalizeLearned_TwoSides(t *testing.T) {
	// 标准两段输出：保留分段、去编号、按两面上限裁剪。
	out := normalizeLearned("想看：\n1. 编程\n2. 交易\n3. AI\n4. 播客\n5. 播客重复\n不想看：\n- 广告\n- 标题党\n")
	require.Equal(t, "想看：\n- 编程\n- 交易\n- AI\n- 播客\n不想看：\n- 广告\n- 标题党", out)
	require.LessOrEqual(t, len([]rune(out)), profileLearnMaxChars)

	// 兼容旧模型无分段头的纯文本：归到想看。
	legacy := normalizeLearned("1. 喜欢编程\n2. 关注交易")
	require.Equal(t, "想看：\n- 喜欢编程\n- 关注交易", legacy)

	// 空输出返回空串。
	require.Empty(t, normalizeLearned("  \n "))
}
