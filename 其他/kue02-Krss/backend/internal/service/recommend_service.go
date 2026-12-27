package service

import (
	"context"
	"fmt"
	"math"
	"sort"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
)

// 推荐视图 v1 · 候选与多样性边界（设计稿 §2.1 / §2.3）。
const (
	recommendCandidateWindow   = 7 * 24 * time.Hour
	recommendStatsWindow       = 30 * 24 * time.Hour
	recommendCandidateLimit    = 500
	recommendDiversityTopN     = 20
	recommendDiversityPerFeed  = 5
	recommendDiversityPerTopic = 4
	recommendListDfltLimit     = 50
	recommendListMaxLimit      = 100
)

// 打分权重（设计稿 §2.2）：集中一处，前后端不要另造数字。
const (
	recommendFreshnessDecayHours = 36
	recommendFreshnessWeight     = 0.18
	recommendSourceWeight        = 0.18
	recommendStateWeight         = 0.04
	recommendWantWeight          = 0.40
	recommendSkipWeight          = 0.15
	recommendNegSkipThreshold    = 0.62
	recommendNegWeight           = 0.45
	recommendNoJudgmentFreshness = 0.55
	recommendSourceRawDivisor    = 20
	recommendSourceClearDivisor  = 10
	recommendSourcePosThreshold  = 0.05
	recommendSourceNegThreshold  = -0.05
	// open 是弱行为：只给来源分加一点 raw，且没有明确反馈时置信度仅 0.1（借鉴 Dibao 的 open-only 处理）。
	recommendOpenOnlyConfidence = 0.1
)

// 来源分每类反馈的系数（§2.2 来源分 + 感兴趣/不感兴趣变更）。
const (
	recommendPerStarred       = 6
	recommendPerReadCompleted = 4
	recommendPerInterested    = 4
	recommendPerMuted         = -3.5
	recommendPerNotInterested = -6
	recommendPerFolded        = -1.5
	// 打开过只算很弱的正信号，避免「点开又关」被当成强喜欢。
	recommendPerOpened = 0.5
)

// RecommendReason 单条推荐理由：type 取 interest/interest_negative/source/feedback/fallback；
// impact 取 positive/negative/neutral。时间（新鲜度）只参与打分，不生成理由 chip。
type RecommendReason struct {
	Type   string `json:"type"`
	Label  string `json:"label"`
	Impact string `json:"impact"`
}

// RecommendResult 推荐列表结果：entries 已分页，reasons 按 entryID 挂载；
// Total 为当前列表（未读 / 全部）的条目总数，CandidateTotal 为未读候选总数（侧栏角标 / 未读数口径）；
// ProfileEmpty/Basic 为画像空时的基础排序标记。
type RecommendResult struct {
	Entries        []model.Entry
	Reasons        map[int64][]RecommendReason
	Decided        int
	Total          int
	CandidateTotal int
	ProfileEmpty   bool
	Basic          bool
}

// RecommendFoldedResult 推荐折叠页脚结果：Entries 已分页；Total 为同口径总数（最多 500 条候选）。
type RecommendFoldedResult struct {
	Entries []model.Entry
	Total   int
}

// RecommendQuery 推荐列表/计数查询条件：unreadOnly 决定「未读候选 / 7 天全部」；
// FeedID / FolderID 来自第一栏选中订阅或文件夹（文件夹覆盖整棵子树），为空表示全量推荐。
type RecommendQuery struct {
	UnreadOnly bool
	FeedID     *int64
	FolderID   *int64
}

// RecommendCountResult 推荐计数结果：Total 为当前查询范围（含订阅/文件夹筛选）的条数；
// FeedCounts 为未叠加订阅/文件夹筛选时各订阅在推荐范围内的条数（第一栏「参与推荐的订阅」用）。
type RecommendCountResult struct {
	Total      int
	FeedCounts map[int64]int
}

// recommendEntryRepository 推荐服务对条目仓储的窄接口。
type recommendEntryRepository interface {
	ListRecommendedCandidates(ctx context.Context, since time.Time, limit int) ([]repository.RecommendedCandidate, error)
	ListRecommendedAll(ctx context.Context, since time.Time, limit int) ([]repository.RecommendedCandidate, error)
	ListRecommendedFoldedCandidates(ctx context.Context, since time.Time, limit int) ([]repository.RecommendedCandidate, error)
	FeedFeedbackStats(ctx context.Context, since time.Time) (map[int64]repository.FeedFeedbackStat, error)
}

