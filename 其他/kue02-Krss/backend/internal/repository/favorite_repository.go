//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package repository

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/pkg/snowflake"
)

// FavoriteListParams 收藏列表查询参数。
type FavoriteListParams struct {
	Source  string // 空 = 全部来源
	Kind    string // 空 = 全部类型（video / article / picture / podcast / notification / social / other）
	Account string // 空 = 全部账号；按 favorite_accounts 关联筛选某个来源账号
	Folder  string // 空 = 全部收藏夹；按平台收藏夹名称精确筛选
	Query   string // 标题/作者/收藏夹模糊搜索
	Limit   int
	Offset  int
}

// FavoriteFolderCount 收藏夹筛选分组：收藏夹名称绑定来源（同名的不同站点收藏夹分别计数）。
type FavoriteFolderCount struct {
	Source string `json:"source"`
	Folder string `json:"folder"`
	Count  int64  `json:"count"`
}

type FavoriteRepository interface {
	// UpsertMany 按 (source, source_item_id) 幂等写入；新增或覆盖字段。
	UpsertMany(ctx context.Context, items []model.Favorite) error
	// List 按收藏时间倒序分页，同时返回满足筛选条件的总数。
	List(ctx context.Context, params FavoriteListParams) ([]model.Favorite, int64, error)
	// ListFolders 按来源 + 收藏夹名称统计条目数（空收藏夹不返回）；source/account 可选，
	// 让第一栏的收藏夹列表跟随当前来源与账号范围，不受收藏夹自身筛选影响。
	ListFolders(ctx context.Context, source, account string) ([]FavoriteFolderCount, error)
	GetByID(ctx context.Context, id int64) (model.Favorite, error)
	// ListSavedAt 返回某来源已有的 source_item_id -> saved_at，供适配器在平台不提供
	// 收藏时间（X 书签）时保留首次同步时间，避免排序每次刷新被打乱。
	ListSavedAt(ctx context.Context, source string) (map[string]time.Time, error)
	// ListURLIndex 返回某来源已有收藏的 URL -> source_item_id，供同步时做跨账号 URL 去重，
	// 避免 Cookie 账号与公开主页收藏同一视频时重复入库 / 反复抖动。
	ListURLIndex(ctx context.Context, source string) (map[string]string, error)
	Delete(ctx context.Context, id int64) error
	// DeleteMissing 删除该来源中不在 keepIDs 里的条目（平台侧已取消收藏），返回删除条数。
	DeleteMissing(ctx context.Context, source string, keepIDs []string) (int64, error)
	// DeleteMissingForAccount 只清理「该账号已取消」的条目：source 内不在 keepIDs 且
	// 没有关联到其他账号的条目才删除，避免单个账号刷新误删其他账号的收藏。
	DeleteMissingForAccount(ctx context.Context, source, accountKey string, keepIDs []string) (int64, error)
	// DeleteAccountData 删除账号时立即清理该账号名下的收藏范围、范围条目关联与专属收藏；
	// 同时被其他账号收藏的条目只解除归属，不删除条目。
	DeleteAccountData(ctx context.Context, source, accountKey string) (int64, error)
	// PruneLegacyPublicOutOfScope 清理公开账号名下已不属于收藏范围的历史条目（如 B站「公开点赞」、
	// 知乎「公开动态」）：即使本次刷新被截断也能按明确的范围口径清掉旧数据；只删仅关联该公开账号
	// 的条目，与其他账号（如登录态）共享的条目不动，避免误删登录收藏。
	PruneLegacyPublicOutOfScope(ctx context.Context, source, accountKey string, legacyFolders []string, legacyIDPrefix string) (int64, error)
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
	// ListScopes 列出分页抓取范围状态（source/account 可选，空 = 全部）。
	ListScopes(ctx context.Context, source, account string) ([]model.FavoriteScope, error)
	// GetScopeByID 按 id 取一条分页抓取范围。
	GetScopeByID(ctx context.Context, id int64) (model.FavoriteScope, error)
	// UpsertScope 按 scope_key 幂等写入分页抓取范围状态，返回带 id 的结果。
	UpsertScope(ctx context.Context, scope model.FavoriteScope) (model.FavoriteScope, error)
	// DeleteScopes 删除指定的分页抓取范围记录（清理已消失的收藏夹）。
	DeleteScopes(ctx context.Context, ids []int64) error
	// DeleteFavoritesForScope 删除仅属于该账号且只在该 scope 里的收藏（已删除的收藏夹/合集）。
	// 条目仍属于其它 scope 或其它账号时只解除本范围归属，不删除条目本身。
	DeleteFavoritesForScope(ctx context.Context, source, accountKey, scopeKey string) (int64, error)
	// DeleteMissingInScope 已完全加载的范围刷新首页时，删掉不在最新列表里的旧条目（取消收藏）。
	// 同样只删除不再属于任何其它 scope / 账号的条目。
	DeleteMissingInScope(ctx context.Context, source, accountKey, scopeKey string, keepIDs []string) (int64, error)
	// AddAccountLinks 为账号追加收藏归属（增量同步不清空旧关联，只补新拉到的条目）。
	AddAccountLinks(ctx context.Context, source, accountKey string, itemIDs []string) error
	// AddScopeLinks 为分页范围追加条目归属（同一收藏可同时属于多个收藏夹/合集范围）。
	AddScopeLinks(ctx context.Context, source, scopeKey string, itemIDs []string) error
	// LinkLegacyItemsToScope 把升级前没有 scope_key 的历史收藏按收藏夹名/前缀/条目 ID 前缀
	// 关联到新建的渐进式范围，返回关联条数。
	LinkLegacyItemsToScope(ctx context.Context, source, accountKey, scopeKey, folder string, folderPrefix bool, sourceItemPrefix string) (int64, error)
	// CountByFolderForAccount 统计某账号名下某收藏夹名已有的本地收藏数（升级兼容辅助）。
	CountByFolderForAccount(ctx context.Context, source, accountKey, folder string) (int64, error)
}

