//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package repository

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"github.com/kue02/krss/sdk/model"
	"strings"
	"time"

	"krss/backend/internal/textutil"
	"krss/backend/internal/urlutil"
	"krss/backend/pkg/snowflake"
)

type EntryListFilter struct {
	FeedID *int64
	// FeedIDs 多选订阅（规则/视图的范围支持多选，用户 11-16）；非空时优先于 FeedID。
	FeedIDs  []int64
	FolderID *int64
	// FolderIDs 多选文件夹（范围 = 文件夹时可多选）；非空时优先于 FolderID。
	FolderIDs   []int64
	ContentType *string
	// ContentTypes 多选内容类型（内容类型视图/插件声明式视图可能映射多个类型）；非空时按 f.type IN (...) 过滤。
	ContentTypes []string
	UnreadOnly   bool
	// ReadOnly 仅取已读条目（与 UnreadOnly 互斥；两者同时为 true 时取已读口径）。
	ReadOnly     bool
	StarredOnly  bool
	HasThumbnail bool
	// 默认（两个都为 false）= 隐藏被规则静音的条目
	IncludeMuted bool
	MutedOnly    bool
	// 默认（两个都为 false）= 隐藏被规则折叠的条目；FoldedOnly 只取折叠条目（默认列表底部展开用）。
	IncludeFolded bool
	FoldedOnly    bool
	Limit         int
	Offset        int
	// ContentTruncate 列表 content 截断字符数：0 = 全文；>0 则 SELECT 里 content 取 substr(content,1,N)。
	// readable_content 在 List/Search 里一律不传（规则/视图求值只用 content，见 buildEntryContext；全文细读走 GetByID）。
	ContentTruncate int
	// OnlyQualityAutoScore 仅取 quality_auto_score=1（订阅级自动质量打分开启）的订阅条目。
	// 用于「给最近 N 篇打分」时按已启用自动质量打分的订阅筛选；NULL（未设置/跟随全局）与 0 都天然排除。
	OnlyQualityAutoScore bool
	// PublishedBefore 只取发布时间（缺失时回落到 created_at）早于该时刻的条目。
	PublishedBefore *time.Time
	// PublishedAfter 只取发布时间晚于该时刻的条目（与 PublishedBefore 组成区间）。
	PublishedAfter *time.Time
	// BeforeID / AfterID 按条目自增 ID 范围过滤（e.id < / e.id >）。
	BeforeID *int64
	AfterID  *int64
	// Order 排序："" = published_at DESC, id DESC（默认）；id_asc / id_desc 按条目 ID 排序。
	Order string
}

// 条目列表排序取值（EntryListFilter.Order）。
const (
	EntryOrderDefault = ""
	EntryOrderIDAsc   = "id_asc"
	EntryOrderIDDesc  = "id_desc"
)

// ListContentTruncate 列表/搜索默认的 content 截断字符数：卡片只需要开头一点正文，全文细读走 GetByID。
const ListContentTruncate = 2000

// SearchParams 是 SearchEntries 的检索参数（搜索增强 C：分页 / 范围 / 相关度）。
type SearchParams struct {
	Keyword     string
	Limit       int
	Offset      int
	FeedID      *int64
	UnreadOnly  bool
	StarredOnly bool
	// PrioritizeTitle 标题命中优先排序（搜索接口用 true）。
	// 旧 Search（MCP 等调用方）传 false，保持原有的纯 published_at DESC 语义。
	PrioritizeTitle bool
}

// SearchHit 单条命中：条目本身 + 高亮片段。
type SearchHit struct {
	Entry   model.Entry
	Snippet string
}

// SearchResult 检索结果：当前页命中（Hits）+ 同条件命中总数（Total，供分页判定 hasMore）。
type SearchResult struct {
	Hits  []SearchHit
	Total int
}

// folderSubtreeSQLFor 给定 n 个文件夹 id（n 个占位符 ?），返回这些文件夹自身 + 所有后代文件夹的 id。
// 用于「选中父文件夹时，条目/未读/全部标读应覆盖整棵子树」——OPML 多层导入会产生多层文件夹，
// 只按 f.folder_id = ? 匹配会漏掉子/孙级文件夹里的订阅。递归 CTE（SQLite 支持）。
// 单文件夹与多选文件夹（规则/视图的 scopeIds）共用同一语义：范围 = 整棵子树。
// UNION（去重）而非 UNION ALL：即使历史数据里 parent_id 成环也能终止，不会无限递归。
func folderSubtreeSQLFor(n int) string {
	// 调用点保证 n >= 1；这里只做防御：n <= 0 时返回永不命中的子查询，
	// 避免下面的占位符切片出现 [: -1] 而 panic。
	if n <= 0 {
		return "SELECT id FROM folders WHERE 1 = 0"
	}
	placeholders := strings.Repeat("?,", n)
	placeholders = placeholders[:len(placeholders)-1]
	return `WITH RECURSIVE folder_subtree(id) AS (
	SELECT id FROM folders WHERE id IN (` + placeholders + `)
	UNION
	SELECT child.id FROM folders child JOIN folder_subtree sub ON child.parent_id = sub.id
) SELECT id FROM folder_subtree`
}

// listContentExpr 返回 List/Search SELECT 里的 content 表达式：0 = 全文，否则 substr 截断。
// readable_content 在 List/Search 里永远不选（列表/计数/预览都不消费它），调用方直接拼 NULL 占位，scanEntry 列数不变。
func listContentExpr(truncate int) string {
	if truncate > 0 {
		return fmt.Sprintf("substr(e.content, 1, %d)", truncate)
	}
	return "e.content"
}

// EntryFilterState 过滤规则要写到条目上的标记（nil 表示该位不动）。
type EntryFilterState struct {
	Muted    bool
	Folded   bool
	Read     *bool
	Starred  *bool
	FilterID int64
	// AutoTranslate / AutoSummary：条目级的「打开时自动翻译 / 摘要」标记（规则动作 translate/summarize）。
	// 只在为 true 时写；撤销规则时由 ResetFilterState 清零。
	AutoTranslate *bool
	AutoSummary   *bool
}

type UnreadCount struct {
	FeedID int64
	Count  int
}

// RecommendedCandidate 推荐候选：条目本体 + 所属订阅标题（打分/理由生成用）。
type RecommendedCandidate struct {
	Entry     model.Entry
	FeedTitle string
	FeedType  string
}

// FeedFeedbackStat 近一段时间某订阅的阅读反馈聚合（推荐来源分与「你星标过该订阅」理由用）。
type FeedFeedbackStat struct {
	Starred       int
	ReadCompleted int
	Muted         int
	Folded        int
	Interested    int
	NotInterested int
	// MoreLike 近窗内「多看这类」且未被星标/读完/感兴趣重复计入的条目数（显式正例，按篇去重只计一次）。
	MoreLike int
	// Opened 近窗内打开过的条目数（opened_at 非空或 open_count > 0）；弱正信号，仅参与来源分，
	// 单独出现时只给很低置信度（借鉴 Dibao：open 不单独形成强偏好）。
	Opened int
	// Engaged 近窗内长停留达标的条目数（与画像同阈值，按篇数而非毫秒累加）；弱正信号。
	Engaged int
}

// FeedbackSample 画像学习用的一条阅读样本：标题 + 订阅名 + 信号来源 + 受控标签（负例附命中规则名）。
type FeedbackSample struct {
	EntryID    int64
	FeedID     int64
	Title      string
	FeedTitle  string
	FilterName string
	Positive   bool
	// Kind 是样本来源：starred / read_completed / interested / long_dwell /
	// muted / folded / not_interested / shown_unopened；空值兼容旧调用。
	Kind       string
	Tags       []string
	DwellMs    int64
	ShownCount int
}

// 画像样本的信号来源。
const (
	FeedbackKindStarred       = "starred"
	FeedbackKindReadCompleted = "read_completed"
	FeedbackKindInterested    = "interested"
	FeedbackKindLongDwell     = "long_dwell"
	FeedbackKindMuted         = "muted"
	FeedbackKindFolded        = "folded"
	FeedbackKindNotInterested = "not_interested"
	FeedbackKindShownUnopened = "shown_unopened"
)

type EntryRepository interface {
	GetByID(ctx context.Context, id int64) (model.Entry, error)
	// GetByIDs 按 id 批量取条目（全文列），返回存在的条目并保持请求顺序。
	GetByIDs(ctx context.Context, ids []int64) ([]model.Entry, error)
	List(ctx context.Context, filter EntryListFilter) ([]model.Entry, error)
	// ListIDs 与 List 同口径的条目 ID 列表（e.id 升序），供按状态批量操作圈定目标。
	ListIDs(ctx context.Context, filter EntryListFilter) ([]int64, error)
	// Count 与 List 完全同一套筛选条件，只返回命中总数（不分页，供视图/列表的「共 N 条」标识）。
	Count(ctx context.Context, filter EntryListFilter) (int, error)
	// Search 用 FTS5 检索条目（标题/正文/作者/链接）
	Search(ctx context.Context, keyword string, limit int) ([]model.Entry, error)
	// SearchEntries 是搜索增强（Issue #10）的新入口：基于 search_text 纯文本列检索，
	// 支持分页 / 范围过滤（feedId / 未读 / 收藏）与相关度排序，并返回片段与总数。
	SearchEntries(ctx context.Context, p SearchParams) (SearchResult, error)
	UpdateReadStatus(ctx context.Context, id int64, read bool) error
	UpdateManyReadStatus(ctx context.Context, ids []int64, read bool) error
	UpdateStarredStatus(ctx context.Context, id int64, starred bool) error
	UpdateManyStarredStatus(ctx context.Context, ids []int64, starred bool) error
	// MarkOpened 累加打开次数并刷新最近打开时间；返回更新后的 open_count 与 opened_at（幂等语义：每次调用累加）。
	MarkOpened(ctx context.Context, id int64) (openCount int, openedAt time.Time, err error)
	// MarkReadComplete 置读完标记（同时标已读，幂等）。
	MarkReadComplete(ctx context.Context, id int64) error
	// SetInterested 置/清「感兴趣」：true 同时标已读并清不感兴趣；false 仅撤销。
	SetInterested(ctx context.Context, id int64, value bool) error
	// SetNotInterested 置/清「不感兴趣」：true 同时标已读并清感兴趣；false 仅撤销。
	SetNotInterested(ctx context.Context, id int64, value bool) error
	// SetMoreLike 「多看这类」：true 置 more_like=1、read=1，清 interested/not_interested；false 仅撤销 more_like。
	SetMoreLike(ctx context.Context, id int64, value bool) error
	UpdateReadableContent(ctx context.Context, id int64, content string) error
	MarkAllAsRead(ctx context.Context, feedID *int64, folderID *int64, contentType *string) error
	// MarkAllAsReadScoped 按列表筛选口径（星标 / 已静音 / 订阅 / 文件夹子树 / 内容类型）把命中的未读标已读。
	// 星标视图包含被规则静音的条目（IncludeMuted）；已折叠条目仍按默认排除。
	MarkAllAsReadScoped(ctx context.Context, filter EntryListFilter) error
	GetAllUnreadCounts(ctx context.Context) ([]UnreadCount, error)
	// GetStarredCount 星标总数；contentType 非 nil 时只数该内容类型（侧栏两档星标各要一个数）。
	GetStarredCount(ctx context.Context, contentType *string) (int, error)
	// FeedEntryStats 某个订阅的条目数与其中星标数（合并订阅时给弹框显示两边各有几条）
	FeedEntryStats(ctx context.Context, feedID int64) (total int64, starred int64, err error)
	// MoveFeedEntries 把 from 订阅的条目改归到 to：先删掉与目标同 hash 的重复项（保留目标那份），再改归属。
	// 返回 (改了归属的条数, 因重复被删掉的条数)。
	MoveFeedEntries(ctx context.Context, fromFeedID, toFeedID int64) (moved int64, deduped int64, err error)
	// Deprecated: 生产入库路径必须使用 CreateOrUpdateSkippingTombstones；本方法会绕过
	// entry_tombstones 检查，仅保留给测试/特殊场景，误用会让清理过的文章回流。
	CreateOrUpdate(ctx context.Context, entry model.Entry) error
	// CreateOrUpdateSkippingTombstones 与 CreateOrUpdate 相同，但若 (feed_id, hash) 或
	// (feed_id, 规范化 url) 命中 entry_tombstones 则直接跳过、不写库，返回 false。
	CreateOrUpdateSkippingTombstones(ctx context.Context, entry model.Entry) (bool, error)
	ExistsByHash(ctx context.Context, feedID int64, hash string) (bool, error)
	ExistsByLegacyURL(ctx context.Context, feedID int64, rawURL string, hash string) (bool, error)
	// GetExistingEntry 取「入库时会撞到的那一行」（22-4：「更新 N 条」按内容真变计数用）。
	// 先按 hash 精确找；找不到再按 legacy URL 兜底（与 ExistsByLegacyURL 同一谓词 ——
	// CreateOrUpdate 的兼容分支会就地升级那一行，所以比较基准也得是它）。
	// 都没有返回 (nil, nil)。
	GetExistingEntry(ctx context.Context, feedID int64, hash string, rawURL string) (*model.Entry, error)
	ClearAllReadableContent(ctx context.Context) (int64, error)
	// DeleteReadUnstarred 删除「已读且未收藏」的条目（保留已收藏和未读）。
	// entryBefore != nil 时只删 COALESCE(updated_at, created_at) < entryBefore 的（最近阅读/更新时间早于该时刻）；
	// nil = 不设时间门槛，清理全部已读未收藏（老行为）。
	// tombstoneBefore != nil 时清理 created_at < tombstoneBefore 的旧墓碑；nil = 永不清墓碑（永久保留）。
	DeleteReadUnstarred(ctx context.Context, entryBefore *time.Time, tombstoneBefore *time.Time) (int64, error)
	// GetIDsByHashes 按 feed 内 hash 批量取条目 ID（规则引擎在入库后定位刚写进去的那批条目）。
	GetIDsByHashes(ctx context.Context, feedID int64, hashes []string) (map[string]int64, error)
	// ApplyFilterState 写入规则标记（muted / filter_id，可选 read / starred）。
	ApplyFilterState(ctx context.Context, id int64, state EntryFilterState) error
	// ResetFilterState 撤销规则标记（muted / folded 清零、filter_id 置空；restoreUnread 时把已读退回未读）。
	ResetFilterState(ctx context.Context, ids []int64, restoreUnread bool) (int64, error)
	// ListPodcastProgress 全部播客单集的收听进度（issue #13），供列表进度条与断点续播使用。
	ListPodcastProgress(ctx context.Context) ([]model.PodcastProgress, error)
	// UpsertPodcastProgress 写入/覆盖单集的收听进度（entry_id 唯一）。
	UpsertPodcastProgress(ctx context.Context, progress model.PodcastProgress) error

	// ListRecommendedCandidates 推荐视图候选：未读 / 未静音 / 未折叠 / 未标不感兴趣，发布时间 ≥ since；
	// 按时间倒序取 limit 条进内存打分。
	ListRecommendedCandidates(ctx context.Context, since time.Time, limit int) ([]RecommendedCandidate, error)
	// ListRecommendedAll 推荐视图「全部」（unreadOnly=false）：7 天窗内未读+已读全部条目，仅排除 muted/folded；
	// interested / not_interested 只是标记仍保留，按时间倒序取 limit 条进内存按同一公式打分。
	ListRecommendedAll(ctx context.Context, since time.Time, limit int) ([]RecommendedCandidate, error)
	// ListRecommendedFoldedCandidates 推荐视图折叠页脚：按推荐候选口径被规则折叠的条目——
	// 7 天窗内、未静音、未标 interested / not_interested、folded=1；fold 动作会把 read 置 1，故不要求 read=0。
	ListRecommendedFoldedCandidates(ctx context.Context, since time.Time, limit int) ([]RecommendedCandidate, error)
	// FeedFeedbackStats 近一段时间按订阅聚合反馈计数；key = feed_id。
	FeedFeedbackStats(ctx context.Context, since time.Time) (map[int64]FeedFeedbackStat, error)
	// ListRecentFeedbackSamples 最近的正例（星标/读完/感兴趣 + 长停留补齐）与负例
	// （静音/折叠/不感兴趣 + 多次曝光未打开补齐）样本；两类各自封顶，并附条目标签。
	ListRecentFeedbackSamples(ctx context.Context, positiveLimit, negativeLimit int) ([]FeedbackSample, error)
	// LatestFeedbackSignalAt 最近一条反馈信号（显式反馈、长停留、多次曝光未打开）的更新时间；无信号返回 nil。
	LatestFeedbackSignalAt(ctx context.Context) (*time.Time, error)
}

