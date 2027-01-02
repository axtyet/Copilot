package repository

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"time"
)

// Tag Jev 受控标签库的一条标签资产（迁移 95）。
type Tag struct {
	ID          int64
	Name        string
	Slug        string
	Type        string // topic / entity / format
	Aliases     []string
	Description string
	RefCount    int
	Status      string // candidate / active / archived
	MergedInto  *int64
	Preference  string // "" / focus / less / more / ignore
	FirstSeenAt time.Time
	CreatedAt   time.Time
	UpdatedAt   time.Time
}

// EntryTag 条目与标签的关联。
type EntryTag struct {
	EntryID    int64
	Tag        Tag
	Source     string
	Confidence float64
}

// TagRepository 受控标签库仓储：只做持久化与计数，归一化 / 黑名单 / 门槛在 TagService。
type TagRepository interface {
	ListTags(ctx context.Context, includeCandidates bool) ([]Tag, error)
	GetTag(ctx context.Context, id int64) (Tag, error)
	CreateTag(ctx context.Context, tag Tag) (Tag, error)
	UpdateTag(ctx context.Context, tag Tag) error
	DeleteTag(ctx context.Context, id int64) error
	MergeTag(ctx context.Context, sourceID, targetID int64) error
	// AttachEntryTag 关联条目与标签（幂等），并把 ref_count 重算为实际关联条目数；
	// candidate 达到 3 条自动转 active。返回最新标签。
	AttachEntryTag(ctx context.Context, entryID, tagID int64, source string, confidence float64) (Tag, error)
	DetachEntryTag(ctx context.Context, entryID, tagID int64) error
	SetEntryTags(ctx context.Context, entryID int64, tagIDs []int64, source string) error
	ListEntryTags(ctx context.Context, entryIDs []int64) (map[int64][]EntryTag, error)
	ListEntryIDsByTag(ctx context.Context, tagID int64, limit, offset int) ([]int64, int, error)
	FindTagBySlugOrAlias(ctx context.Context, keys []string) (*Tag, error)
}

const tagAutoActivateRefCount = 3

type tagRepository struct {
	db dbtx
}

func NewTagRepository(db dbtx) TagRepository {
	return &tagRepository{db: db}
}

func (r *tagRepository) ListTags(ctx context.Context, includeCandidates bool) ([]Tag, error) {
	where := `status != 'archived'`
	if !includeCandidates {
		where = `status = 'active' OR (status = 'candidate' AND ref_count >= ?)`
	}
	query := `SELECT id, name, slug, type, aliases, description, ref_count, status, merged_into, preference, first_seen_at, created_at, updated_at FROM tags WHERE ` + where + ` ORDER BY CASE status WHEN 'active' THEN 0 ELSE 1 END, ref_count DESC, name ASC`
	var args []interface{}
	if !includeCandidates {
		args = append(args, tagAutoActivateRefCount)
	}
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list tags: %w", err)
	}
	defer rows.Close()
	out := make([]Tag, 0)
	for rows.Next() {
		tag, err := scanTag(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, tag)
	}
	return out, rows.Err()
}

func (r *tagRepository) GetTag(ctx context.Context, id int64) (Tag, error) {
	row := r.db.QueryRowContext(ctx, `SELECT id, name, slug, type, aliases, description, ref_count, status, merged_into, preference, first_seen_at, created_at, updated_at FROM tags WHERE id = ?`, id)
	tag, err := scanTag(row)
	if err == sql.ErrNoRows {
		return Tag{}, ErrNotFound
	}
	return tag, err
}

func (r *tagRepository) CreateTag(ctx context.Context, tag Tag) (Tag, error) {
	now := formatTime(time.Now())
	aliases := marshalAliases(tag.Aliases)
	if tag.FirstSeenAt.IsZero() {
		tag.FirstSeenAt = time.Now()
	}
	if tag.Status == "" {
		tag.Status = "candidate"
	}
	if tag.Type == "" {
		tag.Type = "topic"
	}
	res, err := r.db.ExecContext(ctx,
		`INSERT INTO tags (name, slug, type, aliases, description, ref_count, status, merged_into, preference, first_seen_at, created_at, updated_at)
		 VALUES (?, ?, ?, ?, ?, 0, ?, NULL, ?, ?, ?, ?)`,
		tag.Name, tag.Slug, tag.Type, aliases, tag.Description, tag.Status, tag.Preference, formatTime(tag.FirstSeenAt), now, now,
	)
	if err != nil {
		return Tag{}, fmt.Errorf("create tag: %w", err)
	}
	id, err := res.LastInsertId()
	if err != nil {
		return Tag{}, err
	}
	return r.GetTag(ctx, id)
}