type favoriteRepository struct {
	db *sql.DB
}

func NewFavoriteRepository(db *sql.DB) FavoriteRepository {
	return &favoriteRepository{db: db}
}

const favoriteColumns = `id, source, source_item_id, title, url, author, author_url, cover_url, summary, content, folder, scope_key, kind, kind_source, published_at, saved_at, source_meta, stats_json, created_at, updated_at`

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
			summary, content, folder, scope_key, kind, kind_source, published_at, saved_at, source_meta, stats_json, created_at, updated_at
		) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
			-- 本次没带范围（旧版同步/测试）时保留原范围，避免把渐进同步条目打回空
			scope_key = CASE WHEN excluded.scope_key != '' THEN excluded.scope_key ELSE favorites.scope_key END,
			-- 用户手动标注过的类型同步时不被自动分类覆盖
			kind = CASE WHEN favorites.kind_source = 'manual' THEN favorites.kind ELSE excluded.kind END,
			kind_source = CASE WHEN favorites.kind_source = 'manual' THEN 'manual' ELSE excluded.kind_source END,
			published_at = excluded.published_at,
			saved_at = excluded.saved_at,
			source_meta = excluded.source_meta,
			-- 本次没带统计计数时保留上次存下来的，不要清空
			stats_json = CASE WHEN excluded.stats_json != '' THEN excluded.stats_json ELSE favorites.stats_json END,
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
		// 防御：任何入库路径都不允许把零值 saved_at 写成 0001-01-01。
		savedAt := item.SavedAt
		if savedAt.IsZero() {
			savedAt = created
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
			item.CoverURL, item.Summary, item.Content, item.Folder, item.ScopeKey, kind, kindSource, published, formatTime(savedAt),
			item.SourceMeta, item.Stats, formatTime(created), formatTime(now),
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
	if folder := strings.TrimSpace(params.Folder); folder != "" {
		clauses = append(clauses, "folder = ?")
		args = append(args, folder)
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

func (r *favoriteRepository) ListFolders(ctx context.Context, source, account string) ([]FavoriteFolderCount, error) {
	clauses := []string{"TRIM(folder) <> ''"}
	args := make([]interface{}, 0, 2)
	if source != "" {
		clauses = append(clauses, "source = ?")
		args = append(args, source)
	}
	if account != "" {
		clauses = append(clauses, "EXISTS (SELECT 1 FROM favorite_accounts fa WHERE fa.favorite_id = favorites.id AND fa.account_key = ?)")
		args = append(args, account)
	}
	query := "SELECT source, folder, COUNT(*) FROM favorites WHERE " +
		strings.Join(clauses, " AND ") +
		" GROUP BY source, folder ORDER BY COUNT(*) DESC, source ASC, folder ASC"
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list favorite folders: %w", err)
	}
	folders := make([]FavoriteFolderCount, 0)
	seen := make(map[string]bool)
	for rows.Next() {
		var row FavoriteFolderCount
		if err := rows.Scan(&row.Source, &row.Folder, &row.Count); err != nil {
			rows.Close()
			return nil, fmt.Errorf("scan favorite folder: %w", err)
		}
		folders = append(folders, row)
		seen[row.Source+"\x00"+row.Folder] = true
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return nil, fmt.Errorf("iterate favorite folders: %w", err)
	}
	rows.Close()

	// 懒加载只拉了各收藏夹首页；还没开始拉（首拉失败/风控冷却）或本来就是空的收藏夹
	// 没有任何 favorites 行，但范围已发现并入库。这里把 scope 的收藏夹也补进来，
	// 保证第一栏的「收藏夹」列表完整，点进去再续拉。知乎赞同范围按内容类型拆成
	// 「赞同的回答/文章…」行，不能直接拿范围名「赞同」当收藏夹行。
	scopeClauses := []string{"TRIM(folder) <> ''", "kind <> 'zhihu_voted'"}
	scopeArgs := make([]interface{}, 0, 2)
	if source != "" {
		scopeClauses = append(scopeClauses, "source = ?")
		scopeArgs = append(scopeArgs, source)
	}
	if account != "" {
		scopeClauses = append(scopeClauses, "account_key = ?")
		scopeArgs = append(scopeArgs, account)
	}
	scopeQuery := "SELECT DISTINCT source, folder FROM favorite_scopes WHERE " + strings.Join(scopeClauses, " AND ")
	scopeRows, err := r.db.QueryContext(ctx, scopeQuery, scopeArgs...)
	if err != nil {
		return nil, fmt.Errorf("list favorite scope folders: %w", err)
	}
	defer scopeRows.Close()
	for scopeRows.Next() {
		var src, folder string
		if err := scopeRows.Scan(&src, &folder); err != nil {
			return nil, fmt.Errorf("scan favorite scope folder: %w", err)
		}
		key := src + "\x00" + folder
		if seen[key] {
			continue
		}
		seen[key] = true
		folders = append(folders, FavoriteFolderCount{Source: src, Folder: folder, Count: 0})
	}
	if err := scopeRows.Err(); err != nil {
		return nil, fmt.Errorf("iterate favorite scope folders: %w", err)
	}
	sort.SliceStable(folders, func(i, j int) bool {
		if folders[i].Count != folders[j].Count {
			return folders[i].Count > folders[j].Count
		}
		if folders[i].Source != folders[j].Source {
			return folders[i].Source < folders[j].Source
		}
		return folders[i].Folder < folders[j].Folder
	})
	return folders, nil
}

func scanFavorite(row rowScanner) (model.Favorite, error) {
	var item model.Favorite
	var published sql.NullString
	var savedAt, createdAt, updatedAt string
	if err := row.Scan(
		&item.ID, &item.Source, &item.SourceItemID, &item.Title, &item.URL, &item.Author,
		&item.AuthorURL, &item.CoverURL, &item.Summary, &item.Content, &item.Folder, &item.ScopeKey, &item.Kind, &item.KindSource, &published,
		&savedAt, &item.SourceMeta, &item.Stats, &createdAt, &updatedAt,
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

func (r *favoriteRepository) ListURLIndex(ctx context.Context, source string) (map[string]string, error) {
	// 优先保留 Cookie 来源的 source_item_id（非 public: 前缀），已有历史重复时以它作为规范条目。
	rows, err := r.db.QueryContext(ctx, `
		SELECT url, source_item_id FROM favorites
		WHERE source = ? AND TRIM(url) <> ''
		ORDER BY CASE WHEN source_item_id LIKE 'public:%' THEN 1 ELSE 0 END, id ASC
	`, source)
	if err != nil {
		return nil, fmt.Errorf("list favorite url index: %w", err)
	}
	defer rows.Close()
	result := make(map[string]string)
	for rows.Next() {
		var rawURL, itemID string
		if err := rows.Scan(&rawURL, &itemID); err != nil {
			return nil, fmt.Errorf("scan favorite url index: %w", err)
		}
		rawURL = strings.TrimSpace(rawURL)
		itemID = strings.TrimSpace(itemID)
		if rawURL == "" || itemID == "" {
			continue
		}
		if _, exists := result[rawURL]; !exists {
			result[rawURL] = itemID
		}
	}
	return result, rows.Err()
}

func (r *favoriteRepository) Delete(ctx context.Context, id int64) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM favorites WHERE id = ?`, id)
	if err != nil {
		return fmt.Errorf("delete favorite: %w", err)
	}
	if err := r.deleteFavoriteAICache(ctx, []int64{id}); err != nil {
		return fmt.Errorf("delete favorite ai cache: %w", err)
	}
	return nil
}

// deleteFavoriteAICache 清理指定收藏的 AI 译文 / 摘要缓存。
func (r *favoriteRepository) deleteFavoriteAICache(ctx context.Context, ids []int64) error {
	if len(ids) == 0 {
		return nil
	}
	payload, err := json.Marshal(ids)
	if err != nil {
		return err
	}
	if _, err := r.db.ExecContext(ctx, `DELETE FROM favorite_ai_translations WHERE favorite_id IN (SELECT value FROM json_each(?))`, string(payload)); err != nil {
		return err
	}
	_, err = r.db.ExecContext(ctx, `DELETE FROM favorite_ai_summaries WHERE favorite_id IN (SELECT value FROM json_each(?))`, string(payload))
	return err
}

// selectFavoriteIDs 按给定 SQL 选出收藏 id（占位符参数由 args 提供）。
func (r *favoriteRepository) selectFavoriteIDs(ctx context.Context, query string, args ...interface{}) ([]int64, error) {
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	ids := make([]int64, 0)
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		ids = append(ids, id)
	}
	return ids, rows.Err()
}

func (r *favoriteRepository) DeleteMissing(ctx context.Context, source string, keepIDs []string) (int64, error) {
	if keepIDs == nil {
		keepIDs = []string{}
	}
	payload, err := json.Marshal(keepIDs)
	if err != nil {
		return 0, fmt.Errorf("encode favorite keep ids: %w", err)
	}
	ids, err := r.selectFavoriteIDs(ctx, `SELECT id FROM favorites WHERE source = ? AND source_item_id NOT IN (SELECT value FROM json_each(?))`, source, string(payload))
	if err != nil {
		return 0, fmt.Errorf("select missing favorites: %w", err)
	}
	res, err := r.db.ExecContext(ctx, `
		DELETE FROM favorites
		WHERE source = ? AND source_item_id NOT IN (SELECT value FROM json_each(?))
	`, source, string(payload))
	if err != nil {
		return 0, fmt.Errorf("delete missing favorites: %w", err)
	}
	if err := r.deleteFavoriteAICache(ctx, ids); err != nil {
		return 0, fmt.Errorf("delete missing favorite ai cache: %w", err)
	}
	deleted, _ := res.RowsAffected()
	return deleted, nil
}

func (r *favoriteRepository) DeleteAccountData(ctx context.Context, source, accountKey string) (int64, error) {
	source = strings.TrimSpace(source)
	accountKey = strings.TrimSpace(accountKey)
	if source == "" || accountKey == "" {
		return 0, nil
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("begin delete account data: %w", err)
	}
	defer tx.Rollback()

	scopeRows, err := tx.QueryContext(ctx, `
		SELECT scope_key FROM favorite_scopes WHERE source = ? AND account_key = ?
	`, source, accountKey)
	if err != nil {
		return 0, fmt.Errorf("select account scope keys: %w", err)
	}
	scopeKeys := make([]string, 0)
	for scopeRows.Next() {
		var key string
		if err := scopeRows.Scan(&key); err != nil {
			scopeRows.Close()
			return 0, fmt.Errorf("scan account scope key: %w", err)
		}
		if strings.TrimSpace(key) != "" {
			scopeKeys = append(scopeKeys, key)
		}
	}
	if err := scopeRows.Err(); err != nil {
		scopeRows.Close()
		return 0, fmt.Errorf("iterate account scope keys: %w", err)
	}
	scopeRows.Close()
	scopePayload, _ := json.Marshal(scopeKeys)

	candidateRows, err := tx.QueryContext(ctx, `
		SELECT DISTINCT f.id
		FROM favorites f
		WHERE f.source = ?
		  AND (
			EXISTS (
				SELECT 1 FROM favorite_accounts fa
				WHERE fa.favorite_id = f.id AND fa.source = f.source AND fa.account_key = ?
			)
			OR f.scope_key IN (SELECT value FROM json_each(?))
		  )
	`, source, accountKey, string(scopePayload))
	if err != nil {
		return 0, fmt.Errorf("select account favorite ids: %w", err)
	}
	candidates := make([]int64, 0)
	for candidateRows.Next() {
		var id int64
		if err := candidateRows.Scan(&id); err != nil {
			candidateRows.Close()
			return 0, fmt.Errorf("scan account favorite id: %w", err)
		}
		candidates = append(candidates, id)
	}
	if err := candidateRows.Err(); err != nil {
		candidateRows.Close()
		return 0, fmt.Errorf("iterate account favorite ids: %w", err)
	}
	candidateRows.Close()

	if _, err := tx.ExecContext(ctx, `
		DELETE FROM favorite_scope_items
		WHERE source = ? AND scope_key IN (SELECT value FROM json_each(?))
	`, source, string(scopePayload)); err != nil {
		return 0, fmt.Errorf("delete account scope links: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `
		DELETE FROM favorite_scopes WHERE source = ? AND account_key = ?
	`, source, accountKey); err != nil {
		return 0, fmt.Errorf("delete account scopes: %w", err)
	}
	deleted := int64(0)
	if len(candidates) > 0 {
		candidatePayload, _ := json.Marshal(candidates)
		res, err := tx.ExecContext(ctx, `
			DELETE FROM favorites
			WHERE source = ?
			  AND id IN (SELECT value FROM json_each(?))
			  AND NOT EXISTS (
				SELECT 1 FROM favorite_accounts other
				WHERE other.favorite_id = favorites.id
				  AND other.source = favorites.source
				  AND other.account_key <> ?
			  )
			  AND NOT EXISTS (
				SELECT 1 FROM favorite_scope_items other_scope
				WHERE other_scope.favorite_id = favorites.id
				  AND other_scope.source = favorites.source
			  )
		`, source, string(candidatePayload), accountKey)
		if err != nil {
			return 0, fmt.Errorf("delete account exclusive favorites: %w", err)
		}
		deleted, _ = res.RowsAffected()
	}
	if _, err := tx.ExecContext(ctx, `
		DELETE FROM favorite_accounts WHERE source = ? AND account_key = ?
	`, source, accountKey); err != nil {
		return 0, fmt.Errorf("delete account favorite links: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `
		UPDATE favorites SET scope_key = ''
		WHERE source = ? AND scope_key IN (SELECT value FROM json_each(?))
	`, source, string(scopePayload)); err != nil {
		return 0, fmt.Errorf("clear removed account scope keys: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `
		DELETE FROM favorite_scope_items
		WHERE NOT EXISTS (SELECT 1 FROM favorites f WHERE f.id = favorite_scope_items.favorite_id)
	`); err != nil {
		return 0, fmt.Errorf("clean orphan scope links: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `
		DELETE FROM favorite_accounts
		WHERE NOT EXISTS (SELECT 1 FROM favorites f WHERE f.id = favorite_accounts.favorite_id)
	`); err != nil {
		return 0, fmt.Errorf("clean orphan account links: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("commit delete account data: %w", err)
	}
	return deleted, nil
}

func (r *favoriteRepository) DeleteMissingForAccount(ctx context.Context, source, accountKey string, keepIDs []string) (int64, error) {
	if keepIDs == nil {
		keepIDs = []string{}
	}
	payload, err := json.Marshal(keepIDs)
	if err != nil {
		return 0, fmt.Errorf("encode favorite keep ids: %w", err)
	}
	// 只清理目标账号自己名下（有目标账号关联）、且未被其他账号关联、且本次未抓到的条目；
	// 未关联任何账号的历史/遗留条目不动，避免升级迁移刚回填后误删其他账号旧收藏。
	// 调用方必须在本方法之后再执行 SyncAccountLinks（本方法依赖旧的账号关联判断归属）。
	ids, err := r.selectFavoriteIDs(ctx, `
		SELECT id FROM favorites
		WHERE source = ?
		  AND source_item_id NOT IN (SELECT value FROM json_each(?))
		  AND EXISTS (
			SELECT 1 FROM favorite_accounts own
			WHERE own.favorite_id = favorites.id
			  AND own.source = favorites.source
			  AND own.account_key = ?
		  )
		  AND NOT EXISTS (
			SELECT 1 FROM favorite_accounts other
			WHERE other.favorite_id = favorites.id
			  AND other.source = favorites.source
			  AND other.account_key <> ?
		  )
	`, source, string(payload), accountKey, accountKey)
	if err != nil {
		return 0, fmt.Errorf("select missing favorites for account: %w", err)
	}
	res, err := r.db.ExecContext(ctx, `
		DELETE FROM favorites
		WHERE source = ?
		  AND source_item_id NOT IN (SELECT value FROM json_each(?))
		  AND EXISTS (
			SELECT 1 FROM favorite_accounts own
			WHERE own.favorite_id = favorites.id
			  AND own.source = favorites.source
			  AND own.account_key = ?
		  )
		  AND NOT EXISTS (
			SELECT 1 FROM favorite_accounts other
			WHERE other.favorite_id = favorites.id
			  AND other.source = favorites.source
			  AND other.account_key <> ?
		  )
	`, source, string(payload), accountKey, accountKey)
	if err != nil {
		return 0, fmt.Errorf("delete missing favorites for account: %w", err)
	}
	if err := r.deleteFavoriteAICache(ctx, ids); err != nil {
		return 0, fmt.Errorf("delete missing favorite ai cache for account: %w", err)
	}
	deleted, _ := res.RowsAffected()
	return deleted, nil
}

func (r *favoriteRepository) PruneLegacyPublicOutOfScope(ctx context.Context, source, accountKey string, legacyFolders []string, legacyIDPrefix string) (int64, error) {
	folders := make([]string, 0, len(legacyFolders))
	for _, folder := range legacyFolders {
		if trimmed := strings.TrimSpace(folder); trimmed != "" {
			folders = append(folders, trimmed)
		}
	}
	legacyIDPrefix = strings.TrimSpace(legacyIDPrefix)
	if len(folders) == 0 && legacyIDPrefix == "" {
		return 0, nil
	}
	payload, err := json.Marshal(folders)
	if err != nil {
		return 0, fmt.Errorf("encode legacy favorite folders: %w", err)
	}
	scope := "TRIM(folder) IN (SELECT value FROM json_each(?))"
	args := []interface{}{source, string(payload)}
	if legacyIDPrefix != "" {
		scope = "(" + scope + " OR source_item_id LIKE ? ESCAPE '\\')"
		args = append(args, escapeLikePattern(legacyIDPrefix)+"%")
	}
	args = append(args, accountKey, accountKey)
	selectArgs := append([]interface{}{source}, args[1:]...)
	ids, err := r.selectFavoriteIDs(ctx, `
		SELECT id FROM favorites
		WHERE source = ?
		  AND `+scope+`
		  AND EXISTS (
			SELECT 1 FROM favorite_accounts own
			WHERE own.favorite_id = favorites.id
			  AND own.source = favorites.source
			  AND own.account_key = ?
		  )
		  AND NOT EXISTS (
			SELECT 1 FROM favorite_accounts other
			WHERE other.favorite_id = favorites.id
			  AND other.source = favorites.source
			  AND other.account_key <> ?
		  )
	`, selectArgs...)
	if err != nil {
		return 0, fmt.Errorf("select pruned legacy public favorites: %w", err)
	}
	res, err := r.db.ExecContext(ctx, `
		DELETE FROM favorites
		WHERE source = ?
		  AND `+scope+`
		  AND EXISTS (
			SELECT 1 FROM favorite_accounts own
			WHERE own.favorite_id = favorites.id
			  AND own.source = favorites.source
			  AND own.account_key = ?
		  )
		  AND NOT EXISTS (
			SELECT 1 FROM favorite_accounts other
			WHERE other.favorite_id = favorites.id
			  AND other.source = favorites.source
			  AND other.account_key <> ?
		  )
	`, args...)
	if err != nil {
		return 0, fmt.Errorf("prune legacy public favorites: %w", err)
	}
	if err := r.deleteFavoriteAICache(ctx, ids); err != nil {
		return 0, fmt.Errorf("delete pruned favorite ai cache: %w", err)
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

const favoriteScopeColumns = `id, scope_key, source, account_key, kind, external_key, folder, title, total, loaded, next_cursor, has_more, meta, last_error, synced_at, loaded_at, created_at, updated_at`

func scanFavoriteScope(row rowScanner) (model.FavoriteScope, error) {
	var scope model.FavoriteScope
	var hasMore int
	var syncedAt, loadedAt sql.NullString
	var createdAt, updatedAt string
	if err := row.Scan(
		&scope.ID, &scope.ScopeKey, &scope.Source, &scope.AccountKey, &scope.Kind, &scope.ExternalKey,
		&scope.Folder, &scope.Title, &scope.Total, &scope.Loaded, &scope.NextCursor, &hasMore,
		&scope.Meta, &scope.LastError, &syncedAt, &loadedAt, &createdAt, &updatedAt,
	); err != nil {
		return model.FavoriteScope{}, fmt.Errorf("scan favorite scope: %w", err)
	}
	scope.HasMore = hasMore != 0
	if syncedAt.Valid && syncedAt.String != "" {
		if t, err := parseTime(syncedAt.String); err == nil {
			scope.SyncedAt = &t
		}
	}
	if loadedAt.Valid && loadedAt.String != "" {
		if t, err := parseTime(loadedAt.String); err == nil {
			scope.LoadedAt = &t
		}
	}
	scope.CreatedAt, _ = parseTime(createdAt)
	scope.UpdatedAt, _ = parseTime(updatedAt)
	if strings.TrimSpace(scope.Meta) == "" {
		scope.Meta = "{}"
	}
	return scope, nil
}

func (r *favoriteRepository) ListScopes(ctx context.Context, source, account string) ([]model.FavoriteScope, error) {
	clauses := []string{"1 = 1"}
	args := make([]interface{}, 0, 2)
	if source = strings.TrimSpace(source); source != "" {
		clauses = append(clauses, "source = ?")
		args = append(args, source)
	}
	if account = strings.TrimSpace(account); account != "" {
		clauses = append(clauses, "account_key = ?")
		args = append(args, account)
	}
	rows, err := r.db.QueryContext(ctx,
		"SELECT "+favoriteScopeColumns+" FROM favorite_scopes WHERE "+strings.Join(clauses, " AND ")+" ORDER BY source ASC, folder ASC, title ASC, id ASC",
		args...,
	)
	if err != nil {
		return nil, fmt.Errorf("list favorite scopes: %w", err)
	}
	defer rows.Close()
	scopes := make([]model.FavoriteScope, 0)
	for rows.Next() {
		scope, err := scanFavoriteScope(rows)
		if err != nil {
			return nil, err
		}
		scopes = append(scopes, scope)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate favorite scopes: %w", err)
	}
	return scopes, nil
}

func (r *favoriteRepository) GetScopeByID(ctx context.Context, id int64) (model.FavoriteScope, error) {
	row := r.db.QueryRowContext(ctx, "SELECT "+favoriteScopeColumns+" FROM favorite_scopes WHERE id = ?", id)
	return scanFavoriteScope(row)
}

func (r *favoriteRepository) UpsertScope(ctx context.Context, scope model.FavoriteScope) (model.FavoriteScope, error) {
	if scope.ID == 0 {
		scope.ID = snowflake.NextID()
	}
	now := scope.UpdatedAt
	if now.IsZero() {
		now = time.Now().UTC()
	}
	created := scope.CreatedAt
	if created.IsZero() {
		created = now
	}
	hasMore := 0
	if scope.HasMore {
		hasMore = 1
	}
	meta := strings.TrimSpace(scope.Meta)
	if meta == "" {
		meta = "{}"
	}
	var syncedAt, loadedAt interface{}
	if scope.SyncedAt != nil && !scope.SyncedAt.IsZero() {
		syncedAt = formatTime(*scope.SyncedAt)
	}
	if scope.LoadedAt != nil && !scope.LoadedAt.IsZero() {
		loadedAt = formatTime(*scope.LoadedAt)
	}
	if _, err := r.db.ExecContext(ctx, `
		INSERT INTO favorite_scopes (
			id, scope_key, source, account_key, kind, external_key, folder, title,
			total, loaded, next_cursor, has_more, meta, last_error, synced_at, loaded_at, created_at, updated_at
		) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(scope_key) DO UPDATE SET
			source = excluded.source,
			account_key = excluded.account_key,
			kind = excluded.kind,
			external_key = excluded.external_key,
			folder = excluded.folder,
			title = excluded.title,
			total = excluded.total,
			loaded = excluded.loaded,
			next_cursor = excluded.next_cursor,
			has_more = excluded.has_more,
			meta = excluded.meta,
			last_error = excluded.last_error,
			synced_at = excluded.synced_at,
			loaded_at = excluded.loaded_at,
			updated_at = excluded.updated_at
	`,
		scope.ID, scope.ScopeKey, scope.Source, scope.AccountKey, scope.Kind, scope.ExternalKey,
		scope.Folder, scope.Title, scope.Total, scope.Loaded, scope.NextCursor, hasMore,
		meta, scope.LastError, syncedAt, loadedAt, formatTime(created), formatTime(now),
	); err != nil {
		return model.FavoriteScope{}, fmt.Errorf("upsert favorite scope: %w", err)
	}
	row := r.db.QueryRowContext(ctx, "SELECT "+favoriteScopeColumns+" FROM favorite_scopes WHERE scope_key = ?", scope.ScopeKey)
	return scanFavoriteScope(row)
}

func (r *favoriteRepository) DeleteScopes(ctx context.Context, ids []int64) error {
	if len(ids) == 0 {
		return nil
	}
	payload, err := json.Marshal(ids)
	if err != nil {
		return fmt.Errorf("encode favorite scope ids: %w", err)
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin delete favorite scopes: %w", err)
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx, `
		DELETE FROM favorite_scope_items
		WHERE EXISTS (
			SELECT 1 FROM favorite_scopes s
			WHERE s.id IN (SELECT value FROM json_each(?))
			  AND s.source = favorite_scope_items.source
			  AND s.scope_key = favorite_scope_items.scope_key
		)
	`, string(payload)); err != nil {
		return fmt.Errorf("delete favorite scope item links: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM favorite_scopes WHERE id IN (SELECT value FROM json_each(?))`, string(payload)); err != nil {
		return fmt.Errorf("delete favorite scopes: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit delete favorite scopes: %w", err)
	}
	return nil
}

type favoriteQueryer interface {
	QueryContext(ctx context.Context, query string, args ...interface{}) (*sql.Rows, error)
}

func (r *favoriteRepository) scopeCandidateIDs(ctx context.Context, q favoriteQueryer, source, scopeKey string) ([]int64, error) {
	rows, err := q.QueryContext(ctx, `
		SELECT id FROM favorites
		WHERE source = ?
		  AND (
			scope_key = ?
			OR id IN (SELECT favorite_id FROM favorite_scope_items WHERE source = ? AND scope_key = ?)
		  )
	`, source, scopeKey, source, scopeKey)
	if err != nil {
		return nil, fmt.Errorf("select scope candidate favorites: %w", err)
	}
	defer rows.Close()
	ids := make([]int64, 0)
	seen := make(map[int64]bool)
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, fmt.Errorf("scan scope candidate favorite: %w", err)
		}
		if !seen[id] {
			seen[id] = true
			ids = append(ids, id)
		}
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate scope candidate favorites: %w", err)
	}
	return ids, nil
}

