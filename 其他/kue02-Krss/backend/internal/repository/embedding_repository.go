//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package repository

import (
	"context"
	"database/sql"
	"encoding/binary"
	"fmt"
	"math"
	"regexp"
	"strings"
	"time"
)

// 语义检索（issue #23）向量存储。
//
// 所有 vec0（sqlite-vec v0.1.9 纯 Go 转译版，随 modernc.org/sqlite 内置）SQL 都收在这个文件里：
//   - entry_embeddings：普通表（迁移 94），记 model / dim / content_hash / status / error；
//   - vec_entries：vec0 虚拟表，列维度是 DDL 的一部分，运行时按当前模型维度建 / 重建。
//
// 已踩过的坑（升级 modernc.org/sqlite 前先跑 embedding_repository_test.go）：
//   - `WHERE embedding MATCH ? AND k = ?` 不能再写 `LIMIT`（报 Only LIMIT or 'k =?' can be provided）；
//   - vec0 不支持 INSERT OR REPLACE（报 UNIQUE constraint failed）→ 重算用 UPDATE，新写入用 INSERT；
//   - KNN 的 WHERE 只认 vec0 自己的 metadata / partition 列（feed_id / published_at），
//     unread / starred 这类会变的状态只能回 entries 表过滤。

// EmbeddingRecord entry_embeddings 一行。
type EmbeddingRecord struct {
	EntryID     int64
	Model       string
	Dim         int
	ContentHash string
	Status      string // ok / failed
	Error       string
	UpdatedAt   time.Time
}

// VecMatch 一次 KNN 命中：条目 id 与 cosine 距离（相似度 = 1 - 距离）。
type VecMatch struct {
	EntryID  int64
	Distance float64
}

// EmbeddingCounts 语义索引状态统计。
type EmbeddingCounts struct {
	Embedded    int
	Failed      int
	LastError   string
	LastErrorAt *time.Time
}

// EmbeddingRepository 语义检索存储接口。
type EmbeddingRepository interface {
	// VecTableDim 当前 vec_entries 的向量维度；表不存在返回 0。
	VecTableDim(ctx context.Context) (int, error)
	// CreateVecTable 按维度新建 vec_entries（调用方保证此前不存在或已 DROP）。
	CreateVecTable(ctx context.Context, dim int) error
	// DropVecTable 删除 vec_entries（不存在不报错）。
	DropVecTable(ctx context.Context) error
	// Get 读一条 embedding 元数据；没有返回 nil。
	Get(ctx context.Context, entryID int64) (*EmbeddingRecord, error)
	// SaveVector 在一个事务里写 vec_entries（存在则 UPDATE，否则 INSERT）+ upsert entry_embeddings。
	SaveVector(ctx context.Context, rec EmbeddingRecord, vector []float32, feedID int64, publishedAt int64) error
	// MarkFailed 记一条失败（不写向量；已有旧向量保留不动）。
	MarkFailed(ctx context.Context, entryID int64, model string, dim int, contentHash, errMsg string) error
	// MarkSkipped 记一条「无可向量化文本」（标题与正文都为空），避免兜底扫描反复捞它。
	MarkSkipped(ctx context.Context, entryID int64, model, contentHash string) error
	// ListFailedEntryIDs 失败条目 id（按更新时间倒序），供「重试失败项」显式重试。
	ListFailedEntryIDs(ctx context.Context, since time.Time, limit int) ([]int64, error)
	// DeleteVector 删除单条向量与元数据（条目不满足范围 / 已静音时用）。
	DeleteVector(ctx context.Context, entryID int64) error
	// GetVector 读一条已存向量；没有返回 nil。
	GetVector(ctx context.Context, entryID int64) ([]float32, error)
	// Search 向量 KNN：k 必须为字面量占位（不写 LIMIT）；feedID / publishedAfter 为可选下推过滤。
	Search(ctx context.Context, query []float32, k int, feedID *int64, publishedAfter *int64) ([]VecMatch, error)
	// Counts 状态统计（已向量化 / 失败 / 最近错误）。
	Counts(ctx context.Context) (EmbeddingCounts, error)
	// ListMissingEntryIDs 还没有 embedding 记录（或指定模型下记录缺失）的条目，按发布时间倒序；
	// since 为零值时不限时间；muted 条目跳过；只取未达 maxEntries 的部分（由 limit 控制）。
	ListMissingEntryIDs(ctx context.Context, model string, since time.Time, limit int) ([]int64, error)
	// ListScopeEntryIDs 可向量化范围内的全部条目 id（重建 / 补全用；范围内 = 未静音且（时间窗内或 starred））。
	ListScopeEntryIDs(ctx context.Context, since time.Time, limit int) ([]int64, error)
	// ListStaleVectorEntryIDs 已超出范围 / 已静音 / 条目已删除的向量记录 id（sweep 清理孤儿向量用）。
	ListStaleVectorEntryIDs(ctx context.Context, since time.Time) ([]int64, error)
	// ListEvictableEntryIDs 超出 maxEntries 时按时间从旧到新返回可淘汰的非星标已向量化条目。
	ListEvictableEntryIDs(ctx context.Context, limit int) ([]int64, error)
	// ListVerifiedEntryIDs 当前模型下已 ok 的条目 id（按 id 升序、从 afterID 之后取，供 sweep 轮转核对内容哈希）。
	ListVerifiedEntryIDs(ctx context.Context, model string, afterID int64, limit int) ([]int64, error)
	// DeleteAllVectors 清空 entry_embeddings 元数据（重建用；vec_entries 由调用方 Drop / 重建）。
	DeleteAllVectors(ctx context.Context) error
}

