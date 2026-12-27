package service

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"time"

	"golang.org/x/sync/errgroup"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

// 入库自动阅读判定（阅读判定层 v1 §1.3）的边界：
// 异步、不阻塞入库主流程；有界并发 + 单次上限 + 整体超时；失败只记日志。
const (
	decisionAutoScoreConcurrency = 3
	decisionAutoScoreMaxEntries  = 20
	decisionAutoScoreTimeout     = 30 * time.Second
	decisionRescoreDfltLimit     = 200
	decisionRescoreMaxLimit      = 2000
)

// ReadingProfile 阅读画像：唯一来源是从阅读记录自动归纳的 Learned（想看 / 不想看两面）。
// Learned 为空 = 未配置，判定服务按 fail open 处理（不写表、不报错），推荐退回基础排序。
type ReadingProfile struct {
	// Learned 行为归纳画像（含「想看 / 不想看」两面，≤200 字）；LearnedAt 为归纳时间（RFC3339）。
	Learned   string `json:"learned,omitempty"`
	LearnedAt string `json:"learnedAt,omitempty"`
}

// IsEmpty learned 是否为空。
func (p *ReadingProfile) IsEmpty() bool {
	if p == nil {
		return true
	}
	return strings.TrimSpace(p.Learned) == ""
}

// IsWorthReading 是否「值得读」：want ≥ 0.5 且 skip_prob < 0.5。
// 前后端同一口径，阈值只此一处定义。
func IsWorthReading(want, skipProb float64) bool {
	return want >= 0.5 && skipProb < 0.5
}

// IsFolded 是否折叠：skip_prob ≥ 0.7 或 want < 0.25。
// 折叠 ≠ 删除 ≠ 标已读：条目仍在库里，展开可见（阅读判定层 v1 §5）。
func IsFolded(want, skipProb float64) bool {
	return skipProb >= 0.7 || want < 0.25
}

// HashReadingProfile 画像 hash：自动画像 learned 文本 trim 后的 SHA-256 前 16 位 hex。
// 写进每条判定记录，用来判断画像改了之后旧判定是否过期。
func HashReadingProfile(p *ReadingProfile) string {
	learned := ""
	if p != nil {
		learned = strings.TrimSpace(p.Learned)
	}
	sum := sha256.Sum256([]byte(learned))
	return hex.EncodeToString(sum[:])[:16]
}

// decisionJudgeAI 判定对 AI 服务的最小依赖（窄接口，便于黑盒测试替身）。
type decisionJudgeAI interface {
	JudgeReadingDecision(ctx context.Context, title, content, learned string) (*ReadingDecisionScore, error)
	ReadingDecisionSceneReady(ctx context.Context) bool
}

// decisionProfileReader 读阅读画像设置。
type decisionProfileReader interface {
	GetReadingProfile(ctx context.Context) (*ReadingProfile, error)
}

// decisionEntryResolver 新入库条目 hash → id（入参还没有 id）。
type decisionEntryResolver interface {
	GetIDsByHashes(ctx context.Context, feedID int64, hashes []string) (map[string]int64, error)
}

// decisionEntryGetter 读单条条目（手动重判拿 title/content）。
type decisionEntryGetter interface {
	GetByID(ctx context.Context, id int64) (model.Entry, error)
}

// ReadingDecisionScorer 入库后异步阅读判定 + 手动重判。
type ReadingDecisionScorer interface {
	// ScoreNewEntriesAsync 后台对刚入库的条目判定并落库，立即返回，不阻塞入库。
	ScoreNewEntriesAsync(ctx context.Context, feed model.Feed, entries []model.Entry)
	// RescoreAsync 后台重判「未判定或画像过期」的条目；返回实际启动队列的条数
	// （场景未就绪 / 画像为空返回 0）。
	RescoreAsync(ctx context.Context, limit int) int
}

type readingDecisionScorer struct {
	ai       decisionJudgeAI
	repo     repository.EntryAIDecisionRepository
	resolver decisionEntryResolver
	profiles decisionProfileReader
	entries  decisionEntryGetter
}

