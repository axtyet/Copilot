//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package repository

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/pkg/snowflake"
)

// feedBadgeStatesMu 串行化 feeds.badge_states 列的读改写：插件动态状态（"<pluginId>:<badgeId>"）
// 与宿主同步源状态（"sync:<pluginId>"）必须在同一把锁内「重读当前列 → 合并/补丁 → 写回」，
// 避免两条读改写路径互相覆盖。当前为单进程后端，进程内互斥锁足够；多副本部署时需换成数据库行锁 / 乐观并发。
var feedBadgeStatesMu sync.Mutex

type FeedRepository interface {
	Create(ctx context.Context, feed model.Feed) (model.Feed, error)
	GetByID(ctx context.Context, id int64) (model.Feed, error)
	GetByIDs(ctx context.Context, ids []int64) ([]model.Feed, error)
	FindByURL(ctx context.Context, url string) (*model.Feed, error)
	List(ctx context.Context, folderID *int64) ([]model.Feed, error)
	ListWithoutIcon(ctx context.Context) ([]model.Feed, error)
	Update(ctx context.Context, feed model.Feed) (model.Feed, error)
	// UpdateSortOrder 只更新单条订阅的拖动排序值（迁移 39），不碰标题/文件夹等其它列。
	UpdateSortOrder(ctx context.Context, id int64, sortOrder int64) error
	UpdateIconPath(ctx context.Context, id int64, iconPath string) error
	// UpdateIconBadgePath 只更新订阅图标右下角小徽标文件名（空串 = 清除徽标；迁移 89）。
	UpdateIconBadgePath(ctx context.Context, id int64, badgePath string) error
	// UpdateIconBadgeOverrides 只更新订阅级角标覆盖 JSON（nil = 清除覆盖，跟随全局；迁移 91）。
	UpdateIconBadgeOverrides(ctx context.Context, id int64, overrides *model.FeedIconBadgeOverrides) error
	// UpdatePluginBadges 只更新通用 FeedBadgeProvider 命中到该订阅的徽标键列表（空切片 = 清除；迁移 91）。
	UpdatePluginBadges(ctx context.Context, id int64, badgeKeys []string) error
	// UpdateBadgeStates 只更新动态徽标状态 JSON（空 map = 清除；迁移 92）。
	// 整列替换；与 MergePluginBadgeStates / UpdateSyncBadgeChangedAt 共用 feedBadgeStatesMu 串行保护。
	UpdateBadgeStates(ctx context.Context, id int64, states map[string]model.FeedBadgeState) error
	// MergePluginBadgeStates 在锁内重读当前 badge_states 后按 key 合并插件动态状态：保留全部
	// "sync:*" 宿主记录；用 pluginStates（键即 "<pluginId>:<badgeId>"）替换其余非 sync 键，
	// 不在本次集合内的旧插件键删除；Label/Description/Revision 三者全等且原 ChangedAt 非空时沿用旧
	// ChangedAt，否则写入传入的 now（UTC RFC3339Nano，由调用方生成）。合并结果与当前完全一致时不写库，
	// 返回 (nil, false, nil)；否则写库并返回合并后的新 map 与 changed=true。feed 不存在返回 (nil, false, nil)。
	MergePluginBadgeStates(ctx context.Context, id int64, pluginStates map[string]model.FeedBadgeState, now string) (map[string]model.FeedBadgeState, bool, error)
	// UpdateSyncBadgeChangedAt 在锁内只把 key（"sync:<pluginId>"）的 ChangedAt 补丁为 changedAt，
	// 保留该键其它字段（Label/Description/Revision）与其它所有键；feed 不存在或 key 为空时静默返回 nil。
	UpdateSyncBadgeChangedAt(ctx context.Context, id int64, key string, changedAt string) error
	UpdateErrorMessage(ctx context.Context, id int64, errorMessage *string) error
	// RecordRefreshFailure 连续失败计数 +1 并打上失败时间（22-4 退避用；SQL 里原子加，不怕并发轮）。
	RecordRefreshFailure(ctx context.Context, id int64, failedAt time.Time) error
	// ResetRefreshFailure 抓取成功一次就清零（22-4）。
	ResetRefreshFailure(ctx context.Context, id int64) error
	// RecordFeedFetched 记录一次真正发起过的抓取（迁移 41）：总是写 last_fetched_at；
	// success && changed → no_change_streak 清零；success && !changed → streak+1（封顶 6）；失败 → 写时间并把 streak 清零。
	RecordFeedFetched(ctx context.Context, id int64, fetchedAt time.Time, success bool, changed bool) error
	UpdateType(ctx context.Context, id int64, feedType string) error
	// UpdateProxyOverride 只写代理覆盖两列（迁移 26）：mode nil = 跟随文件夹链 → 全局。
	UpdateProxyOverride(ctx context.Context, id int64, mode *model.ProxyMode, cfg *model.ProxyOverrideConfig) error
	UpdateTypeByFolderID(ctx context.Context, folderID int64, feedType string) error
	Delete(ctx context.Context, id int64) error
	DeleteBatch(ctx context.Context, ids []int64) (int64, error)
	ClearAllIconPaths(ctx context.Context) (int64, error)
	ClearAllConditionalGet(ctx context.Context) (int64, error)
	UpdateSiteURL(ctx context.Context, id int64, siteURL string) error
	// GetStats 统计某订阅的条目概况（编辑订阅弹窗顶部统计条）：
	// 最新条目发布时间、近 28 天发布数、过去 4 周（旧→新）每 7 天发布数。
	// 口径只看 published_at（未读/已读不计入）；now 由调用方传入，便于测试固定时间边界。
	GetStats(ctx context.Context, feedID int64, now time.Time) (FeedStats, error)
}