// deleteOrphanFavorites 删除给定候选中：仅关联该账号、且不再属于任何其它范围/账号的条目。
// 调用前本范围的 favorite_scope_items 关联应已解除（或不在 keep 里）。
func (r *favoriteRepository) deleteOrphanFavorites(ctx context.Context, tx *sql.Tx, source, accountKey string, candidateIDs []int64) (int64, error) {
	if len(candidateIDs) == 0 {
		return 0, nil
	}
	payload, err := json.Marshal(candidateIDs)
	if err != nil {
		return 0, fmt.Errorf("encode candidate favorite ids: %w", err)
	}
	res, err := tx.ExecContext(ctx, `
		DELETE FROM favorites
		WHERE source = ?
		  AND id IN (SELECT value FROM json_each(?))
		  AND EXISTS (
			SELECT 1 FROM favorite_accounts own
			WHERE own.favorite_id = favorites.id
			  AND own.source = favorites.source
			  AND own.account_key = ?
		  )
		  AND NOT EXISTS (
			SELECT 1 FROM favorite_accounts other
			WHERE other.favorite_id = favorites.id
			  AND other.source = favorites.source
			  AND other.account_key <> ?
		  )
		  AND NOT EXISTS (
			SELECT 1 FROM favorite_scope_items other_scope
			WHERE other_scope.favorite_id = favorites.id
			  AND other_scope.source = favorites.source
		  )
	`, source, string(payload), accountKey, accountKey)
	if err != nil {
		return 0, fmt.Errorf("delete orphan favorites: %w", err)
	}
	deleted, _ := res.RowsAffected()
	if deleted > 0 {
		if _, err := tx.ExecContext(ctx, `
			DELETE FROM favorite_accounts
			WHERE favorite_id IN (SELECT value FROM json_each(?))
			  AND NOT EXISTS (SELECT 1 FROM favorites WHERE id = favorite_accounts.favorite_id)
		`, string(payload)); err != nil {
			return 0, fmt.Errorf("clean orphan favorite account links: %w", err)
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM favorite_ai_translations WHERE favorite_id IN (SELECT value FROM json_each(?))`, string(payload)); err != nil {
			return 0, fmt.Errorf("clean orphan favorite ai translations: %w", err)
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM favorite_ai_summaries WHERE favorite_id IN (SELECT value FROM json_each(?))`, string(payload)); err != nil {
			return 0, fmt.Errorf("clean orphan favorite ai summaries: %w", err)
		}
	}
	return deleted, nil
}