func (r *tagRepository) UpdateTag(ctx context.Context, tag Tag) error {
	tx, err := beginTx(ctx, r.db)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	var prevStatus string
	if err := tx.QueryRowContext(ctx, `SELECT status FROM tags WHERE id = ?`, tag.ID).Scan(&prevStatus); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return fmt.Errorf("get tag status: %w", err)
	}
	now := formatTime(time.Now())
	archived := tag.Status == "archived"
	if archived && prevStatus != "archived" {
		// 手动归档与合并归档保持同一口径：清掉条目标签关联并把引用计数归零。
		if _, err := tx.ExecContext(ctx, `DELETE FROM entry_tags WHERE tag_id = ?`, tag.ID); err != nil {
			return fmt.Errorf("archive tag delete entry tags: %w", err)
		}
	}
	if _, err := tx.ExecContext(ctx,
		`UPDATE tags SET name = ?, slug = ?, type = ?, aliases = ?, description = ?, ref_count = CASE WHEN ? THEN 0 ELSE ref_count END, preference = ?, status = ?, updated_at = ? WHERE id = ?`,
		tag.Name, tag.Slug, tag.Type, marshalAliases(tag.Aliases), tag.Description, archived, tag.Preference, tag.Status, now, tag.ID,
	); err != nil {
		return fmt.Errorf("update tag: %w", err)
	}
	return tx.Commit()
}