// FeedStats 订阅统计的原始聚合结果（repository 层；服务层再换算日均）。
type FeedStats struct {
	// LatestEntryAt 最新一条有可解析 published_at 的条目时间；没有则为 nil。
	LatestEntryAt *time.Time
	// RecentCount 近 28 天窗口 [now-28d, now] 内的条目数。
	RecentCount int
	// WeeklyCounts 过去 4 周每周条数，索引 0 = 最旧一周 [now-28d, now-21d)，索引 3 = 最近一周 [now-7d, now]。
	WeeklyCounts [4]int
}

type feedRepository struct {
	db dbtx
}

func NewFeedRepository(db dbtx) FeedRepository {
	return &feedRepository{db: db}
}

func (r *feedRepository) Create(ctx context.Context, feed model.Feed) (model.Feed, error) {
	feed.ID = snowflake.NextID()
	now := time.Now().UTC()
	if feed.Type == "" {
		feed.Type = "article"
	}
	articleMode, legacyReaderMode := deriveArticleModeColumns(feed)
	// sort_order 取同文件夹最大值 +1，新订阅排到末尾（而不是恒为 0 挤到最前）。
	_, err := r.db.ExecContext(
		ctx,
		`INSERT INTO feeds (id, folder_id, title, url, site_url, description, summary_prompt_reminder, type, etag, last_modified, error_message, created_at, updated_at, source_type, mcp_config, sync_fields, article_mode, reader_mode, sort_order)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE((SELECT MAX(sort_order) + 1 FROM feeds WHERE folder_id IS ?), 0))`,
		feed.ID,
		nullableInt64(feed.FolderID),
		feed.Title,
		feed.URL,
		nullableString(feed.SiteURL),
		nullableString(feed.Description),
		nullableString(feed.SummaryPromptReminder),
		feed.Type,
		nullableString(feed.ETag),
		nullableString(feed.LastModified),
		nullableString(feed.ErrorMessage),
		formatTime(now),
		formatTime(now),
		feedSourceTypeOrDefault(feed),
		nullableString(feed.MCPConfig),
		encodeSyncFields(feed.SyncFields),
		nullableString(articleMode),
		nullableBool(legacyReaderMode),
		nullableInt64(feed.FolderID),
	)
	if err != nil {
		return model.Feed{}, fmt.Errorf("create feed: %w", err)
	}
	var sortOrder int
	if err := r.db.QueryRowContext(ctx, `SELECT sort_order FROM feeds WHERE id = ?`, feed.ID).Scan(&sortOrder); err != nil {
		return model.Feed{}, fmt.Errorf("read feed sort order: %w", err)
	}
	feed.SortOrder = sortOrder
	feed.ArticleMode = articleMode
	feed.ReaderMode = legacyReaderMode
	feed.CreatedAt = now
	feed.UpdatedAt = now
	return feed, nil
}

func (r *feedRepository) GetByID(ctx context.Context, id int64) (model.Feed, error) {
	row := r.db.QueryRowContext(ctx, `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, icon_badge_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, article_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, quality_auto_score, sync_fields, icon_badge_overrides, plugin_badges, badge_states FROM feeds WHERE id = ?`, id)
	return scanFeed(row)
}

func (r *feedRepository) GetByIDs(ctx context.Context, ids []int64) ([]model.Feed, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	placeholders := strings.Repeat("?,", len(ids)-1) + "?"
	args := make([]interface{}, len(ids))
	for i, id := range ids {
		args[i] = id
	}
	rows, err := r.db.QueryContext(ctx, `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, icon_badge_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, article_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, quality_auto_score, sync_fields, icon_badge_overrides, plugin_badges, badge_states FROM feeds WHERE id IN (`+placeholders+`)`, args...)
	if err != nil {
		return nil, fmt.Errorf("get feeds by ids: %w", err)
	}
	defer rows.Close()

	var feeds []model.Feed
	for rows.Next() {
		feed, err := scanFeed(rows)
		if err != nil {
			return nil, err
		}
		feeds = append(feeds, feed)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate feeds: %w", err)
	}
	return feeds, nil
}