func (r *favoriteRepository) DeleteFavoritesForScope(ctx context.Context, source, accountKey, scopeKey string) (int64, error) {
	source = strings.TrimSpace(source)
	accountKey = strings.TrimSpace(accountKey)
	scopeKey = strings.TrimSpace(scopeKey)
	if source == "" || accountKey == "" || scopeKey == "" {
		return 0, nil
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("begin delete favorites for scope: %w", err)
	}
	defer tx.Rollback()
	candidates, err := r.scopeCandidateIDs(ctx, tx, source, scopeKey)
	if err != nil {
		return 0, err
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM favorite_scope_items WHERE source = ? AND scope_key = ?`, source, scopeKey); err != nil {
		return 0, fmt.Errorf("delete scope links: %w", err)
	}
	deleted, err := r.deleteOrphanFavorites(ctx, tx, source, accountKey, candidates)
	if err != nil {
		return 0, err
	}
	// 条目即使还属于其它收藏夹，也不再挂在这个被删除的范围名下。
	if len(candidates) > 0 {
		payload, _ := json.Marshal(candidates)
		if _, err := tx.ExecContext(ctx, `
			UPDATE favorites SET scope_key = ''
			WHERE source = ? AND scope_key = ? AND id IN (SELECT value FROM json_each(?))
		`, source, scopeKey, string(payload)); err != nil {
			return 0, fmt.Errorf("clear favorite scope key: %w", err)
		}
	}
	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("commit delete favorites for scope: %w", err)
	}
	return deleted, nil
}

func (r *favoriteRepository) DeleteMissingInScope(ctx context.Context, source, accountKey, scopeKey string, keepIDs []string) (int64, error) {
	source = strings.TrimSpace(source)
	accountKey = strings.TrimSpace(accountKey)
	scopeKey = strings.TrimSpace(scopeKey)
	if source == "" || accountKey == "" || scopeKey == "" {
		return 0, nil
	}
	if keepIDs == nil {
		keepIDs = []string{}
	}
	payloadKeep, err := json.Marshal(keepIDs)
	if err != nil {
		return 0, fmt.Errorf("encode scope keep ids: %w", err)
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("begin delete missing in scope: %w", err)
	}
	defer tx.Rollback()
	rows, err := tx.QueryContext(ctx, `
		SELECT DISTINCT f.id
		FROM favorites f
		WHERE f.source = ?
		  AND (
			f.scope_key = ?
			OR EXISTS (
				SELECT 1 FROM favorite_scope_items si
				WHERE si.favorite_id = f.id AND si.source = ? AND si.scope_key = ?
			)
		  )
		  AND EXISTS (
			SELECT 1 FROM favorite_accounts own
			WHERE own.favorite_id = f.id AND own.source = f.source AND own.account_key = ?
		  )
		  AND f.source_item_id NOT IN (SELECT value FROM json_each(?))
	`, source, scopeKey, source, scopeKey, accountKey, string(payloadKeep))
	if err != nil {
		return 0, fmt.Errorf("select missing favorites in scope: %w", err)
	}
	candidates := make([]int64, 0)
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return 0, fmt.Errorf("scan missing favorite in scope: %w", err)
		}
		candidates = append(candidates, id)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return 0, fmt.Errorf("iterate missing favorites in scope: %w", err)
	}
	rows.Close()
	if len(candidates) == 0 {
		if err := tx.Commit(); err != nil {
			return 0, fmt.Errorf("commit empty delete missing in scope: %w", err)
		}
		return 0, nil
	}
	payloadCandidates, _ := json.Marshal(candidates)
	if _, err := tx.ExecContext(ctx, `
		DELETE FROM favorite_scope_items
		WHERE source = ? AND scope_key = ? AND favorite_id IN (SELECT value FROM json_each(?))
	`, source, scopeKey, string(payloadCandidates)); err != nil {
		return 0, fmt.Errorf("delete missing scope links: %w", err)
	}
	deleted, err := r.deleteOrphanFavorites(ctx, tx, source, accountKey, candidates)
	if err != nil {
		return 0, err
	}
	if _, err := tx.ExecContext(ctx, `
		UPDATE favorites SET scope_key = ''
		WHERE source = ? AND scope_key = ? AND id IN (SELECT value FROM json_each(?))
	`, source, scopeKey, string(payloadCandidates)); err != nil {
		return 0, fmt.Errorf("clear missing favorite scope key: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("commit delete missing in scope: %w", err)
	}
	return deleted, nil
}

func (r *favoriteRepository) AddAccountLinks(ctx context.Context, source, accountKey string, itemIDs []string) error {
	accountKey = strings.TrimSpace(accountKey)
	if source == "" || accountKey == "" || len(itemIDs) == 0 {
		return nil
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin favorite account links add: %w", err)
	}
	defer tx.Rollback()
	stmt, err := tx.PrepareContext(ctx, `
		INSERT OR IGNORE INTO favorite_accounts (favorite_id, account_key, source, created_at)
		SELECT id, ?, ?, ? FROM favorites WHERE source = ? AND source_item_id = ?
	`)
	if err != nil {
		return fmt.Errorf("prepare favorite account link add: %w", err)
	}
	defer stmt.Close()
	now := formatTime(time.Now().UTC())
	seen := make(map[string]bool, len(itemIDs))
	for _, itemID := range itemIDs {
		itemID = strings.TrimSpace(itemID)
		if itemID == "" || seen[itemID] {
			continue
		}
		seen[itemID] = true
		if _, err := stmt.ExecContext(ctx, accountKey, source, now, source, itemID); err != nil {
			return fmt.Errorf("add favorite account link %s/%s: %w", itemID, accountKey, err)
		}
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit favorite account links add: %w", err)
	}
	return nil
}

func (r *favoriteRepository) AddScopeLinks(ctx context.Context, source, scopeKey string, itemIDs []string) error {
	source = strings.TrimSpace(source)
	scopeKey = strings.TrimSpace(scopeKey)
	if source == "" || scopeKey == "" || len(itemIDs) == 0 {
		return nil
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin favorite scope links add: %w", err)
	}
	defer tx.Rollback()
	stmt, err := tx.PrepareContext(ctx, `
		INSERT OR IGNORE INTO favorite_scope_items (favorite_id, scope_key, source, created_at)
		SELECT id, ?, ?, ? FROM favorites WHERE source = ? AND source_item_id = ?
	`)
	if err != nil {
		return fmt.Errorf("prepare favorite scope link add: %w", err)
	}
	defer stmt.Close()
	now := formatTime(time.Now().UTC())
	seen := make(map[string]bool, len(itemIDs))
	for _, itemID := range itemIDs {
		itemID = strings.TrimSpace(itemID)
		if itemID == "" || seen[itemID] {
			continue
		}
		seen[itemID] = true
		if _, err := stmt.ExecContext(ctx, scopeKey, source, now, source, itemID); err != nil {
			return fmt.Errorf("add favorite scope link %s: %w", itemID, err)
		}
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit favorite scope links add: %w", err)
	}
	return nil
}

func (r *favoriteRepository) LinkLegacyItemsToScope(ctx context.Context, source, accountKey, scopeKey, folder string, folderPrefix bool, sourceItemPrefix string) (int64, error) {
	source = strings.TrimSpace(source)
	accountKey = strings.TrimSpace(accountKey)
	scopeKey = strings.TrimSpace(scopeKey)
	folder = strings.TrimSpace(folder)
	sourceItemPrefix = strings.TrimSpace(sourceItemPrefix)
	if source == "" || accountKey == "" || scopeKey == "" || (folder == "" && sourceItemPrefix == "") {
		return 0, nil
	}
	clauses := []string{
		"f.source = ?",
		"fa.source = f.source",
		"fa.account_key = ?",
		"TRIM(f.scope_key) = ''",
	}
	args := []interface{}{source, accountKey}
	matchClauses := make([]string, 0, 2)
	if folder != "" {
		if folderPrefix {
			matchClauses = append(matchClauses, "substr(TRIM(f.folder), 1, length(?)) = ?")
			args = append(args, folder, folder)
		} else {
			matchClauses = append(matchClauses, "TRIM(f.folder) = ?")
			args = append(args, folder)
		}
	}
	if sourceItemPrefix != "" {
		matchClauses = append(matchClauses, "substr(f.source_item_id, 1, length(?)) = ?")
		args = append(args, sourceItemPrefix, sourceItemPrefix)
	}
	query := `
		SELECT DISTINCT f.id
		FROM favorites f
		JOIN favorite_accounts fa ON fa.favorite_id = f.id
		WHERE ` + strings.Join(clauses, " AND ") + `
		  AND (` + strings.Join(matchClauses, " OR ") + `)
	`
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return 0, fmt.Errorf("select legacy scope items: %w", err)
	}
	ids := make([]int64, 0)
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return 0, fmt.Errorf("scan legacy scope item: %w", err)
		}
		ids = append(ids, id)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return 0, fmt.Errorf("iterate legacy scope items: %w", err)
	}
	rows.Close()
	if len(ids) == 0 {
		return 0, nil
	}
	payload, err := json.Marshal(ids)
	if err != nil {
		return 0, fmt.Errorf("encode legacy scope item ids: %w", err)
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("begin link legacy scope items: %w", err)
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx, `
		UPDATE favorites SET scope_key = ?
		WHERE source = ? AND TRIM(scope_key) = '' AND id IN (SELECT value FROM json_each(?))
	`, scopeKey, source, string(payload)); err != nil {
		return 0, fmt.Errorf("backfill legacy scope key: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `
		INSERT OR IGNORE INTO favorite_scope_items (favorite_id, scope_key, source, created_at)
		SELECT id, ?, ?, ? FROM favorites
		WHERE source = ? AND id IN (SELECT value FROM json_each(?))
	`, scopeKey, source, formatTime(time.Now().UTC()), source, string(payload)); err != nil {
		return 0, fmt.Errorf("backfill legacy scope links: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("commit link legacy scope items: %w", err)
	}
	return int64(len(ids)), nil
}

func (r *favoriteRepository) CountByFolderForAccount(ctx context.Context, source, accountKey, folder string) (int64, error) {
	folder = strings.TrimSpace(folder)
	if source == "" || accountKey == "" || folder == "" {
		return 0, nil
	}
	var count int64
	err := r.db.QueryRowContext(ctx, `
		SELECT COUNT(DISTINCT f.id)
		FROM favorites f
		JOIN favorite_accounts fa ON fa.favorite_id = f.id
		WHERE f.source = ? AND fa.account_key = ? AND TRIM(f.folder) = ?
	`, source, accountKey, folder).Scan(&count)
	if err != nil {
		return 0, fmt.Errorf("count favorites by folder for account: %w", err)
	}
	return count, nil
}
