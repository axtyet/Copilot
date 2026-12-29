package repository

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
)

// 同步源（sync.source）持久化（迁移 81）：
//   - plugin_sync_state：每个插件一份游标与最近一次同步状态；
//   - plugin_sync_feeds：远端 feed key ↔ 本地 feed 映射（一个本地 feed 只能属于一个同步源）；
//   - plugin_sync_entries：远端 entry key ↔ 本地 entry 映射（与发布者插件绑定，不靠 URL 认条目）；
//   - plugin_sync_outbox：用户显式状态变更的待回写队列（已读/未读、星标/取消星标）。

// PluginSyncState 同步源游标与状态（字符串时间统一 RFC3339 UTC，空串 = 未知）。
type PluginSyncState struct {
	PluginID      string
	Cursor        string
	LastSyncAt    string
	LastAttemptAt string
	LastError     string
	LastWarning   string
	UpdatedAt     string
	// LastFeedsSyncAt / LastFeedsError 轻量订阅元数据同步（op=feeds）的独立状态：
	// 只记录最近一次成功时间与最近一次失败原因，与整轮 pull 的 LastSyncAt/LastError 互不覆盖。
	LastFeedsSyncAt string
	LastFeedsError  string
}

// PluginSyncFeedLink 远端 feed ↔ 本地 feed 映射。
type PluginSyncFeedLink struct {
	PluginID      string
	RemoteFeedKey string
	FeedID        int64
	CreatedAt     string
}

// PluginSyncDetachedFeed 已从同步源脱离的本地订阅（转换为本地 RSS 的 durable exclusion）。
// 对账时按 (PluginID, RemoteFeedKey) 忽略同 key，按 FeedID 阻止同 URL 接管与远端缺失删除；
// feed 删除时随外键级联清理。
type PluginSyncDetachedFeed struct {
	PluginID      string
	RemoteFeedKey string
	FeedID        int64
	DetachedAt    string
}

// ErrSyncFeedNotManaged 本地订阅当前没有同步源托管映射（或已不是插件托管状态）。
var ErrSyncFeedNotManaged = errors.New("feed is not managed by sync source")

// ErrSyncFeedOwnershipMismatch 本地订阅由其它同步源插件托管，调用方无权脱离。
var ErrSyncFeedOwnershipMismatch = errors.New("feed is managed by another plugin")

// PluginSyncEntryLink 远端 entry ↔ 本地 entry 映射。同一本地 entry 可被同一插件多个远端 key 映射
// （通用多对一，不写死同步源特例）；RemoteRead/RemoteStarred 是该别名最近一次已知的远端状态。
type PluginSyncEntryLink struct {
	PluginID       string
	RemoteEntryKey string
	EntryID        int64
	FeedID         int64
	CreatedAt      string
	RemoteRead     bool
	RemoteStarred  bool
}

// outbox 回写维度：status（已读/未读）与 star（星标/取消星标）独立排队。
const (
	OutboxKindStatus = "status"
	OutboxKindStar   = "star"
)

// outboxKindForAction 把回写动作归到排队维度：read/unread → status，star/unstar → star。
func outboxKindForAction(action string) string {
	switch action {
	case "star", "unstar":
		return OutboxKindStar
	default:
		return OutboxKindStatus
	}
}

// PluginSyncOutboxItem 一条待回写变更。RemoteEntryKey 是确定性首个别名（映射缺失时为空串，
// 调用方应清理这种悬挂行）；全别名扇出由 flush 链路按 ListEntryLinksByEntryID 展开。
// Kind 是排队维度（status/star），同一条目两个维度可各有一行。
type PluginSyncOutboxItem struct {
	PluginID       string
	EntryID        int64
	RemoteEntryKey string
	Kind           string
	Action         string
	CreatedAt      string
	UpdatedAt      string
	Attempts       int
	LastError      string
}