func (r *feedRepository) FindByURL(ctx context.Context, url string) (*model.Feed, error) {
	row := r.db.QueryRowContext(ctx, `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, icon_badge_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, article_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, quality_auto_score, sync_fields, icon_badge_overrides, plugin_badges, badge_states FROM feeds WHERE url = ?`, url)
	feed, err := scanFeed(row)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("find feed: %w", err)
	}
	return &feed, nil
}

func (r *feedRepository) List(ctx context.Context, folderID *int64) ([]model.Feed, error) {
	query := `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, icon_badge_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, article_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, quality_auto_score, sync_fields, icon_badge_overrides, plugin_badges, badge_states FROM feeds ORDER BY sort_order, title`
	args := []interface{}{}
	if folderID != nil {
		query = `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, icon_badge_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, article_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, quality_auto_score, sync_fields, icon_badge_overrides, plugin_badges, badge_states FROM feeds WHERE folder_id = ? ORDER BY sort_order, title`
		args = append(args, *folderID)
	}
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list feeds: %w", err)
	}
	defer rows.Close()

	var feeds []model.Feed
	for rows.Next() {
		feed, err := scanFeed(rows)
		if err != nil {
			return nil, err
		}
		feeds = append(feeds, feed)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate feeds: %w", err)
	}

	return feeds, nil
}

func (r *feedRepository) ListWithoutIcon(ctx context.Context) ([]model.Feed, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, icon_badge_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, article_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, quality_auto_score, sync_fields, icon_badge_overrides, plugin_badges, badge_states FROM feeds WHERE icon_path IS NULL OR icon_path = ''`)
	if err != nil {
		return nil, fmt.Errorf("list feeds without icon: %w", err)
	}
	defer rows.Close()

	var feeds []model.Feed
	for rows.Next() {
		feed, err := scanFeed(rows)
		if err != nil {
			return nil, err
		}
		feeds = append(feeds, feed)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate feeds: %w", err)
	}

	return feeds, nil
}

func (r *feedRepository) Update(ctx context.Context, feed model.Feed) (model.Feed, error) {
	now := time.Now().UTC()
	articleMode, legacyReaderMode := deriveArticleModeColumns(feed)
	proxyConfig, err := marshalProxyConfig(feed.ProxyConfig)
	if err != nil {
		return model.Feed{}, fmt.Errorf("marshal feed proxy config: %w", err)
	}
	_, err = r.db.ExecContext(
		ctx,
		`UPDATE feeds SET folder_id = ?, title = ?, url = ?, site_url = ?, description = ?, summary_prompt_reminder = ?, auto_translate = ?, auto_summary = ?, reader_mode = ?, article_mode = ?, proxy_mode = ?, proxy_config = ?, etag = ?, last_modified = ?, error_message = ?, source_type = COALESCE(NULLIF(?, ''), source_type), mcp_config = COALESCE(?, mcp_config), sync_fields = COALESCE(?, sync_fields), quality_auto_score = ?, updated_at = ? WHERE id = ?`,
		nullableInt64(feed.FolderID),
		feed.Title,
		feed.URL,
		nullableString(feed.SiteURL),
		nullableString(feed.Description),
		nullableString(feed.SummaryPromptReminder),
		nullableBool(feed.AutoTranslate),
		nullableBool(feed.AutoSummary),
		nullableBool(legacyReaderMode),
		nullableString(articleMode),
		nullableProxyMode(feed.ProxyMode),
		proxyConfig,
		nullableString(feed.ETag),
		nullableString(feed.LastModified),
		nullableString(feed.ErrorMessage),
		feedSourceType(feed),
		nullableString(feed.MCPConfig),
		encodeSyncFields(feed.SyncFields),
		nullableBool(feed.QualityAutoScore),
		formatTime(now),
		feed.ID,
	)
	if err != nil {
		return model.Feed{}, fmt.Errorf("update feed: %w", err)
	}
	feed.UpdatedAt = now
	return feed, nil
}

// UpdateSortOrder 只更新单条订阅的拖动排序值（迁移 39）。
func (r *feedRepository) UpdateSortOrder(ctx context.Context, id int64, sortOrder int64) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET sort_order = ?, updated_at = ? WHERE id = ?`,
		sortOrder,
		formatTime(time.Now()),
		id,
	)
	if err != nil {
		return fmt.Errorf("update feed sort order: %w", err)
	}
	return nil
}

// UpdateProxyOverride 只写代理覆盖两列（订阅级）：mode nil = 跟随上级，config nil = 用全局那套。
func (r *feedRepository) UpdateProxyOverride(ctx context.Context, id int64, mode *model.ProxyMode, cfg *model.ProxyOverrideConfig) error {
	proxyConfig, err := marshalProxyConfig(cfg)
	if err != nil {
		return fmt.Errorf("marshal feed proxy config: %w", err)
	}
	_, err = r.db.ExecContext(
		ctx,
		`UPDATE feeds SET proxy_mode = ?, proxy_config = ?, updated_at = ? WHERE id = ?`,
		nullableProxyMode(mode),
		proxyConfig,
		formatTime(time.Now()),
		id,
	)
	return err
}