type embeddingRepository struct {
	db dbtx
}

func NewEmbeddingRepository(db dbtx) EmbeddingRepository {
	return &embeddingRepository{db: db}
}

var vecTableDimPattern = regexp.MustCompile(`(?i)float\s*\[\s*(\d+)\s*\]`)

func (r *embeddingRepository) VecTableDim(ctx context.Context) (int, error) {
	var schema sql.NullString
	err := r.db.QueryRowContext(ctx, `SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'vec_entries'`).Scan(&schema)
	if err == sql.ErrNoRows || !schema.Valid {
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("read vec_entries schema: %w", err)
	}
	m := vecTableDimPattern.FindStringSubmatch(schema.String)
	if len(m) != 2 {
		return 0, nil
	}
	var dim int
	if _, err := fmt.Sscanf(m[1], "%d", &dim); err != nil {
		return 0, fmt.Errorf("parse vec_entries dim: %w", err)
	}
	return dim, nil
}

func (r *embeddingRepository) CreateVecTable(ctx context.Context, dim int) error {
	if dim <= 0 {
		return fmt.Errorf("invalid embedding dimension %d", dim)
	}
	ddl := fmt.Sprintf(`CREATE VIRTUAL TABLE vec_entries USING vec0(
		entry_id     INTEGER PRIMARY KEY,
		embedding    FLOAT[%d] distance_metric=cosine,
		feed_id      INTEGER,
		published_at INTEGER
	)`, dim)
	if _, err := r.db.ExecContext(ctx, ddl); err != nil {
		return fmt.Errorf("create vec_entries: %w", err)
	}
	return nil
}

func (r *embeddingRepository) DropVecTable(ctx context.Context) error {
	if _, err := r.db.ExecContext(ctx, `DROP TABLE IF EXISTS vec_entries`); err != nil {
		return fmt.Errorf("drop vec_entries: %w", err)
	}
	return nil
}

func (r *embeddingRepository) Get(ctx context.Context, entryID int64) (*EmbeddingRecord, error) {
	var rec EmbeddingRecord
	var updatedAt string
	err := r.db.QueryRowContext(ctx,
		`SELECT entry_id, model, dim, content_hash, status, error, updated_at FROM entry_embeddings WHERE entry_id = ?`,
		entryID,
	).Scan(&rec.EntryID, &rec.Model, &rec.Dim, &rec.ContentHash, &rec.Status, &rec.Error, &updatedAt)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("get entry embedding: %w", err)
	}
	rec.UpdatedAt, _ = parseTime(updatedAt)
	return &rec, nil
}

// encodeVector 把 float32 向量按小端序编码成 vec0 接受的 BLOB（FLOAT[N] 列的输入格式）。
// 调一次 /embeddings 返回的原始 float64 在 service 层就转成 float32，这里不再二次转换。
func encodeVector(vector []float32) []byte {
	buf := make([]byte, len(vector)*4)
	for i, value := range vector {
		binary.LittleEndian.PutUint32(buf[i*4:], math.Float32bits(value))
	}
	return buf
}

// decodeVector 把 vec0 返回的 BLOB 解回 float32。
func decodeVector(buf []byte) ([]float32, error) {
	if len(buf)%4 != 0 {
		return nil, fmt.Errorf("invalid vector blob length %d", len(buf))
	}
	out := make([]float32, len(buf)/4)
	for i := range out {
		out[i] = math.Float32frombits(binary.LittleEndian.Uint32(buf[i*4:]))
	}
	return out, nil
}