// PluginSyncRepository 同步源状态 / 映射 / outbox 的读写。
type PluginSyncRepository interface {
	GetState(ctx context.Context, pluginID string) (PluginSyncState, error)
	SaveState(ctx context.Context, state PluginSyncState) error

	ListFeedLinks(ctx context.Context, pluginID string) ([]PluginSyncFeedLink, error)
	// CountFeedLinksByPlugin 统计各同步源插件当前有效托管订阅数（排除已脱离的遗留映射）。
	CountFeedLinksByPlugin(ctx context.Context) (map[string]int, error)
	GetFeedLink(ctx context.Context, pluginID, remoteFeedKey string) (*PluginSyncFeedLink, error)
	// GetFeedLinkByFeedID 按本地 feed 反查映射（不限插件：UNIQUE(feed_id) 保证全局唯一）。
	GetFeedLinkByFeedID(ctx context.Context, feedID int64) (*PluginSyncFeedLink, error)
	UpsertFeedLink(ctx context.Context, pluginID, remoteFeedKey string, feedID int64, now string) error
	DeleteFeedLink(ctx context.Context, pluginID, remoteFeedKey string) error

	// ListDetachedFeeds 列出该插件已脱离的订阅（remote_feed_key/feed_id 排除集）。
	ListDetachedFeeds(ctx context.Context, pluginID string) ([]PluginSyncDetachedFeed, error)
	// GetDetachedFeedByFeedID 按本地 feed 反查脱离记录（不限插件；无记录返回 nil）。
	GetDetachedFeedByFeedID(ctx context.Context, feedID int64) (*PluginSyncDetachedFeed, error)
	// DetachFeedToLocal 单事务把托管订阅转成本地 RSS：校验托管归属、置 source_type='rss'、
	// 清空 sync_fields/etag/last_modified，写 durable exclusion，并清理该 feed 的 feed link、
	// entry 映射与 outbox 待写项。任何一步失败整体回滚。
	DetachFeedToLocal(ctx context.Context, pluginID string, feedID int64, now string) error
	// DetachAllFeedsToLocal 单事务把该插件当前托管的全部订阅转成本地 RSS（逐条复用单条脱离逻辑），
	// 任一条失败整体回滚；返回实际转换的本地 feed id（按 id 升序）。没有托管订阅时返回空切片。
	DetachAllFeedsToLocal(ctx context.Context, pluginID, now string) ([]int64, error)

	GetEntryLink(ctx context.Context, pluginID, remoteEntryKey string) (*PluginSyncEntryLink, error)
	// ListEntryLinks 列出该插件全部 entry 映射（同步开始前快照用）。
	ListEntryLinks(ctx context.Context, pluginID string) ([]PluginSyncEntryLink, error)
	// ListEntryLinksByEntryID 返回指向同一本地 entry 的全部远端别名（按 remote_entry_key 排序）；
	// 多对一映射下不再只有单条。
	ListEntryLinksByEntryID(ctx context.Context, pluginID string, entryID int64) ([]PluginSyncEntryLink, error)
	UpsertEntryLink(ctx context.Context, pluginID, remoteEntryKey string, entryID, feedID int64, remoteRead, remoteStarred bool, now string) error
	DeleteEntryLink(ctx context.Context, pluginID, remoteEntryKey string) error
	// MarkEntryLinkRemoteState 按回写动作更新该别名映射的远端状态：read/unread 改 remote_read，
	// star/unstar 改 remote_starred。
	MarkEntryLinkRemoteState(ctx context.Context, pluginID, remoteEntryKey, action string) error

	// EnqueueOutbox 给「已映射到该插件」的本地条目入队一条变更；未映射时静默不写（返回 false）。
	EnqueueOutbox(ctx context.Context, pluginID string, entryID int64, action, now string) (bool, error)
	// EnqueueReadForFilter 按列表筛选口径把「命中范围内未读且已映射到该插件」的条目批量入队 read；
	// 与 EntryRepository.MarkAllAsRead / MarkAllAsReadScoped 的筛选口径对齐。
	EnqueueReadForFilter(ctx context.Context, pluginID string, filter EntryListFilter, now string) (int64, error)
	ListOutbox(ctx context.Context, pluginID string, limit int) ([]PluginSyncOutboxItem, error)
	CountOutbox(ctx context.Context, pluginID string) (int, error)
	PendingOutboxEntryIDs(ctx context.Context, pluginID string, entryIDs []int64) (map[int64]bool, error)
	// MarkOutboxAccepted 仅当当前行的维度与 action 仍等于这次推送的结果时才删除
	// （期间用户又改了状态则保留最新意图；同条目另一维度的行不受影响）。
	MarkOutboxAccepted(ctx context.Context, pluginID string, entryID int64, action, kind string) (bool, error)
	RecordOutboxFailure(ctx context.Context, pluginID string, entryID int64, action, kind, errMsg string) error
	DeleteOutbox(ctx context.Context, pluginID string, entryID int64) error
}

