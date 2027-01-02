package service

import (
	"math"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
)

// 推荐统一策略常量 —— 同一语义只在这里定义一次，打分 / 画像 / 诊断 / 影子规则都引用这一份。
const (
	// 长停留统一口径：样本 ≥20 取 P75，不足退回 30s，最低 3s（画像与推荐共用）。
	recommendLongDwellMinMs       = int64(3000)
	recommendLongDwellMinSamples  = 20
	recommendLongDwellFallbackMs  = int64(30000)
	recommendOriginDwellWindow    = 30 * 24 * time.Hour
	recommendSourceWindow         = 30 * 24 * time.Hour
	recommendRecentFeedbackWindow = 7 * 24 * time.Hour
	recommendFeedDecay            = 0.8
	recommendAuthorDecay          = 0.85
	recommendTopNAuthorCap        = 3
	recommendFallbackTagMaxWeight = 0.12
	recommendEngagedWeight        = 0.5
	recommendInterestMixBlock     = 10

	interestBucketFamiliar    = "familiar"
	interestBucketAdjacent    = "adjacent"
	interestBucketChallenging = "challenging"
	interestBucketUnfamiliar  = "unfamiliar"
)

// interestMixPatternLess 每 10 条：8 熟悉 / 1 相邻 / 1 挑战 / 0 陌生（探索程度 less）。
var interestMixPatternLess = [recommendInterestMixBlock]string{
	interestBucketFamiliar, interestBucketFamiliar, interestBucketFamiliar, interestBucketFamiliar, interestBucketFamiliar,
	interestBucketFamiliar, interestBucketFamiliar, interestBucketFamiliar, interestBucketAdjacent, interestBucketChallenging,
}

// interestMixPattern 每 10 条目标配比：6 熟悉 / 2 相邻 / 1 挑战 / 1 陌生（standard，替代原低占比分类探索槽）。
var interestMixPatternStandard = [recommendInterestMixBlock]string{
	interestBucketFamiliar, interestBucketFamiliar, interestBucketAdjacent, interestBucketFamiliar, interestBucketChallenging,
	interestBucketFamiliar, interestBucketAdjacent, interestBucketFamiliar, interestBucketUnfamiliar, interestBucketFamiliar,
}

// interestMixPatternMore 每 10 条：4 熟悉 / 2 相邻 / 2 挑战 / 2 陌生（探索程度 more）。
var interestMixPatternMore = [recommendInterestMixBlock]string{
	interestBucketFamiliar, interestBucketFamiliar, interestBucketFamiliar, interestBucketFamiliar, interestBucketAdjacent,
	interestBucketAdjacent, interestBucketChallenging, interestBucketChallenging, interestBucketUnfamiliar, interestBucketUnfamiliar,
}

// mixPatternForLevel 按探索程度预设返回每 10 条的兴趣桶配比；未知值回落 standard。
func mixPatternForLevel(level string) [recommendInterestMixBlock]string {
	switch level {
	case ExplorationLevelLess:
		return interestMixPatternLess
	case ExplorationLevelMore:
		return interestMixPatternMore
	default:
		return interestMixPatternStandard
	}
}

// ScoreTraceItem 一次打分拆解（诊断与画像校准共用；不参与持久化）。
type ScoreTraceItem struct {
	Key        string  `json:"key"`
	Label      string  `json:"label"`
	Delta      float64 `json:"delta,omitempty"`
	Multiplier float64 `json:"multiplier,omitempty"`
}

// ConstraintHit 命中的一条少看约束（诊断/理由用）。
type ConstraintHit struct {
	Dimension string `json:"dimension"`
	Value     string `json:"value"`
	Label     string `json:"label"`
}

// RecommendDiagnostic 单条推荐诊断信息（列表响应内部/诊断接口共用）。
type RecommendDiagnostic struct {
	EntryID        int64                 `json:"entryId"`
	Score          float64               `json:"score"`
	Source         float64               `json:"source"`
	Reasons        []RecommendReason     `json:"reasons,omitempty"`
	Trace          []ScoreTraceItem      `json:"trace,omitempty"`
	InterestBucket string                `json:"interestBucket,omitempty"`
	Slot           string                `json:"slot,omitempty"`
	ConstraintHits []ConstraintHit       `json:"constraintHits,omitempty"`
	ConstraintMult float64               `json:"constraintMultiplier,omitempty"`
	ExternalMemory []MemoryDiagnosticHit `json:"externalMemory,omitempty"`
	MemoryBonus    float64               `json:"memoryBonus,omitempty"`
}

// MemoryDiagnosticHit 诊断里展示的一条外部记忆命中（契约 §8）。
type MemoryDiagnosticHit struct {
	ID     string  `json:"id"`
	Title  string  `json:"title"`
	Source string  `json:"source,omitempty"`
	Bonus  float64 `json:"bonus"`
}

// RecommendDiagnosis 诊断接口的独立响应结构（契约 §8）；不与列表内部用的 RecommendDiagnostic 混用。
// EntryID 序列化为 JSON string，避免雪花 ID 在前端 number 丢精度。
type RecommendDiagnosis struct {
	EntryID        string                `json:"entryId"`
	EntryTitle     string                `json:"entryTitle"`
	EntryAuthor    string                `json:"entryAuthor"`
	EntryTags      []string              `json:"entryTags"`
	Recommended    bool                  `json:"recommended"`
	Position       int                   `json:"position"`
	Score          float64               `json:"score"`
	Source         float64               `json:"source"`
	Reasons        []RecommendReason     `json:"reasons"`
	Trace          []ScoreTraceItem      `json:"trace"`
	InterestBucket string                `json:"interestBucket"`
	Slot           string                `json:"slot"`
	SkipReasons    []string              `json:"skipReasons"`
	ConstraintHits []ConstraintHit       `json:"constraintHits,omitempty"`
	ConstraintMult float64               `json:"constraintMultiplier,omitempty"`
	ExternalMemory []MemoryDiagnosticHit `json:"externalMemory,omitempty"`
	MemoryBonus    float64               `json:"memoryBonus,omitempty"`
}