func (r *embeddingRepository) SaveVector(ctx context.Context, rec EmbeddingRecord, vector []float32, feedID, publishedAt int64) error {
	if len(vector) != rec.Dim || rec.Dim <= 0 {
		return fmt.Errorf("vector dim %d does not match record dim %d", len(vector), rec.Dim)
	}
	tx, ok := r.db.(*sql.DB)
	if !ok {
		return r.saveVectorWith(ctx, r.db, rec, vector, feedID, publishedAt)
	}
	sqlTx, err := tx.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin embedding tx: %w", err)
	}
	defer func() { _ = sqlTx.Rollback() }()
	if err := r.saveVectorWith(ctx, sqlTx, rec, vector, feedID, publishedAt); err != nil {
		return err
	}
	if err := sqlTx.Commit(); err != nil {
		return fmt.Errorf("commit embedding tx: %w", err)
	}
	return nil
}

func (r *embeddingRepository) saveVectorWith(ctx context.Context, tx dbtx, rec EmbeddingRecord, vector []float32, feedID, publishedAt int64) error {
	blob := encodeVector(vector)
	now := time.Now().UTC().Format(time.RFC3339)

	var exists int
	err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM vec_entries WHERE entry_id = ?`, rec.EntryID).Scan(&exists)
	if err != nil {
		return fmt.Errorf("check vec entry: %w", err)
	}
	if exists > 0 {
		// vec0 不支持 INSERT OR REPLACE（UNIQUE constraint failed），重算只能 UPDATE。
		if _, err := tx.ExecContext(ctx,
			`UPDATE vec_entries SET embedding = ?, feed_id = ?, published_at = ? WHERE entry_id = ?`,
			blob, feedID, publishedAt, rec.EntryID,
		); err != nil {
			return fmt.Errorf("update vec entry: %w", err)
		}
	} else {
		if _, err := tx.ExecContext(ctx,
			`INSERT INTO vec_entries(entry_id, embedding, feed_id, published_at) VALUES (?, ?, ?, ?)`,
			rec.EntryID, blob, feedID, publishedAt,
		); err != nil {
			return fmt.Errorf("insert vec entry: %w", err)
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO entry_embeddings(entry_id, model, dim, content_hash, status, error, updated_at)
		VALUES (?, ?, ?, ?, 'ok', '', ?)
		ON CONFLICT(entry_id) DO UPDATE SET
			model = excluded.model,
			dim = excluded.dim,
			content_hash = excluded.content_hash,
			status = 'ok',
			error = '',
			updated_at = excluded.updated_at`,
		rec.EntryID, rec.Model, rec.Dim, rec.ContentHash, now,
	); err != nil {
		return fmt.Errorf("upsert entry embedding: %w", err)
	}
	return nil
}

func (r *embeddingRepository) MarkFailed(ctx context.Context, entryID int64, model string, dim int, contentHash, errMsg string) error {
	now := time.Now().UTC().Format(time.RFC3339)
	if len([]rune(errMsg)) > 500 {
		errMsg = string([]rune(errMsg)[:500])
	}
	_, err := r.db.ExecContext(ctx, `INSERT INTO entry_embeddings(entry_id, model, dim, content_hash, status, error, updated_at)
		VALUES (?, ?, ?, ?, 'failed', ?, ?)
		ON CONFLICT(entry_id) DO UPDATE SET
			model = CASE WHEN entry_embeddings.status = 'ok' THEN entry_embeddings.model ELSE excluded.model END,
			dim = CASE WHEN entry_embeddings.status = 'ok' THEN entry_embeddings.dim ELSE excluded.dim END,
			content_hash = CASE WHEN entry_embeddings.status = 'ok' THEN entry_embeddings.content_hash ELSE excluded.content_hash END,
			status = CASE WHEN entry_embeddings.status = 'ok' THEN 'ok' ELSE 'failed' END,
			error = CASE WHEN entry_embeddings.status = 'ok' THEN '' ELSE excluded.error END,
			updated_at = excluded.updated_at`,
		entryID, model, dim, contentHash, errMsg, now,
	)
	if err != nil {
		return fmt.Errorf("mark embedding failed: %w", err)
	}
	return nil
}

func (r *embeddingRepository) MarkSkipped(ctx context.Context, entryID int64, model, contentHash string) error {
	now := time.Now().UTC().Format(time.RFC3339)
	_, err := r.db.ExecContext(ctx, `INSERT INTO entry_embeddings(entry_id, model, dim, content_hash, status, error, updated_at)
		VALUES (?, ?, 0, ?, 'skipped', '', ?)
		ON CONFLICT(entry_id) DO UPDATE SET
			model = CASE WHEN entry_embeddings.status = 'ok' THEN entry_embeddings.model ELSE excluded.model END,
			content_hash = CASE WHEN entry_embeddings.status = 'ok' THEN entry_embeddings.content_hash ELSE excluded.content_hash END,
			status = CASE WHEN entry_embeddings.status = 'ok' THEN 'ok' ELSE 'skipped' END,
			updated_at = excluded.updated_at`,
		entryID, model, contentHash, now,
	)
	if err != nil {
		return fmt.Errorf("mark embedding skipped: %w", err)
	}
	return nil
}

