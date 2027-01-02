package service

import (
	"context"
	"encoding/json"
	"sync"
	"time"
	"unicode/utf8"

	"golang.org/x/sync/errgroup"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

// 入库自动质量打分（issue #12 阶段二 A）的边界：
// 异步、不阻塞入库主流程；有界并发 + 单次上限 + 整体超时；失败只记日志。
const (
	qualityAutoScoreConcurrency = 3
	qualityAutoScoreMaxEntries  = 20
	qualityAutoScoreTimeout     = 30 * time.Second
)

// qualityJudgeAI 是打分对 AI 服务的最小依赖，便于黑盒测试用小替身（不实现整个 AIService）。
type qualityJudgeAI interface {
	JudgeQuality(ctx context.Context, title, content string) (*QualityScore, error)
	QualitySceneReady(ctx context.Context) bool
}

// qualitySettingsReader 读取 AI 设置（判断 qualityAutoScore 开关）。
type qualitySettingsReader interface {
	GetAISettings(ctx context.Context) (*AISettings, error)
}

// qualityIDResolver 把条目 hash 映射成条目 id（新入库的条目入参还没有 id）。
type qualityIDResolver interface {
	GetIDsByHashes(ctx context.Context, feedID int64, hashes []string) (map[string]int64, error)
}

// QualityRuleReapplier 打分成功后回调：对这批已成功打分的条目补跑含 ai_quality_* 条件的规则动作。
// 由 filterService 实现（ReapplyQualityRules），装配时经 WithQualityRuleReapplier 注入。
type QualityRuleReapplier interface {
	ReapplyQualityRules(ctx context.Context, entryIDs []int64) (int, error)
}

// ScoreEntryToRepo 对单条条目打分并落库。抽出来供「质量打分 handler（手动 batch/recent）」
// 与「入库自动打分（QualityAutoScorer）」共用，避免两处各写一份算分 + 落库。
//
// 算分失败时返回 (nil, err)；落库失败只记警告、仍返回算好的 score（与 handler 旧行为一致：
// 算出的分可展示，只是没持久化）。
func ScoreEntryToRepo(ctx context.Context, ai qualityJudgeAI, repo repository.EntryAIQualityRepository, entry model.Entry) (*QualityScore, error) {
	title := ""
	if entry.Title != nil {
		title = *entry.Title
	}
	content := scoringContent(entry)
	if IsErrorOrEmptyContent(title, content) {
		return nil, ErrEntryContentUnavailable
	}
	score, err := ai.JudgeQuality(ctx, title, content)
	if err != nil {
		return nil, err
	}
	details := ""
	if len(score.Details) > 0 {
		if raw, marshalErr := json.Marshal(score.Details); marshalErr == nil {
			details = string(raw)
		}
	}
	if repo != nil {
		if saveErr := repo.Save(ctx, model.EntryAIQuality{
			EntryID:       entry.ID,
			Quality:       score.Quality,
			Category:      score.Category,
			IsAd:          score.IsAd,
			AdProb:        score.AdProb,
			IsClickbait:   score.IsClickbait,
			ClickbaitProb: score.ClickbaitProb,
			Confidence:    score.Confidence,
			Model:         score.Model,
			ProviderName:  score.ProviderName,
			Details:       details,
		}); saveErr != nil {
			logger.Warn("ai quality save failed", "module", "service", "action", "save", "resource", "ai_quality", "result", "failed", "entry_id", entry.ID, "error", saveErr)
		}
	}
	return score, nil
}

// scoringContent 取打分用的正文：优先 ReadableContent（抓全文后的干净正文），
// 否则回退 Content。入库时 ReadableContent 为空，行为与旧版一致（issue #12 阶段三 B）。
func scoringContent(entry model.Entry) string {
	if entry.ReadableContent != nil && *entry.ReadableContent != "" {
		return *entry.ReadableContent
	}
	if entry.Content != nil {
		return *entry.Content
	}
	return ""
}

// entryGetter 读单条条目（重打分需要拿到含 ReadableContent 的完整条目）。
type entryGetter interface {
	GetByID(ctx context.Context, id int64) (model.Entry, error)
}

// QualityAutoScorer 在入库后对新条目异步质量打分（issue #12 阶段二 A）。
type QualityAutoScorer interface {
	// ScoreNewEntriesAsync 在后台对刚入库的条目打分，立即返回，不阻塞入库主流程。
	// 仅当该订阅（三态/类型范围）启用、全局 qualityAutoScore 打开且质量打分场景能解析到可用提供商时才会真打分。
	ScoreNewEntriesAsync(ctx context.Context, feed model.Feed, entries []model.Entry)
	// RescoreEntryAsync 获取全文后在后台对单条条目重打分（issue #12 阶段三 C）。
	// 仅当 qualityRescoreOnFullText=true、质量场景就绪、且该条目已有质量记录或该订阅已启用自动打分时才会重打。
	RescoreEntryAsync(ctx context.Context, entryID int64)
	// RescoreEntryNowAsync 用户手动「重新打分」：忽略 qualityRescoreOnFullText 开关，
	// 只要该订阅启用自动打分且质量场景就绪就直接重打（issue #12 阶段四）。
	RescoreEntryNowAsync(ctx context.Context, entryID int64)
}

// feedGetter 读订阅（重打分时判断该订阅是否启用自动打分）。
type feedGetter interface {
	GetByID(ctx context.Context, id int64) (model.Feed, error)
}

type qualityAutoScorer struct {
	ai        qualityJudgeAI
	quality   repository.EntryAIQualityRepository
	resolver  qualityIDResolver
	settings  qualitySettingsReader
	entries   entryGetter
	feeds     feedGetter
	reapplier QualityRuleReapplier
}

// NewQualityAutoScorer 建自动打分器。依赖都用窄接口，既方便接线也方便黑盒测试替身。
// 返回具体类型（未导出），便于 main 再串 WithQualityRuleReapplier；同时仍实现 QualityAutoScorer 接口。
func NewQualityAutoScorer(ai qualityJudgeAI, quality repository.EntryAIQualityRepository, resolver qualityIDResolver, settings qualitySettingsReader, entries entryGetter) *qualityAutoScorer {
	return &qualityAutoScorer{ai: ai, quality: quality, resolver: resolver, settings: settings, entries: entries}
}

// WithQualityRuleReapplier 注入「打分完成后补跑质量规则」的回调（filterService）。nil = 不补跑。
func (s *qualityAutoScorer) WithQualityRuleReapplier(reapplier QualityRuleReapplier) *qualityAutoScorer {
	s.reapplier = reapplier
	return s
}

// WithFeedGetter 注入订阅读取（重打分判断订阅级开关用）。nil = 退回「仅已有记录才重打」的旧口径。
func (s *qualityAutoScorer) WithFeedGetter(feeds feedGetter) *qualityAutoScorer {
	s.feeds = feeds
	return s
}

// ScoreNewEntriesAsync 见接口注释。整个流程（读设置、解析 id、去重、打分）都放到后台
// goroutine 里，入库调用只做一次浅拷贝就立刻返回，保证「异步、不阻塞」。
func (s *qualityAutoScorer) ScoreNewEntriesAsync(ctx context.Context, feed model.Feed, entries []model.Entry) {
	if s == nil || len(entries) == 0 {
		return
	}
	// 拷贝一份，避免调用方之后复用/改写这个切片。
	pending := make([]model.Entry, len(entries))
	copy(pending, entries)

	// 用脱离入库 ctx 的后台 context：入库请求可能先结束/被取消，这里要独立跑完，
	// 同时受整体超时约束，避免无界占用。
	bg, cancel := context.WithTimeout(context.WithoutCancel(ctx), qualityAutoScoreTimeout)
	go func() {
		defer cancel()
		s.scoreEntries(bg, feed, pending)
	}()
}

// scoreEntries 是后台真正干活的部分：前置条件 → hash 解析 id → 去重 → 限量 → 有界并发打分。
func (s *qualityAutoScorer) scoreEntries(ctx context.Context, feed model.Feed, entries []model.Entry) {
	if s.ai == nil || s.quality == nil || s.resolver == nil || s.settings == nil {
		return
	}
	if !s.enabled(ctx, feed) {
		return
	}
	// 正文只有摘要（去标签纯文本 < 400 字）且尚未抓到全文时，入库先不打分：
	// 用 100 多字的 RSS 摘要打出来的分与全文差异很大（用户实测），等抓回全文再打更准。
	// 与「视图是否开了自动抓全文」无关：摘要就那么多字，任何视图下都不该拿它打分。
	kept := entries[:0]
	for _, e := range entries {
		title := ""
		if e.Title != nil {
			title = *e.Title
		}
		if IsErrorOrEmptyContent(title, scoringContent(e)) {
			continue
		}
		if !needsFullTextBeforeScore(e) {
			kept = append(kept, e)
		}
	}
	entries = kept
	if len(entries) == 0 {
		logger.Info("quality auto score deferred to full text", "module", "service", "action", "score", "resource", "ai_quality", "result", "deferred", "feed_type", feed.Type)
		return
	}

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
		logger.Warn("quality auto score resolve ids failed", "module", "service", "action", "resolve", "resource", "ai_quality", "result", "failed", "feed_id", feed.ID, "error", err)
		return
	}

	// 按 entries 顺序收敛成 (id, entry) 列表，丢弃解析不到 id 的。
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

	// 去重：已经有质量记录的条目跳过，不再重复花钱。
	if existing, getErr := s.quality.GetBatch(ctx, ids); getErr != nil {
		logger.Warn("quality auto score load existing failed", "module", "service", "action", "load", "resource", "ai_quality", "result", "failed", "error", getErr)
	} else if len(existing) > 0 {
		filtered := targets[:0]
		for _, t := range targets {
			if _, ok := existing[t.id]; ok {
				continue
			}
			filtered = append(filtered, t)
		}
		targets = filtered
	}
	if len(targets) == 0 {
		return
	}
	if len(targets) > qualityAutoScoreMaxEntries {
		logger.Info("quality auto score truncated", "module", "service", "action", "score", "resource", "ai_quality", "result", "skipped", len(targets)-qualityAutoScoreMaxEntries, "limit", qualityAutoScoreMaxEntries)
		targets = targets[:qualityAutoScoreMaxEntries]
	}

	var mu sync.Mutex
	scoredIDs := make([]int64, 0, len(targets))
	group, gctx := errgroup.WithContext(ctx)
	group.SetLimit(qualityAutoScoreConcurrency)
	for _, t := range targets {
		t := t
		entry := t.entry
		entry.ID = t.id
		group.Go(func() error {
			if _, scoreErr := ScoreEntryToRepo(gctx, s.ai, s.quality, entry); scoreErr != nil {
				logger.Warn("quality auto score failed", "module", "service", "action", "score", "resource", "ai_quality", "result", "failed", "entry_id", t.id, "error", scoreErr)
				return nil
			}
			mu.Lock()
			scoredIDs = append(scoredIDs, t.id)
			mu.Unlock()
			return nil
		})
	}
	_ = group.Wait()

	// 打分成功后补跑「含 ai_quality_* 条件」的规则动作：入库时这些规则因未打分不命中，
	// 异步打分完成后需再给它们一次机会（否则 quality<40 → mute 这类规则永远不生效）。
	if s.reapplier != nil && len(scoredIDs) > 0 {
		if _, err := s.reapplier.ReapplyQualityRules(ctx, scoredIDs); err != nil {
			logger.Warn("quality auto score reapply rules failed", "module", "service", "action", "reapply", "resource", "filter", "result", "failed", "error", err)
		}
	}
}