func (r *feedRepository) UpdateIconPath(ctx context.Context, id int64, iconPath string) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET icon_path = ?, updated_at = ? WHERE id = ?`,
		iconPath,
		formatTime(time.Now()),
		id,
	)
	return err
}

// UpdateIconBadgePath 只更新订阅图标右下角小徽标文件名；空串写 NULL 清除徽标。
func (r *feedRepository) UpdateIconBadgePath(ctx context.Context, id int64, badgePath string) error {
	var value interface{}
	if badgePath != "" {
		value = badgePath
	}
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET icon_badge_path = ?, updated_at = ? WHERE id = ?`,
		value,
		formatTime(time.Now()),
		id,
	)
	return err
}

// UpdateIconBadgeOverrides 只写订阅级角标覆盖列（迁移 91）；nil 写 NULL 清除覆盖。
func (r *feedRepository) UpdateIconBadgeOverrides(ctx context.Context, id int64, overrides *model.FeedIconBadgeOverrides) error {
	normalized := overrides.Normalize()
	var raw interface{}
	if normalized != nil {
		payload, err := json.Marshal(normalized)
		if err != nil {
			return fmt.Errorf("marshal icon badge overrides: %w", err)
		}
		raw = string(payload)
	}
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET icon_badge_overrides = ?, updated_at = ? WHERE id = ?`,
		raw,
		formatTime(time.Now()),
		id,
	)
	if err != nil {
		return fmt.Errorf("update icon badge overrides: %w", err)
	}
	return nil
}

// UpdatePluginBadges 只写通用插件徽标键列表列（迁移 91）；空列表写 NULL 清除。
func (r *feedRepository) UpdatePluginBadges(ctx context.Context, id int64, badgeKeys []string) error {
	var raw interface{}
	if len(badgeKeys) > 0 {
		clean := make([]string, 0, len(badgeKeys))
		seen := make(map[string]struct{}, len(badgeKeys))
		for _, key := range badgeKeys {
			if key == "" {
				continue
			}
			if _, dup := seen[key]; dup {
				continue
			}
			seen[key] = struct{}{}
			clean = append(clean, key)
		}
		if len(clean) > 0 {
			payload, err := json.Marshal(clean)
			if err != nil {
				return fmt.Errorf("marshal plugin badges: %w", err)
			}
			raw = string(payload)
		}
	}
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET plugin_badges = ?, updated_at = ? WHERE id = ?`,
		raw,
		formatTime(time.Now()),
		id,
	)
	if err != nil {
		return fmt.Errorf("update plugin badges: %w", err)
	}
	return nil
}

// UpdateBadgeStates 只写动态徽标状态列（迁移 92）；空 map 写 NULL 清除。
// 整列替换，与按 key 合并/补丁的两条路径共用 feedBadgeStatesMu，避免读改写之间互相覆盖。
func (r *feedRepository) UpdateBadgeStates(ctx context.Context, id int64, states map[string]model.FeedBadgeState) error {
	feedBadgeStatesMu.Lock()
	defer feedBadgeStatesMu.Unlock()
	return r.writeBadgeStatesLocked(ctx, id, states)
}

// readBadgeStatesLocked 读取当前 badge_states 列。调用方必须已持有 feedBadgeStatesMu。
// 返回值 exists=false 表示 feed 不存在（sql.ErrNoRows），调用方按无变化/静默处理。
func (r *feedRepository) readBadgeStatesLocked(ctx context.Context, id int64) (states map[string]model.FeedBadgeState, exists bool, err error) {
	var raw sql.NullString
	if err := r.db.QueryRowContext(ctx, `SELECT badge_states FROM feeds WHERE id = ?`, id).Scan(&raw); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, false, nil
		}
		return nil, false, err
	}
	if !raw.Valid || strings.TrimSpace(raw.String) == "" {
		return map[string]model.FeedBadgeState{}, true, nil
	}
	states = make(map[string]model.FeedBadgeState)
	if err := json.Unmarshal([]byte(raw.String), &states); err != nil {
		return nil, true, fmt.Errorf("unmarshal badge states: %w", err)
	}
	return states, true, nil
}