type entryRepository struct {
	db dbtx
}

func NewEntryRepository(db dbtx) EntryRepository {
	return &entryRepository{db: db}
}

func (r *entryRepository) GetByID(ctx context.Context, id int64) (model.Entry, error) {
	row := r.db.QueryRowContext(
		ctx,
		`SELECT id, feed_id, hash, title, url, content, readable_content, thumbnail_url, author, published_at, read, starred, muted, folded, filter_id, auto_translate, auto_summary, created_at, updated_at, enclosure_url, enclosure_type, duration_seconds, interested, not_interested, read_completed, opened_at, open_count, more_like
		 FROM entries WHERE id = ?`,
		id,
	)
	return scanEntry(row)
}

// GetByIDs 按 id 批量取条目（全文列），返回存在的条目并保持请求顺序。
func (r *entryRepository) GetByIDs(ctx context.Context, ids []int64) ([]model.Entry, error) {
	if len(ids) == 0 {
		return []model.Entry{}, nil
	}
	unique := make([]int64, 0, len(ids))
	seen := make(map[int64]struct{}, len(ids))
	for _, id := range ids {
		if _, ok := seen[id]; ok || id <= 0 {
			continue
		}
		seen[id] = struct{}{}
		unique = append(unique, id)
	}
	if len(unique) == 0 {
		return []model.Entry{}, nil
	}
	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(unique)), ",")
	args := make([]interface{}, 0, len(unique))
	for _, id := range unique {
		args = append(args, id)
	}
	rows, err := r.db.QueryContext(ctx,
		`SELECT id, feed_id, hash, title, url, content, readable_content, thumbnail_url, author, published_at, read, starred, muted, folded, filter_id, auto_translate, auto_summary, created_at, updated_at, enclosure_url, enclosure_type, duration_seconds, interested, not_interested, read_completed, opened_at, open_count, more_like
		 FROM entries WHERE id IN (`+placeholders+`)`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	byID := make(map[int64]model.Entry, len(unique))
	for rows.Next() {
		entry, err := scanEntry(rows)
		if err != nil {
			return nil, err
		}
		byID[entry.ID] = entry
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	out := make([]model.Entry, 0, len(byID))
	for _, id := range ids {
		if entry, ok := byID[id]; ok {
			out = append(out, entry)
		}
	}
	return out, nil
}

// Search 关键词检索条目（标题/正文/作者/链接）。
//
// 保留旧签名给 MCP 等调用方；内部委托 SearchEntries（基于 search_text 纯文本列），
// 行为与「首页命中、按时间倒序」一致，自动享受新字段。
func (r *entryRepository) Search(ctx context.Context, keyword string, limit int) ([]model.Entry, error) {
	res, err := r.SearchEntries(ctx, SearchParams{Keyword: keyword, Limit: limit})
	if err != nil {
		return nil, err
	}
	entries := make([]model.Entry, len(res.Hits))
	for i, hit := range res.Hits {
		entries[i] = hit.Entry
	}
	return entries, nil
}

// SearchEntries 基于 search_text 纯文本列做子串检索（搜索增强 Issue #10 C 期）。
//
// 与旧 Search 的差异：
//   - 检索列换成 search_text（标题/正文/阅读全文/作者/链接的纯文本拼接），
//     所以被 <br/> 和标签切开的连续句子也能整句命中；
//   - 标题命中优先（ORDER BY CASE ... THEN 0 ELSE 1），其余按 published_at DESC, id DESC；
//   - 支持范围过滤（feedId / 未读 / 收藏）与分页（LIMIT/OFFSET），并单独跑 COUNT 得 Total；
//   - 每条带一段命中片段 Snippet（search_text 里关键词前 40 字起、长 140 字的窗口）。
//
// muted = 0：被规则静音的条目在列表里默认隐藏，搜索口径必须一致（否则「搜得到、点开找不到」）。
func (r *entryRepository) SearchEntries(ctx context.Context, p SearchParams) (SearchResult, error) {
	trimmed := strings.TrimSpace(p.Keyword)
	if trimmed == "" {
		return SearchResult{Hits: []SearchHit{}, Total: 0}, nil
	}

	limit := p.Limit
	if limit <= 0 || limit > 200 {
		limit = 30
	}
	offset := p.Offset
	if offset < 0 {
		offset = 0
	}

	pattern := "%" + escapeLikePattern(trimmed) + "%"

	// 列表与计数共用的 WHERE 片段（muted 排除 + search_text 子串匹配 + 范围过滤）。
	where := `e.muted = 0 AND e.search_text LIKE ? ESCAPE '\'`
	whereArgs := []interface{}{pattern}
	if p.FeedID != nil {
		where += ` AND e.feed_id = ?`
		whereArgs = append(whereArgs, *p.FeedID)
	}
	if p.UnreadOnly {
		where += ` AND e.read = 0`
	}
	if p.StarredOnly {
		where += ` AND e.starred = 1`
	}

	// 先计数（同 WHERE），再取当前页；分开跑避免在同一条连接上边开 rows 边再查询。
	countQuery := `SELECT COUNT(*) FROM entries e WHERE ` + where
	var total int
	if err := r.db.QueryRowContext(ctx, countQuery, whereArgs...).Scan(&total); err != nil {
		return SearchResult{}, fmt.Errorf("count search entries: %w", err)
	}

	// 排序：搜索接口标题命中优先（PrioritizeTitle=true）；旧 Search 走 false，保持纯 published_at DESC。
	orderBy := `e.published_at DESC`
	if p.PrioritizeTitle {
		orderBy = `CASE WHEN e.title LIKE ? ESCAPE '\' THEN 0 ELSE 1 END, e.published_at DESC, e.id DESC`
	}

	// SELECT 列与 scanEntry 对齐（27 列，content 截断、readable_content 用 NULL 占位），
	// 末尾再追加一列 snippet。snippet 的 instr 参数用原词（字面匹配），不是 LIKE 的转义模式。
	query := `
		SELECT e.id, e.feed_id, e.hash, e.title, e.url, ` + listContentExpr(ListContentTruncate) + `, NULL, e.thumbnail_url, e.author,
		       e.published_at, e.read, e.starred, e.muted, e.folded, e.filter_id, e.auto_translate, e.auto_summary, e.created_at, e.updated_at, e.enclosure_url, e.enclosure_type, e.duration_seconds,
		       e.interested, e.not_interested, e.read_completed, e.opened_at, e.open_count, e.more_like,
		       CASE WHEN e.search_text <> ''
		            THEN substr(e.search_text, max(instr(lower(e.search_text), lower(?)) - 40, 1), 140)
		            ELSE '' END
		FROM entries e
		WHERE ` + where + `
		ORDER BY ` + orderBy + `
		LIMIT ? OFFSET ?
	`

	// 参数顺序严格按 SQL 文本出现顺序：snippet(原词) → WHERE(search_text pattern + feedId) → ORDER BY(title pattern，仅 PrioritizeTitle) → LIMIT/OFFSET。
	queryArgs := make([]interface{}, 0, len(whereArgs)+4)
	queryArgs = append(queryArgs, trimmed)
	queryArgs = append(queryArgs, whereArgs...)
	if p.PrioritizeTitle {
		queryArgs = append(queryArgs, pattern)
	}
	queryArgs = append(queryArgs, limit, offset)

	rows, err := r.db.QueryContext(ctx, query, queryArgs...)
	if err != nil {
		return SearchResult{}, fmt.Errorf("search entries: %w", err)
	}
	defer rows.Close()

	hits := make([]SearchHit, 0, limit)
	for rows.Next() {
		var snippet string
		entry, scanErr := scanEntry(scanWithExtra{s: rows, extra: []interface{}{&snippet}})
		if scanErr != nil {
			return SearchResult{}, fmt.Errorf("scan entry: %w", scanErr)
		}
		// snippet 里的换行（search_text 用 \n 连接各语料段）在 Go 侧换成空格并去首尾空白。
		clean := strings.TrimSpace(strings.NewReplacer("\n", " ", "\r", " ").Replace(snippet))
		hits = append(hits, SearchHit{Entry: entry, Snippet: clean})
	}
	if err := rows.Err(); err != nil {
		return SearchResult{}, fmt.Errorf("iterate entries: %w", err)
	}

	return SearchResult{Hits: hits, Total: total}, nil
}

// escapeLikePattern 转义 LIKE 的通配符，避免用户输入的 % _ 变成「匹配任意」。
func escapeLikePattern(input string) string {
	replacer := strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)
	return replacer.Replace(input)
}

