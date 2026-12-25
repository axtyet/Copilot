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

	"krss/backend/internal/model"
	"krss/backend/pkg/snowflake"
)

// FavoriteListParams 收藏列表查询参数。
type FavoriteListParams struct {
	Source  string // 空 = 全部来源
	Kind    string // 空 = 全部类型（video / article / picture / podcast / notification / social / other）
	Account string // 空 = 全部账号；按 favorite_accounts 关联筛选某个来源账号
	Query   string // 标题/作者/收藏夹模糊搜索
	Limit   int
	Offset  int
}

type FavoriteRepository interface {
	// UpsertMany 按 (source, source_item_id) 幂等写入；新增或覆盖字段。
	UpsertMany(ctx context.Context, items []model.Favorite) error
	// List 按收藏时间倒序分页，同时返回满足筛选条件的总数。
	List(ctx context.Context, params FavoriteListParams) ([]model.Favorite, int64, error)
	GetByID(ctx context.Context, id int64) (model.Favorite, error)
	// ListSavedAt 返回某来源已有的 source_item_id -> saved_at，供适配器在平台不提供
	// 收藏时间（X 书签）时保留首次同步时间，避免排序每次刷新被打乱。
	ListSavedAt(ctx context.Context, source string) (map[string]time.Time, error)
	Delete(ctx context.Context, id int64) error
	// DeleteMissing 删除该来源中不在 keepIDs 里的条目（平台侧已取消收藏），返回删除条数。
	DeleteMissing(ctx context.Context, source string, keepIDs []string) (int64, error)
	// CountBySource 每个来源的条目数（含 0 条来源不返回，由调用方补 0）。
	CountBySource(ctx context.Context) (map[string]int64, error)
	// CountByKind 每个内容形态的条目数（含 0 条来源不返回，由调用方补 0）。
	CountByKind(ctx context.Context) (map[string]int64, error)
	// CountByAccount 每个来源账号名下的条目数（同一个收藏被多个账号同时收藏只计入各自账号，按 favorited 去重）。
	CountByAccount(ctx context.Context) (map[string]int64, error)
	// SyncAccountLinks 按本次成功同步的账号刷新收藏-账号关联：只替换 syncedAccountKeys
	// 对应的关联（失败账号保留旧关联），itemAccounts 是 source_item_id -> 账号 key 列表。
	SyncAccountLinks(ctx context.Context, source string, syncedAccountKeys []string, itemAccounts map[string][]string) error
	// UpdateKind 手动标注 / 重置单条收藏的内容形态与来源（manual / auto）。
	UpdateKind(ctx context.Context, id int64, kind, kindSource string) error
	// UpdateContent 回写详情按需抓到的正文 HTML，避免下次打开重复请求源站。
	UpdateContent(ctx context.Context, id int64, content string) error
	// FindCachedEntryContent 在订阅条目里按链接（或 LIKE 模式）找已入库的正文 HTML，
	// 让收藏详情复用同一篇文章的订阅源全文，不再重复抓源站。
	FindCachedEntryContent(ctx context.Context, rawURL string, patterns []string) (string, error)
}

type favoriteRepository struct {
	db *sql.DB
}

func NewFavoriteRepository(db *sql.DB) FavoriteRepository {
	return &favoriteRepository{db: db}
}

const favoriteColumns = `id, source, source_item_id, title, url, author, author_url, cover_url, summary, content, folder, kind, kind_source, published_at, saved_at, source_meta, created_at, updated_at`