// NewReadingDecisionScorer 建阅读判定器。依赖都用窄接口，既方便接线也方便黑盒测试替身。
func NewReadingDecisionScorer(
	ai decisionJudgeAI,
	repo repository.EntryAIDecisionRepository,
	resolver decisionEntryResolver,
	profiles decisionProfileReader,
	entries decisionEntryGetter,
) *readingDecisionScorer {
	return &readingDecisionScorer{ai: ai, repo: repo, resolver: resolver, profiles: profiles, entries: entries}
}

// ScoreNewEntriesAsync 见接口注释：读设置、解析 id、去重、判定都放到后台 goroutine，
// 入库调用只做一次浅拷贝就立刻返回，保证「异步、不阻塞」。
func (s *readingDecisionScorer) ScoreNewEntriesAsync(ctx context.Context, feed model.Feed, entries []model.Entry) {
	if s == nil || len(entries) == 0 {
		return
	}
	pending := make([]model.Entry, len(entries))
	copy(pending, entries)

	// 脱离入库 ctx 的后台 context：入库请求可能先结束/被取消，这里要独立跑完，
	// 同时受整体超时约束，避免无界占用。
	bg, cancel := context.WithTimeout(context.WithoutCancel(ctx), decisionAutoScoreTimeout)
	go func() {
		defer cancel()
		s.scoreEntries(bg, feed, pending)
	}()
}

// scoreEntries 后台真正干活的部分：前置条件 → hash 解析 id → 跳过已判定且画像相同的 →
// 限量 → 有界并发判定落库。
func (s *readingDecisionScorer) scoreEntries(ctx context.Context, feed model.Feed, entries []model.Entry) {
	if s.ai == nil || s.repo == nil || s.resolver == nil || s.profiles == nil || s.entries == nil {
		return
	}
	profile, err := s.profiles.GetReadingProfile(ctx)
	if err != nil {
		logger.Warn("reading decision read profile failed", "module", "service", "action", "load", "resource", "reading_profile", "result", "failed", "error", err)
		return
	}
	if profile.IsEmpty() {
		return
	}
	if !s.ai.ReadingDecisionSceneReady(ctx) {
		return
	}
	profileHash := HashReadingProfile(profile)

	hashes := make([]string, 0, len(entries))
	byHash := make(map[string]model.Entry, len(entries))
	for _, entry := range entries {
		if entry.Hash == "" {
			continue
		}
		if _, ok := byHash[entry.Hash]; ok {
			continue
		}
		byHash[entry.Hash] = entry
		hashes = append(hashes, entry.Hash)
	}
	if len(hashes) == 0 {
		return
	}

	idsByHash, err := s.resolver.GetIDsByHashes(ctx, feed.ID, hashes)
	if err != nil {
		logger.Warn("reading decision resolve ids failed", "module", "service", "action", "resolve", "resource", "entry", "result", "failed", "feed_id", feed.ID, "error", err)
		return
	}

	type target struct {
		id    int64
		entry model.Entry
	}
	targets := make([]target, 0, len(entries))
	ids := make([]int64, 0, len(entries))
	for _, hash := range hashes {
		id, ok := idsByHash[hash]
		if !ok || id <= 0 {
			continue
		}
		targets = append(targets, target{id: id, entry: byHash[hash]})
		ids = append(ids, id)
	}
	if len(targets) == 0 {
		return
	}

	// 去重：已判定且画像 hash 相同的跳过；hash 不同（画像过期）的重新判定。
	existing, getErr := s.repo.GetByEntryIDs(ctx, ids)
	if getErr != nil {
		logger.Warn("reading decision load existing failed", "module", "service", "action", "load", "resource", "entry_ai_decision", "result", "failed", "error", getErr)
	} else if len(existing) > 0 {
		filtered := targets[:0]
		for _, t := range targets {
			if d, ok := existing[t.id]; ok && d.ProfileHash == profileHash {
				continue
			}
			filtered = append(filtered, t)
		}
		targets = filtered
	}
	if len(targets) == 0 {
		return
	}
	if len(targets) > decisionAutoScoreMaxEntries {
		logger.Info("reading decision truncated", "module", "service", "action", "score", "resource", "entry_ai_decision", "result", "skipped", len(targets)-decisionAutoScoreMaxEntries, "limit", decisionAutoScoreMaxEntries)
		targets = targets[:decisionAutoScoreMaxEntries]
	}

	group, gctx := errgroup.WithContext(ctx)
	group.SetLimit(decisionAutoScoreConcurrency)
	for _, t := range targets {
		t := t
		entry := t.entry
		entry.ID = t.id
		group.Go(func() error {
			s.judgeAndSave(gctx, entry, profile)
			return nil
		})
	}
	_ = group.Wait()
}