func (r *entryRepository) List(ctx context.Context, filter EntryListFilter) ([]model.Entry, error) {
	join, where, args := buildEntryListWhere(filter)
	query := `
		SELECT e.id, e.feed_id, e.hash, e.title, e.url, ` + listContentExpr(filter.ContentTruncate) + `, NULL, e.thumbnail_url, e.author,
		       e.published_at, e.read, e.starred, e.muted, e.folded, e.filter_id, e.auto_translate, e.auto_summary, e.created_at, e.updated_at, e.enclosure_url, e.enclosure_type, e.duration_seconds,
		       e.interested, e.not_interested, e.read_completed, e.opened_at, e.open_count, e.more_like,
		       EXISTS(SELECT 1 FROM podcast_transcript_sources ts WHERE ts.entry_id = e.id) AS has_transcript
		FROM entries e` + join + where + `
		ORDER BY ` + entryListOrderBy(filter.Order)

	if filter.Limit > 0 {
		query += ` LIMIT ?`
		args = append(args, filter.Limit)
	}
	if filter.Offset > 0 {
		query += ` OFFSET ?`
		args = append(args, filter.Offset)
	}

	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var entries []model.Entry
	for rows.Next() {
		var hasTranscript int
		entry, err := scanEntry(scanWithExtra{s: rows, extra: []interface{}{&hasTranscript}})
		if err != nil {
			return nil, err
		}
		entry.HasTranscript = hasTranscript == 1
		entries = append(entries, entry)
	}

	if err := rows.Err(); err != nil {
		return nil, err
	}

	return entries, nil
}

// Count 返回与 List 同口径（同样的 joins / conditions）的命中总数。
// 只用于「共 N 条」这种标识，不分页；分页参数 Limit/Offset 与排序被忽略。
func (r *entryRepository) Count(ctx context.Context, filter EntryListFilter) (int, error) {
	join, where, args := buildEntryListWhere(filter)
	query := `SELECT COUNT(*) FROM entries e` + join + where
	var total int
	if err := r.db.QueryRowContext(ctx, query, args...).Scan(&total); err != nil {
		return 0, err
	}
	return total, nil
}

// ListIDs 返回与 List 同口径的条目 ID 列表（按 e.id 升序），供按状态批量操作圈定目标。
func (r *entryRepository) ListIDs(ctx context.Context, filter EntryListFilter) ([]int64, error) {
	join, where, args := buildEntryListWhere(filter)
	query := `SELECT e.id FROM entries e` + join + where + ` ORDER BY e.id ASC`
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
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return ids, nil
}

// buildEntryListWhere 构造 List / Count / ListIDs 共用的 JOIN 与 WHERE（避免三种查询口径漂移）。
func buildEntryListWhere(filter EntryListFilter) (string, string, []interface{}) {
	var args []interface{}
	var join string
	var conditions []string
	needFeedsJoin := filter.FolderID != nil || len(filter.FolderIDs) > 0 || filter.ContentType != nil || len(filter.ContentTypes) > 0 || filter.OnlyQualityAutoScore
	if needFeedsJoin {
		join = " INNER JOIN feeds f ON e.feed_id = f.id"
	}
	if len(filter.FolderIDs) > 0 {
		// 多选文件夹同样按整棵子树展开：过滤器/视图编辑器保存的范围走 FolderIDs，
		// 若这里只做直接匹配，会与单选文件夹（子树）语义分叉。
		conditions = append(conditions, "f.folder_id IN ("+folderSubtreeSQLFor(len(filter.FolderIDs))+")")
		for _, id := range filter.FolderIDs {
			args = append(args, id)
		}
	} else if filter.FolderID != nil {
		// 选中一个文件夹时，条目应包含其所有后代（多级子文件夹）里的订阅，
		// 而非只有直接挂在当前文件夹下的订阅。用递归 CTE 展开整棵子树。
		conditions = append(conditions, "f.folder_id IN ("+folderSubtreeSQLFor(1)+")")
		args = append(args, *filter.FolderID)
	}
	if filter.ContentType != nil {
		conditions = append(conditions, "f.type = ?")
		args = append(args, *filter.ContentType)
	}
	if len(filter.ContentTypes) > 0 {
		placeholders := strings.Repeat("?,", len(filter.ContentTypes))
		placeholders = placeholders[:len(placeholders)-1]
		conditions = append(conditions, "f.type IN ("+placeholders+")")
		for _, t := range filter.ContentTypes {
			args = append(args, t)
		}
	}
	if filter.OnlyQualityAutoScore {
		// quality_auto_score 为 NULL（未设置/跟随全局）时 = 1 为假，天然排除，只有 =1 才算已启用。
		conditions = append(conditions, "f.quality_auto_score = 1")
	}
	if len(filter.FeedIDs) > 0 {
		placeholders := strings.Repeat("?,", len(filter.FeedIDs))
		placeholders = placeholders[:len(placeholders)-1]
		conditions = append(conditions, "e.feed_id IN ("+placeholders+")")
		for _, id := range filter.FeedIDs {
			args = append(args, id)
		}
	} else if filter.FeedID != nil {
		conditions = append(conditions, "e.feed_id = ?")
		args = append(args, *filter.FeedID)
	}
	if filter.UnreadOnly {
		conditions = append(conditions, "e.read = 0")
	} else if filter.ReadOnly {
		conditions = append(conditions, "e.read = 1")
	}
	if filter.StarredOnly {
		conditions = append(conditions, "e.starred = 1")
	}
	if filter.HasThumbnail {
		conditions = append(conditions, "e.thumbnail_url IS NOT NULL AND e.thumbnail_url != ''")
	}
	// 被规则静音的条目默认不出现在列表里；「已静音」视图里才单独看
	if filter.MutedOnly {
		conditions = append(conditions, "e.muted = 1")
	} else if !filter.IncludeMuted {
		conditions = append(conditions, "e.muted = 0")
	}
	// 被规则折叠的条目默认不出现在列表里；「查看折叠」才按 FoldedOnly 单独取
	if filter.FoldedOnly {
		conditions = append(conditions, "e.folded = 1")
	} else if !filter.IncludeFolded {
		conditions = append(conditions, "e.folded = 0")
	}
	if filter.PublishedBefore != nil {
		conditions = append(conditions, "COALESCE(e.published_at, e.created_at) < ?")
		args = append(args, formatTime(*filter.PublishedBefore))
	}
	if filter.PublishedAfter != nil {
		conditions = append(conditions, "COALESCE(e.published_at, e.created_at) > ?")
		args = append(args, formatTime(*filter.PublishedAfter))
	}
	if filter.BeforeID != nil {
		conditions = append(conditions, "e.id < ?")
		args = append(args, *filter.BeforeID)
	}
	if filter.AfterID != nil {
		conditions = append(conditions, "e.id > ?")
		args = append(args, *filter.AfterID)
	}
	where := ""
	if len(conditions) > 0 {
		where = " WHERE " + strings.Join(conditions, " AND ")
	}
	return join, where, args
}

func entryListOrderBy(order string) string {
	switch order {
	case EntryOrderIDAsc:
		return "e.id ASC"
	case EntryOrderIDDesc:
		return "e.id DESC"
	default:
		return "e.published_at DESC, e.id DESC"
	}
}

// GetIDsByHashes 按 feed 内 hash 批量取条目 ID（规则引擎在入库后定位刚写进去的那批条目）。
func (r *entryRepository) GetIDsByHashes(ctx context.Context, feedID int64, hashes []string) (map[string]int64, error) {
	result := make(map[string]int64, len(hashes))
	if len(hashes) == 0 {
		return result, nil
	}

	unique := make([]string, 0, len(hashes))
	seen := make(map[string]struct{}, len(hashes))
	for _, hash := range hashes {
		if hash == "" {
			continue
		}
		if _, ok := seen[hash]; ok {
			continue
		}
		seen[hash] = struct{}{}
		unique = append(unique, hash)
	}
	if len(unique) == 0 {
		return result, nil
	}

	// SQLite 变量数有上限，分批查
	const batchSize = 400
	for start := 0; start < len(unique); start += batchSize {
		end := start + batchSize
		if end > len(unique) {
			end = len(unique)
		}
		chunk := unique[start:end]
		placeholders := strings.TrimSuffix(strings.Repeat("?,", len(chunk)), ",")
		args := make([]interface{}, 0, len(chunk)+1)
		args = append(args, feedID)
		for _, hash := range chunk {
			args = append(args, hash)
		}

		rows, err := r.db.QueryContext(ctx,
			`SELECT hash, id FROM entries WHERE feed_id = ? AND hash IN (`+placeholders+`)`, args...)
		if err != nil {
			return result, err
		}
		for rows.Next() {
			var (
				hash string
				id   int64
			)
			if err := rows.Scan(&hash, &id); err != nil {
				rows.Close()
				return result, err
			}
			result[hash] = id
		}
		scanErr := rows.Err()
		rows.Close()
		if scanErr != nil {
			return result, scanErr
		}
	}
	return result, nil
}

// ApplyFilterState 写入规则标记（muted / folded / filter_id，可选 read / starred）。
// muted 与 folded 互斥：每次应用状态都同时写两个位（当前规则不选的那个写 0）。
func (r *entryRepository) ApplyFilterState(ctx context.Context, id int64, state EntryFilterState) error {
	sets := []string{"muted = ?", "folded = ?", "filter_id = ?"}
	args := []interface{}{boolToInt(state.Muted), boolToInt(state.Folded), state.FilterID}
	if state.Read != nil {
		sets = append(sets, "read = ?")
		args = append(args, boolToInt(*state.Read))
		// 规则把条目退回未读时，同样撤销读完信号。
		if !*state.Read {
			sets = append(sets, "read_completed = 0")
		}
	}
	if state.Starred != nil {
		sets = append(sets, "starred = ?")
		args = append(args, boolToInt(*state.Starred))
	}
	if state.AutoTranslate != nil {
		sets = append(sets, "auto_translate = ?")
		args = append(args, boolToInt(*state.AutoTranslate))
	}
	if state.AutoSummary != nil {
		sets = append(sets, "auto_summary = ?")
		args = append(args, boolToInt(*state.AutoSummary))
	}
	sets = append(sets, "updated_at = ?")
	args = append(args, formatTime(time.Now()))
	args = append(args, id)

	_, err := r.db.ExecContext(ctx, `UPDATE entries SET `+strings.Join(sets, ", ")+` WHERE id = ?`, args...)
	return err
}

// ResetFilterState 撤销规则标记（muted / folded 清零、filter_id 置空；restoreUnread 时把已读退回未读）。
func (r *entryRepository) ResetFilterState(ctx context.Context, ids []int64, restoreUnread bool) (int64, error) {
	if len(ids) == 0 {
		return 0, nil
	}

	sets := "muted = 0, folded = 0, filter_id = NULL, auto_translate = 0, auto_summary = 0"
	if restoreUnread {
		// 退回未读同时撤销读完信号（与单条/批量标回未读同口径）。
		sets += ", read = 0, read_completed = 0"
	}
	sets += ", updated_at = ?"
	stamp := formatTime(time.Now())

	var affected int64
	const batchSize = 400
	for start := 0; start < len(ids); start += batchSize {
		end := start + batchSize
		if end > len(ids) {
			end = len(ids)
		}
		chunk := ids[start:end]
		placeholders := strings.TrimSuffix(strings.Repeat("?,", len(chunk)), ",")
		args := make([]interface{}, 0, len(chunk)+1)
		args = append(args, stamp)
		for _, id := range chunk {
			args = append(args, id)
		}

		result, err := r.db.ExecContext(ctx,
			`UPDATE entries SET `+sets+` WHERE id IN (`+placeholders+`)`, args...)
		if err != nil {
			return affected, err
		}
		if rows, err := result.RowsAffected(); err == nil {
			affected += rows
		}
	}
	return affected, nil
}

func boolToInt(value bool) int {
	if value {
		return 1
	}
	return 0
}

func (r *entryRepository) UpdateReadStatus(ctx context.Context, id int64, read bool) error {
	readInt := boolToInt(read)
	// 标回未读 = 撤销读完信号（read_completed 清零）；标已读保留 read_completed（不抹掉读完记录）。
	sets := "read = ?"
	args := []interface{}{readInt}
	if !read {
		sets += ", read_completed = 0"
	}
	sets += ", updated_at = ?"
	args = append(args, formatTime(time.Now()), id)

	_, err := r.db.ExecContext(ctx,
		`UPDATE entries SET `+sets+` WHERE id = ?`,
		args...,
	)
	return err
}