func (r *favoriteRepository) UpsertMany(ctx context.Context, items []model.Favorite) error {
	if len(items) == 0 {
		return nil
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin favorites upsert: %w", err)
	}
	defer tx.Rollback()

	stmt, err := tx.PrepareContext(ctx, `
		INSERT INTO favorites (
			id, source, source_item_id, title, url, author, author_url, cover_url,
			summary, content, folder, kind, kind_source, published_at, saved_at, source_meta, created_at, updated_at
		) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(source, source_item_id) DO UPDATE SET
			title = excluded.title,
			url = excluded.url,
			author = excluded.author,
			author_url = excluded.author_url,
			cover_url = excluded.cover_url,
			summary = excluded.summary,
			-- 本次同步没带正文时保留上次存下来的正文，不要清空
			content = CASE WHEN excluded.content != '' THEN excluded.content ELSE favorites.content END,
			folder = excluded.folder,
			-- 用户手动标注过的类型同步时不被自动分类覆盖
			kind = CASE WHEN favorites.kind_source = 'manual' THEN favorites.kind ELSE excluded.kind END,
			kind_source = CASE WHEN favorites.kind_source = 'manual' THEN 'manual' ELSE excluded.kind_source END,
			published_at = excluded.published_at,
			saved_at = excluded.saved_at,
			source_meta = excluded.source_meta,
			updated_at = excluded.updated_at
	`)
	if err != nil {
		return fmt.Errorf("prepare favorites upsert: %w", err)
	}
	defer stmt.Close()

	for _, item := range items {
		id := item.ID
		if id == 0 {
			id = snowflake.NextID()
		}
		now := item.UpdatedAt
		if now.IsZero() {
			now = time.Now().UTC()
		}
		created := item.CreatedAt
		if created.IsZero() {
			created = now
		}
		var published interface{}
		if item.PublishedAt != nil && !item.PublishedAt.IsZero() {
			published = formatTime(*item.PublishedAt)
		}
		kind := item.Kind
		if kind == "" {
			kind = model.FavoriteKindOther
		}
		kindSource := item.KindSource
		if kindSource == "" {
			kindSource = model.FavoriteKindSourceAuto
		}
		if _, err := stmt.ExecContext(ctx,
			id, item.Source, item.SourceItemID, item.Title, item.URL, item.Author, item.AuthorURL,
			item.CoverURL, item.Summary, item.Content, item.Folder, kind, kindSource, published, formatTime(item.SavedAt),
			item.SourceMeta, formatTime(created), formatTime(now),
		); err != nil {
			return fmt.Errorf("upsert favorite %s/%s: %w", item.Source, item.SourceItemID, err)
		}
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit favorites upsert: %w", err)
	}
	return nil
}

func favoriteWhere(params FavoriteListParams) (string, []interface{}) {
	clauses := []string{"1 = 1"}
	args := make([]interface{}, 0, 4)
	if params.Source != "" {
		clauses = append(clauses, "source = ?")
		args = append(args, params.Source)
	}
	if params.Kind != "" {
		clauses = append(clauses, "kind = ?")
		args = append(args, params.Kind)
	}
	if params.Account != "" {
		clauses = append(clauses, "EXISTS (SELECT 1 FROM favorite_accounts fa WHERE fa.favorite_id = favorites.id AND fa.account_key = ?)")
		args = append(args, params.Account)
	}
	if q := strings.TrimSpace(params.Query); q != "" {
		like := "%" + escapeLikePattern(q) + "%"
		clauses = append(clauses, "(title LIKE ? ESCAPE '\\' OR author LIKE ? ESCAPE '\\' OR folder LIKE ? ESCAPE '\\' OR summary LIKE ? ESCAPE '\\')")
		args = append(args, like, like, like, like)
	}
	return strings.Join(clauses, " AND "), args
}

func (r *favoriteRepository) List(ctx context.Context, params FavoriteListParams) ([]model.Favorite, int64, error) {
	where, args := favoriteWhere(params)
	var total int64
	if err := r.db.QueryRowContext(ctx, "SELECT COUNT(*) FROM favorites WHERE "+where, args...).Scan(&total); err != nil {
		return nil, 0, fmt.Errorf("count favorites: %w", err)
	}
	limit := params.Limit
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	offset := params.Offset
	if offset < 0 {
		offset = 0
	}
	query := "SELECT " + favoriteColumns + " FROM favorites WHERE " + where +
		" ORDER BY saved_at DESC, id DESC LIMIT ? OFFSET ?"
	rows, err := r.db.QueryContext(ctx, query, append(args, limit, offset)...)
	if err != nil {
		return nil, 0, fmt.Errorf("list favorites: %w", err)
	}
	defer rows.Close()
	items := make([]model.Favorite, 0)
	for rows.Next() {
		item, err := scanFavorite(rows)
		if err != nil {
			return nil, 0, err
		}
		items = append(items, item)
	}
	if err := rows.Err(); err != nil {
		return nil, 0, fmt.Errorf("iterate favorites: %w", err)
	}
	return items, total, nil
}