// enabled 判断该订阅是否该自动打分：订阅级三态为 true（默认关，逐订阅手动开启）+ 质量打分场景可用。
// issue #12 阶段四：去掉全局开关与内容类型范围，完全照「翻译/摘要」的逐订阅口径。
func (s *qualityAutoScorer) enabled(ctx context.Context, feed model.Feed) bool {
	if s.settings != nil {
		if _, err := s.settings.GetAISettings(ctx); err != nil {
			logger.Warn("quality auto score read settings failed", "module", "service", "action", "load", "resource", "ai_settings", "result", "failed", "error", err)
			return false
		}
	}
	if feed.QualityAutoScore == nil || !*feed.QualityAutoScore {
		return false
	}
	return s.ai.QualitySceneReady(ctx)
}

// needsFullTextBeforeScore：正文只有摘要（去标签纯文本 < 400 字）且尚无抓取全文，需要等全文。
func needsFullTextBeforeScore(entry model.Entry) bool {
	if entry.ReadableContent != nil && *entry.ReadableContent != "" {
		return false
	}
	// Content 为空（理论上不该出现在真实入库路径）时不据此推迟，交给打分侧兜底；
	// 只有「有正文但只是几十上百字的摘要」才必须等全文，否则分会明显失准。
	if entry.Content == nil {
		return false
	}
	return utf8.RuneCountInString(htmlToPlain(*entry.Content)) < 400
}