func (r *entryRepository) UpdateManyReadStatus(ctx context.Context, ids []int64, read bool) error {
	if len(ids) == 0 {
		return nil
	}

	readInt := boolToInt(read)

	sets := "read = ?"
	if !read {
		sets += ", read_completed = 0"
	}
	sets += ", updated_at = ?"

	args := make([]interface{}, 0, len(ids)+2)
	args = append(args, readInt, formatTime(time.Now()))
	placeholders := make([]string, len(ids))
	for i, id := range ids {
		placeholders[i] = "?"
		args = append(args, id)
	}

	_, err := r.db.ExecContext(
		ctx,
		`UPDATE entries SET `+sets+` WHERE id IN (`+strings.Join(placeholders, ",")+")",
		args...,
	)
	return err
}

// MarkAllAsReadScoped 按列表筛选口径把命中的未读标已读（星标 / 已静音 / 订阅 / 文件夹子树 / 内容类型）。
// 只更新 read = 0 的条目；星标视图沿用列表口径包含被规则静音的条目，已折叠条目默认排除。
func (r *entryRepository) MarkAllAsReadScoped(ctx context.Context, filter EntryListFilter) error {
	now := formatTime(time.Now())
	query := `UPDATE entries SET read = 1, updated_at = ? WHERE read = 0`
	args := []interface{}{now}
	if filter.FolderID != nil {
		query += ` AND feed_id IN (SELECT id FROM feeds WHERE folder_id IN (` + folderSubtreeSQLFor(1) + `))`
		args = append(args, *filter.FolderID)
	}
	if filter.ContentType != nil {
		query += ` AND feed_id IN (SELECT id FROM feeds WHERE type = ?)`
		args = append(args, *filter.ContentType)
	}
	if filter.FeedID != nil {
		query += ` AND feed_id = ?`
		args = append(args, *filter.FeedID)
	}
	if filter.StarredOnly {
		query += ` AND starred = 1`
	}
	if filter.MutedOnly {
		query += ` AND muted = 1`
	} else if !filter.IncludeMuted {
		query += ` AND muted = 0`
	}
	if !filter.IncludeFolded {
		query += ` AND folded = 0`
	}
	if filter.PublishedBefore != nil {
		query += ` AND COALESCE(published_at, created_at) < ?`
		args = append(args, formatTime(*filter.PublishedBefore))
	}
	_, err := r.db.ExecContext(ctx, query, args...)
	return err
}

func (r *entryRepository) MarkAllAsRead(ctx context.Context, feedID *int64, folderID *int64, contentType *string) error {
	now := formatTime(time.Now())

	// 推荐视图「全部标为已读」：只标当前推荐候选（未读/未静音/未折叠/未不感兴趣，7 天内），
	// 与 GET /api/entries?contentType=recommended 的候选口径一致；选中订阅/文件夹时只清该范围，
	// 不能把其它订阅的推荐候选一起标掉。
	if contentType != nil && *contentType == "recommended" {
		since := time.Now().Add(-7 * 24 * time.Hour)
		query := `UPDATE entries SET read = 1, updated_at = ?
			 WHERE read = 0 AND muted = 0 AND folded = 0 AND interested = 0 AND not_interested = 0
			   AND COALESCE(published_at, created_at) >= ?`
		args := []interface{}{now, formatTime(since)}
		if folderID != nil {
			query += " AND feed_id IN (SELECT id FROM feeds WHERE folder_id IN (" + folderSubtreeSQLFor(1) + "))"
			args = append(args, *folderID)
		} else if feedID != nil {
			query += " AND feed_id = ?"
			args = append(args, *feedID)
		}
		_, err := r.db.ExecContext(ctx, query, args...)
		return err
	}

	if folderID != nil {
		// 与列表口径一致：选中文件夹「全部标为已读」要覆盖整棵子树，而不只是直接子文件夹；
		// contentType 有值时只清该类型的订阅（列表此时也只展示该类型，数量才对得上）。
		query := `UPDATE entries SET read = 1, updated_at = ?
			 WHERE feed_id IN (SELECT id FROM feeds WHERE folder_id IN (` + folderSubtreeSQLFor(1) + `)`
		args := []interface{}{now, *folderID}
		if contentType != nil {
			query += " AND type = ?"
			args = append(args, *contentType)
		}
		query += ") AND read = 0"
		_, err := r.db.ExecContext(ctx, query, args...)
		return err
	}

	if feedID != nil {
		_, err := r.db.ExecContext(
			ctx,
			`UPDATE entries SET read = 1, updated_at = ? WHERE feed_id = ? AND read = 0`,
			now,
			*feedID,
		)
		return err
	}

	// Mark all as read with optional content type filter
	if contentType != nil {
		_, err := r.db.ExecContext(
			ctx,
			`UPDATE entries SET read = 1, updated_at = ?
			 WHERE feed_id IN (SELECT id FROM feeds WHERE type = ?) AND read = 0`,
			now,
			*contentType,
		)
		return err
	}

	// Mark all as read without filter
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE entries SET read = 1, updated_at = ? WHERE read = 0`,
		now,
	)
	return err
}

func (r *entryRepository) GetAllUnreadCounts(ctx context.Context) ([]UnreadCount, error) {
	rows, err := r.db.QueryContext(
		ctx,
		`SELECT feed_id, COUNT(*) as count FROM entries WHERE read = 0 GROUP BY feed_id`,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var counts []UnreadCount
	for rows.Next() {
		var uc UnreadCount
		if err := rows.Scan(&uc.FeedID, &uc.Count); err != nil {
			return nil, err
		}
		counts = append(counts, uc)
	}

	if err := rows.Err(); err != nil {
		return nil, err
	}

	return counts, nil
}

// entryScanner is an interface for scanning entry rows.
type entryScanner interface {
	Scan(dest ...interface{}) error
}

// scanWithExtra 在底层行扫描时，为 scanEntry 的 27 个目标之后追加额外列的目标。
// SearchEntries 的 SELECT 在 27 个条目列之后多一列 snippet，用它在不复制 scanEntry 逻辑的前提下取到。
type scanWithExtra struct {
	s     entryScanner
	extra []interface{}
}

func (w scanWithExtra) Scan(dest ...interface{}) error {
	return w.s.Scan(append(dest, w.extra...)...)
}

func scanEntry(s entryScanner) (model.Entry, error) {
	var e model.Entry
	var publishedAt sql.NullString
	var createdAt, updatedAt string
	var readInt, starredInt, mutedInt, foldedInt, autoTranslateInt, autoSummaryInt int
	var interestedInt, notInterestedInt, readCompletedInt, openCountInt, moreLikeInt int
	var filterID sql.NullInt64
	var durationSeconds sql.NullInt64
	var openedAt sql.NullString

	err := s.Scan(
		&e.ID, &e.FeedID, &e.Hash, &e.Title, &e.URL, &e.Content, &e.ReadableContent, &e.ThumbnailURL, &e.Author,
		&publishedAt, &readInt, &starredInt, &mutedInt, &foldedInt, &filterID, &autoTranslateInt, &autoSummaryInt, &createdAt, &updatedAt,
		&e.EnclosureURL, &e.EnclosureType, &durationSeconds,
		&interestedInt, &notInterestedInt, &readCompletedInt, &openedAt, &openCountInt, &moreLikeInt,
	)
	if err != nil {
		return model.Entry{}, err
	}

	e.Read = readInt == 1
	e.Starred = starredInt == 1
	e.Muted = mutedInt == 1
	e.Folded = foldedInt == 1
	e.AutoTranslate = autoTranslateInt == 1
	e.AutoSummary = autoSummaryInt == 1
	e.Interested = interestedInt == 1
	e.NotInterested = notInterestedInt == 1
	e.ReadCompleted = readCompletedInt == 1
	e.OpenCount = openCountInt
	e.MoreLike = moreLikeInt == 1
	if openedAt.Valid {
		e.OpenedAt = parseTimePtr(openedAt.String)
	}
	if filterID.Valid {
		value := filterID.Int64
		e.FilterID = &value
	}
	if durationSeconds.Valid {
		value := int(durationSeconds.Int64)
		e.DurationSeconds = &value
	}
	if publishedAt.Valid {
		e.PublishedAt = parseTimePtr(publishedAt.String)
	}
	e.CreatedAt, _ = parseTime(createdAt)
	e.UpdatedAt, _ = parseTime(updatedAt)

	return e, nil
}

func parseTimePtr(s string) *time.Time {
	if s == "" {
		return nil
	}
	t, _ := parseTime(s)
	return &t
}

// derefString 解引用可空字符串指针（nil 当空串），拼 search_text 用。
func derefString(p *string) string {
	if p == nil {
		return ""
	}
	return *p
}

func (r *entryRepository) CreateOrUpdate(ctx context.Context, entry model.Entry) error {
	written, err := r.createOrUpdate(ctx, entry, false)
	if err != nil || !written {
		return err
	}
	if !mayHaveTranscriptSources(entry) {
		return nil
	}
	return r.replaceTranscriptSources(ctx, entry)
}

// CreateOrUpdateSkippingTombstones 与 CreateOrUpdate 相同，但写入前先查 entry_tombstones：
// 若 (feed_id, hash) 或 (feed_id, 规范化 url) 命中墓碑，就直接跳过、不写库并返回 false。
// 这是「清理文章缓存」后防止被删文章在下次刷新时重新入库变回未读的关键闸门。
func (r *entryRepository) CreateOrUpdateSkippingTombstones(ctx context.Context, entry model.Entry) (bool, error) {
	written, err := r.createOrUpdate(ctx, entry, true)
	if err != nil || !written {
		return written, err
	}
	if mayHaveTranscriptSources(entry) {
		if err := r.replaceTranscriptSources(ctx, entry); err != nil {
			return true, err
		}
	}
	return true, nil
}

// mayHaveTranscriptSources 非播客文章（无 enclosure 且无字幕来源）跳过字幕来源表查询与清理，
// 避免每次刷新普通订阅都为每条文章多打 SELECT + DELETE。
func mayHaveTranscriptSources(entry model.Entry) bool {
	return len(entry.TranscriptSources) > 0 || entry.EnclosureURL != nil || entry.EnclosureType != nil
}

// replaceTranscriptSources 把 RSS <podcast:transcript> 解析出的来源替换成最新一份（迁移 50）。
// 两条入库路径最终都会走 CreateOrUpdate*，因此播客首次建源与后续刷新都不会漏。
// TranscriptSources 为空时也会清空旧来源（订阅源删掉 transcript 标签后不留下过期地址）。
func (r *entryRepository) replaceTranscriptSources(ctx context.Context, entry model.Entry) error {
	if entry.Hash == "" {
		return nil
	}
	var entryID int64
	err := r.db.QueryRowContext(
		ctx,
		`SELECT id FROM entries WHERE feed_id = ? AND hash = ? LIMIT 1`,
		entry.FeedID,
		entry.Hash,
	).Scan(&entryID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil
		}
		return err
	}
	if _, err := r.db.ExecContext(ctx, `DELETE FROM podcast_transcript_sources WHERE entry_id = ?`, entryID); err != nil {
		return err
	}
	for i, source := range entry.TranscriptSources {
		_, err := r.db.ExecContext(
			ctx,
			`INSERT OR REPLACE INTO podcast_transcript_sources (entry_id, url, type, language, rel, position)
			 VALUES (?, ?, ?, ?, ?, ?)`,
			entryID,
			source.URL,
			source.Type,
			source.Language,
			source.Rel,
			i,
		)
		if err != nil {
			return err
		}
	}
	return nil
}

func (r *entryRepository) createOrUpdate(ctx context.Context, entry model.Entry, respectTombstones bool) (bool, error) {
	if respectTombstones {
		hit, err := r.isTombstoned(ctx, entry)
		if err != nil {
			return false, err
		}
		if hit {
			return false, nil
		}
	}

	id := snowflake.NextID()
	now := formatTime(time.Now())

	// search_text 是检索用纯文本列（迁移 46）：把标题/正文/阅读全文/作者/链接压成一份。
	// 两条入库路径（refresh_service.saveEntries / feed_service.Add）最终都走 createOrUpdate，
	// 在这里统一维护，任何新增/更新的条目都不会落下检索字段。
	//
	// 兼容 read全文：刷新/订阅入库时 entry.ReadableContent 通常为 nil，但库里已有的
	// readable_content 列会保留（不在这条 SQL 里改）。若此处用空 readable 直接算 search_text，
	// 会用 excluded.search_text 把已缓存的「阅读全文」从检索列里抹掉（用户读过的文章刷新后正文搜不到）。
	// 故当入参 readable 为空时，回查旧行的 readable_content 一起参与计算；无旧行则保持空。
	readableForSearch := derefString(entry.ReadableContent)
	if strings.TrimSpace(readableForSearch) == "" {
		existing, err := r.GetExistingEntry(ctx, entry.FeedID, entry.Hash, derefString(entry.URL))
		if err != nil {
			return false, err
		}
		if existing != nil {
			readableForSearch = derefString(existing.ReadableContent)
		}
	}

	searchText := textutil.BuildSearchText(
		derefString(entry.Title), derefString(entry.Content), readableForSearch,
		derefString(entry.Author), derefString(entry.URL),
	)

	var publishedAt interface{}
	if entry.PublishedAt != nil {
		publishedAt = formatTime(*entry.PublishedAt)
	}

	// Compatibility path:
	// legacy databases might still carry URL-derived hashes after migration.
	// If we receive the same URL with a new GUID-derived hash, upgrade that row in place
	// so the first refresh after migration doesn't create duplicates.
	if entry.URL != nil && *entry.URL != "" && entry.Hash != "" {
		normalizedURL := urlutil.StripFragment(*entry.URL)
		result, err := r.db.ExecContext(
			ctx,
			`UPDATE entries SET
			   hash = ?,
			   title = ?,
			   url = ?,
			   content = ?,
			   thumbnail_url = ?,
			   author = ?,
			   enclosure_url = ?,
			   enclosure_type = ?,
			   duration_seconds = ?,
			   search_text = ?,
			   published_at = COALESCE(entries.published_at, ?),
			   updated_at = ?
			 WHERE id = (
			   SELECT id
			   FROM entries
			   WHERE feed_id = ?
			     AND hash <> ?
			     AND (
			       url = ?
			       OR (CASE WHEN instr(url, '#') > 0 THEN substr(url, 1, instr(url, '#') - 1) ELSE url END) = ?
			     )
			   ORDER BY updated_at DESC, id DESC
			   LIMIT 1
			 )
			   AND NOT EXISTS (
			     SELECT 1
			     FROM entries e2
			     WHERE e2.feed_id = ?
			       AND e2.hash = ?
			       AND e2.id <> entries.id
			   )`,
			entry.Hash,
			entry.Title,
			entry.URL,
			entry.Content,
			entry.ThumbnailURL,
			entry.Author,
			entry.EnclosureURL,
			entry.EnclosureType,
			entry.DurationSeconds,
			searchText,
			publishedAt,
			now,
			entry.FeedID,
			entry.Hash,
			entry.URL,
			normalizedURL,
			entry.FeedID,
			entry.Hash,
		)
		if err != nil {
			return false, err
		}
		if affected, err := result.RowsAffected(); err == nil && affected > 0 {
			return true, nil
		}
	}

	_, err := r.db.ExecContext(
		ctx,
		`INSERT INTO entries (id, feed_id, hash, title, url, content, thumbnail_url, author, enclosure_url, enclosure_type, duration_seconds, search_text, published_at, read, created_at, updated_at)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)
		 ON CONFLICT(feed_id, hash) DO UPDATE SET
		   title = excluded.title,
		   url = excluded.url,
		   content = excluded.content,
		   thumbnail_url = excluded.thumbnail_url,
		   author = excluded.author,
		   enclosure_url = excluded.enclosure_url,
		   enclosure_type = excluded.enclosure_type,
		   duration_seconds = excluded.duration_seconds,
		   search_text = excluded.search_text,
		   published_at = COALESCE(entries.published_at, excluded.published_at),
		   updated_at = excluded.updated_at`,
		id,
		entry.FeedID,
		entry.Hash,
		entry.Title,
		entry.URL,
		entry.Content,
		entry.ThumbnailURL,
		entry.Author,
		entry.EnclosureURL,
		entry.EnclosureType,
		entry.DurationSeconds,
		searchText,
		publishedAt,
		now,
		now,
	)
	if err != nil {
		return false, err
	}
	return true, nil
}

// isTombstoned 判断这条待入库条目是否命中墓碑：feed 相同且 hash 相等，
// 或 feed 相同且 url 规范化（去 fragment）后相等。hash 为空时不按空 hash 命中；
// url 为空时也不参与 url 比较。墓碑表只存指纹，不含正文/标题。
func (r *entryRepository) isTombstoned(ctx context.Context, entry model.Entry) (bool, error) {
	hashCond := "0"
	args := []interface{}{entry.FeedID}
	if entry.Hash != "" {
		hashCond = "hash = ?"
		args = append(args, entry.Hash)
	}
	urlCond := "0"
	if entry.URL != nil && *entry.URL != "" {
		urlCond = "url = ?"
		args = append(args, urlutil.StripFragment(*entry.URL))
	}

	query := fmt.Sprintf(
		`SELECT COUNT(*) FROM entry_tombstones WHERE feed_id = ? AND (%s OR %s)`,
		hashCond, urlCond,
	)
	var count int
	if err := r.db.QueryRowContext(ctx, query, args...).Scan(&count); err != nil {
		return false, err
	}
	return count > 0, nil
}

func (r *entryRepository) ExistsByHash(ctx context.Context, feedID int64, hash string) (bool, error) {
	var count int
	err := r.db.QueryRowContext(
		ctx,
		`SELECT COUNT(*) FROM entries WHERE feed_id = ? AND hash = ?`,
		feedID,
		hash,
	).Scan(&count)
	if err != nil {
		return false, err
	}
	return count > 0, nil
}

func (r *entryRepository) GetExistingEntry(ctx context.Context, feedID int64, hash string, rawURL string) (*model.Entry, error) {
	const columns = `SELECT id, feed_id, hash, title, url, content, readable_content, thumbnail_url, author, published_at, read, starred, muted, folded, filter_id, auto_translate, auto_summary, created_at, updated_at, enclosure_url, enclosure_type, duration_seconds, interested, not_interested, read_completed, opened_at, open_count, more_like
	 FROM entries`

	if hash != "" {
		row := r.db.QueryRowContext(
			ctx,
			columns+` WHERE feed_id = ? AND hash = ? LIMIT 1`,
			feedID,
			hash,
		)
		entry, err := scanEntry(row)
		if err == nil {
			if err := r.attachTranscriptSources(ctx, &entry); err != nil {
				return nil, err
			}
			return &entry, nil
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return nil, err
		}
	}

	trimmedURL := strings.TrimSpace(rawURL)
	if trimmedURL == "" {
		return nil, nil
	}
	normalizedURL := urlutil.StripFragment(trimmedURL)
	row := r.db.QueryRowContext(
		ctx,
		columns+` WHERE feed_id = ?
		   AND (hash = '' OR hash <> ?)
		   AND (
		     url = ?
		     OR (CASE WHEN instr(url, '#') > 0 THEN substr(url, 1, instr(url, '#') - 1) ELSE url END) = ?
		   )
		 ORDER BY updated_at DESC, id DESC
		 LIMIT 1`,
		feedID,
		hash,
		trimmedURL,
		normalizedURL,
	)
	entry, err := scanEntry(row)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, err
	}
	if err := r.attachTranscriptSources(ctx, &entry); err != nil {
		return nil, err
	}
	return &entry, nil
}

// attachTranscriptSources 给刷新比较用的旧条目补上字幕来源；仅当条目带音频字段时查一次，
// 避免给纯文章刷新增加逐条查询。不补的话 entryContentEqual 永远判不等，每次刷新都会虚增 updated 数。
func (r *entryRepository) attachTranscriptSources(ctx context.Context, entry *model.Entry) error {
	if entry == nil || (entry.EnclosureURL == nil && entry.EnclosureType == nil) {
		return nil
	}
	sources, err := queryTranscriptSources(ctx, r.db, entry.ID)
	if err != nil {
		return err
	}
	entry.TranscriptSources = sources
	return nil
}

func (r *entryRepository) ExistsByLegacyURL(ctx context.Context, feedID int64, rawURL string, hash string) (bool, error) {
	trimmedURL := strings.TrimSpace(rawURL)
	if trimmedURL == "" {
		return false, nil
	}
	normalizedURL := urlutil.StripFragment(trimmedURL)

	var count int
	err := r.db.QueryRowContext(
		ctx,
		`SELECT COUNT(*) FROM entries
		 WHERE feed_id = ?
		   AND hash <> ?
		   AND (
		     url = ?
		     OR (CASE WHEN instr(url, '#') > 0 THEN substr(url, 1, instr(url, '#') - 1) ELSE url END) = ?
		   )`,
		feedID,
		hash,
		trimmedURL,
		normalizedURL,
	).Scan(&count)
	if err != nil {
		return false, err
	}
	return count > 0, nil
}

func (r *entryRepository) UpdateReadableContent(ctx context.Context, id int64, content string) error {
	// 阅读全文入库时 search_text 也要跟着重算（阅读全文是检索语料的一部分）。
	var title, rawContent, author, url string
	err := r.db.QueryRowContext(ctx,
		`SELECT COALESCE(title, ''), COALESCE(content, ''), COALESCE(author, ''), COALESCE(url, '') FROM entries WHERE id = ?`,
		id,
	).Scan(&title, &rawContent, &author, &url)
	if errors.Is(err, sql.ErrNoRows) {
		// 条目已不存在：保持旧行为（不报错、什么都不做）。
		return nil
	}
	if err != nil {
		return err
	}

	searchText := textutil.BuildSearchText(title, rawContent, content, author, url)
	_, err = r.db.ExecContext(
		ctx,
		`UPDATE entries SET readable_content = ?, search_text = ?, updated_at = ? WHERE id = ?`,
		content,
		searchText,
		formatTime(time.Now()),
		id,
	)
	return err
}

func (r *entryRepository) UpdateManyStarredStatus(ctx context.Context, ids []int64, starred bool) error {
	if len(ids) == 0 {
		return nil
	}
	starredInt := 0
	if starred {
		starredInt = 1
	}
	args := make([]interface{}, 0, len(ids)+2)
	args = append(args, starredInt, formatTime(time.Now()))
	placeholders := make([]string, len(ids))
	for i, id := range ids {
		placeholders[i] = "?"
		args = append(args, id)
	}
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE entries SET starred = ?, updated_at = ? WHERE id IN (`+strings.Join(placeholders, ",")+")",
		args...,
	)
	return err
}