func scanFavorite(row rowScanner) (model.Favorite, error) {
	var item model.Favorite
	var published sql.NullString
	var savedAt, createdAt, updatedAt string
	if err := row.Scan(
		&item.ID, &item.Source, &item.SourceItemID, &item.Title, &item.URL, &item.Author,
		&item.AuthorURL, &item.CoverURL, &item.Summary, &item.Content, &item.Folder, &item.Kind, &item.KindSource, &published,
		&savedAt, &item.SourceMeta, &createdAt, &updatedAt,
	); err != nil {
		return model.Favorite{}, fmt.Errorf("scan favorite: %w", err)
	}
	if published.Valid && published.String != "" {
		if t, err := parseTime(published.String); err == nil {
			item.PublishedAt = &t
		}
	}
	item.SavedAt, _ = parseTime(savedAt)
	item.CreatedAt, _ = parseTime(createdAt)
	item.UpdatedAt, _ = parseTime(updatedAt)
	return item, nil
}

func (r *favoriteRepository) GetByID(ctx context.Context, id int64) (model.Favorite, error) {
	row := r.db.QueryRowContext(ctx, "SELECT "+favoriteColumns+" FROM favorites WHERE id = ?", id)
	return scanFavorite(row)
}

func (r *favoriteRepository) ListSavedAt(ctx context.Context, source string) (map[string]time.Time, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT source_item_id, saved_at FROM favorites WHERE source = ?`, source)
	if err != nil {
		return nil, fmt.Errorf("list favorite saved_at: %w", err)
	}
	defer rows.Close()
	result := make(map[string]time.Time)
	for rows.Next() {
		var itemID, savedAt string
		if err := rows.Scan(&itemID, &savedAt); err != nil {
			return nil, fmt.Errorf("scan favorite saved_at: %w", err)
		}
		if t, err := parseTime(savedAt); err == nil {
			result[itemID] = t
		}
	}
	return result, rows.Err()
}

func (r *favoriteRepository) Delete(ctx context.Context, id int64) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM favorites WHERE id = ?`, id)
	if err != nil {
		return fmt.Errorf("delete favorite: %w", err)
	}
	return nil
}

func (r *favoriteRepository) DeleteMissing(ctx context.Context, source string, keepIDs []string) (int64, error) {
	if keepIDs == nil {
		keepIDs = []string{}
	}
	payload, err := json.Marshal(keepIDs)
	if err != nil {
		return 0, fmt.Errorf("encode favorite keep ids: %w", err)
	}
	res, err := r.db.ExecContext(ctx, `
		DELETE FROM favorites
		WHERE source = ? AND source_item_id NOT IN (SELECT value FROM json_each(?))
	`, source, string(payload))
	if err != nil {
		return 0, fmt.Errorf("delete missing favorites: %w", err)
	}
	deleted, _ := res.RowsAffected()
	return deleted, nil
}

func (r *favoriteRepository) CountByKind(ctx context.Context) (map[string]int64, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT kind, COUNT(*) FROM favorites GROUP BY kind`)
	if err != nil {
		return nil, fmt.Errorf("count favorites by kind: %w", err)
	}
	defer rows.Close()
	result := make(map[string]int64)
	for rows.Next() {
		var kind string
		var count int64
		if err := rows.Scan(&kind, &count); err != nil {
			return nil, fmt.Errorf("scan favorite kind count: %w", err)
		}
		result[kind] = count
	}
	return result, rows.Err()
}

func (r *favoriteRepository) CountByAccount(ctx context.Context) (map[string]int64, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT fa.account_key, COUNT(DISTINCT fa.favorite_id)
		FROM favorite_accounts fa
		JOIN favorites f ON f.id = fa.favorite_id
		GROUP BY fa.account_key
	`)
	if err != nil {
		return nil, fmt.Errorf("count favorites by account: %w", err)
	}
	defer rows.Close()
	result := make(map[string]int64)
	for rows.Next() {
		var key string
		var count int64
		if err := rows.Scan(&key, &count); err != nil {
			return nil, fmt.Errorf("scan favorite account count: %w", err)
		}
		result[key] = count
	}
	return result, rows.Err()
}