// RescoreEntryAsync 见接口注释：读设置、校验、重打都放到后台 goroutine，立即返回。
func (s *qualityAutoScorer) RescoreEntryAsync(ctx context.Context, entryID int64) {
	if s == nil || entryID <= 0 {
		return
	}
	bg, cancel := context.WithTimeout(context.WithoutCancel(ctx), qualityAutoScoreTimeout)
	go func() {
		defer cancel()
		s.rescoreEntry(bg, entryID)
	}()
}

// RescoreEntryNowAsync 用户手动重新打分：忽略 qualityRescoreOnFullText，直接跑。
func (s *qualityAutoScorer) RescoreEntryNowAsync(ctx context.Context, entryID int64) {
	s.runRescore(ctx, entryID, false)
}

// rescoreEntry 获取全文后的自动重打分：受 qualityRescoreOnFullText 开关约束。
func (s *qualityAutoScorer) rescoreEntry(ctx context.Context, entryID int64) {
	s.runRescore(ctx, entryID, true)
}

// runRescore 重打分主体：respectSwitch=true 时要求 qualityRescoreOnFullText 打开。
// 是否真打：已有质量记录，或该订阅已启用自动打分（全文优先时入库没打过，需要这里补打）。
func (s *qualityAutoScorer) runRescore(ctx context.Context, entryID int64, respectSwitch bool) {
	if s.ai == nil || s.quality == nil || s.entries == nil || s.settings == nil {
		return
	}
	settings, err := s.settings.GetAISettings(ctx)
	if err != nil {
		logger.Warn("quality rescore read settings failed", "module", "service", "action", "load", "resource", "ai_settings", "result", "failed", "entry_id", entryID, "error", err)
		return
	}
	if respectSwitch && (settings == nil || !settings.QualityRescoreOnFullText) {
		return
	}
	if !s.ai.QualitySceneReady(ctx) {
		return
	}
	entry, entryErr := s.entries.GetByID(ctx, entryID)
	if entryErr != nil {
		logger.Warn("quality rescore load entry failed", "module", "service", "action", "load", "resource", "entry", "result", "failed", "entry_id", entryID, "error", entryErr)
		return
	}
	rescoreTitle := ""
	if entry.Title != nil {
		rescoreTitle = *entry.Title
	}
	if IsErrorOrEmptyContent(rescoreTitle, scoringContent(entry)) {
		return
	}
	feedEnabled := false
	if s.feeds != nil {
		if feed, feedErr := s.feeds.GetByID(ctx, entry.FeedID); feedErr == nil && feed.QualityAutoScore != nil && *feed.QualityAutoScore {
			feedEnabled = true
		}
	}
	existing, getErr := s.quality.GetBatch(ctx, []int64{entryID})
	if getErr != nil {
		logger.Warn("quality rescore load existing failed", "module", "service", "action", "load", "resource", "ai_quality", "result", "failed", "entry_id", entryID, "error", getErr)
		return
	}
	if respectSwitch && len(existing) == 0 && !feedEnabled {
		// 自动重打分：没打过分、订阅也没启用自动打分时不凭空花钱；
		// 手动「重新打分」是用户显式要求，即使订阅没开、此前无记录也要打。
		return
	}
	if _, scoreErr := ScoreEntryToRepo(ctx, s.ai, s.quality, entry); scoreErr != nil {
		logger.Warn("quality rescore failed", "module", "service", "action", "score", "resource", "ai_quality", "result", "failed", "entry_id", entryID, "error", scoreErr)
		return
	}
	if s.reapplier != nil {
		if _, reapplyErr := s.reapplier.ReapplyQualityRules(ctx, []int64{entryID}); reapplyErr != nil {
			logger.Warn("quality rescore reapply rules failed", "module", "service", "action", "reapply", "resource", "filter", "result", "failed", "entry_id", entryID, "error", reapplyErr)
		}
	}
}