func (r *entryRepository) UpdateStarredStatus(ctx context.Context, id int64, starred bool) error {
	starredInt := 0
	if starred {
		starredInt = 1
	}

	_, err := r.db.ExecContext(
		ctx,
		`UPDATE entries SET starred = ?, updated_at = ? WHERE id = ?`,
		starredInt,
		formatTime(time.Now()),
		id,
	)
	return err
}

// MarkOpened 记录打开：同一自然日内重复打开同一篇只计一次（open_count 不累加），
// 仅刷新 opened_at；跨天再次打开才 +1。opened_at 始终刷新为当前时间（可测）。
func (r *entryRepository) MarkOpened(ctx context.Context, id int64) (int, time.Time, error) {
	now := formatTime(time.Now())
	// 只有 opened_at 为空或上次打开不在今天（UTC 自然日）时才把 open_count +1。
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE entries SET open_count = open_count + CASE WHEN opened_at IS NULL OR date(opened_at) <> date('now') THEN 1 ELSE 0 END, opened_at = ?, updated_at = ? WHERE id = ?`,
		now, now, id,
	)
	if err != nil {
		return 0, time.Time{}, err
	}
	entry, err := r.GetByID(ctx, id)
	if err != nil {
		return 0, time.Time{}, err
	}
	openedAt := time.Time{}
	if entry.OpenedAt != nil {
		openedAt = *entry.OpenedAt
	}
	return entry.OpenCount, openedAt, nil
}

// MarkReadComplete 置读完标记并标已读（幂等）；不覆盖其它反馈位。
func (r *entryRepository) MarkReadComplete(ctx context.Context, id int64) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE entries SET read_completed = 1, read = 1, updated_at = ? WHERE id = ?`,
		formatTime(time.Now()), id,
	)
	return err
}

// SetInterested 置/清「感兴趣」：true 同时标已读并清不感兴趣；false 只撤销 interested（read 保持）。
func (r *entryRepository) SetInterested(ctx context.Context, id int64, value bool) error {
	now := formatTime(time.Now())
	if value {
		_, err := r.db.ExecContext(
			ctx,
			`UPDATE entries SET interested = 1, read = 1, not_interested = 0, more_like = 0, updated_at = ? WHERE id = ?`,
			now, id,
		)
		return err
	}
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE entries SET interested = 0, updated_at = ? WHERE id = ?`,
		now, id,
	)
	return err
}

// SetNotInterested 置/清「不感兴趣」：true 同时标已读并清感兴趣；false 只撤销 not_interested（read 保持）。
func (r *entryRepository) SetNotInterested(ctx context.Context, id int64, value bool) error {
	now := formatTime(time.Now())
	if value {
		_, err := r.db.ExecContext(
			ctx,
			`UPDATE entries SET not_interested = 1, read = 1, interested = 0, more_like = 0, updated_at = ? WHERE id = ?`,
			now, id,
		)
		return err
	}
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE entries SET not_interested = 0, updated_at = ? WHERE id = ?`,
		now, id,
	)
	return err
}