func (r *favoriteRepository) SyncAccountLinks(ctx context.Context, source string, syncedAccountKeys []string, itemAccounts map[string][]string) error {
	if source == "" || len(syncedAccountKeys) == 0 {
		return nil
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin favorite account links sync: %w", err)
	}
	defer tx.Rollback()
	for _, key := range syncedAccountKeys {
		key = strings.TrimSpace(key)
		if key == "" {
			continue
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM favorite_accounts WHERE source = ? AND account_key = ?`, source, key); err != nil {
			return fmt.Errorf("clear favorite account links: %w", err)
		}
	}
	stmt, err := tx.PrepareContext(ctx, `
		INSERT OR IGNORE INTO favorite_accounts (favorite_id, account_key, source, created_at)
		SELECT id, ?, ?, ? FROM favorites WHERE source = ? AND source_item_id = ?
	`)
	if err != nil {
		return fmt.Errorf("prepare favorite account link insert: %w", err)
	}
	defer stmt.Close()
	now := formatTime(time.Now().UTC())
	for itemID, keys := range itemAccounts {
		for _, key := range keys {
			key = strings.TrimSpace(key)
			if key == "" {
				continue
			}
			if _, err := stmt.ExecContext(ctx, key, source, now, source, itemID); err != nil {
				return fmt.Errorf("insert favorite account link %s/%s: %w", itemID, key, err)
			}
		}
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit favorite account links sync: %w", err)
	}
	return nil
}

func (r *favoriteRepository) UpdateKind(ctx context.Context, id int64, kind, kindSource string) error {
	_, err := r.db.ExecContext(ctx,
		`UPDATE favorites SET kind = ?, kind_source = ?, updated_at = ? WHERE id = ?`,
		kind, kindSource, formatTime(time.Now().UTC()), id,
	)
	if err != nil {
		return fmt.Errorf("update favorite kind: %w", err)
	}
	return nil
}

func (r *favoriteRepository) UpdateContent(ctx context.Context, id int64, content string) error {
	_, err := r.db.ExecContext(ctx,
		`UPDATE favorites SET content = ?, updated_at = ? WHERE id = ?`,
		content, formatTime(time.Now().UTC()), id,
	)
	if err != nil {
		return fmt.Errorf("update favorite content: %w", err)
	}
	return nil
}

func (r *favoriteRepository) CountBySource(ctx context.Context) (map[string]int64, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT source, COUNT(*) FROM favorites GROUP BY source`)
	if err != nil {
		return nil, fmt.Errorf("count favorites by source: %w", err)
	}
	defer rows.Close()
	result := make(map[string]int64)
	for rows.Next() {
		var source string
		var count int64
		if err := rows.Scan(&source, &count); err != nil {
			return nil, fmt.Errorf("scan favorite counts: %w", err)
		}
		result[source] = count
	}
	return result, rows.Err()
}

func (r *favoriteRepository) FindCachedEntryContent(ctx context.Context, rawURL string, patterns []string) (string, error) {
	conds := []string{"url = ?"}
	args := []interface{}{rawURL}
	for _, pattern := range patterns {
		pattern = strings.TrimSpace(pattern)
		if pattern == "" {
			continue
		}
		conds = append(conds, "url LIKE ?")
		args = append(args, pattern)
	}
	query := `SELECT COALESCE(NULLIF(TRIM(readable_content), ''), content)
		FROM entries
		WHERE (` + strings.Join(conds, " OR ") + `)
		  AND (TRIM(COALESCE(readable_content, '')) != '' OR TRIM(COALESCE(content, '')) != '')
		ORDER BY updated_at DESC
		LIMIT 1`
	var content string
	if err := r.db.QueryRowContext(ctx, query, args...).Scan(&content); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return "", nil
		}
		return "", fmt.Errorf("find cached entry content: %w", err)
	}
	return strings.TrimSpace(content), nil
}