type pluginSyncRepository struct {
	db *sql.DB
}

// NewPluginSyncRepository 构造同步源仓储。
func NewPluginSyncRepository(db *sql.DB) PluginSyncRepository {
	return &pluginSyncRepository{db: db}
}

func (r *pluginSyncRepository) GetState(ctx context.Context, pluginID string) (PluginSyncState, error) {
	state := PluginSyncState{PluginID: pluginID}
	row := r.db.QueryRowContext(ctx, `
		SELECT plugin_id, cursor, last_sync_at, last_attempt_at, last_error, last_warning, updated_at, last_feeds_sync_at, last_feeds_error
		FROM plugin_sync_state WHERE plugin_id = ?
	`, pluginID)
	err := row.Scan(&state.PluginID, &state.Cursor, &state.LastSyncAt, &state.LastAttemptAt, &state.LastError, &state.LastWarning, &state.UpdatedAt, &state.LastFeedsSyncAt, &state.LastFeedsError)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return state, nil
		}
		return PluginSyncState{}, fmt.Errorf("get plugin sync state: %w", err)
	}
	return state, nil
}

func (r *pluginSyncRepository) SaveState(ctx context.Context, state PluginSyncState) error {
	_, err := r.db.ExecContext(ctx, `
		INSERT INTO plugin_sync_state (plugin_id, cursor, last_sync_at, last_attempt_at, last_error, last_warning, updated_at, last_feeds_sync_at, last_feeds_error)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(plugin_id) DO UPDATE SET
			cursor = excluded.cursor,
			last_sync_at = excluded.last_sync_at,
			last_attempt_at = excluded.last_attempt_at,
			last_error = excluded.last_error,
			last_warning = excluded.last_warning,
			updated_at = excluded.updated_at,
			last_feeds_sync_at = excluded.last_feeds_sync_at,
			last_feeds_error = excluded.last_feeds_error
	`, state.PluginID, state.Cursor, state.LastSyncAt, state.LastAttemptAt, state.LastError, state.LastWarning, state.UpdatedAt, state.LastFeedsSyncAt, state.LastFeedsError)
	if err != nil {
		return fmt.Errorf("save plugin sync state: %w", err)
	}
	return nil
}

func (r *pluginSyncRepository) ListFeedLinks(ctx context.Context, pluginID string) ([]PluginSyncFeedLink, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT plugin_id, remote_feed_key, feed_id, created_at
		FROM plugin_sync_feeds WHERE plugin_id = ? ORDER BY remote_feed_key
	`, pluginID)
	if err != nil {
		return nil, fmt.Errorf("list plugin sync feed links: %w", err)
	}
	defer rows.Close()
	out := make([]PluginSyncFeedLink, 0)
	for rows.Next() {
		var link PluginSyncFeedLink
		if err := rows.Scan(&link.PluginID, &link.RemoteFeedKey, &link.FeedID, &link.CreatedAt); err != nil {
			return nil, err
		}
		out = append(out, link)
	}
	return out, rows.Err()
}

func (r *pluginSyncRepository) CountFeedLinksByPlugin(ctx context.Context) (map[string]int, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT l.plugin_id, COUNT(*)
		FROM plugin_sync_feeds l
		WHERE NOT EXISTS (
			SELECT 1 FROM plugin_sync_detached_feeds d
			WHERE d.plugin_id = l.plugin_id
			  AND (d.remote_feed_key = l.remote_feed_key OR d.feed_id = l.feed_id)
		)
		GROUP BY l.plugin_id
	`)
	if err != nil {
		return nil, fmt.Errorf("count plugin sync feed links: %w", err)
	}
	defer rows.Close()
	out := make(map[string]int)
	for rows.Next() {
		var pluginID string
		var count int
		if err := rows.Scan(&pluginID, &count); err != nil {
			return nil, err
		}
		out[pluginID] = count
	}
	return out, rows.Err()
}

func (r *pluginSyncRepository) GetFeedLink(ctx context.Context, pluginID, remoteFeedKey string) (*PluginSyncFeedLink, error) {
	var link PluginSyncFeedLink
	err := r.db.QueryRowContext(ctx, `
		SELECT plugin_id, remote_feed_key, feed_id, created_at
		FROM plugin_sync_feeds WHERE plugin_id = ? AND remote_feed_key = ?
	`, pluginID, remoteFeedKey).Scan(&link.PluginID, &link.RemoteFeedKey, &link.FeedID, &link.CreatedAt)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("get plugin sync feed link: %w", err)
	}
	return &link, nil
}