// writeBadgeStatesLocked 清洗空 key、空 map 写 NULL 后整列写回。调用方必须已持有 feedBadgeStatesMu。
func (r *feedRepository) writeBadgeStatesLocked(ctx context.Context, id int64, states map[string]model.FeedBadgeState) error {
	clean := make(map[string]model.FeedBadgeState, len(states))
	for key, state := range states {
		if strings.TrimSpace(key) == "" {
			continue
		}
		clean[key] = state
	}
	var raw interface{}
	if len(clean) > 0 {
		payload, err := json.Marshal(clean)
		if err != nil {
			return fmt.Errorf("marshal badge states: %w", err)
		}
		raw = string(payload)
	}
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET badge_states = ?, updated_at = ? WHERE id = ?`,
		raw,
		formatTime(time.Now()),
		id,
	)
	if err != nil {
		return fmt.Errorf("update badge states: %w", err)
	}
	return nil
}

// badgeStatesEqual 比较两份动态徽标状态；nil 与空 map 等价。
func badgeStatesEqual(a, b map[string]model.FeedBadgeState) bool {
	if len(a) != len(b) {
		return false
	}
	for key, av := range a {
		bv, ok := b[key]
		if !ok || av != bv {
			return false
		}
	}
	return true
}

// MergePluginBadgeStates 按 key 合并插件动态状态（见接口注释）。
func (r *feedRepository) MergePluginBadgeStates(ctx context.Context, id int64, pluginStates map[string]model.FeedBadgeState, now string) (map[string]model.FeedBadgeState, bool, error) {
	feedBadgeStatesMu.Lock()
	defer feedBadgeStatesMu.Unlock()
	current, exists, err := r.readBadgeStatesLocked(ctx, id)
	if err != nil || !exists {
		return nil, false, err
	}
	merged := make(map[string]model.FeedBadgeState, len(current)+len(pluginStates))
	// 保留宿主同步源维护的全部 "sync:*" 记录。
	for key, state := range current {
		if strings.HasPrefix(key, "sync:") {
			merged[key] = state
		}
	}
	for key, state := range pluginStates {
		if strings.TrimSpace(key) == "" || strings.HasPrefix(key, "sync:") {
			// 空 key 不落库；"sync:*" 由宿主同步源维护，插件结果不得覆盖。
			continue
		}
		mergedState := model.FeedBadgeState{
			Label:       state.Label,
			Description: state.Description,
			Revision:    state.Revision,
			ChangedAt:   now,
		}
		// 内容/版本三者全等且原 ChangedAt 非空：沿用旧变化时间，不刷新置顶。
		if prev, hadPrev := current[key]; hadPrev && prev.ChangedAt != "" &&
			prev.Label == state.Label && prev.Description == state.Description && prev.Revision == state.Revision {
			mergedState.ChangedAt = prev.ChangedAt
		}
		merged[key] = mergedState
	}
	if badgeStatesEqual(current, merged) {
		return current, false, nil
	}
	if err := r.writeBadgeStatesLocked(ctx, id, merged); err != nil {
		return nil, false, err
	}
	return merged, true, nil
}

// UpdateSyncBadgeChangedAt 补丁单个 "sync:<pluginId>" 键的 ChangedAt（见接口注释）。
func (r *feedRepository) UpdateSyncBadgeChangedAt(ctx context.Context, id int64, key string, changedAt string) error {
	key = strings.TrimSpace(key)
	if key == "" {
		return nil
	}
	feedBadgeStatesMu.Lock()
	defer feedBadgeStatesMu.Unlock()
	current, exists, err := r.readBadgeStatesLocked(ctx, id)
	if err != nil || !exists {
		return err
	}
	state, ok := current[key]
	if ok && state.ChangedAt == changedAt {
		return nil
	}
	state.ChangedAt = changedAt
	current[key] = state
	return r.writeBadgeStatesLocked(ctx, id, current)
}

func (r *feedRepository) UpdateSiteURL(ctx context.Context, id int64, siteURL string) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET site_url = ?, updated_at = ? WHERE id = ?`,
		siteURL,
		formatTime(time.Now()),
		id,
	)
	return err
}

func (r *feedRepository) UpdateErrorMessage(ctx context.Context, id int64, errorMessage *string) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET error_message = ?, updated_at = ? WHERE id = ?`,
		nullableString(errorMessage),
		formatTime(time.Now()),
		id,
	)
	return err
}

func (r *feedRepository) RecordRefreshFailure(ctx context.Context, id int64, failedAt time.Time) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET refresh_fail_count = refresh_fail_count + 1, refresh_last_fail_at = ? WHERE id = ?`,
		formatTime(failedAt.UTC()),
		id,
	)
	return err
}

func (r *feedRepository) ResetRefreshFailure(ctx context.Context, id int64) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET refresh_fail_count = 0, refresh_last_fail_at = NULL WHERE id = ?`,
		id,
	)
	return err
}

// RecordFeedFetched 记录一次真正发起过的抓取（迁移 41）。
// 不改 updated_at：仅因后台抓取而刷新源的「更新时间」会让前端误判源有更新。
func (r *feedRepository) RecordFeedFetched(ctx context.Context, id int64, fetchedAt time.Time, success bool, changed bool) error {
	set := `last_fetched_at = ?`
	switch {
	case success && changed:
		set += `, no_change_streak = 0`
	case success && !changed:
		// 封顶到 6（effectiveRefreshInterval 里再 clamp 到 2 位移，即最多放大到 4 倍），避免长期稳定源该计数无限增长。
		set += `, no_change_streak = MIN(no_change_streak + 1, 6)`
	default:
		// 失败：本次并非「抓到但无变化」，不计入降频，反而清零 streak，
		// 让该源回到全局间隔重试（由 22-4 失败退避单独治理），
		// 否则此前稳定(streak>0)的源一次失败后会被到期门按 2^streak×全局 长时跳过（最高 24h）。
		set += `, no_change_streak = 0`
	}
	_, err := r.db.ExecContext(ctx, `UPDATE feeds SET `+set+` WHERE id = ?`, formatTime(fetchedAt.UTC()), id)
	return err
}

func (r *feedRepository) UpdateType(ctx context.Context, id int64, feedType string) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET type = ?, updated_at = ? WHERE id = ?`,
		feedType,
		formatTime(time.Now()),
		id,
	)
	return err
}

