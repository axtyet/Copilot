//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package repository

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/pkg/snowflake"
)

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
	// sort_order 取同文件夹最大值 +1，新订阅排到末尾（而不是恒为 0 挤到最前）。
	_, err := r.db.ExecContext(
		ctx,
		`INSERT INTO feeds (id, folder_id, title, url, site_url, description, summary_prompt_reminder, type, etag, last_modified, error_message, created_at, updated_at, source_type, mcp_config, sync_fields, is_r18, sort_order)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE((SELECT MAX(sort_order) + 1 FROM feeds WHERE folder_id IS ?), 0))`,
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
		boolToInt(feed.IsR18),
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
	feed.CreatedAt = now
	feed.UpdatedAt = now
	return feed, nil
}

func (r *feedRepository) GetByID(ctx context.Context, id int64) (model.Feed, error) {
	row := r.db.QueryRowContext(ctx, `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, is_r18, quality_auto_score, sync_fields FROM feeds WHERE id = ?`, id)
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
	rows, err := r.db.QueryContext(ctx, `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, is_r18, quality_auto_score, sync_fields FROM feeds WHERE id IN (`+placeholders+`)`, args...)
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
	row := r.db.QueryRowContext(ctx, `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, is_r18, quality_auto_score, sync_fields FROM feeds WHERE url = ?`, url)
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
	query := `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, is_r18, quality_auto_score, sync_fields FROM feeds ORDER BY sort_order, title`
	args := []interface{}{}
	if folderID != nil {
		query = `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, is_r18, quality_auto_score, sync_fields FROM feeds WHERE folder_id = ? ORDER BY sort_order, title`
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
	rows, err := r.db.QueryContext(ctx, `SELECT id, folder_id, title, url, site_url, description, summary_prompt_reminder, icon_path, type, etag, last_modified, error_message, created_at, updated_at, auto_translate, auto_summary, reader_mode, proxy_mode, proxy_config, refresh_fail_count, refresh_last_fail_at, source_type, mcp_config, sort_order, last_fetched_at, no_change_streak, is_r18, quality_auto_score, sync_fields FROM feeds WHERE icon_path IS NULL OR icon_path = ''`)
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
	proxyConfig, err := marshalProxyConfig(feed.ProxyConfig)
	if err != nil {
		return model.Feed{}, fmt.Errorf("marshal feed proxy config: %w", err)
	}
	_, err = r.db.ExecContext(
		ctx,
		`UPDATE feeds SET folder_id = ?, title = ?, url = ?, site_url = ?, description = ?, summary_prompt_reminder = ?, auto_translate = ?, auto_summary = ?, reader_mode = ?, proxy_mode = ?, proxy_config = ?, etag = ?, last_modified = ?, error_message = ?, source_type = COALESCE(NULLIF(?, ''), source_type), mcp_config = COALESCE(?, mcp_config), sync_fields = COALESCE(?, sync_fields), is_r18 = ?, quality_auto_score = ?, updated_at = ? WHERE id = ?`,
		nullableInt64(feed.FolderID),
		feed.Title,
		feed.URL,
		nullableString(feed.SiteURL),
		nullableString(feed.Description),
		nullableString(feed.SummaryPromptReminder),
		nullableBool(feed.AutoTranslate),
		nullableBool(feed.AutoSummary),
		nullableBool(feed.ReaderMode),
		nullableProxyMode(feed.ProxyMode),
		proxyConfig,
		nullableString(feed.ETag),
		nullableString(feed.LastModified),
		nullableString(feed.ErrorMessage),
		feedSourceType(feed),
		nullableString(feed.MCPConfig),
		encodeSyncFields(feed.SyncFields),
		boolToInt(feed.IsR18),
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
	if _, err := r.db.ExecContext(ctx, `DELETE FROM feeds WHERE id = ?`, id); err != nil {
		return fmt.Errorf("delete feed: %w", err)
	}
	return nil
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
	result, err := r.db.ExecContext(ctx, `DELETE FROM feeds WHERE id IN (`+placeholders+`)`, args...)
	if err != nil {
		return 0, fmt.Errorf("delete feeds batch: %w", err)
	}
	return result.RowsAffected()
}

func (r *feedRepository) ClearAllIconPaths(ctx context.Context) (int64, error) {
	result, err := r.db.ExecContext(ctx, `UPDATE feeds SET icon_path = NULL, updated_at = ? WHERE icon_path IS NOT NULL`, formatTime(time.Now()))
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

func scanFeed(scanner interface {
	Scan(dest ...interface{}) error
}) (model.Feed, error) {
	var feed model.Feed
	var folderID sql.NullInt64
	var siteURL sql.NullString
	var description sql.NullString
	var summaryPromptReminder sql.NullString
	var iconPath sql.NullString
	var feedType sql.NullString
	var etag sql.NullString
	var lastModified sql.NullString
	var errorMessage sql.NullString
	var createdAt string
	var updatedAt string
	var autoTranslate sql.NullBool
	var autoSummary sql.NullBool
	var readerMode sql.NullBool
	var proxyMode sql.NullInt64
	var proxyConfig sql.NullString
	var refreshFailCount int
	var refreshLastFailAt sql.NullString
	var sourceType sql.NullString
	var mcpConfig sql.NullString
	var lastFetchedAt sql.NullString
	var noChangeStreak int
	var isR18 int
	var qualityAutoScore sql.NullBool
	var syncFields sql.NullString
	if err := scanner.Scan(
		&feed.ID,
		&folderID,
		&feed.Title,
		&feed.URL,
		&siteURL,
		&description,
		&summaryPromptReminder,
		&iconPath,
		&feedType,
		&etag,
		&lastModified,
		&errorMessage,
		&createdAt,
		&updatedAt,
		&autoTranslate,
		&autoSummary,
		&readerMode,
		&proxyMode,
		&proxyConfig,
		&refreshFailCount,
		&refreshLastFailAt,
		&sourceType,
		&mcpConfig,
		&feed.SortOrder,
		&lastFetchedAt,
		&noChangeStreak,
		&isR18,
		&qualityAutoScore,
		&syncFields,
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
	if readerMode.Valid {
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
	feed.IsR18 = isR18 != 0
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