// recommendDecisionRepository 推荐服务对判定仓储的窄接口。
type recommendDecisionRepository interface {
	GetByEntryIDs(ctx context.Context, ids []int64) (map[int64]model.EntryAIDecision, error)
}

// recommendProfileSource 推荐服务对画像设置的窄接口。
type recommendProfileSource interface {
	GetReadingProfile(ctx context.Context) (*ReadingProfile, error)
}

// recommendFolderFeedLister 可选能力：按文件夹子树取订阅 id（用于推荐列表按文件夹筛选的
// 内存回退路径；具体仓储实现了 SQL 下推时不会再走这里）。
// 不放进 recommendEntryRepository 主接口，避免只为推荐视图改动仓储接口与既有替身。
type recommendFolderFeedLister interface {
	ListFeedIDsByFolderSubtree(ctx context.Context, folderID int64) ([]int64, error)
}

// recommendScopedCandidateRepository 可选能力：在 SQL 层先按订阅/文件夹过滤再 LIMIT 取候选，
// 避免全站前 500 条截断把目标订阅挤出推荐列表；未实现的替身仍走 filterCandidates 内存过滤回退。
type recommendScopedCandidateRepository interface {
	ListRecommendedCandidatesScoped(ctx context.Context, since time.Time, limit int, feedID, folderID *int64) ([]repository.RecommendedCandidate, error)
	ListRecommendedAllScoped(ctx context.Context, since time.Time, limit int, feedID, folderID *int64) ([]repository.RecommendedCandidate, error)
}

// RecommendService 推荐视图 v1：候选过滤 → 打分 → 多样性 rerank → 理由生成。
type RecommendService interface {
	ListRecommended(ctx context.Context, limit, offset int, query RecommendQuery) (*RecommendResult, error)
	CountRecommended(ctx context.Context, query RecommendQuery) (*RecommendCountResult, error)
	// ListRecommendedFolded / CountRecommendedFolded：推荐折叠页脚（与推荐候选同 7 天窗、排除静音/已反馈）。
	ListRecommendedFolded(ctx context.Context, limit, offset int) (*RecommendFoldedResult, error)
	CountRecommendedFolded(ctx context.Context) (int, error)
}

type recommendService struct {
	entries   recommendEntryRepository
	decisions recommendDecisionRepository
	profiles  recommendProfileSource
	now       func() time.Time
}

// NewRecommendService 建推荐服务；依赖都用窄接口，便于黑盒单测替身。
func NewRecommendService(entries recommendEntryRepository, decisions recommendDecisionRepository, profiles recommendProfileSource) RecommendService {
	return &recommendService{entries: entries, decisions: decisions, profiles: profiles, now: time.Now}
}

// scoredEntry 打分过程中的中间结构。
type scoredEntry struct {
	cand          repository.RecommendedCandidate
	score         float64
	source        float64
	hasDecision   bool
	staleDecision bool
	basic         bool
	decision      model.EntryAIDecision
}