func (r *embeddingRepository) ListFailedEntryIDs(ctx context.Context, since time.Time, limit int) ([]int64, error) {
	if limit <= 0 {
		return nil, nil
	}
	query := `SELECT ee.entry_id FROM entry_embeddings ee
		JOIN entries e ON e.id = ee.entry_id
		WHERE ee.status = 'failed' AND e.muted = 0`
	var args []interface{}
	if !since.IsZero() {
		query += ` AND COALESCE(e.published_at, e.created_at) >= ?`
		args = append(args, formatTime(since))
	}
	query += ` ORDER BY ee.updated_at DESC LIMIT ?`
	args = append(args, limit)
	return r.queryIDs(ctx, query, args...)
}

func (r *embeddingRepository) DeleteVector(ctx context.Context, entryID int64) error {
	if _, err := r.db.ExecContext(ctx, `DELETE FROM vec_entries WHERE entry_id = ?`, entryID); err != nil {
		return fmt.Errorf("delete vec entry: %w", err)
	}
	if _, err := r.db.ExecContext(ctx, `DELETE FROM entry_embeddings WHERE entry_id = ?`, entryID); err != nil {
		return fmt.Errorf("delete entry embedding: %w", err)
	}
	return nil
}

func (r *embeddingRepository) GetVector(ctx context.Context, entryID int64) ([]float32, error) {
	var blob []byte
	err := r.db.QueryRowContext(ctx, `SELECT embedding FROM vec_entries WHERE entry_id = ?`, entryID).Scan(&blob)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("get vec entry: %w", err)
	}
	return decodeVector(blob)
}

func (r *embeddingRepository) Search(ctx context.Context, query []float32, k int, feedID *int64, publishedAfter *int64) ([]VecMatch, error) {
	if k <= 0 {
		return nil, nil
	}
	// 注意：vec0 语法里 k = ? 不能与 LIMIT 同用，这里只写 k = ?；metadata 过滤放 k 之前（实测可用）。
	var sb strings.Builder
	sb.WriteString(`SELECT entry_id, distance FROM vec_entries WHERE embedding MATCH ?`)
	args := []interface{}{encodeVector(query)}
	if feedID != nil {
		sb.WriteString(` AND feed_id = ?`)
		args = append(args, *feedID)
	}
	if publishedAfter != nil {
		sb.WriteString(` AND published_at >= ?`)
		args = append(args, *publishedAfter)
	}
	sb.WriteString(` AND k = ? ORDER BY distance`)
	args = append(args, k)

	rows, err := r.db.QueryContext(ctx, sb.String(), args...)
	if err != nil {
		return nil, fmt.Errorf("search vec entries: %w", err)
	}
	defer rows.Close()
	out := make([]VecMatch, 0, k)
	for rows.Next() {
		var m VecMatch
		if err := rows.Scan(&m.EntryID, &m.Distance); err != nil {
			return nil, fmt.Errorf("scan vec match: %w", err)
		}
		out = append(out, m)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate vec matches: %w", err)
	}
	return out, nil
}

func (r *embeddingRepository) Counts(ctx context.Context) (EmbeddingCounts, error) {
	var counts EmbeddingCounts
	if err := r.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM entry_embeddings WHERE status = 'ok'`).Scan(&counts.Embedded); err != nil {
		return EmbeddingCounts{}, fmt.Errorf("count embedded: %w", err)
	}
	if err := r.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM entry_embeddings WHERE status = 'failed'`).Scan(&counts.Failed); err != nil {
		return EmbeddingCounts{}, fmt.Errorf("count failed embeddings: %w", err)
	}
	var errMsg, updatedAt sql.NullString
	err := r.db.QueryRowContext(ctx, `SELECT error, updated_at FROM entry_embeddings WHERE status = 'failed' AND error <> '' ORDER BY updated_at DESC LIMIT 1`).Scan(&errMsg, &updatedAt)
	if err == nil && errMsg.Valid {
		counts.LastError = errMsg.String
		if updatedAt.Valid {
			if parsed, parseErr := parseTime(updatedAt.String); parseErr == nil {
				counts.LastErrorAt = &parsed
			}
		}
	} else if err != nil && err != sql.ErrNoRows {
		return EmbeddingCounts{}, fmt.Errorf("read last embedding error: %w", err)
	}
	return counts, nil
}