// SetMoreLike 「多看这类」：true 置 more_like=1、read=1，清 interested/not_interested；false 仅撤销 more_like。
func (r *entryRepository) SetMoreLike(ctx context.Context, id int64, value bool) error {
	now := formatTime(time.Now())
	if value {
		_, err := r.db.ExecContext(
			ctx,
			`UPDATE entries SET more_like = 1, read = 1, interested = 0, not_interested = 0, updated_at = ? WHERE id = ?`,
			now, id,
		)
		return err
	}
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE entries SET more_like = 0, updated_at = ? WHERE id = ?`,
		now, id,
	)
	return err
}

// recommendCandidateColumns 推荐候选 SELECT 的条目列（与 scanEntry 对齐，末尾再追加订阅标题与订阅类型两列）。
func recommendCandidateColumns() string {
	return `e.id, e.feed_id, e.hash, e.title, e.url, ` + listContentExpr(0) + `, e.readable_content, e.thumbnail_url, e.author,
       e.published_at, e.read, e.starred, e.muted, e.folded, e.filter_id, e.auto_translate, e.auto_summary, e.created_at, e.updated_at, e.enclosure_url, e.enclosure_type, e.duration_seconds,
       e.interested, e.not_interested, e.read_completed, e.opened_at, e.open_count, e.more_like`
}

// appendRecommendedScope 把推荐视图第一栏选中的订阅/文件夹过滤下推到 SQL，
// 保证 LIMIT 前先筛范围（否则全站前 500 条之外的目标订阅会整段被截掉）。
func appendRecommendedScope(query string, args []interface{}, feedID, folderID *int64) (string, []interface{}) {
	if folderID != nil {
		query += " AND e.feed_id IN (SELECT id FROM feeds WHERE folder_id IN (" + folderSubtreeSQLFor(1) + "))"
		args = append(args, *folderID)
	} else if feedID != nil {
		query += " AND e.feed_id = ?"
		args = append(args, *feedID)
	}
	return query, args
}

// ListRecommendedCandidates 推荐视图候选：未读 / 未静音 / 未折叠 / 未标不感兴趣，发布时间 ≥ since；
// 按时间倒序取 limit 条（进内存打分）。
func (r *entryRepository) ListRecommendedCandidates(ctx context.Context, since time.Time, limit int) ([]RecommendedCandidate, error) {
	return r.ListRecommendedCandidatesScoped(ctx, since, limit, nil, nil)
}

// ListRecommendedCandidatesScoped 同 ListRecommendedCandidates，但在 SQL 层先按订阅/文件夹过滤再 LIMIT。
func (r *entryRepository) ListRecommendedCandidatesScoped(ctx context.Context, since time.Time, limit int, feedID, folderID *int64) ([]RecommendedCandidate, error) {
	if limit <= 0 {
		limit = 500
	}
	query := `SELECT ` + recommendCandidateColumns() + `, f.title, f.type
		   FROM entries e
		   INNER JOIN feeds f ON e.feed_id = f.id
		  WHERE e.read = 0 AND e.muted = 0 AND e.folded = 0 AND e.interested = 0 AND e.not_interested = 0
		    AND COALESCE(e.published_at, e.created_at) >= ?`
	args := []interface{}{formatTime(since)}
	query, args = appendRecommendedScope(query, args, feedID, folderID)
	query += `
		  ORDER BY COALESCE(e.published_at, e.created_at) DESC, e.id DESC
		  LIMIT ?`
	args = append(args, limit)
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list recommended candidates: %w", err)
	}
	defer rows.Close()

	out := make([]RecommendedCandidate, 0, limit)
	for rows.Next() {
		var feedTitle, feedType string
		entry, scanErr := scanEntry(scanWithExtra{s: rows, extra: []interface{}{&feedTitle, &feedType}})
		if scanErr != nil {
			return nil, fmt.Errorf("scan recommended candidate: %w", scanErr)
		}
		out = append(out, RecommendedCandidate{Entry: entry, FeedTitle: feedTitle, FeedType: feedType})
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

// ListFeedIDsByFolderSubtree 取某文件夹整棵子树（含自身与子/孙级）下的订阅 id。
// 推荐视图第一栏选中文件夹时，推荐服务用它把候选过滤到该文件夹范围内。
func (r *entryRepository) ListFeedIDsByFolderSubtree(ctx context.Context, folderID int64) ([]int64, error) {
	rows, err := r.db.QueryContext(ctx,
		`SELECT id FROM feeds WHERE folder_id IN (`+folderSubtreeSQLFor(1)+`)`,
		folderID,
	)
	if err != nil {
		return nil, fmt.Errorf("list feed ids by folder subtree: %w", err)
	}
	defer rows.Close()
	var ids []int64
	for rows.Next() {
		var id int64
		if scanErr := rows.Scan(&id); scanErr != nil {
			return nil, fmt.Errorf("scan feed id: %w", scanErr)
		}
		ids = append(ids, id)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return ids, nil
}

// ListRecommendedAll 推荐视图「全部」（unreadOnly=false）：7 天窗内未读+已读全部条目，仅排除 muted/folded；
// interested / not_interested 只是标记仍保留，按时间倒序取 limit 条（进内存按同一推荐公式打分）。
func (r *entryRepository) ListRecommendedAll(ctx context.Context, since time.Time, limit int) ([]RecommendedCandidate, error) {
	return r.ListRecommendedAllScoped(ctx, since, limit, nil, nil)
}

// ListRecommendedAllScoped 同 ListRecommendedAll，但在 SQL 层先按订阅/文件夹过滤再 LIMIT。
func (r *entryRepository) ListRecommendedAllScoped(ctx context.Context, since time.Time, limit int, feedID, folderID *int64) ([]RecommendedCandidate, error) {
	if limit <= 0 {
		limit = 500
	}
	query := `SELECT ` + recommendCandidateColumns() + `, f.title, f.type
		   FROM entries e
		   INNER JOIN feeds f ON e.feed_id = f.id
		  WHERE e.muted = 0 AND e.folded = 0
		    AND COALESCE(e.published_at, e.created_at) >= ?`
	args := []interface{}{formatTime(since)}
	query, args = appendRecommendedScope(query, args, feedID, folderID)
	query += `
		  ORDER BY COALESCE(e.published_at, e.created_at) DESC, e.id DESC
		  LIMIT ?`
	args = append(args, limit)
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list recommended all entries: %w", err)
	}
	defer rows.Close()

	out := make([]RecommendedCandidate, 0, limit)
	for rows.Next() {
		var feedTitle, feedType string
		entry, scanErr := scanEntry(scanWithExtra{s: rows, extra: []interface{}{&feedTitle, &feedType}})
		if scanErr != nil {
			return nil, fmt.Errorf("scan recommended all entry: %w", scanErr)
		}
		out = append(out, RecommendedCandidate{Entry: entry, FeedTitle: feedTitle, FeedType: feedType})
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

// ListRecommendedFoldedCandidates 推荐视图折叠页脚：7 天窗内、未静音、未标 interested/not_interested、
// folded=1 的条目（fold 动作会把 read 置 1，所以不要求 read=0）；按发布时间倒序取 limit 条。
// 与 ListRecommendedCandidates 的区别只有 folded=1（候选是 folded=0）且不筛 read。
func (r *entryRepository) ListRecommendedFoldedCandidates(ctx context.Context, since time.Time, limit int) ([]RecommendedCandidate, error) {
	if limit <= 0 {
		limit = 500
	}
	rows, err := r.db.QueryContext(ctx,
		`SELECT `+recommendCandidateColumns()+`, f.title, f.type
		   FROM entries e
		   INNER JOIN feeds f ON e.feed_id = f.id
		  WHERE e.folded = 1 AND e.muted = 0 AND e.interested = 0 AND e.not_interested = 0
		    AND COALESCE(e.published_at, e.created_at) >= ?
		  ORDER BY COALESCE(e.published_at, e.created_at) DESC, e.id DESC
		  LIMIT ?`,
		formatTime(since), limit,
	)
	if err != nil {
		return nil, fmt.Errorf("list recommended folded candidates: %w", err)
	}
	defer rows.Close()

	out := make([]RecommendedCandidate, 0, limit)
	for rows.Next() {
		var feedTitle, feedType string
		entry, scanErr := scanEntry(scanWithExtra{s: rows, extra: []interface{}{&feedTitle, &feedType}})
		if scanErr != nil {
			return nil, fmt.Errorf("scan recommended folded candidate: %w", scanErr)
		}
		out = append(out, RecommendedCandidate{Entry: entry, FeedTitle: feedTitle, FeedType: feedType})
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

// GetFeedTypeByID 只读订阅类型（诊断打分时补齐候选的 feed.type，不必把整条订阅读出来）。
func (r *entryRepository) GetFeedTypeByID(ctx context.Context, feedID int64) (string, error) {
	var feedType string
	err := r.db.QueryRowContext(ctx, `SELECT type FROM feeds WHERE id = ?`, feedID).Scan(&feedType)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	return feedType, nil
}

// FeedFeedbackStats 近一段时间按订阅聚合六类反馈计数（来源分与「星标过该订阅」理由用）。
func (r *entryRepository) FeedFeedbackStats(ctx context.Context, since time.Time) (map[int64]FeedFeedbackStat, error) {
	rows, err := r.db.QueryContext(ctx,
		`SELECT feed_id,
		        SUM(CASE WHEN starred = 1 THEN 1 ELSE 0 END),
		        SUM(CASE WHEN read_completed = 1 THEN 1 ELSE 0 END),
		        SUM(CASE WHEN muted = 1 THEN 1 ELSE 0 END),
		        SUM(CASE WHEN folded = 1 THEN 1 ELSE 0 END),
		        SUM(CASE WHEN interested = 1 THEN 1 ELSE 0 END),
		        SUM(CASE WHEN not_interested = 1 THEN 1 ELSE 0 END),
		        SUM(CASE WHEN opened_at IS NOT NULL OR open_count > 0 THEN 1 ELSE 0 END),
		        SUM(CASE WHEN more_like = 1 AND starred = 0 AND read_completed = 0 AND interested = 0 THEN 1 ELSE 0 END)
		   FROM entries
		  WHERE COALESCE(published_at, created_at) >= ?
		  GROUP BY feed_id`,
		formatTime(since),
	)
	if err != nil {
		return nil, fmt.Errorf("list feed feedback stats: %w", err)
	}
	defer rows.Close()

	stats := make(map[int64]FeedFeedbackStat)
	for rows.Next() {
		var (
			feedID                                                                                  int64
			starred, readCompleted, muted, folded, interested, notInterested, opened, moreLikeCount int
		)
		if err := rows.Scan(&feedID, &starred, &readCompleted, &muted, &folded, &interested, &notInterested, &opened, &moreLikeCount); err != nil {
			return nil, err
		}
		stats[feedID] = FeedFeedbackStat{
			Starred:       starred,
			ReadCompleted: readCompleted,
			Muted:         muted,
			Folded:        folded,
			Interested:    interested,
			NotInterested: notInterested,
			Opened:        opened,
			MoreLike:      moreLikeCount,
		}
	}
	return stats, rows.Err()
}

// 画像隐式信号门槛：有 20 条以上 ≥3s 停留样本时取 P75（与推荐分同口径，最小 3s），
// 样本少时退回 30s，避免冷启动时把 3 秒扫一眼当成「长停留」。
const (
	feedbackDwellMinMs         = 3000
	feedbackDwellFallbackMs    = 30000
	feedbackDwellP75MinSamples = 20
	feedbackTagsPerSample      = 4
)

// feedbackSampleRowsWindow 按 [since, until] 时间窗取显式正/负例；零值表示不限制。
func (r *entryRepository) feedbackSampleRowsWindow(ctx context.Context, positive bool, limit int, since, until time.Time) ([]FeedbackSample, error) {
	if limit <= 0 {
		return nil, nil
	}
	where := `(e.starred = 1 OR e.read_completed = 1 OR e.interested = 1 OR e.more_like = 1)`
	kindExpr := `CASE WHEN e.starred = 1 THEN 'starred' WHEN e.read_completed = 1 THEN 'read_completed' WHEN e.more_like = 1 THEN 'more_like' ELSE 'interested' END`
	if !positive {
		// 负例 = not_interested 且未同时为显式正例；静音/折叠仍按硬过滤口径归入负例。
		where = `(e.muted = 1 OR e.folded = 1 OR e.not_interested = 1)
			  AND NOT (e.starred = 1 OR e.read_completed = 1 OR e.interested = 1 OR e.more_like = 1)`
		kindExpr = `CASE WHEN e.muted = 1 THEN 'muted' WHEN e.folded = 1 THEN 'folded' ELSE 'not_interested' END`
	}
	query := `SELECT e.id, e.feed_id, COALESCE(e.title, ''), f.title, COALESCE(fl.name, ''), ` + kindExpr + `
		   FROM entries e
		   INNER JOIN feeds f ON e.feed_id = f.id
		   LEFT JOIN filters fl ON fl.id = e.filter_id
		  WHERE ` + where
	args := make([]interface{}, 0, limit+2)
	if !since.IsZero() {
		query += ` AND COALESCE(e.updated_at, e.created_at) >= ?`
		args = append(args, formatTime(since))
	}
	if !until.IsZero() {
		query += ` AND COALESCE(e.updated_at, e.created_at) <= ?`
		args = append(args, formatTime(until))
	}
	query += `
		  ORDER BY COALESCE(e.updated_at, e.created_at) DESC, e.id DESC
		  LIMIT ?`
	args = append(args, limit)
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list feedback samples: %w", err)
	}
	defer rows.Close()

	out := make([]FeedbackSample, 0, limit)
	for rows.Next() {
		var sample FeedbackSample
		if err := rows.Scan(&sample.EntryID, &sample.FeedID, &sample.Title, &sample.FeedTitle, &sample.FilterName, &sample.Kind); err != nil {
			return nil, err
		}
		sample.Positive = positive
		out = append(out, sample)
	}
	return out, rows.Err()
}

// feedbackDwellThreshold 计算长停留正例的阈值（ms）：最近秩法直接 SQL 取 P75，
// 样本 <20 退回 30s；避免把全表 dwell 行读进内存（每次信号门槛检查都会调用）。
func (r *entryRepository) feedbackDwellThreshold(ctx context.Context) (int64, error) {
	var n int
	if err := r.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM entry_signals WHERE dwell_ms >= ?`, feedbackDwellMinMs).Scan(&n); err != nil {
		return 0, fmt.Errorf("feedback dwell count: %w", err)
	}
	if n < feedbackDwellP75MinSamples {
		return feedbackDwellFallbackMs, nil
	}
	offset := int(float64(n-1) * 0.75)
	var threshold int64
	if err := r.db.QueryRowContext(ctx,
		`SELECT dwell_ms FROM entry_signals WHERE dwell_ms >= ? ORDER BY dwell_ms ASC LIMIT 1 OFFSET ?`,
		feedbackDwellMinMs, offset,
	).Scan(&threshold); err != nil {
		return 0, fmt.Errorf("feedback dwell p75: %w", err)
	}
	if threshold < feedbackDwellMinMs {
		threshold = feedbackDwellMinMs
	}
	return threshold, nil
}