func (r *feedRepository) UpdateTypeByFolderID(ctx context.Context, folderID int64, feedType string) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE feeds SET type = ?, updated_at = ? WHERE folder_id = ?`,
		feedType,
		formatTime(time.Now()),
		folderID,
	)
	return err
}

// GetStats 统计订阅条目（编辑订阅弹窗统计条）。
// published_at 存的是 RFC3339 UTC 文本，SQLite 的 julianday() 能解析但会把小数秒截到毫秒；
// 所以先按放宽 1 秒的 SQL 窗口捞候选（避免边界毫秒级误差），再用 Go 统一解析做精确窗口判定与分桶。
// 未来时间（> now）与无法解析的 published_at 不计入统计。
func (r *feedRepository) GetStats(ctx context.Context, feedID int64, now time.Time) (FeedStats, error) {
	now = now.UTC()
	windowStart := now.Add(-28 * 24 * time.Hour)
	var stats FeedStats

	// 最新条目：按 julianday 排序取最大；没有可解析时间返回 nil。
	var latestRaw sql.NullString
	err := r.db.QueryRowContext(
		ctx,
		`SELECT published_at FROM entries
		 WHERE feed_id = ? AND published_at IS NOT NULL AND published_at != ''
		   AND julianday(published_at) IS NOT NULL
		 ORDER BY julianday(published_at) DESC, id DESC
		 LIMIT 1`,
		feedID,
	).Scan(&latestRaw)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return FeedStats{}, fmt.Errorf("query latest entry: %w", err)
	}
	if latestRaw.Valid {
		if parsed, parseErr := parseTime(latestRaw.String); parseErr == nil {
			ts := parsed.UTC()
			stats.LatestEntryAt = &ts
		}
	}

	// 近 28 天候选：SQL 侧先用放宽 1 秒的 julianday 下界过滤，避免全表扫描。
	rows, err := r.db.QueryContext(
		ctx,
		`SELECT published_at FROM entries
		 WHERE feed_id = ? AND published_at IS NOT NULL AND published_at != ''
		   AND julianday(published_at) >= julianday(?)`,
		feedID,
		formatTime(windowStart.Add(-time.Second)),
	)
	if err != nil {
		return FeedStats{}, fmt.Errorf("query feed stats entries: %w", err)
	}
	defer rows.Close()

	for rows.Next() {
		var raw string
		if scanErr := rows.Scan(&raw); scanErr != nil {
			return FeedStats{}, fmt.Errorf("scan feed stats entry: %w", scanErr)
		}
		published, parseErr := parseTime(raw)
		if parseErr != nil {
			continue
		}
		ts := published.UTC()
		if ts.After(now) || ts.Before(windowStart) {
			continue
		}
		stats.RecentCount++
		// 周桶：从最旧到最新。边界采用左闭右开，仅最后一桶包含 now（ts == now 归本周）；
		// 这样恰好落在分界点的条目只算一次。
		switch {
		case ts.Before(now.Add(-21 * 24 * time.Hour)):
			stats.WeeklyCounts[0]++
		case ts.Before(now.Add(-14 * 24 * time.Hour)):
			stats.WeeklyCounts[1]++
		case ts.Before(now.Add(-7 * 24 * time.Hour)):
			stats.WeeklyCounts[2]++
		default:
			stats.WeeklyCounts[3]++
		}
	}
	if err := rows.Err(); err != nil {
		return FeedStats{}, fmt.Errorf("iterate feed stats entries: %w", err)
	}
	return stats, nil
}

func (r *feedRepository) Delete(ctx context.Context, id int64) error {
	tx, err := beginTx(ctx, r.db)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	if _, err := tx.ExecContext(ctx, `DELETE FROM feeds WHERE id = ?`, id); err != nil {
		return fmt.Errorf("delete feed: %w", err)
	}
	if err := recountAllTags(ctx, tx); err != nil {
		return err
	}
	return tx.Commit()
}

func (r *feedRepository) DeleteBatch(ctx context.Context, ids []int64) (int64, error) {
	if len(ids) == 0 {
		return 0, nil
	}
	// Build placeholder string: ?,?,?...
	placeholders := strings.Repeat("?,", len(ids)-1) + "?"
	args := make([]interface{}, len(ids))
	for i, id := range ids {
		args[i] = id
	}
	tx, err := beginTx(ctx, r.db)
	if err != nil {
		return 0, err
	}
	defer func() { _ = tx.Rollback() }()
	result, err := tx.ExecContext(ctx, `DELETE FROM feeds WHERE id IN (`+placeholders+`)`, args...)
	if err != nil {
		return 0, fmt.Errorf("delete feeds batch: %w", err)
	}
	if err := recountAllTags(ctx, tx); err != nil {
		return 0, err
	}
	affected, err := result.RowsAffected()
	if err != nil {
		return 0, err
	}
	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("commit delete feeds batch: %w", err)
	}
	return affected, nil
}

func (r *feedRepository) ClearAllIconPaths(ctx context.Context) (int64, error) {
	result, err := r.db.ExecContext(ctx, `UPDATE feeds SET icon_path = NULL, icon_badge_path = NULL, updated_at = ? WHERE icon_path IS NOT NULL OR icon_badge_path IS NOT NULL`, formatTime(time.Now()))
	if err != nil {
		return 0, fmt.Errorf("clear icon paths: %w", err)
	}
	return result.RowsAffected()
}

func (r *feedRepository) ClearAllConditionalGet(ctx context.Context) (int64, error) {
	result, err := r.db.ExecContext(ctx, `UPDATE feeds SET etag = NULL, last_modified = NULL, updated_at = ? WHERE etag IS NOT NULL OR last_modified IS NOT NULL`, formatTime(time.Now()))
	if err != nil {
		return 0, fmt.Errorf("clear conditional get: %w", err)
	}
	return result.RowsAffected()
}

// feedSourceTypeOrDefault 新建行时用：空串落成 rss（列本身 NOT NULL DEFAULT 'rss'，不能显式写 NULL）。
func feedSourceTypeOrDefault(feed model.Feed) interface{} {
	if feed.SourceType == "" {
		return model.FeedSourceRSS
	}
	return feed.SourceType
}

// feedSourceType 更新行时用：空串返回 nil，配合 SQL 里的 COALESCE 保持原值 ——
// 避免老调用方（改名 / 改分类）构造的 Feed 把 MCP 订阅写回 rss。
func feedSourceType(feed model.Feed) interface{} {
	if feed.SourceType == "" {
		return nil
	}
	return feed.SourceType
}

// deriveArticleModeColumns 统一两列写入口径：ArticleMode 为准，旧 ReaderMode 作为兼容回退；
// 返回的 legacy 值保持 reader => true，rss/site => false，跟随全局 => nil。
func deriveArticleModeColumns(feed model.Feed) (*string, *bool) {
	mode := feed.ArticleMode
	if mode == nil && feed.ReaderMode != nil {
		derived := model.ArticleModeRSS
		if *feed.ReaderMode {
			derived = model.ArticleModeReader
		}
		mode = &derived
	}
	if mode == nil {
		return nil, nil
	}
	legacy := *mode == model.ArticleModeReader
	return mode, &legacy
}

func scanFeed(scanner interface {
	Scan(dest ...interface{}) error
}) (model.Feed, error) {
	var feed model.Feed
	var folderID sql.NullInt64
	var siteURL sql.NullString
	var description sql.NullString
	var summaryPromptReminder sql.NullString
	var iconPath sql.NullString
	var iconBadgePath sql.NullString
	var feedType sql.NullString
	var etag sql.NullString
	var lastModified sql.NullString
	var errorMessage sql.NullString
	var createdAt string
	var updatedAt string
	var autoTranslate sql.NullBool
	var autoSummary sql.NullBool
	var readerMode sql.NullBool
	var articleMode sql.NullString
	var proxyMode sql.NullInt64
	var proxyConfig sql.NullString
	var refreshFailCount int
	var refreshLastFailAt sql.NullString
	var sourceType sql.NullString
	var mcpConfig sql.NullString
	var lastFetchedAt sql.NullString
	var noChangeStreak int
	var qualityAutoScore sql.NullBool
	var syncFields sql.NullString
	var iconBadgeOverrides sql.NullString
	var pluginBadges sql.NullString
	var badgeStates sql.NullString
	if err := scanner.Scan(
		&feed.ID,
		&folderID,
		&feed.Title,
		&feed.URL,
		&siteURL,
		&description,
		&summaryPromptReminder,
		&iconPath,
		&iconBadgePath,
		&feedType,
		&etag,
		&lastModified,
		&errorMessage,
		&createdAt,
		&updatedAt,
		&autoTranslate,
		&autoSummary,
		&readerMode,
		&articleMode,
		&proxyMode,
		&proxyConfig,
		&refreshFailCount,
		&refreshLastFailAt,
		&sourceType,
		&mcpConfig,
		&feed.SortOrder,
		&lastFetchedAt,
		&noChangeStreak,
		&qualityAutoScore,
		&syncFields,
		&iconBadgeOverrides,
		&pluginBadges,
		&badgeStates,
	); err != nil {
		return model.Feed{}, err
	}
	if folderID.Valid {
		feed.FolderID = &folderID.Int64
	}
	if siteURL.Valid {
		feed.SiteURL = &siteURL.String
	}
	if description.Valid {
		feed.Description = &description.String
	}
	if summaryPromptReminder.Valid {
		feed.SummaryPromptReminder = &summaryPromptReminder.String
	}
	if iconPath.Valid {
		feed.IconPath = &iconPath.String
	}
	if iconBadgePath.Valid {
		feed.IconBadgePath = &iconBadgePath.String
	}
	if iconBadgeOverrides.Valid && strings.TrimSpace(iconBadgeOverrides.String) != "" {
		var ov model.FeedIconBadgeOverrides
		if err := json.Unmarshal([]byte(iconBadgeOverrides.String), &ov); err == nil {
			if normalized := ov.Normalize(); normalized != nil {
				feed.IconBadgeOverrides = normalized
			}
		}
	}
	if pluginBadges.Valid && strings.TrimSpace(pluginBadges.String) != "" {
		var keys []string
		if err := json.Unmarshal([]byte(pluginBadges.String), &keys); err == nil && len(keys) > 0 {
			feed.PluginBadges = keys
		}
	}
	if badgeStates.Valid && strings.TrimSpace(badgeStates.String) != "" {
		var states map[string]model.FeedBadgeState
		if err := json.Unmarshal([]byte(badgeStates.String), &states); err == nil && len(states) > 0 {
			feed.BadgeStates = states
		}
	}
	if feedType.Valid {
		feed.Type = feedType.String
	} else {
		feed.Type = "article"
	}
	if etag.Valid {
		feed.ETag = &etag.String
	}
	if lastModified.Valid {
		feed.LastModified = &lastModified.String
	}
	if errorMessage.Valid {
		feed.ErrorMessage = &errorMessage.String
	}
	if autoTranslate.Valid {
		value := autoTranslate.Bool
		feed.AutoTranslate = &value
	}
	if autoSummary.Valid {
		value := autoSummary.Bool
		feed.AutoSummary = &value
	}
	if articleMode.Valid && model.IsValidArticleMode(articleMode.String) {
		value := articleMode.String
		feed.ArticleMode = &value
		legacy := value == model.ArticleModeReader
		feed.ReaderMode = &legacy
	} else if readerMode.Valid {
		mode := model.ArticleModeRSS
		if readerMode.Bool {
			mode = model.ArticleModeReader
		}
		feed.ArticleMode = &mode
		value := readerMode.Bool
		feed.ReaderMode = &value
	}
	feed.ProxyMode = parseProxyMode(proxyMode)
	feed.ProxyConfig = parseProxyConfig(proxyConfig)
	feed.RefreshFailCount = refreshFailCount
	if refreshLastFailAt.Valid {
		feed.RefreshLastFailAt = parseTimePtr(refreshLastFailAt.String)
	}
	if sourceType.Valid && sourceType.String != "" {
		feed.SourceType = sourceType.String
	} else {
		// 老行（迁移前建的）没有值 —— 语义就是 rss
		feed.SourceType = model.FeedSourceRSS
	}
	if mcpConfig.Valid {
		feed.MCPConfig = &mcpConfig.String
	}
	if lastFetchedAt.Valid {
		feed.LastFetchedAt = parseTimePtr(lastFetchedAt.String)
	}
	feed.NoChangeStreak = noChangeStreak
	if qualityAutoScore.Valid {
		value := qualityAutoScore.Bool
		feed.QualityAutoScore = &value
	}
	feed.SyncFields = decodeSyncFields(syncFields)
	var err error
	feed.CreatedAt, err = parseTime(createdAt)
	if err != nil {
		return model.Feed{}, fmt.Errorf("parse feed created_at: %w", err)
	}
	feed.UpdatedAt, err = parseTime(updatedAt)
	if err != nil {
		return model.Feed{}, fmt.Errorf("parse feed updated_at: %w", err)
	}
	return feed, nil
}

// encodeSyncFields 把额外字段 map 序列化成 JSON 字符串落库；空 map / nil ⇒ NULL（读回 nil）。
func encodeSyncFields(fields map[string]string) sql.NullString {
	if len(fields) == 0 {
		return sql.NullString{}
	}
	b, err := json.Marshal(fields)
	if err != nil {
		return sql.NullString{}
	}
	return sql.NullString{String: string(b), Valid: true}
}

// decodeSyncFields 读回 sync_fields：空 / 坏 JSON 安全回落 nil，不抛错（坏数据不该让整个订阅列表 500）。
func decodeSyncFields(raw sql.NullString) map[string]string {
	if !raw.Valid || strings.TrimSpace(raw.String) == "" {
		return nil
	}
	var fields map[string]string
	if err := json.Unmarshal([]byte(raw.String), &fields); err != nil {
		return nil
	}
	return fields
}