func (r *embeddingRepository) ListMissingEntryIDs(ctx context.Context, model string, since time.Time, limit int) ([]int64, error) {
	if limit <= 0 {
		return nil, nil
	}
	query := `SELECT e.id FROM entries e
		LEFT JOIN entry_embeddings ee ON ee.entry_id = e.id
		WHERE e.muted = 0 AND (ee.entry_id IS NULL OR ee.model <> ?)`
	args := []interface{}{model}
	if !since.IsZero() {
		// 范围 = 时间窗内 或 starred（设计 §3.4：starred 老条目永不被时间窗淘汰）。
		query += ` AND (COALESCE(e.published_at, e.created_at) >= ? OR e.starred = 1)`
		args = append(args, formatTime(since))
	}
	query += ` ORDER BY COALESCE(e.published_at, e.created_at) DESC, e.id DESC LIMIT ?`
	args = append(args, limit)
	return r.queryIDs(ctx, query, args...)
}

func (r *embeddingRepository) ListScopeEntryIDs(ctx context.Context, since time.Time, limit int) ([]int64, error) {
	if limit <= 0 {
		return nil, nil
	}
	query := `SELECT e.id FROM entries e WHERE e.muted = 0`
	var args []interface{}
	if !since.IsZero() {
		query += ` AND (COALESCE(e.published_at, e.created_at) >= ? OR e.starred = 1)`
		args = append(args, formatTime(since))
	}
	query += ` ORDER BY COALESCE(e.published_at, e.created_at) DESC, e.id DESC LIMIT ?`
	args = append(args, limit)
	return r.queryIDs(ctx, query, args...)
}

func (r *embeddingRepository) ListStaleVectorEntryIDs(ctx context.Context, since time.Time) ([]int64, error) {
	query := `SELECT ee.entry_id FROM entry_embeddings ee
		LEFT JOIN entries e ON e.id = ee.entry_id
		WHERE e.id IS NULL OR e.muted = 1`
	var args []interface{}
	if !since.IsZero() {
		query += ` OR (COALESCE(e.published_at, e.created_at) < ? AND e.starred = 0)`
		args = append(args, formatTime(since))
	}
	query += ` ORDER BY ee.entry_id`
	return r.queryIDs(ctx, query, args...)
}

// ListEvictableEntryIDs 超出 maxEntries 时按时间从旧到新返回可淘汰的非星标已向量化条目（用于压缩总量）。
func (r *embeddingRepository) ListEvictableEntryIDs(ctx context.Context, limit int) ([]int64, error) {
	if limit <= 0 {
		return nil, nil
	}
	rows, err := r.db.QueryContext(ctx, `
		SELECT e.id FROM entry_embeddings ee
		JOIN entries e ON e.id = ee.entry_id
		WHERE ee.status = 'ok' AND COALESCE(e.starred, 0) = 0
		ORDER BY COALESCE(e.published_at, e.created_at) ASC, e.id ASC
		LIMIT ?`, limit)
	if err != nil {
		return nil, fmt.Errorf("list evictable entry ids: %w", err)
	}
	defer rows.Close()
	var ids []int64
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, fmt.Errorf("scan evictable entry id: %w", err)
		}
		ids = append(ids, id)
	}
	return ids, rows.Err()
}

func (r *embeddingRepository) ListVerifiedEntryIDs(ctx context.Context, model string, afterID int64, limit int) ([]int64, error) {
	if limit <= 0 {
		return nil, nil
	}
	return r.queryIDs(ctx,
		`SELECT ee.entry_id FROM entry_embeddings ee
		 JOIN entries e ON e.id = ee.entry_id
		 WHERE ee.status = 'ok' AND ee.model = ? AND e.muted = 0 AND ee.entry_id > ?
		 ORDER BY ee.entry_id ASC LIMIT ?`,
		model, afterID, limit)
}

func (r *embeddingRepository) queryIDs(ctx context.Context, query string, args ...interface{}) ([]int64, error) {
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("query embedding entry ids: %w", err)
	}
	defer rows.Close()
	var ids []int64
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, fmt.Errorf("scan embedding entry id: %w", err)
		}
		ids = append(ids, id)
	}
	return ids, rows.Err()
}

func (r *embeddingRepository) DeleteAllVectors(ctx context.Context) error {
	if _, err := r.db.ExecContext(ctx, `DELETE FROM entry_embeddings`); err != nil {
		return fmt.Errorf("clear entry_embeddings: %w", err)
	}
	return nil
}