func (r *pluginSyncRepository) GetFeedLinkByFeedID(ctx context.Context, feedID int64) (*PluginSyncFeedLink, error) {
	var link PluginSyncFeedLink
	err := r.db.QueryRowContext(ctx, `
		SELECT plugin_id, remote_feed_key, feed_id, created_at
		FROM plugin_sync_feeds WHERE feed_id = ?
	`, feedID).Scan(&link.PluginID, &link.RemoteFeedKey, &link.FeedID, &link.CreatedAt)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("get plugin sync feed link by feed: %w", err)
	}
	return &link, nil
}

func (r *pluginSyncRepository) UpsertFeedLink(ctx context.Context, pluginID, remoteFeedKey string, feedID int64, now string) error {
	_, err := r.db.ExecContext(ctx, `
		INSERT INTO plugin_sync_feeds (plugin_id, remote_feed_key, feed_id, created_at)
		VALUES (?, ?, ?, ?)
		ON CONFLICT(plugin_id, remote_feed_key) DO UPDATE SET feed_id = excluded.feed_id
	`, pluginID, remoteFeedKey, feedID, now)
	if err != nil {
		return fmt.Errorf("upsert plugin sync feed link: %w", err)
	}
	return nil
}

func (r *pluginSyncRepository) DeleteFeedLink(ctx context.Context, pluginID, remoteFeedKey string) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM plugin_sync_feeds WHERE plugin_id = ? AND remote_feed_key = ?`, pluginID, remoteFeedKey)
	if err != nil {
		return fmt.Errorf("delete plugin sync feed link: %w", err)
	}
	return nil
}

func (r *pluginSyncRepository) ListDetachedFeeds(ctx context.Context, pluginID string) ([]PluginSyncDetachedFeed, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT plugin_id, remote_feed_key, feed_id, detached_at
		FROM plugin_sync_detached_feeds WHERE plugin_id = ? ORDER BY remote_feed_key
	`, pluginID)
	if err != nil {
		return nil, fmt.Errorf("list plugin sync detached feeds: %w", err)
	}
	defer rows.Close()
	out := make([]PluginSyncDetachedFeed, 0)
	for rows.Next() {
		var item PluginSyncDetachedFeed
		if err := rows.Scan(&item.PluginID, &item.RemoteFeedKey, &item.FeedID, &item.DetachedAt); err != nil {
			return nil, err
		}
		out = append(out, item)
	}
	return out, rows.Err()
}

func (r *pluginSyncRepository) GetDetachedFeedByFeedID(ctx context.Context, feedID int64) (*PluginSyncDetachedFeed, error) {
	var item PluginSyncDetachedFeed
	err := r.db.QueryRowContext(ctx, `
		SELECT plugin_id, remote_feed_key, feed_id, detached_at
		FROM plugin_sync_detached_feeds WHERE feed_id = ?
	`, feedID).Scan(&item.PluginID, &item.RemoteFeedKey, &item.FeedID, &item.DetachedAt)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("get plugin sync detached feed: %w", err)
	}
	return &item, nil
}

func (r *pluginSyncRepository) DetachFeedToLocal(ctx context.Context, pluginID string, feedID int64, now string) error {
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin detach feed transaction: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	var linkPluginID, remoteFeedKey string
	err = tx.QueryRowContext(ctx, `
		SELECT plugin_id, remote_feed_key FROM plugin_sync_feeds WHERE feed_id = ?
	`, feedID).Scan(&linkPluginID, &remoteFeedKey)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrSyncFeedNotManaged
	}
	if err != nil {
		return fmt.Errorf("query feed sync link: %w", err)
	}
	if linkPluginID != pluginID {
		return ErrSyncFeedOwnershipMismatch
	}
	if err := detachFeedRecordTx(ctx, tx, linkPluginID, remoteFeedKey, feedID, now); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit detach feed transaction: %w", err)
	}
	return nil
}

