package repository

import (
	"context"
	"fmt"
	"strings"
	"time"
)

// InterestAffinity 历史显式反馈沉淀的主题亲和（兴趣配比与无模型冷启动共用）。
type InterestAffinity struct {
	PositiveTags       map[int64]int
	NegativeTags       map[int64]int
	PositiveCategories map[string]bool
	PositiveFeeds      map[int64]bool
}

// RecommendationInsightRepository 推荐策略需要的聚合查询（可选能力，由 recommendationRepository 实现）。
// 不扩 RecommendationRepository 主接口，避免只为新增分析能力改动测试替身。
type RecommendationInsightRepository interface {
	FeedEngagedCounts(ctx context.Context, since time.Time, dwellThresholdMs int64) (map[int64]int, error)
	InterestAffinity(ctx context.Context, since time.Time) (InterestAffinity, error)
}

// NormalizeAuthorKey 作者维度统一规范：trim + 小写 + 折叠内部连续空白；空串表示未知作者。
func NormalizeAuthorKey(raw string) string {
	return strings.ToLower(strings.Join(strings.Fields(raw), " "))
}

func (r *recommendationRepository) FeedEngagedCounts(ctx context.Context, since time.Time, dwellThresholdMs int64) (map[int64]int, error) {
	rows, err := r.db.QueryContext(ctx,
		`SELECT e.feed_id, COUNT(*)
		   FROM entries e
		   INNER JOIN entry_signals es ON es.entry_id = e.id
		  WHERE es.dwell_ms >= ?
		    AND COALESCE(e.published_at, e.created_at) >= ?
		    AND NOT (e.starred = 1 OR e.read_completed = 1 OR e.interested = 1 OR e.more_like = 1)
		    AND NOT (e.muted = 1 OR e.folded = 1 OR e.not_interested = 1)
		  GROUP BY e.feed_id`,
		dwellThresholdMs, formatTime(since),
	)
	if err != nil {
		return nil, fmt.Errorf("feed engaged counts: %w", err)
	}
	defer rows.Close()
	out := make(map[int64]int)
	for rows.Next() {
		var id int64
		var count int
		if err := rows.Scan(&id, &count); err != nil {
			return nil, err
		}
		out[id] = count
	}
	return out, rows.Err()
}

func (r *recommendationRepository) InterestAffinity(ctx context.Context, since time.Time) (InterestAffinity, error) {
	out := InterestAffinity{
		PositiveTags:       make(map[int64]int),
		NegativeTags:       make(map[int64]int),
		PositiveCategories: make(map[string]bool),
		PositiveFeeds:      make(map[int64]bool),
	}
	positiveTagRows, err := r.db.QueryContext(ctx,
		`SELECT et.tag_id, SUM(CASE WHEN e.starred = 1 THEN 2 ELSE 1 END)
		   FROM entries e
		   INNER JOIN entry_tags et ON et.entry_id = e.id
		   INNER JOIN tags t ON t.id = et.tag_id
		  WHERE (e.starred = 1 OR e.read_completed = 1 OR e.interested = 1 OR e.more_like = 1)
		    AND COALESCE(e.published_at, e.created_at) >= ?
		    AND t.status != 'archived'
		    AND t.preference != 'ignore'
		  GROUP BY et.tag_id`,
		formatTime(since),
	)
	if err != nil {
		return out, fmt.Errorf("positive tag affinity: %w", err)
	}
	for positiveTagRows.Next() {
		var id int64
		var weight int
		if err := positiveTagRows.Scan(&id, &weight); err != nil {
			positiveTagRows.Close()
			return out, err
		}
		if weight > 0 {
			out.PositiveTags[id] = weight
		}
	}
	if err := positiveTagRows.Err(); err != nil {
		positiveTagRows.Close()
		return out, err
	}
	positiveTagRows.Close()

	negativeTagRows, err := r.db.QueryContext(ctx,
		`SELECT et.tag_id, SUM(CASE WHEN e.not_interested = 1 THEN 2 ELSE 1 END)
		   FROM entries e
		   INNER JOIN entry_tags et ON et.entry_id = e.id
		   INNER JOIN tags t ON t.id = et.tag_id
		  WHERE (e.not_interested = 1 OR e.muted = 1 OR e.folded = 1)
		    AND COALESCE(e.published_at, e.created_at) >= ?
		    AND t.status != 'archived'
		    AND t.preference != 'ignore'
		  GROUP BY et.tag_id`,
		formatTime(since),
	)
	if err != nil {
		return out, fmt.Errorf("negative tag affinity: %w", err)
	}
	for negativeTagRows.Next() {
		var id int64
		var weight int
		if err := negativeTagRows.Scan(&id, &weight); err != nil {
			negativeTagRows.Close()
			return out, err
		}
		if weight > 0 {
			out.NegativeTags[id] = weight
		}
	}
	if err := negativeTagRows.Err(); err != nil {
		negativeTagRows.Close()
		return out, err
	}
	negativeTagRows.Close()

	categoryRows, err := r.db.QueryContext(ctx,
		`SELECT DISTINCT TRIM(q.category)
		   FROM entries e
		   INNER JOIN entry_ai_quality q ON q.entry_id = e.id
		  WHERE (e.starred = 1 OR e.read_completed = 1 OR e.interested = 1 OR e.more_like = 1)
		    AND COALESCE(e.published_at, e.created_at) >= ?
		    AND TRIM(q.category) != ''`,
		formatTime(since),
	)
	if err != nil {
		return out, fmt.Errorf("positive quality categories: %w", err)
	}
	for categoryRows.Next() {
		var category string
		if err := categoryRows.Scan(&category); err != nil {
			categoryRows.Close()
			return out, err
		}
		out.PositiveCategories[category] = true
	}
	if err := categoryRows.Err(); err != nil {
		categoryRows.Close()
		return out, err
	}
	categoryRows.Close()

	feedRows, err := r.db.QueryContext(ctx,
		`SELECT DISTINCT feed_id
		   FROM entries
		  WHERE (starred = 1 OR read_completed = 1 OR interested = 1 OR more_like = 1)
		    AND COALESCE(published_at, created_at) >= ?`,
		formatTime(since),
	)
	if err != nil {
		return out, fmt.Errorf("positive feeds: %w", err)
	}
	defer feedRows.Close()
	for feedRows.Next() {
		var id int64
		if err := feedRows.Scan(&id); err != nil {
			return out, err
		}
		if id > 0 {
			out.PositiveFeeds[id] = true
		}
	}
	return out, feedRows.Err()
}

var _ RecommendationInsightRepository = (*recommendationRepository)(nil)