// RescoreAsync 手动重判：先取「未判定或画像过期」的条目 id，再后台并发判定落库。
// 场景未就绪 / 画像为空 / 读列表失败都 fail open，返回 0。
func (s *readingDecisionScorer) RescoreAsync(ctx context.Context, limit int) int {
	if s == nil || s.ai == nil || s.repo == nil || s.profiles == nil || s.entries == nil {
		return 0
	}
	if limit <= 0 {
		limit = decisionRescoreDfltLimit
	}
	if limit > decisionRescoreMaxLimit {
		limit = decisionRescoreMaxLimit
	}

	profile, err := s.profiles.GetReadingProfile(ctx)
	if err != nil {
		logger.Warn("reading decision rescore read profile failed", "module", "service", "action", "load", "resource", "reading_profile", "result", "failed", "error", err)
		return 0
	}
	if profile.IsEmpty() {
		return 0
	}
	if !s.ai.ReadingDecisionSceneReady(ctx) {
		return 0
	}

	ids, err := s.repo.ListUndecidedOrStale(ctx, HashReadingProfile(profile), limit)
	if err != nil {
		logger.Warn("reading decision rescore list failed", "module", "service", "action", "list", "resource", "entry_ai_decision", "result", "failed", "error", err)
		return 0
	}
	if len(ids) == 0 {
		return 0
	}

	bg, cancel := context.WithTimeout(context.WithoutCancel(ctx), decisionAutoScoreTimeout)
	go func() {
		defer cancel()
		s.rescoreEntries(bg, profile, ids)
	}()
	return len(ids)
}

// rescoreEntries 后台重判主体：逐条读条目 → 判定 → 落库；单条失败只记日志，不中断整批。
func (s *readingDecisionScorer) rescoreEntries(ctx context.Context, profile *ReadingProfile, ids []int64) {
	group, gctx := errgroup.WithContext(ctx)
	group.SetLimit(decisionAutoScoreConcurrency)
	for _, id := range ids {
		id := id
		group.Go(func() error {
			entry, err := s.entries.GetByID(gctx, id)
			if err != nil {
				logger.Warn("reading decision rescore load entry failed", "module", "service", "action", "load", "resource", "entry", "result", "failed", "entry_id", id, "error", err)
				return nil
			}
			s.judgeAndSave(gctx, entry, profile)
			return nil
		})
	}
	_ = group.Wait()
}

// judgeAndSave 对单条条目判定并落库；算分失败只记警告，不写表（fail open）。
func (s *readingDecisionScorer) judgeAndSave(ctx context.Context, entry model.Entry, profile *ReadingProfile) {
	title := ""
	if entry.Title != nil {
		title = *entry.Title
	}
	score, err := s.ai.JudgeReadingDecision(ctx, title, scoringContent(entry), profile.Learned)
	if err != nil {
		logger.Warn("reading decision judge failed", "module", "service", "action", "score", "resource", "entry_ai_decision", "result", "failed", "entry_id", entry.ID, "error", err)
		return
	}
	if score == nil {
		return
	}
	if err := s.repo.Save(ctx, model.EntryAIDecision{
		EntryID:     entry.ID,
		Want:        score.Want,
		SkipProb:    score.SkipProb,
		Confidence:  score.Confidence,
		Model:       score.Model,
		ProfileHash: HashReadingProfile(profile),
		Topic:       score.Topic,
	}); err != nil {
		logger.Warn("reading decision save failed", "module", "service", "action", "save", "resource", "entry_ai_decision", "result", "failed", "entry_id", entry.ID, "error", err)
	}
}