func (r *pluginSyncRepository) DetachAllFeedsToLocal(ctx context.Context, pluginID, now string) ([]int64, error) {
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, fmt.Errorf("begin detach all feeds transaction: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	// 只处理当前有效托管映射：已脱离订阅可能残留的遗留映射不参与批量转换（由对账路径清理）。
	rows, err := tx.QueryContext(ctx, `
		SELECT l.feed_id, l.remote_feed_key
		FROM plugin_sync_feeds l
		WHERE l.plugin_id = ?
		  AND NOT EXISTS (
			SELECT 1 FROM plugin_sync_detached_feeds d
			WHERE d.plugin_id = l.plugin_id
			  AND (d.remote_feed_key = l.remote_feed_key OR d.feed_id = l.feed_id)
		  )
		ORDER BY l.feed_id
	`, pluginID)
	if err != nil {
		return nil, fmt.Errorf("list plugin sync feed links for detach: %w", err)
	}
	type detachTarget struct {
		feedID        int64
		remoteFeedKey string
	}
	targets := make([]detachTarget, 0)
	for rows.Next() {
		var target detachTarget
		if err := rows.Scan(&target.feedID, &target.remoteFeedKey); err != nil {
			rows.Close()
			return nil, err
		}
		targets = append(targets, target)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return nil, err
	}
	rows.Close()
	if len(targets) == 0 {
		return []int64{}, nil
	}

	feedIDs := make([]int64, 0, len(targets))
	for _, target := range targets {
		if err := detachFeedRecordTx(ctx, tx, pluginID, target.remoteFeedKey, target.feedID, now); err != nil {
			return nil, err
		}
		feedIDs = append(feedIDs, target.feedID)
	}
	if err := tx.Commit(); err != nil {
		return nil, fmt.Errorf("commit detach all feeds transaction: %w", err)
	}
	return feedIDs, nil
}

// detachFeedRecordTx 在已开启的事务内完成一条托管订阅的本地脱离（单条与批量共用）。
// 任一步失败返回错误，由外层事务整体回滚。
func detachFeedRecordTx(ctx context.Context, tx *sql.Tx, pluginID, remoteFeedKey string, feedID int64, now string) error {
	res, err := tx.ExecContext(ctx, `
		UPDATE feeds
		SET source_type = ?, sync_fields = '{}', etag = NULL, last_modified = NULL, error_message = NULL,
		    refresh_fail_count = 0, refresh_last_fail_at = NULL, last_fetched_at = NULL, no_change_streak = 0,
		    updated_at = ?
		WHERE id = ? AND source_type = ?
	`, model.FeedSourceRSS, now, feedID, model.FeedSourcePlugin)
	if err != nil {
		return fmt.Errorf("detach feed source: %w", err)
	}
	changed, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("detach feed rows affected: %w", err)
	}
	if changed != 1 {
		return ErrSyncFeedNotManaged
	}

	if _, err := tx.ExecContext(ctx, `DELETE FROM plugin_sync_detached_feeds WHERE feed_id = ?`, feedID); err != nil {
		return fmt.Errorf("clear old detached feed: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `
		INSERT INTO plugin_sync_detached_feeds (plugin_id, remote_feed_key, feed_id, detached_at)
		VALUES (?, ?, ?, ?)
	`, pluginID, remoteFeedKey, feedID, now); err != nil {
		return fmt.Errorf("insert detached feed: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM plugin_sync_entries WHERE feed_id = ?`, feedID); err != nil {
		return fmt.Errorf("clear feed entry links: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `
		DELETE FROM plugin_sync_outbox WHERE entry_id IN (SELECT id FROM entries WHERE feed_id = ?)
	`, feedID); err != nil {
		return fmt.Errorf("clear feed outbox: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM plugin_sync_feeds WHERE feed_id = ?`, feedID); err != nil {
		return fmt.Errorf("clear feed sync link: %w", err)
	}
	return nil
}

func (r *pluginSyncRepository) GetEntryLink(ctx context.Context, pluginID, remoteEntryKey string) (*PluginSyncEntryLink, error) {
	var link PluginSyncEntryLink
	var remoteRead, remoteStarred int
	err := r.db.QueryRowContext(ctx, `
		SELECT plugin_id, remote_entry_key, entry_id, feed_id, created_at, remote_read, remote_starred
		FROM plugin_sync_entries WHERE plugin_id = ? AND remote_entry_key = ?
	`, pluginID, remoteEntryKey).Scan(&link.PluginID, &link.RemoteEntryKey, &link.EntryID, &link.FeedID, &link.CreatedAt, &remoteRead, &remoteStarred)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("get plugin sync entry link: %w", err)
	}
	link.RemoteRead = remoteRead != 0
	link.RemoteStarred = remoteStarred != 0
	return &link, nil
}

func (r *pluginSyncRepository) ListEntryLinks(ctx context.Context, pluginID string) ([]PluginSyncEntryLink, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT plugin_id, remote_entry_key, entry_id, feed_id, created_at, remote_read, remote_starred
		FROM plugin_sync_entries WHERE plugin_id = ? ORDER BY remote_entry_key
	`, pluginID)
	if err != nil {
		return nil, fmt.Errorf("list plugin sync entry links: %w", err)
	}
	defer rows.Close()
	out := make([]PluginSyncEntryLink, 0)
	for rows.Next() {
		var link PluginSyncEntryLink
		var remoteRead, remoteStarred int
		if err := rows.Scan(&link.PluginID, &link.RemoteEntryKey, &link.EntryID, &link.FeedID, &link.CreatedAt, &remoteRead, &remoteStarred); err != nil {
			return nil, err
		}
		link.RemoteRead = remoteRead != 0
		link.RemoteStarred = remoteStarred != 0
		out = append(out, link)
	}
	return out, rows.Err()
}

func (r *pluginSyncRepository) ListEntryLinksByEntryID(ctx context.Context, pluginID string, entryID int64) ([]PluginSyncEntryLink, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT plugin_id, remote_entry_key, entry_id, feed_id, created_at, remote_read, remote_starred
		FROM plugin_sync_entries WHERE plugin_id = ? AND entry_id = ? ORDER BY remote_entry_key
	`, pluginID, entryID)
	if err != nil {
		return nil, fmt.Errorf("list plugin sync entry links by entry: %w", err)
	}
	defer rows.Close()
	out := make([]PluginSyncEntryLink, 0)
	for rows.Next() {
		var link PluginSyncEntryLink
		var remoteRead, remoteStarred int
		if err := rows.Scan(&link.PluginID, &link.RemoteEntryKey, &link.EntryID, &link.FeedID, &link.CreatedAt, &remoteRead, &remoteStarred); err != nil {
			return nil, err
		}
		link.RemoteRead = remoteRead != 0
		link.RemoteStarred = remoteStarred != 0
		out = append(out, link)
	}
	return out, rows.Err()
}