// ListRecommended 取条目（unreadOnly=true 未读候选；false 返回 7 天窗内未读+已读全部）→ 打分 → 排序 → 多样性 rerank → 分页。
func (s *recommendService) ListRecommended(ctx context.Context, limit, offset int, query RecommendQuery) (*RecommendResult, error) {
	if limit <= 0 {
		limit = recommendListDfltLimit
	}
	if limit > recommendListMaxLimit {
		limit = recommendListMaxLimit
	}
	if offset < 0 {
		offset = 0
	}
	now := s.now()
	since := now.Add(-recommendCandidateWindow)

	profile, err := s.profiles.GetReadingProfile(ctx)
	if err != nil {
		return nil, err
	}
	profileEmpty := profile.IsEmpty()
	// 画像为空且无 learned：强制基础排序公式（§2.2）。
	basic := profileEmpty
	profileHash := HashReadingProfile(profile)

	candidates, preFiltered, err := s.loadRecommendedCandidates(ctx, since, recommendCandidateLimit, query, false)
	if err != nil {
		return nil, err
	}
	if !preFiltered {
		candidates, err = s.filterCandidates(ctx, candidates, query)
		if err != nil {
			return nil, err
		}
	}
	candidateTotal := len(candidates)

	listed := candidates
	if !query.UnreadOnly {
		// 对齐普通视图「全部」语义：7 天窗内未读+已读全部（仅排除 muted/folded；
		// interested / not_interested 只是标记，保留在列表里）。
		allEntries, allPreFiltered, allErr := s.loadRecommendedCandidates(ctx, since, recommendCandidateLimit, query, true)
		if allErr != nil {
			return nil, allErr
		}
		if !allPreFiltered {
			allEntries, allErr = s.filterCandidates(ctx, allEntries, query)
			if allErr != nil {
				return nil, allErr
			}
		}
		listed = allEntries
	}

	stats, err := s.entries.FeedFeedbackStats(ctx, now.Add(-recommendStatsWindow))
	if err != nil {
		return nil, err
	}

	ids := make([]int64, len(listed))
	for i, cand := range listed {
		ids[i] = cand.Entry.ID
	}
	decisionMap, err := s.decisions.GetByEntryIDs(ctx, ids)
	if err != nil {
		return nil, err
	}

	scored := make([]scoredEntry, 0, len(listed))
	decided := 0
	for _, cand := range listed {
		d, hasDecision := decisionMap[cand.Entry.ID]
		// 自动画像重新生成后旧 hash 的判定视为过期：回退基础排序，并让 Decided 反映当前画像已判数。
		staleDecision := false
		if hasDecision && d.ProfileHash != profileHash {
			hasDecision = false
			staleDecision = true
		}
		if hasDecision {
			decided++
		}
		stat := stats[cand.Entry.FeedID]
		source := sourceScore(stat)
		score := s.scoreEntry(cand.Entry, d, hasDecision, source, now, basic)
		scored = append(scored, scoredEntry{
			cand:          cand,
			score:         score,
			source:        source,
			hasDecision:   hasDecision,
			staleDecision: staleDecision,
			basic:         basic,
			decision:      d,
		})
	}

	sort.Slice(scored, func(i, j int) bool {
		if scored[i].score != scored[j].score {
			return scored[i].score > scored[j].score
		}
		return publishedAt(scored[i].cand.Entry).After(publishedAt(scored[j].cand.Entry))
	})

	scored = diversifyRecommend(scored)

	total := len(scored)
	var page []scoredEntry
	if offset < total {
		page = scored[offset:]
		if len(page) > limit {
			page = page[:limit]
		}
	}

	entries := make([]model.Entry, len(page))
	reasons := make(map[int64][]RecommendReason, len(page))
	for i, se := range page {
		entries[i] = se.cand.Entry
		reasons[se.cand.Entry.ID] = buildRecommendReasons(se, stats[se.cand.Entry.FeedID])
	}

	return &RecommendResult{
		Entries:        entries,
		Reasons:        reasons,
		Decided:        decided,
		Total:          total,
		CandidateTotal: candidateTotal,
		ProfileEmpty:   profileEmpty,
		Basic:          basic,
	}, nil
}

// CountRecommended 返回与列表同口径的条目总数（unreadOnly=true 未读候选；false 7 天窗全部）；不打分、不 rerank。
// 同时返回各订阅的参与条数（不叠加 FeedID/FolderID 筛选），供第一栏只展示「当前有推荐的订阅」。
func (s *recommendService) CountRecommended(ctx context.Context, query RecommendQuery) (*RecommendCountResult, error) {
	now := s.now()
	since := now.Add(-recommendCandidateWindow)
	var source []repository.RecommendedCandidate
	var err error
	if query.UnreadOnly {
		source, err = s.entries.ListRecommendedCandidates(ctx, since, recommendCandidateLimit)
	} else {
		source, err = s.entries.ListRecommendedAll(ctx, since, recommendCandidateLimit)
	}
	if err != nil {
		return nil, err
	}
	feedCounts := make(map[int64]int)
	for _, cand := range source {
		feedCounts[cand.Entry.FeedID]++
	}
	filtered := source
	if query.FeedID != nil || query.FolderID != nil {
		var preFiltered bool
		filtered, preFiltered, err = s.loadRecommendedCandidates(ctx, since, recommendCandidateLimit, query, !query.UnreadOnly)
		if err != nil {
			return nil, err
		}
		if !preFiltered {
			filtered, err = s.filterCandidates(ctx, source, query)
			if err != nil {
				return nil, err
			}
		}
	}
	return &RecommendCountResult{Total: len(filtered), FeedCounts: feedCounts}, nil
}