func (r *entryRepository) feedbackImplicitPositiveRowsWindow(ctx context.Context, dwellThreshold int64, limit int, since, until time.Time) ([]FeedbackSample, error) {
	if limit <= 0 {
		return nil, nil
	}
	query := `SELECT e.id, e.feed_id, COALESCE(e.title, ''), f.title, COALESCE(fl.name, ''), es.dwell_ms
		   FROM entries e
		   INNER JOIN entry_signals es ON es.entry_id = e.id
		   INNER JOIN feeds f ON e.feed_id = f.id
		   LEFT JOIN filters fl ON fl.id = e.filter_id
		  WHERE es.dwell_ms >= ?
		    AND NOT (e.starred = 1 OR e.read_completed = 1 OR e.interested = 1 OR e.more_like = 1)
		    AND NOT (e.muted = 1 OR e.folded = 1 OR e.not_interested = 1)
		    AND NOT EXISTS (SELECT 1 FROM entry_tags iet INNER JOIN tags it ON it.id = iet.tag_id WHERE iet.entry_id = e.id AND it.preference = 'ignore')`
	args := []interface{}{dwellThreshold}
	if !since.IsZero() {
		query += ` AND COALESCE(es.last_dwell_at, e.updated_at, e.created_at) >= ?`
		args = append(args, formatTime(since))
	}
	if !until.IsZero() {
		query += ` AND COALESCE(es.last_dwell_at, e.updated_at, e.created_at) <= ?`
		args = append(args, formatTime(until))
	}
	query += `
		  ORDER BY COALESCE(es.last_dwell_at, e.updated_at, e.created_at) DESC, es.dwell_ms DESC, e.id DESC
		  LIMIT ?`
	args = append(args, limit)
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list implicit positive feedback samples: %w", err)
	}
	defer rows.Close()
	out := make([]FeedbackSample, 0, limit)
	for rows.Next() {
		var sample FeedbackSample
		if err := rows.Scan(&sample.EntryID, &sample.FeedID, &sample.Title, &sample.FeedTitle, &sample.FilterName, &sample.DwellMs); err != nil {
			return nil, err
		}
		sample.Positive = true
		sample.Kind = FeedbackKindLongDwell
		out = append(out, sample)
	}
	return out, rows.Err()
}

func (r *entryRepository) feedbackImplicitNegativeRowsWindow(ctx context.Context, dwellThreshold int64, limit int, since, until time.Time) ([]FeedbackSample, error) {
	if limit <= 0 {
		return nil, nil
	}
	query := `SELECT e.id, e.feed_id, COALESCE(e.title, ''), f.title, COALESCE(fl.name, ''), es.shown_count, es.dwell_ms
		   FROM entries e
		   INNER JOIN entry_signals es ON es.entry_id = e.id
		   INNER JOIN feeds f ON e.feed_id = f.id
		   LEFT JOIN filters fl ON fl.id = e.filter_id
		  WHERE es.shown_count >= 2
		    AND COALESCE(f.type, '') <> 'social'
		    AND COALESCE(e.open_count, 0) = 0
		    AND e.opened_at IS NULL
		    AND COALESCE(e.read, 0) = 0
		    AND es.dwell_ms < ?
		    AND NOT (e.starred = 1 OR e.read_completed = 1 OR e.interested = 1 OR e.more_like = 1)
		    AND NOT (e.muted = 1 OR e.folded = 1 OR e.not_interested = 1)
		    AND NOT EXISTS (SELECT 1 FROM entry_tags iet INNER JOIN tags it ON it.id = iet.tag_id WHERE iet.entry_id = e.id AND it.preference = 'ignore')`
	args := []interface{}{dwellThreshold}
	if !since.IsZero() {
		query += ` AND COALESCE(es.last_shown_at, e.created_at) >= ?`
		args = append(args, formatTime(since))
	}
	if !until.IsZero() {
		query += ` AND COALESCE(es.last_shown_at, e.created_at) <= ?`
		args = append(args, formatTime(until))
	}
	query += `
		  ORDER BY es.shown_count DESC, COALESCE(es.last_shown_at, e.created_at) DESC, e.id DESC
		  LIMIT ?`
	args = append(args, limit)
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list implicit negative feedback samples: %w", err)
	}
	defer rows.Close()
	out := make([]FeedbackSample, 0, limit)
	for rows.Next() {
		var sample FeedbackSample
		if err := rows.Scan(&sample.EntryID, &sample.FeedID, &sample.Title, &sample.FeedTitle, &sample.FilterName, &sample.ShownCount, &sample.DwellMs); err != nil {
			return nil, err
		}
		sample.Positive = false
		sample.Kind = FeedbackKindShownUnopened
		out = append(out, sample)
	}
	return out, rows.Err()
}

// attachFeedbackTags 给样本附上条目已挂的受控标签（active 优先，排除归档/已合并），每篇最多 4 个。
func (r *entryRepository) attachFeedbackTags(ctx context.Context, samples []FeedbackSample) error {
	if len(samples) == 0 {
		return nil
	}
	seenIDs := make(map[int64]struct{}, len(samples))
	ids := make([]interface{}, 0, len(samples))
	for _, sample := range samples {
		if sample.EntryID <= 0 {
			continue
		}
		if _, ok := seenIDs[sample.EntryID]; ok {
			continue
		}
		seenIDs[sample.EntryID] = struct{}{}
		ids = append(ids, sample.EntryID)
	}
	if len(ids) == 0 {
		return nil
	}
	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(ids)), ",")
	rows, err := r.db.QueryContext(ctx,
		`SELECT et.entry_id, t.name
		   FROM entry_tags et
		   INNER JOIN tags t ON t.id = et.tag_id
		  WHERE et.entry_id IN (`+placeholders+`)
		    AND t.status != 'archived'
		    AND t.preference != 'ignore'
		  ORDER BY et.entry_id ASC, CASE t.status WHEN 'active' THEN 0 ELSE 1 END, t.ref_count DESC, t.id ASC`,
		ids...,
	)
	if err != nil {
		return fmt.Errorf("list feedback sample tags: %w", err)
	}
	defer rows.Close()
	byEntry := make(map[int64][]string, len(ids))
	for rows.Next() {
		var entryID int64
		var name string
		if err := rows.Scan(&entryID, &name); err != nil {
			return err
		}
		if len(byEntry[entryID]) >= feedbackTagsPerSample {
			continue
		}
		byEntry[entryID] = append(byEntry[entryID], name)
	}
	if err := rows.Err(); err != nil {
		return err
	}
	for i := range samples {
		samples[i].Tags = byEntry[samples[i].EntryID]
	}
	return nil
}

// ListRecentFeedbackSamples 最近的正例（星标/读完/感兴趣，不足时用长停留补齐）与负例
// （静音/折叠/不感兴趣，不足时用多次曝光未打开补齐）；两类各自封顶，并附条目标签。
func (r *entryRepository) ListRecentFeedbackSamples(ctx context.Context, positiveLimit, negativeLimit int) ([]FeedbackSample, error) {
	return r.ListFeedbackSamplesBetween(ctx, positiveLimit, negativeLimit, time.Time{}, time.Time{})
}

// ListFeedbackSamplesBetween 按 [since, until] 时间窗取正负样本（零值不限制）；画像的长期/近期窗口共用这一条路径。
func (r *entryRepository) ListFeedbackSamplesBetween(ctx context.Context, positiveLimit, negativeLimit int, since, until time.Time) ([]FeedbackSample, error) {
	if positiveLimit <= 0 && negativeLimit <= 0 {
		return nil, nil
	}
	positive, err := r.feedbackSampleRowsWindow(ctx, true, positiveLimit, since, until)
	if err != nil {
		return nil, err
	}
	negative, err := r.feedbackSampleRowsWindow(ctx, false, negativeLimit, since, until)
	if err != nil {
		return nil, err
	}
	needThreshold := len(positive) < positiveLimit || len(negative) < negativeLimit
	var threshold int64
	if needThreshold {
		threshold, err = r.feedbackDwellThreshold(ctx)
		if err != nil {
			return nil, err
		}
	}
	if len(positive) < positiveLimit {
		extra, err := r.feedbackImplicitPositiveRowsWindow(ctx, threshold, positiveLimit-len(positive), since, until)
		if err != nil {
			return nil, err
		}
		positive = append(positive, extra...)
	}
	if len(negative) < negativeLimit {
		extra, err := r.feedbackImplicitNegativeRowsWindow(ctx, threshold, negativeLimit-len(negative), since, until)
		if err != nil {
			return nil, err
		}
		negative = append(negative, extra...)
	}
	samples := append(positive, negative...)
	if err := r.attachFeedbackTags(ctx, samples); err != nil {
		return nil, err
	}
	return samples, nil
}