func (r *pluginSyncRepository) UpsertEntryLink(ctx context.Context, pluginID, remoteEntryKey string, entryID, feedID int64, remoteRead, remoteStarred bool, now string) error {
	readVal, starredVal := 0, 0
	if remoteRead {
		readVal = 1
	}
	if remoteStarred {
		starredVal = 1
	}
	_, err := r.db.ExecContext(ctx, `
		INSERT INTO plugin_sync_entries (plugin_id, remote_entry_key, entry_id, feed_id, created_at, remote_read, remote_starred)
		VALUES (?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(plugin_id, remote_entry_key) DO UPDATE SET
			entry_id = excluded.entry_id,
			feed_id = excluded.feed_id,
			remote_read = excluded.remote_read,
			remote_starred = excluded.remote_starred
	`, pluginID, remoteEntryKey, entryID, feedID, now, readVal, starredVal)
	if err != nil {
		return fmt.Errorf("upsert plugin sync entry link: %w", err)
	}
	return nil
}

func (r *pluginSyncRepository) DeleteEntryLink(ctx context.Context, pluginID, remoteEntryKey string) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM plugin_sync_entries WHERE plugin_id = ? AND remote_entry_key = ?`, pluginID, remoteEntryKey)
	if err != nil {
		return fmt.Errorf("delete plugin sync entry link: %w", err)
	}
	return nil
}

func (r *pluginSyncRepository) MarkEntryLinkRemoteState(ctx context.Context, pluginID, remoteEntryKey, action string) error {
	switch action {
	case "read", "unread":
		readVal := 0
		if action == "read" {
			readVal = 1
		}
		_, err := r.db.ExecContext(ctx, `
			UPDATE plugin_sync_entries SET remote_read = ?
			WHERE plugin_id = ? AND remote_entry_key = ?
		`, readVal, pluginID, remoteEntryKey)
		if err != nil {
			return fmt.Errorf("mark entry link remote read: %w", err)
		}
	case "star", "unstar":
		starredVal := 0
		if action == "star" {
			starredVal = 1
		}
		_, err := r.db.ExecContext(ctx, `
			UPDATE plugin_sync_entries SET remote_starred = ?
			WHERE plugin_id = ? AND remote_entry_key = ?
		`, starredVal, pluginID, remoteEntryKey)
		if err != nil {
			return fmt.Errorf("mark entry link remote starred: %w", err)
		}
	}
	return nil
}

func (r *pluginSyncRepository) EnqueueOutbox(ctx context.Context, pluginID string, entryID int64, action, now string) (bool, error) {
	kind := outboxKindForAction(action)
	// 多对一映射下 EXISTS 守卫保证同一本地条目只入队一行，不随别名数量重复。
	result, err := r.db.ExecContext(ctx, `
		INSERT INTO plugin_sync_outbox (plugin_id, entry_id, kind, action, created_at, updated_at, attempts, last_error)
		SELECT ?, ?, ?, ?, ?, ?, 0, ''
		WHERE EXISTS (
			SELECT 1 FROM plugin_sync_entries m
			WHERE m.plugin_id = ? AND m.entry_id = ?
		)
		ON CONFLICT(plugin_id, entry_id, kind) DO UPDATE SET
			action = excluded.action,
			updated_at = excluded.updated_at
	`, pluginID, entryID, kind, action, now, now, pluginID, entryID)
	if err != nil {
		return false, fmt.Errorf("enqueue plugin sync outbox: %w", err)
	}
	affected, err := result.RowsAffected()
	if err != nil {
		return false, nil
	}
	return affected > 0, nil
}

func (r *pluginSyncRepository) EnqueueReadForFilter(ctx context.Context, pluginID string, filter EntryListFilter, now string) (int64, error) {
	args := []interface{}{pluginID, OutboxKindStatus, now, now, pluginID}
	// EXISTS 守卫：多对一映射下同一本地条目只入队一行，不随别名数量重复。
	query := `INSERT INTO plugin_sync_outbox (plugin_id, entry_id, kind, action, created_at, updated_at, attempts, last_error)
		SELECT ?, e.id, ?, 'read', ?, ?, 0, ''
		FROM entries e
		JOIN feeds f ON f.id = e.feed_id
		WHERE EXISTS (SELECT 1 FROM plugin_sync_entries m WHERE m.plugin_id = ? AND m.entry_id = e.id)
		AND e.read = 0`
	if filter.ContentType != nil && *filter.ContentType == "recommended" {
		// 与 EntryRepository.MarkAllAsRead 的推荐视图口径一致：未静音/未折叠/无感兴趣标记、7 天窗内。
		query += ` AND e.muted = 0 AND e.folded = 0 AND e.interested = 0 AND e.not_interested = 0
			AND COALESCE(e.published_at, e.created_at) >= ?`
		args = append(args, formatTime(time.Now().Add(-7*24*time.Hour)))
		if filter.FolderID != nil {
			query += " AND e.feed_id IN (SELECT id FROM feeds WHERE folder_id IN (" + folderSubtreeSQLFor(1) + "))"
			args = append(args, *filter.FolderID)
		} else if filter.FeedID != nil {
			query += " AND e.feed_id = ?"
			args = append(args, *filter.FeedID)
		}
	} else {
		if filter.FolderID != nil {
			query += " AND e.feed_id IN (SELECT id FROM feeds WHERE folder_id IN (" + folderSubtreeSQLFor(1) + "))"
			args = append(args, *filter.FolderID)
		}
		if filter.ContentType != nil {
			query += " AND f.type = ?"
			args = append(args, *filter.ContentType)
		}
		if filter.FeedID != nil {
			query += " AND e.feed_id = ?"
			args = append(args, *filter.FeedID)
		}
		if filter.StarredOnly {
			query += " AND e.starred = 1"
		}
		if filter.MutedOnly {
			query += " AND e.muted = 1"
		} else if !filter.IncludeMuted {
			query += " AND e.muted = 0"
		}
		if !filter.IncludeFolded {
			query += " AND e.folded = 0"
		}
	}
	query += ` ON CONFLICT(plugin_id, entry_id, kind) DO UPDATE SET
		action = excluded.action,
		updated_at = excluded.updated_at`
	result, err := r.db.ExecContext(ctx, query, args...)
	if err != nil {
		return 0, fmt.Errorf("enqueue plugin sync outbox for filter: %w", err)
	}
	affected, _ := result.RowsAffected()
	return affected, nil
}

func (r *pluginSyncRepository) ListOutbox(ctx context.Context, pluginID string, limit int) ([]PluginSyncOutboxItem, error) {
	if limit <= 0 {
		limit = 200
	}
	// 每个 outbox 行只返回一项：不 JOIN 映射表，避免多对一别名把一行扇成多行；
	// RemoteEntryKey 取确定性首个别名（最小 remote_entry_key），兼容旧消费方与测试。
	rows, err := r.db.QueryContext(ctx, `
		SELECT o.plugin_id, o.entry_id,
			COALESCE((SELECT m.remote_entry_key FROM plugin_sync_entries m
				WHERE m.plugin_id = o.plugin_id AND m.entry_id = o.entry_id
				ORDER BY m.remote_entry_key LIMIT 1), ''),
			o.kind, o.action, o.created_at, o.updated_at, o.attempts, o.last_error
		FROM plugin_sync_outbox o
		WHERE o.plugin_id = ?
		ORDER BY o.updated_at ASC, o.entry_id ASC, o.kind ASC
		LIMIT ?
	`, pluginID, limit)
	if err != nil {
		return nil, fmt.Errorf("list plugin sync outbox: %w", err)
	}
	defer rows.Close()
	out := make([]PluginSyncOutboxItem, 0)
	for rows.Next() {
		var item PluginSyncOutboxItem
		if err := rows.Scan(&item.PluginID, &item.EntryID, &item.RemoteEntryKey, &item.Kind, &item.Action, &item.CreatedAt, &item.UpdatedAt, &item.Attempts, &item.LastError); err != nil {
			return nil, err
		}
		out = append(out, item)
	}
	return out, rows.Err()
}

func (r *pluginSyncRepository) CountOutbox(ctx context.Context, pluginID string) (int, error) {
	var count int
	if err := r.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM plugin_sync_outbox WHERE plugin_id = ?`, pluginID).Scan(&count); err != nil {
		return 0, fmt.Errorf("count plugin sync outbox: %w", err)
	}
	return count, nil
}