// loadRecommendedCandidates 取推荐候选；选中订阅/文件夹且仓储支持下推时在 SQL 里过滤后再 LIMIT
// （preFiltered=true，调用方无需再做内存过滤），否则返回全站候选由调用方 filterCandidates。
func (s *recommendService) loadRecommendedCandidates(ctx context.Context, since time.Time, limit int, query RecommendQuery, all bool) ([]repository.RecommendedCandidate, bool, error) {
	if query.FeedID != nil || query.FolderID != nil {
		if scoped, ok := s.entries.(recommendScopedCandidateRepository); ok {
			var (
				out []repository.RecommendedCandidate
				err error
			)
			if all {
				out, err = scoped.ListRecommendedAllScoped(ctx, since, limit, query.FeedID, query.FolderID)
			} else {
				out, err = scoped.ListRecommendedCandidatesScoped(ctx, since, limit, query.FeedID, query.FolderID)
			}
			return out, true, err
		}
	}
	var (
		out []repository.RecommendedCandidate
		err error
	)
	if all {
		out, err = s.entries.ListRecommendedAll(ctx, since, limit)
	} else {
		out, err = s.entries.ListRecommendedCandidates(ctx, since, limit)
	}
	return out, false, err
}

// filterCandidates 按第一栏选中的订阅/文件夹过滤推荐候选；文件夹展开为整棵子树内的订阅 id。
func (s *recommendService) filterCandidates(ctx context.Context, candidates []repository.RecommendedCandidate, query RecommendQuery) ([]repository.RecommendedCandidate, error) {
	if query.FeedID == nil && query.FolderID == nil {
		return candidates, nil
	}
	var allowed map[int64]bool
	if query.FolderID != nil {
		allowed = make(map[int64]bool)
		if lister, ok := s.entries.(recommendFolderFeedLister); ok {
			feedIDs, err := lister.ListFeedIDsByFolderSubtree(ctx, *query.FolderID)
			if err != nil {
				return nil, err
			}
			for _, id := range feedIDs {
				allowed[id] = true
			}
		}
	}
	out := make([]repository.RecommendedCandidate, 0, len(candidates))
	for _, cand := range candidates {
		if query.FeedID != nil && cand.Entry.FeedID != *query.FeedID {
			continue
		}
		if allowed != nil && !allowed[cand.Entry.FeedID] {
			continue
		}
		out = append(out, cand)
	}
	return out, nil
}

// ListRecommendedFolded 返回推荐折叠页脚：推荐候选口径（7 天窗、未静音、未标 interested/not_interested）
// 下被自动化规则折叠的条目（folded=1，不要求 read=0），按发布时间倒序分页；limit 沿用推荐列表上限（默认 50、最多 100），
// 候选上限与推荐候选一致取 500。
func (s *recommendService) ListRecommendedFolded(ctx context.Context, limit, offset int) (*RecommendFoldedResult, error) {
	if limit <= 0 {
		limit = recommendListDfltLimit
	}
	if limit > recommendListMaxLimit {
		limit = recommendListMaxLimit
	}
	if offset < 0 {
		offset = 0
	}
	now := s.now()
	since := now.Add(-recommendCandidateWindow)
	candidates, err := s.entries.ListRecommendedFoldedCandidates(ctx, since, recommendCandidateLimit)
	if err != nil {
		return nil, err
	}
	total := len(candidates)
	entries := make([]model.Entry, 0)
	if offset < total {
		end := offset + limit
		if end > total {
			end = total
		}
		for _, c := range candidates[offset:end] {
			entries = append(entries, c.Entry)
		}
	}
	return &RecommendFoldedResult{Entries: entries, Total: total}, nil
}