// LatestFeedbackSignalAt 最近一条反馈信号（星标/读完/感兴趣/静音/折叠/不感兴趣/长停留/多次曝光未打开）的更新时间；无信号返回 nil。
func (r *entryRepository) LatestFeedbackSignalAt(ctx context.Context) (*time.Time, error) {
	threshold, err := r.feedbackDwellThreshold(ctx)
	if err != nil {
		return nil, err
	}
	var raw sql.NullString
	// 统一归一为固定毫秒宽度的 UTC 文本再取 MAX，避免 RFC3339Nano 小数位长短不一时字典序误判。
	// 隐式分支与 ListRecentFeedbackSamples 使用同一阈值与排除条件，避免样本没变也触发重学。
	err = r.db.QueryRowContext(ctx,
		`SELECT MAX(ts) FROM (
		   SELECT strftime('%Y-%m-%dT%H:%M:%fZ', COALESCE(updated_at, created_at)) AS ts FROM entries
		    WHERE starred = 1 OR read_completed = 1 OR interested = 1 OR more_like = 1 OR muted = 1 OR folded = 1 OR not_interested = 1
		   UNION ALL
		   SELECT strftime('%Y-%m-%dT%H:%M:%fZ', es.last_dwell_at) AS ts FROM entry_signals es
		   INNER JOIN entries e ON e.id = es.entry_id
		    WHERE es.last_dwell_at IS NOT NULL AND es.dwell_ms >= ?
		      AND NOT (e.starred = 1 OR e.read_completed = 1 OR e.interested = 1 OR e.more_like = 1)
		      AND NOT (e.muted = 1 OR e.folded = 1 OR e.not_interested = 1)
		   UNION ALL
		   SELECT strftime('%Y-%m-%dT%H:%M:%fZ', es.last_shown_at) AS ts FROM entry_signals es
		   INNER JOIN entries e ON e.id = es.entry_id
		   INNER JOIN feeds f ON f.id = e.feed_id
		    WHERE es.shown_count >= 2 AND es.last_shown_at IS NOT NULL
		      AND COALESCE(f.type, '') <> 'social'
		      AND COALESCE(e.open_count, 0) = 0 AND e.opened_at IS NULL AND COALESCE(e.read, 0) = 0
		      AND es.dwell_ms < ?
		      AND NOT (e.starred = 1 OR e.read_completed = 1 OR e.interested = 1 OR e.more_like = 1)
		      AND NOT (e.muted = 1 OR e.folded = 1 OR e.not_interested = 1)
		 )`,
		threshold, threshold,
	).Scan(&raw)
	if err != nil {
		return nil, err
	}
	if !raw.Valid || raw.String == "" {
		return nil, nil
	}
	t, _ := parseTime(raw.String)
	return &t, nil
}

func (r *entryRepository) GetStarredCount(ctx context.Context, contentType *string) (int, error) {
	var count int
	if contentType == nil {
		err := r.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM entries WHERE starred = 1`).Scan(&count)
		return count, err
	}
	err := r.db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM entries e INNER JOIN feeds f ON e.feed_id = f.id WHERE e.starred = 1 AND f.type = ?`,
		*contentType).Scan(&count)
	return count, err
}

func (r *entryRepository) ClearAllReadableContent(ctx context.Context) (int64, error) {
	// 清空阅读全文时，search_text 里「阅读全文」那一段也要去掉，否则清完仍能靠全文搜到。
	// 先查出受影响行的 title/content/author/url，再逐条把 readable_content 置 NULL 并重算 search_text。
	type clearRow struct {
		id                          int64
		title, content, author, url string
	}

	rows, err := r.db.QueryContext(ctx,
		`SELECT id, COALESCE(title, ''), COALESCE(content, ''), COALESCE(author, ''), COALESCE(url, '')
		 FROM entries WHERE readable_content IS NOT NULL`)
	if err != nil {
		return 0, err
	}
	var pending []clearRow
	for rows.Next() {
		var cr clearRow
		if err := rows.Scan(&cr.id, &cr.title, &cr.content, &cr.author, &cr.url); err != nil {
			rows.Close()
			return 0, err
		}
		pending = append(pending, cr)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return 0, err
	}
	rows.Close()

	if len(pending) == 0 {
		return 0, nil
	}

	now := formatTime(time.Now())
	// execer 同时被 *sql.Tx 与 dbtx 满足（两者都有 ExecContext）。
	type execer interface {
		ExecContext(ctx context.Context, query string, args ...interface{}) (sql.Result, error)
	}
	run := func(exec execer) (int64, error) {
		var affected int64
		for _, cr := range pending {
			searchText := textutil.BuildSearchText(cr.title, cr.content, "", cr.author, cr.url)
			res, err := exec.ExecContext(ctx,
				`UPDATE entries SET readable_content = NULL, search_text = ?, updated_at = ? WHERE id = ?`,
				searchText, now, cr.id)
			if err != nil {
				return 0, err
			}
			if n, err := res.RowsAffected(); err == nil {
				affected += n
			}
		}
		return affected, nil
	}

	// 尽量放在同一事务里（*sql.DB 支持 BeginTx；测试 dbtx 不支持则退回顺序执行）。
	if txer, ok := r.db.(interface {
		BeginTx(context.Context, *sql.TxOptions) (*sql.Tx, error)
	}); ok {
		tx, err := txer.BeginTx(ctx, nil)
		if err != nil {
			return 0, fmt.Errorf("begin clear readable content: %w", err)
		}
		count, err := run(tx)
		if err != nil {
			_ = tx.Rollback()
			return 0, err
		}
		if err := tx.Commit(); err != nil {
			return 0, fmt.Errorf("commit clear readable content: %w", err)
		}
		return count, nil
	}
	return run(r.db)
}

// DeleteReadUnstarred 删除「已读且未收藏」的条目：只删 starred = 0 AND read = 1，
// 保留已收藏（starred = 1）与未读（read = 0）的条目。
//
// 删除前先把这些条目的指纹（feed_id + hash + url）写进 entry_tombstones。
// **必须先写墓碑再删除**：否则一旦删除成功、随后的刷新又把同一文章抓回来，
// 它会以 read 默认 0 重新 INSERT，刚清掉的文章就回流成未读。先写墓碑后删，
// 保证「删掉的那批」在再次入库时一定被 CreateOrUpdateSkippingTombstones 挡住。
// 两步尽量放在同一事务里（*sql.DB 支持 BeginTx；测试用的 dbtx 若不支持则退回顺序执行）。
func (r *entryRepository) DeleteReadUnstarred(ctx context.Context, entryBefore *time.Time, tombstoneBefore *time.Time) (int64, error) {
	if txer, ok := r.db.(interface {
		BeginTx(context.Context, *sql.TxOptions) (*sql.Tx, error)
	}); ok {
		tx, err := txer.BeginTx(ctx, nil)
		if err != nil {
			return 0, fmt.Errorf("begin delete read unstarred: %w", err)
		}
		count, err := deleteReadUnstarred(ctx, tx, entryBefore, tombstoneBefore)
		if err != nil {
			_ = tx.Rollback()
			return 0, err
		}
		if err := tx.Commit(); err != nil {
			return 0, fmt.Errorf("commit delete read unstarred: %w", err)
		}
		return count, nil
	}
	return deleteReadUnstarred(ctx, r.db, entryBefore, tombstoneBefore)
}

// deleteReadUnstarred 在同一事务里先写墓碑再删条目，保证「删掉的那批」再次入库时被挡住。
//
// entryBefore != nil 时删除集合限定为「最近阅读/更新时间（COALESCE(updated_at, created_at)）早于
// entryBefore」的已读未收藏条目；nil = 不限时间（清全部，老行为）。墓碑写入用同一套时间条件，
// 只覆盖「本次真正删除的那批」，不会把保留期内的近期已读文章也打上墓碑。
// tombstoneBefore != nil 时顺带清理更早的旧墓碑；nil = 永久保留，不做墓碑过期清理。
func deleteReadUnstarred(ctx context.Context, db dbtx, entryBefore *time.Time, tombstoneBefore *time.Time) (int64, error) {
	now := time.Now()

	// 删除/墓碑共用的时间门槛（两者必须一致：墓碑只覆盖本次实际删除的集合）。
	// updated_at 在标已读时会刷新，符合「最近阅读/更新时间」口径；created_at 作兜底。
	entryWhere := `starred = 0 AND read = 1`
	var entryArgs []any
	if entryBefore != nil {
		entryWhere += ` AND COALESCE(updated_at, created_at) < ?`
		entryArgs = append(entryArgs, formatTime(*entryBefore))
	}

	// 墓碑过期：仅在 tombstoneBefore != nil 时执行；nil = 永久保留（0 天）。
	if tombstoneBefore != nil {
		if _, err := db.ExecContext(ctx,
			`DELETE FROM entry_tombstones WHERE created_at < ?`,
			formatTime(*tombstoneBefore),
		); err != nil {
			return 0, fmt.Errorf("expire old entry tombstones: %w", err)
		}
	}

	// 先写墓碑（用同一 entryWhere 条件，只覆盖本次删除的那批；hash 为空的条目无法作为指纹，跳过）。
	insertSQL := `INSERT OR IGNORE INTO entry_tombstones (feed_id, hash, url, created_at)
		 SELECT feed_id, hash,
		        CASE WHEN instr(url, '#') > 0 THEN substr(url, 1, instr(url, '#') - 1) ELSE url END,
		        ? FROM entries
		  WHERE ` + entryWhere + ` AND hash <> ''`
	insertArgs := append([]any{formatTime(now)}, entryArgs...)
	if _, err := db.ExecContext(ctx, insertSQL, insertArgs...); err != nil {
		return 0, fmt.Errorf("insert entry tombstones: %w", err)
	}

	result, err := db.ExecContext(ctx, `DELETE FROM entries WHERE `+entryWhere, entryArgs...)
	if err != nil {
		return 0, fmt.Errorf("delete read unstarred entries: %w", err)
	}
	if err := recountAllTags(ctx, db); err != nil {
		return 0, err
	}
	return result.RowsAffected()
}

// FeedEntryStats 统计某个订阅的条目数与星标数。
func (r *entryRepository) FeedEntryStats(ctx context.Context, feedID int64) (int64, int64, error) {
	var total, starred int64
	err := r.db.QueryRowContext(ctx,
		`SELECT COUNT(*), COALESCE(SUM(CASE WHEN starred THEN 1 ELSE 0 END), 0)
		   FROM entries WHERE feed_id = ?`, feedID).Scan(&total, &starred)
	if err != nil {
		return 0, 0, fmt.Errorf("feed entry stats: %w", err)
	}
	return total, starred, nil
}

// MoveFeedEntries 合并订阅用：把来源订阅的条目改归到目标订阅。
//
// entries 上有唯一索引 (feed_id, hash)，所以必须**先删掉目标已存在的同 hash 条目**再改归属，
// 否则会撞唯一约束。注意 FTS 只有 INSERT/DELETE 触发器（没有 UPDATE），改 feed_id 不碰 FTS。
//
// 刻意不用显式事务：仓储层拿到的 dbtx 只有 Query/Exec（没有 BeginTx）；而两步的顺序本身是安全的 ——
// 第一步删的只是**与目标重复**的条目（保留目标那份），即使第二步失败也只是少一批重复项，不会丢数据。
func (r *entryRepository) MoveFeedEntries(ctx context.Context, fromFeedID, toFeedID int64) (int64, int64, error) {
	del, err := r.db.ExecContext(ctx,
		`DELETE FROM entries
		  WHERE feed_id = ?
		    AND hash IN (SELECT hash FROM entries WHERE feed_id = ?)`,
		fromFeedID, toFeedID)
	if err != nil {
		return 0, 0, fmt.Errorf("delete duplicate entries: %w", err)
	}
	deduped, _ := del.RowsAffected()
	if err := recountAllTags(ctx, r.db); err != nil {
		return 0, 0, err
	}

	upd, err := r.db.ExecContext(ctx,
		`UPDATE entries SET feed_id = ?, updated_at = ? WHERE feed_id = ?`,
		toFeedID, time.Now().UTC(), fromFeedID)
	if err != nil {
		return 0, 0, fmt.Errorf("move entries: %w", err)
	}
	moved, _ := upd.RowsAffected()

	return moved, deduped, nil
}

// ListPodcastProgress 全部播客单集进度；按更新时间倒序，行数随收听集数增长，量级很小。
func (r *entryRepository) ListPodcastProgress(ctx context.Context) ([]model.PodcastProgress, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT entry_id, position, duration, updated_at FROM podcast_progress ORDER BY updated_at DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var out []model.PodcastProgress
	for rows.Next() {
		var p model.PodcastProgress
		var updatedAt string
		if err := rows.Scan(&p.EntryID, &p.Position, &p.Duration, &updatedAt); err != nil {
			return nil, err
		}
		p.UpdatedAt, _ = parseTime(updatedAt)
		out = append(out, p)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

// UpsertPodcastProgress 写入/覆盖单集收听进度。
func (r *entryRepository) UpsertPodcastProgress(ctx context.Context, progress model.PodcastProgress) error {
	_, err := r.db.ExecContext(
		ctx,
		`INSERT INTO podcast_progress (entry_id, position, duration, updated_at)
		 VALUES (?, ?, ?, ?)
		 ON CONFLICT(entry_id) DO UPDATE SET
		   position = excluded.position,
		   duration = excluded.duration,
		   updated_at = excluded.updated_at`,
		progress.EntryID,
		progress.Position,
		progress.Duration,
		formatTime(progress.UpdatedAt),
	)
	return err
}