// LongDwellThreshold 统一长停留阈值：样本数不足 20 用 30s，否则取 P75，最低 3s。
func LongDwellThreshold(sampleCount int, p75Ms float64) int64 {
	if sampleCount < recommendLongDwellMinSamples {
		return recommendLongDwellFallbackMs
	}
	threshold := int64(math.Round(p75Ms))
	if threshold < recommendLongDwellMinMs {
		return recommendLongDwellMinMs
	}
	return threshold
}

// buildInterestAffinity 把历史显式反馈转成兴趣桶分类数据（空/错误时返回空结构，不阻断推荐）。
func buildInterestAffinity(raw repository.InterestAffinity) repository.InterestAffinity {
	out := repository.InterestAffinity{
		PositiveTags:       make(map[int64]int, len(raw.PositiveTags)),
		NegativeTags:       make(map[int64]int, len(raw.NegativeTags)),
		PositiveCategories: make(map[string]bool, len(raw.PositiveCategories)),
		PositiveFeeds:      make(map[int64]bool, len(raw.PositiveFeeds)),
	}
	for id, weight := range raw.PositiveTags {
		if id > 0 && weight > 0 {
			out.PositiveTags[id] = weight
		}
	}
	for id, weight := range raw.NegativeTags {
		if id > 0 && weight > 0 {
			out.NegativeTags[id] = weight
		}
	}
	for category := range raw.PositiveCategories {
		if key := strings.TrimSpace(category); key != "" {
			out.PositiveCategories[key] = true
		}
	}
	for id := range raw.PositiveFeeds {
		if id > 0 {
			out.PositiveFeeds[id] = true
		}
	}
	return out
}

// classifyInterestBucket 按统一优先级分桶：熟悉 > 相邻 > 挑战 > 陌生。
// 负向标签（历史负反馈）不进入非熟悉桶，只按正常分数排序。
func classifyInterestBucket(tagIDs []int64, feedID int64, category string, qualityScored bool, affinity repository.InterestAffinity, negativeTag bool) string {
	if negativeTag {
		return interestBucketUnfamiliar
	}
	for _, id := range tagIDs {
		if affinity.PositiveTags[id] > 0 {
			return interestBucketFamiliar
		}
	}
	if affinity.PositiveFeeds[feedID] {
		return interestBucketAdjacent
	}
	if category != "" && affinity.PositiveCategories[category] {
		return interestBucketAdjacent
	}
	if qualityScored && category != "" && len(tagIDs) > 0 {
		return interestBucketChallenging
	}
	return interestBucketUnfamiliar
}

// fallbackTagOverlap 无模型冷启动（空画像 / 无 AI 判定）时，用历史显式正反馈标签重叠加权；负向标签不叠正分。
func fallbackTagOverlap(tagIDs []int64, affinity repository.InterestAffinity) float64 {
	positive := 0
	negative := 0
	for _, id := range tagIDs {
		positive += affinity.PositiveTags[id]
		negative += affinity.NegativeTags[id]
	}
	if positive <= 0 || positive <= negative {
		return 0
	}
	// 两个正反馈权重即封顶，避免少数标签在冷启动时压过质量/新鲜度。
	overlap := math.Min(1, float64(positive)/2.0)
	return recommendFallbackTagMaxWeight * overlap
}

// matchConstraints 返回命中的生效少看约束（feed_id / 作者规范键 / active 标签 id 任一命中）。
// sets 为 dimension → (value → 约束展示名 label)，命中时 label 优先取约束自身存储的展示名。
func matchConstraints(entry model.Entry, author string, activeTagIDs []int64, sets map[string]map[string]string) []ConstraintHit {
	if len(sets) == 0 {
		return nil
	}
	var hits []ConstraintHit
	if v, ok := sets["feed"]; ok {
		feedID := strconv.FormatInt(entry.FeedID, 10)
		if label, hit := v[feedID]; hit {
			if strings.TrimSpace(label) == "" {
				label = feedID
			}
			hits = append(hits, ConstraintHit{Dimension: "feed", Value: feedID, Label: label})
		}
	}
	if authorKey := repository.NormalizeAuthorKey(author); authorKey != "" {
		if v, ok := sets["author"]; ok {
			if label, hit := v[authorKey]; hit {
				if strings.TrimSpace(label) == "" {
					label = author
				}
				hits = append(hits, ConstraintHit{Dimension: "author", Value: authorKey, Label: label})
			}
		}
	}
	if v, ok := sets["tag"]; ok {
		for _, id := range activeTagIDs {
			key := strconv.FormatInt(id, 10)
			if label, hit := v[key]; hit {
				if strings.TrimSpace(label) == "" {
					label = key
				}
				hits = append(hits, ConstraintHit{Dimension: "tag", Value: key, Label: label})
				break
			}
		}
	}
	return hits
}

func sanitizeScoreTrace(trace []ScoreTraceItem) []ScoreTraceItem {
	out := make([]ScoreTraceItem, 0, len(trace))
	for _, item := range trace {
		if item.Key == "" {
			continue
		}
		out = append(out, item)
	}
	return out
}