// CountRecommendedFolded 与 ListRecommendedFolded 同口径：同样取 500 条候选后计数，避免 SQL 与列表口径漂移。
func (s *recommendService) CountRecommendedFolded(ctx context.Context) (int, error) {
	now := s.now()
	since := now.Add(-recommendCandidateWindow)
	candidates, err := s.entries.ListRecommendedFoldedCandidates(ctx, since, recommendCandidateLimit)
	if err != nil {
		return 0, err
	}
	return len(candidates), nil
}

// scoreEntry 单条打分（§2.2）：画像空走基础公式；有判定走判定公式；无判定走无判定公式。
func (s *recommendService) scoreEntry(entry model.Entry, d model.EntryAIDecision, hasDecision bool, source float64, now time.Time, basic bool) float64 {
	ageHours := recommendAgeHours(entry, now)
	freshness := math.Exp(-ageHours/recommendFreshnessDecayHours) * recommendFreshnessWeight
	state := 0.0
	if entry.Starred {
		state = recommendStateWeight
	}

	if basic {
		return clamp01(recommendNoJudgmentFreshness*math.Exp(-ageHours/recommendFreshnessDecayHours) + source + state)
	}
	if hasDecision {
		interest := recommendWantWeight*d.Want + recommendSkipWeight*(1-d.SkipProb)
		neg := 0.0
		if d.SkipProb >= recommendNegSkipThreshold {
			neg = (d.SkipProb - recommendNegSkipThreshold) / (1 - recommendNegSkipThreshold) * recommendNegWeight
		}
		return clamp01(interest + freshness + source + state - neg)
	}
	return clamp01(recommendNoJudgmentFreshness*math.Exp(-ageHours/recommendFreshnessDecayHours) + source + state)
}

// sourceScore 来源分：raw_feed 按明确反馈加权（星标 +6、读完 +4、感兴趣 +4、静音 -3.5、不感兴趣 -6、折叠 -1.5），
// 打开过的条目只给很弱的正权（+0.5），不进入 clear_signals 置信度；
// 没有任何明确反馈、只有打开记录时置信度固定 0.1，避免偶然点开被误判成强来源偏好（借鉴 Dibao 的来源分置信度）。
func sourceScore(stat repository.FeedFeedbackStat) float64 {
	// 系数本身带符号（静音/折叠/不感兴趣为负），直接乘计数即可。
	raw := recommendPerStarred*float64(stat.Starred) +
		recommendPerReadCompleted*float64(stat.ReadCompleted) +
		recommendPerInterested*float64(stat.Interested) +
		recommendPerMuted*float64(stat.Muted) +
		recommendPerNotInterested*float64(stat.NotInterested) +
		recommendPerFolded*float64(stat.Folded) +
		recommendPerOpened*float64(stat.Opened)
	clear := stat.Starred + stat.ReadCompleted + stat.Interested + stat.Muted + stat.Folded + stat.NotInterested
	clearFactor := clamp01(float64(clear) / recommendSourceClearDivisor)
	if clear == 0 && stat.Opened > 0 {
		clearFactor = recommendOpenOnlyConfidence
	}
	return math.Tanh(raw/recommendSourceRawDivisor) * recommendSourceWeight * clearFactor
}

// recommendTopic 取判定命中的主题（仅当前画像有效判定且非基础排序时参与多样性；没有则为空串）。
func recommendTopic(item scoredEntry) string {
	if item.basic || !item.hasDecision {
		return ""
	}
	return strings.TrimSpace(item.decision.Topic)
}

// diversifyRecommend 前 20 名内：同 feed 最多 5 条、同一判定主题最多 4 条；超额条目顺延到后面，
// 不删条目，保留原有相对顺序（主题多样性借鉴 Dibao 的 cluster diversity，只有带主题的判定参与）。
func diversifyRecommend(items []scoredEntry) []scoredEntry {
	feedCounts := make(map[int64]int)
	topicCounts := make(map[string]int)
	out := make([]scoredEntry, 0, len(items))
	pending := make([]scoredEntry, 0)
	for i, item := range items {
		topic := recommendTopic(item)
		if i < recommendDiversityTopN {
			feedOver := feedCounts[item.cand.Entry.FeedID] >= recommendDiversityPerFeed
			topicOver := topic != "" && topicCounts[topic] >= recommendDiversityPerTopic
			if feedOver || topicOver {
				pending = append(pending, item)
				continue
			}
		}
		out = append(out, item)
		feedCounts[item.cand.Entry.FeedID]++
		if topic != "" {
			topicCounts[topic]++
		}
	}
	return append(out, pending...)
}