func (r *tagRepository) DeleteTag(ctx context.Context, id int64) error {
	tx, err := beginTx(ctx, r.db)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	now := formatTime(time.Now())
	// 等价于合并来源外键 ON DELETE SET NULL：删目标标签时清掉归档来源的 merged_into，不留悬空引用。
	if _, err := tx.ExecContext(ctx, `UPDATE tags SET merged_into = NULL, updated_at = ? WHERE merged_into = ?`, now, id); err != nil {
		return fmt.Errorf("clear merged tag links: %w", err)
	}
	res, err := tx.ExecContext(ctx, `DELETE FROM tags WHERE id = ?`, id)
	if err != nil {
		return fmt.Errorf("delete tag: %w", err)
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return tx.Commit()
}

func (r *tagRepository) MergeTag(ctx context.Context, sourceID, targetID int64) error {
	if sourceID == targetID {
		return fmt.Errorf("merge tag: same tag")
	}
	tx, err := beginTx(ctx, r.db)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	var exists int
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM tags WHERE id = ?`, targetID).Scan(&exists); err != nil || exists == 0 {
		return ErrNotFound
	}
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM tags WHERE id = ?`, sourceID).Scan(&exists); err != nil || exists == 0 {
		return ErrNotFound
	}
	now := formatTime(time.Now())
	if _, err := tx.ExecContext(ctx,
		`INSERT OR IGNORE INTO entry_tags (entry_id, tag_id, source, confidence, created_at)
		 SELECT entry_id, ?, source, confidence, created_at FROM entry_tags WHERE tag_id = ?`,
		targetID, sourceID,
	); err != nil {
		return fmt.Errorf("merge tag links: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM entry_tags WHERE tag_id = ?`, sourceID); err != nil {
		return fmt.Errorf("merge tag delete source links: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `UPDATE tags SET status = 'archived', merged_into = ?, slug = slug || '#archived-' || id, updated_at = ? WHERE id = ?`, targetID, now, sourceID); err != nil {
		return fmt.Errorf("merge tag archive source: %w", err)
	}
	if err := recountTagTx(ctx, tx, targetID); err != nil {
		return err
	}
	if err := recountTagTx(ctx, tx, sourceID); err != nil {
		return err
	}
	return tx.Commit()
}

func (r *tagRepository) AttachEntryTag(ctx context.Context, entryID, tagID int64, source string, confidence float64) (Tag, error) {
	if source == "" {
		source = "jev"
	}
	confidence = clampConfidence(confidence)
	now := formatTime(time.Now())
	if _, err := r.db.ExecContext(ctx,
		`INSERT OR IGNORE INTO entry_tags (entry_id, tag_id, source, confidence, created_at)
		 SELECT id, ?, ?, ?, ? FROM entries WHERE id = ?`,
		tagID, source, confidence, now, entryID,
	); err != nil {
		return Tag{}, fmt.Errorf("attach entry tag: %w", err)
	}
	if err := recountTagByDB(ctx, r.db, tagID); err != nil {
		return Tag{}, err
	}
	return r.GetTag(ctx, tagID)
}

func (r *tagRepository) DetachEntryTag(ctx context.Context, entryID, tagID int64) error {
	if _, err := r.db.ExecContext(ctx, `DELETE FROM entry_tags WHERE entry_id = ? AND tag_id = ?`, entryID, tagID); err != nil {
		return fmt.Errorf("detach entry tag: %w", err)
	}
	return recountTagByDB(ctx, r.db, tagID)
}

func (r *tagRepository) SetEntryTags(ctx context.Context, entryID int64, tagIDs []int64, source string) error {
	if source == "" {
		source = "manual"
	}
	tx, err := beginTx(ctx, r.db)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	rows, err := tx.QueryContext(ctx, `SELECT DISTINCT tag_id FROM entry_tags WHERE entry_id = ?`, entryID)
	if err != nil {
		return err
	}
	old := make([]int64, 0)
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return err
		}
		old = append(old, id)
	}
	rows.Close()
	if _, err := tx.ExecContext(ctx, `DELETE FROM entry_tags WHERE entry_id = ?`, entryID); err != nil {
		return err
	}
	now := formatTime(time.Now())
	seen := make(map[int64]bool, len(tagIDs))
	keys := make([]int64, 0, len(tagIDs)+len(old))
	for _, id := range tagIDs {
		if id <= 0 || seen[id] {
			continue
		}
		seen[id] = true
		if _, err := tx.ExecContext(ctx,
			`INSERT OR IGNORE INTO entry_tags (entry_id, tag_id, source, confidence, created_at)
			 SELECT ?, id, ?, 1, ? FROM tags WHERE id = ? AND status != 'archived'`,
			entryID, source, now, id,
		); err != nil {
			return err
		}
		keys = append(keys, id)
	}
	for _, id := range old {
		if !seen[id] {
			keys = append(keys, id)
		}
	}
	for _, id := range keys {
		if err := recountTagTx(ctx, tx, id); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func (r *tagRepository) ListEntryTags(ctx context.Context, entryIDs []int64) (map[int64][]EntryTag, error) {
	out := make(map[int64][]EntryTag)
	ids := uniquePositiveIDs(entryIDs)
	if len(ids) == 0 {
		return out, nil
	}
	query := `SELECT et.entry_id, et.source, et.confidence,
	                 t.id, t.name, t.slug, t.type, t.aliases, t.description, t.ref_count, t.status, t.merged_into, t.preference, t.first_seen_at, t.created_at, t.updated_at
	            FROM entry_tags et
	            INNER JOIN tags t ON t.id = et.tag_id
	           WHERE et.entry_id IN (`
	args := make([]interface{}, 0, len(ids))
	for i, id := range ids {
		if i > 0 {
			query += ","
		}
		query += "?"
		args = append(args, id)
	}
	query += `) AND t.status != 'archived' ORDER BY et.entry_id, t.ref_count DESC, t.id ASC`
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list entry tags: %w", err)
	}
	defer rows.Close()
	for rows.Next() {
		var (
			item     EntryTag
			id       int64
			name     string
			slug     string
			typ      string
			aliases  string
			desc     string
			refCount int
			status   string
			merged   sql.NullInt64
			pref     string
			firstRaw string
			created  string
			updated  string
		)
		if err := rows.Scan(&item.EntryID, &item.Source, &item.Confidence, &id, &name, &slug, &typ, &aliases, &desc, &refCount, &status, &merged, &pref, &firstRaw, &created, &updated); err != nil {
			return nil, err
		}
		tag := scanTagValues(id, name, slug, typ, aliases, desc, refCount, status, merged, pref, firstRaw, created, updated)
		item.Tag = tag
		out[item.EntryID] = append(out[item.EntryID], item)
	}
	return out, rows.Err()
}

func (r *tagRepository) ListEntryIDsByTag(ctx context.Context, tagID int64, limit, offset int) ([]int64, int, error) {
	var total int
	if err := r.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM entry_tags WHERE tag_id = ?`, tagID).Scan(&total); err != nil {
		return nil, 0, err
	}
	if limit <= 0 {
		limit = 50
	}
	if limit > 100 {
		limit = 100
	}
	if offset < 0 {
		offset = 0
	}
	rows, err := r.db.QueryContext(ctx,
		`SELECT et.entry_id FROM entry_tags et INNER JOIN entries e ON e.id = et.entry_id
		  WHERE et.tag_id = ? ORDER BY COALESCE(e.published_at, e.created_at) DESC, e.id DESC LIMIT ? OFFSET ?`,
		tagID, limit, offset,
	)
	if err != nil {
		return nil, 0, fmt.Errorf("list entry ids by tag: %w", err)
	}
	defer rows.Close()
	out := make([]int64, 0, limit)
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, 0, err
		}
		out = append(out, id)
	}
	return out, total, rows.Err()
}

func clampConfidence(v float64) float64 {
	if math.IsNaN(v) || v < 0 {
		return 0
	}
	if v > 1 {
		return 1
	}
	return v
}

func (r *tagRepository) FindTagBySlugOrAlias(ctx context.Context, keys []string) (*Tag, error) {
	if len(keys) == 0 {
		return nil, nil
	}
	rows, err := r.db.QueryContext(ctx, `SELECT id, name, slug, type, aliases, description, ref_count, status, merged_into, preference, first_seen_at, created_at, updated_at FROM tags WHERE status != 'archived'`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	keySet := make(map[string]bool, len(keys))
	for _, k := range keys {
		keySet[k] = true
	}
	for rows.Next() {
		tag, err := scanTag(rows)
		if err != nil {
			return nil, err
		}
		if keySet[tag.Slug] {
			return &tag, nil
		}
		for _, alias := range tag.Aliases {
			if keySet[alias] {
				return &tag, nil
			}
		}
	}
	return nil, rows.Err()
}

type tagScanner interface {
	Scan(dest ...interface{}) error
}

func scanTag(s tagScanner) (Tag, error) {
	var (
		tag      Tag
		aliases  string
		merged   sql.NullInt64
		firstRaw string
		created  string
		updated  string
	)
	if err := s.Scan(&tag.ID, &tag.Name, &tag.Slug, &tag.Type, &aliases, &tag.Description, &tag.RefCount, &tag.Status, &merged, &tag.Preference, &firstRaw, &created, &updated); err != nil {
		return Tag{}, err
	}
	return scanTagValues(tag.ID, tag.Name, tag.Slug, tag.Type, aliases, tag.Description, tag.RefCount, tag.Status, merged, tag.Preference, firstRaw, created, updated), nil
}

func scanTagValues(id int64, name, slug, typ, aliases, desc string, refCount int, status string, merged sql.NullInt64, pref, firstRaw, created, updated string) Tag {
	tag := Tag{ID: id, Name: name, Slug: slug, Type: typ, Description: desc, RefCount: refCount, Status: status, Preference: pref}
	_ = json.Unmarshal([]byte(aliases), &tag.Aliases)
	if tag.Aliases == nil {
		tag.Aliases = []string{}
	}
	if merged.Valid {
		v := merged.Int64
		tag.MergedInto = &v
	}
	tag.FirstSeenAt, _ = parseTime(firstRaw)
	tag.CreatedAt, _ = parseTime(created)
	tag.UpdatedAt, _ = parseTime(updated)
	return tag
}

func marshalAliases(aliases []string) string {
	if aliases == nil {
		aliases = []string{}
	}
	raw, err := json.Marshal(aliases)
	if err != nil {
		return "[]"
	}
	return string(raw)
}

func recountTagByDB(ctx context.Context, db dbtx, tagID int64) error {
	return recountTagQuery(ctx, db, tagID)
}

func recountTagTx(ctx context.Context, tx *sql.Tx, tagID int64) error {
	return recountTagQuery(ctx, tx, tagID)
}

func recountTagQuery(ctx context.Context, db dbtx, tagID int64) error {
	now := formatTime(time.Now())
	_, err := db.ExecContext(ctx,
		`UPDATE tags SET
		   ref_count = (SELECT COUNT(DISTINCT entry_id) FROM entry_tags WHERE tag_id = tags.id),
		   status = CASE WHEN status = 'candidate' AND (SELECT COUNT(DISTINCT entry_id) FROM entry_tags WHERE tag_id = tags.id) >= ? THEN 'active' ELSE status END,
		   updated_at = ?
		 WHERE id = ?`,
		tagAutoActivateRefCount, now, tagID,
	)
	if err != nil {
		return fmt.Errorf("recount tag: %w", err)
	}
	return nil
}

// recountAllTags 在条目/订阅级联删除后同步标签计数与候选转正状态（审查 P1-3）。
// 所有删除入口都在同包内复用这一条集合更新，避免只有 en/解绑路径维护 ref_count。
func recountAllTags(ctx context.Context, db dbtx) error {
	now := formatTime(time.Now())
	_, err := db.ExecContext(ctx,
		`UPDATE tags SET
		   ref_count = (SELECT COUNT(DISTINCT entry_id) FROM entry_tags WHERE tag_id = tags.id),
		   status = CASE WHEN status = 'candidate' AND (SELECT COUNT(DISTINCT entry_id) FROM entry_tags WHERE tag_id = tags.id) >= ? THEN 'active' ELSE status END,
		   updated_at = ?
		 WHERE ref_count <> (SELECT COUNT(DISTINCT entry_id) FROM entry_tags WHERE tag_id = tags.id)
		    OR (status = 'candidate' AND (SELECT COUNT(DISTINCT entry_id) FROM entry_tags WHERE tag_id = tags.id) >= ?)`,
		tagAutoActivateRefCount, now, tagAutoActivateRefCount,
	)
	if err != nil {
		return fmt.Errorf("recount all tags: %w", err)
	}
	return nil
}