func (r *pluginSyncRepository) PendingOutboxEntryIDs(ctx context.Context, pluginID string, entryIDs []int64) (map[int64]bool, error) {
	out := make(map[int64]bool)
	if len(entryIDs) == 0 {
		return out, nil
	}
	placeholders := make([]string, len(entryIDs))
	args := make([]interface{}, 0, len(entryIDs)+1)
	args = append(args, pluginID)
	for i, id := range entryIDs {
		placeholders[i] = "?"
		args = append(args, id)
	}
	rows, err := r.db.QueryContext(ctx, `
		SELECT entry_id FROM plugin_sync_outbox
		WHERE plugin_id = ? AND entry_id IN (`+strings.Join(placeholders, ",")+`)
	`, args...)
	if err != nil {
		return nil, fmt.Errorf("query pending plugin sync outbox: %w", err)
	}
	defer rows.Close()
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		out[id] = true
	}
	return out, rows.Err()
}

func (r *pluginSyncRepository) MarkOutboxAccepted(ctx context.Context, pluginID string, entryID int64, action, kind string) (bool, error) {
	result, err := r.db.ExecContext(ctx, `DELETE FROM plugin_sync_outbox WHERE plugin_id = ? AND entry_id = ? AND kind = ? AND action = ?`, pluginID, entryID, kind, action)
	if err != nil {
		return false, fmt.Errorf("delete accepted plugin sync outbox: %w", err)
	}
	affected, _ := result.RowsAffected()
	return affected > 0, nil
}

func (r *pluginSyncRepository) RecordOutboxFailure(ctx context.Context, pluginID string, entryID int64, action, kind, errMsg string) error {
	// 只有当前行仍是这次推送的维度与 action 时才记失败：期间用户改了状态则保留新 intent、
	// 不把旧失败的 attempts/错误算到新 action 头上；同条目另一维度的行不动。
	_, err := r.db.ExecContext(ctx, `
		UPDATE plugin_sync_outbox SET attempts = attempts + 1, last_error = ?
		WHERE plugin_id = ? AND entry_id = ? AND kind = ? AND action = ?
	`, errMsg, pluginID, entryID, kind, action)
	if err != nil {
		return fmt.Errorf("record plugin sync outbox failure: %w", err)
	}
	return nil
}

func (r *pluginSyncRepository) DeleteOutbox(ctx context.Context, pluginID string, entryID int64) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM plugin_sync_outbox WHERE plugin_id = ? AND entry_id = ?`, pluginID, entryID)
	if err != nil {
		return fmt.Errorf("delete plugin sync outbox: %w", err)
	}
	return nil
}