// buildRecommendReasons 按 §3 优先级生成理由：interest → source → feedback → fallback；
// 同类型不重复，最终 ≤3 条。硬要求：返回至少 1 条非空理由，且每条都对应真实打分依据：
//   - interest / interest_negative ↔ want / skip 判定分；basic（画像为空）时不输出判定理由；
//   - source ↔ sourceScore 阈值（来源分由六类反馈 + open 弱信号计算）；
//   - feedback ↔ 该订阅有星标（仅无 source 理由时补位）；
//   - fallback ↔ 其余分支的真实排序依据（基础排序 / 未判定 / 旧判定过期 / 已判定中性），
//     新鲜度只参与打分，不再生成「N 小时前」「刚发布」时间 chip。
func buildRecommendReasons(se scoredEntry, stat repository.FeedFeedbackStat) []RecommendReason {
	var reasons []RecommendReason
	seen := make(map[string]bool)
	add := func(typ, label, impact string) {
		if seen[typ] || strings.TrimSpace(label) == "" {
			return
		}
		seen[typ] = true
		reasons = append(reasons, RecommendReason{Type: typ, Label: label, Impact: impact})
	}

	if !se.basic && se.hasDecision {
		d := se.decision
		if d.Want >= 0.5 {
			if topic := strings.TrimSpace(d.Topic); topic != "" {
				add("interest", "符合画像「"+topic+"」", "positive")
			} else {
				add("interest", "符合你的阅读画像：想读 / 必读", "positive")
			}
		}
		if d.SkipProb >= recommendNegSkipThreshold {
			add("interest_negative", "命中画像「不想看」· 已降权", "negative")
		}
	}

	feedTitle := strings.TrimSpace(se.cand.FeedTitle)
	if feedTitle == "" {
		feedTitle = "该订阅"
	}
	sourceAdded := false
	if se.source >= recommendSourcePosThreshold {
		add("source", "来自「"+feedTitle+"」（你常读）", "positive")
		sourceAdded = true
	} else if se.source <= recommendSourceNegThreshold {
		add("source", "来自「"+feedTitle+"」· 互动偏少", "negative")
		sourceAdded = true
	}

	// feed 无 source 理由时补位（设计 §3 第 4 条），不挤占已有来源理由的名额。
	if !sourceAdded && stat.Starred > 0 {
		add("feedback", fmt.Sprintf("你星标过该订阅 %d 篇文章", stat.Starred), "positive")
	}

	// 兜底理由必须覆盖所有分支：基础排序 / 未判定 / 旧判定过期 / 已判定中性。
	switch {
	case se.basic:
		add("fallback", "画像学习中 · 按新鲜度与订阅分排序", "neutral")
	case !se.hasDecision:
		if se.staleDecision {
			add("fallback", "画像已更新 · 旧判定已过期，按新鲜度与订阅分排序", "neutral")
		} else {
			add("fallback", "还没判定 · 按新鲜度与订阅分排序", "neutral")
		}
	case len(reasons) == 0:
		add("fallback", "已判定 · 综合画像、新鲜度与订阅分排序", "neutral")
	}

	// 防御性保证：任何条目都至少有一条非空理由。
	if len(reasons) == 0 {
		add("fallback", "综合推荐分排序", "neutral")
	}

	if len(reasons) > 3 {
		reasons = reasons[:3]
	}
	return reasons
}

// recommendAgeHours 条目距现在的小时数（按 published_at，缺失用 created_at）。
func recommendAgeHours(entry model.Entry, now time.Time) float64 {
	age := now.Sub(publishedAt(entry))
	if age < 0 {
		return 0
	}
	return age.Hours()
}

// publishedAt 取发布时间，缺失回落到入库时间。
func publishedAt(e model.Entry) time.Time {
	if e.PublishedAt != nil {
		return *e.PublishedAt
	}
	return e.CreatedAt
}
