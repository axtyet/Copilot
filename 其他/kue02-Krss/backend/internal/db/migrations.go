package db

import (
	"crypto/sha1"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"html"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/hashutil"
	"krss/backend/internal/textutil"
	"krss/backend/internal/urlutil"
)

// Base schema - uses Snowflake IDs (no AUTOINCREMENT)
const baseSchema = `
CREATE TABLE IF NOT EXISTS folders (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  parent_id INTEGER,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  FOREIGN KEY (parent_id) REFERENCES folders(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_folders_parent_id ON folders(parent_id);

CREATE TABLE IF NOT EXISTS feeds (
  id INTEGER PRIMARY KEY,
  folder_id INTEGER,
  title TEXT NOT NULL,
  url TEXT NOT NULL UNIQUE,
  site_url TEXT,
  description TEXT,
  summary_prompt_reminder TEXT,
  etag TEXT,
  last_modified TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  FOREIGN KEY (folder_id) REFERENCES folders(id) ON DELETE SET NULL
);

CREATE INDEX IF NOT EXISTS idx_feeds_folder_id ON feeds(folder_id);

CREATE TABLE IF NOT EXISTS entries (
  id INTEGER PRIMARY KEY,
  feed_id INTEGER NOT NULL,
  hash TEXT NOT NULL DEFAULT '',
  title TEXT,
  url TEXT,
  content TEXT,
  author TEXT,
  published_at TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  FOREIGN KEY (feed_id) REFERENCES feeds(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_entries_feed_id ON entries(feed_id);

CREATE VIRTUAL TABLE IF NOT EXISTS entries_fts USING fts5(
  title,
  content,
  author,
  url,
  tokenize = 'unicode61'
);

CREATE TRIGGER IF NOT EXISTS entries_ai AFTER INSERT ON entries BEGIN
  INSERT INTO entries_fts(rowid, title, content, author, url)
  VALUES (new.id, new.title, new.content, new.author, new.url);
END;

CREATE TRIGGER IF NOT EXISTS entries_ad AFTER DELETE ON entries BEGIN
  DELETE FROM entries_fts WHERE rowid = old.id;
END;
`

func Migrate(db *sql.DB) error {
	// Run base schema first (without read column)
	if _, err := db.Exec(baseSchema); err != nil {
		return fmt.Errorf("migrate base schema: %w", err)
	}

	// Run incremental migrations
	if err := runMigrations(db); err != nil {
		return fmt.Errorf("run migrations: %w", err)
	}

	// 记录数据库结构版本（SQLite 内建的 32 位头字段）。下次启动 Open 先比对它：
	// 库被更新版本迁移过（user_version > SchemaVersion）时拒绝旧二进制启动。
	if _, err := db.Exec(fmt.Sprintf(`PRAGMA user_version = %d`, SchemaVersion)); err != nil {
		return fmt.Errorf("stamp schema version: %w", err)
	}

	return nil
}

func runMigrations(db *sql.DB) error {
	// Migration 1: Add read column to entries if not exists
	var count int
	err := db.QueryRow(`
		SELECT COUNT(*) FROM pragma_table_info('entries') WHERE name = 'read'
	`).Scan(&count)
	if err != nil {
		return fmt.Errorf("check read column: %w", err)
	}

	if count == 0 {
		if _, err := db.Exec(`ALTER TABLE entries ADD COLUMN read INTEGER NOT NULL DEFAULT 0`); err != nil {
			return fmt.Errorf("add read column: %w", err)
		}
	}

	// Create indexes (safe to run even if they exist)
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_entries_read ON entries(read)`); err != nil {
		return fmt.Errorf("create idx_entries_read: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_entries_feed_read ON entries(feed_id, read)`); err != nil {
		return fmt.Errorf("create idx_entries_feed_read: %w", err)
	}

	// Migration 3: Drop the UPDATE trigger (causes issues with FTS5 on read status changes)
	// RSS entries rarely change content after insertion, so we only need INSERT/DELETE triggers
	if _, err := db.Exec(`DROP TRIGGER IF EXISTS entries_au`); err != nil {
		return fmt.Errorf("drop entries_au trigger: %w", err)
	}

	// Migration 4: Add readable_content column to entries for readability-extracted content
	err = db.QueryRow(`
		SELECT COUNT(*) FROM pragma_table_info('entries') WHERE name = 'readable_content'
	`).Scan(&count)
	if err != nil {
		return fmt.Errorf("check readable_content column: %w", err)
	}

	if count == 0 {
		if _, err := db.Exec(`ALTER TABLE entries ADD COLUMN readable_content TEXT`); err != nil {
			return fmt.Errorf("add readable_content column: %w", err)
		}
	}

	// Migration 5: Add icon_path column to feeds for cached icon file path
	err = db.QueryRow(`
		SELECT COUNT(*) FROM pragma_table_info('feeds') WHERE name = 'icon_path'
	`).Scan(&count)
	if err != nil {
		return fmt.Errorf("check icon_path column: %w", err)
	}

	if count == 0 {
		if _, err := db.Exec(`ALTER TABLE feeds ADD COLUMN icon_path TEXT`); err != nil {
			return fmt.Errorf("add icon_path column: %w", err)
		}
	}

	// Migration 6: Add thumbnail_url column to entries for article cover image
	err = db.QueryRow(`
		SELECT COUNT(*) FROM pragma_table_info('entries') WHERE name = 'thumbnail_url'
	`).Scan(&count)
	if err != nil {
		return fmt.Errorf("check thumbnail_url column: %w", err)
	}

	if count == 0 {
		if _, err := db.Exec(`ALTER TABLE entries ADD COLUMN thumbnail_url TEXT`); err != nil {
			return fmt.Errorf("add thumbnail_url column: %w", err)
		}
	}

	// Migration 7: Add starred column to entries for bookmarking
	err = db.QueryRow(`
		SELECT COUNT(*) FROM pragma_table_info('entries') WHERE name = 'starred'
	`).Scan(&count)
	if err != nil {
		return fmt.Errorf("check starred column: %w", err)
	}

	if count == 0 {
		if _, err := db.Exec(`ALTER TABLE entries ADD COLUMN starred INTEGER NOT NULL DEFAULT 0`); err != nil {
			return fmt.Errorf("add starred column: %w", err)
		}
	}

	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_entries_starred ON entries(starred)`); err != nil {
		return fmt.Errorf("create idx_entries_starred: %w", err)
	}

	// Migration 8: Add error_message column to feeds for tracking fetch/refresh errors
	err = db.QueryRow(`
		SELECT COUNT(*) FROM pragma_table_info('feeds') WHERE name = 'error_message'
	`).Scan(&count)
	if err != nil {
		return fmt.Errorf("check error_message column: %w", err)
	}

	if count == 0 {
		if _, err := db.Exec(`ALTER TABLE feeds ADD COLUMN error_message TEXT`); err != nil {
			return fmt.Errorf("add error_message column: %w", err)
		}
	}

	// Migration 9: Create settings table for key-value configuration storage
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS settings (
			key TEXT PRIMARY KEY,
			value TEXT NOT NULL,
			updated_at TEXT NOT NULL
		)
	`); err != nil {
		return fmt.Errorf("create settings table: %w", err)
	}

	// Migration 10: Create ai_summaries table for AI summary cache
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS ai_summaries (
			id INTEGER PRIMARY KEY,
			entry_id INTEGER NOT NULL,
			is_readability INTEGER NOT NULL DEFAULT 0,
			language TEXT NOT NULL,
			summary TEXT NOT NULL,
			created_at TEXT NOT NULL,
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create ai_summaries table: %w", err)
	}

	if _, err := db.Exec(`CREATE UNIQUE INDEX IF NOT EXISTS idx_ai_summaries_entry_mode ON ai_summaries(entry_id, is_readability, language)`); err != nil {
		return fmt.Errorf("create idx_ai_summaries_entry_mode: %w", err)
	}

	// Migration 11: Create ai_translations table for AI translation cache
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS ai_translations (
			id INTEGER PRIMARY KEY,
			entry_id INTEGER NOT NULL,
			is_readability INTEGER NOT NULL DEFAULT 0,
			language TEXT NOT NULL,
			content TEXT NOT NULL,
			created_at TEXT NOT NULL,
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create ai_translations table: %w", err)
	}

	if _, err := db.Exec(`CREATE UNIQUE INDEX IF NOT EXISTS idx_ai_translations_entry_mode ON ai_translations(entry_id, is_readability, language)`); err != nil {
		return fmt.Errorf("create idx_ai_translations_entry_mode: %w", err)
	}

	// Migration 12: Create ai_list_translations table for title/summary translation cache
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS ai_list_translations (
			id INTEGER PRIMARY KEY,
			entry_id INTEGER NOT NULL,
			language TEXT NOT NULL,
			title TEXT NOT NULL,
			summary TEXT NOT NULL,
			created_at TEXT NOT NULL,
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create ai_list_translations table: %w", err)
	}

	if _, err := db.Exec(`CREATE UNIQUE INDEX IF NOT EXISTS idx_ai_list_translations_entry_lang ON ai_list_translations(entry_id, language)`); err != nil {
		return fmt.Errorf("create idx_ai_list_translations_entry_lang: %w", err)
	}

	// Migration 13: Add type column to feeds for content type (article/picture/notification)
	err = db.QueryRow(`
		SELECT COUNT(*) FROM pragma_table_info('feeds') WHERE name = 'type'
	`).Scan(&count)
	if err != nil {
		return fmt.Errorf("check feeds type column: %w", err)
	}

	if count == 0 {
		if _, err := db.Exec(`ALTER TABLE feeds ADD COLUMN type TEXT NOT NULL DEFAULT 'article'`); err != nil {
			return fmt.Errorf("add feeds type column: %w", err)
		}
	}

	// Migration 14: Add type column to folders for content type (article/picture/notification)
	err = db.QueryRow(`
		SELECT COUNT(*) FROM pragma_table_info('folders') WHERE name = 'type'
	`).Scan(&count)
	if err != nil {
		return fmt.Errorf("check folders type column: %w", err)
	}

	if count == 0 {
		if _, err := db.Exec(`ALTER TABLE folders ADD COLUMN type TEXT NOT NULL DEFAULT 'article'`); err != nil {
			return fmt.Errorf("add folders type column: %w", err)
		}
	}

	// Migration 15: Fix FTS5 delete trigger (modernc.org/sqlite doesn't support the special insert syntax)
	// Recreate the trigger with direct DELETE syntax
	if _, err := db.Exec(`DROP TRIGGER IF EXISTS entries_ad`); err != nil {
		return fmt.Errorf("drop entries_ad trigger: %w", err)
	}
	if _, err := db.Exec(`CREATE TRIGGER IF NOT EXISTS entries_ad AFTER DELETE ON entries BEGIN
		DELETE FROM entries_fts WHERE rowid = old.id;
	END`); err != nil {
		return fmt.Errorf("create entries_ad trigger: %w", err)
	}

	// Migration 16: Create domain_rate_limits table for per-host rate limiting
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS domain_rate_limits (
			id INTEGER PRIMARY KEY,
			host TEXT NOT NULL UNIQUE,
			interval_seconds INTEGER NOT NULL,
			created_at TEXT NOT NULL,
			updated_at TEXT NOT NULL
		)
	`); err != nil {
		return fmt.Errorf("create domain_rate_limits table: %w", err)
	}

	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_domain_rate_limits_host ON domain_rate_limits(host)`); err != nil {
		return fmt.Errorf("create idx_domain_rate_limits_host: %w", err)
	}

	// Migration 17: Switch entry dedup key to hash and merge historical duplicates.
	if err := migrateEntryHashDeduplication(db); err != nil {
		return fmt.Errorf("migrate entry hash deduplication: %w", err)
	}

	// Migration 18: Add summary_prompt_reminder column to feeds for per-feed summarize prompt customization.
	err = db.QueryRow(`
		SELECT COUNT(*) FROM pragma_table_info('feeds') WHERE name = 'summary_prompt_reminder'
	`).Scan(&count)
	if err != nil {
		return fmt.Errorf("check feeds summary_prompt_reminder column: %w", err)
	}

	if count == 0 {
		if _, err := db.Exec(`ALTER TABLE feeds ADD COLUMN summary_prompt_reminder TEXT`); err != nil {
			return fmt.Errorf("add feeds summary_prompt_reminder column: %w", err)
		}
	}

	// Migration 19/20: 每个订阅可单独覆盖「自动翻译 / 自动摘要 / 正文打开方式」
	// （NULL = 跟随全局设置；reader_mode 1=阅读模式 0=原文）
	for _, column := range []string{"auto_translate", "auto_summary", "reader_mode"} {
		err = db.QueryRow(`
			SELECT COUNT(*) FROM pragma_table_info('feeds') WHERE name = ?
		`, column).Scan(&count)
		if err != nil {
			return fmt.Errorf("check feeds %s column: %w", column, err)
		}
		if count == 0 {
			if _, err := db.Exec(`ALTER TABLE feeds ADD COLUMN ` + column + ` INTEGER`); err != nil {
				return fmt.Errorf("add feeds %s column: %w", column, err)
			}
		}
	}

	// Migration 21: 过滤规则（自动化）
	// filters = 规则本体（conditions/actions 存 JSON），filter_matches = 命中审计（供「为什么看不到这条」与一键反悔）
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS filters (
			id INTEGER PRIMARY KEY,
			name TEXT NOT NULL,
			enabled INTEGER NOT NULL DEFAULT 1,
			position INTEGER NOT NULL DEFAULT 0,
			scope_type TEXT NOT NULL DEFAULT 'all',
			scope_id INTEGER,
			conditions TEXT NOT NULL DEFAULT '[]',
			actions TEXT NOT NULL DEFAULT '{}',
			match_count INTEGER NOT NULL DEFAULT 0,
			last_matched_at TEXT,
			created_at TEXT NOT NULL,
			updated_at TEXT NOT NULL
		)
	`); err != nil {
		return fmt.Errorf("create filters table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_filters_scope ON filters(scope_type, scope_id)`); err != nil {
		return fmt.Errorf("create filters scope index: %w", err)
	}

	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS filter_matches (
			id INTEGER PRIMARY KEY,
			filter_id INTEGER NOT NULL,
			entry_id INTEGER NOT NULL,
			actions TEXT NOT NULL DEFAULT '{}',
			created_at TEXT NOT NULL
		)
	`); err != nil {
		return fmt.Errorf("create filter_matches table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_filter_matches_entry ON filter_matches(entry_id)`); err != nil {
		return fmt.Errorf("create filter_matches entry index: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_filter_matches_filter ON filter_matches(filter_id, id DESC)`); err != nil {
		return fmt.Errorf("create filter_matches filter index: %w", err)
	}

	// muted = 被规则静音（与 read 区分：可回看、可一键反悔）；filter_id = 最后命中的那条规则
	if err := addColumnIfMissing(db, "entries", "muted", `ALTER TABLE entries ADD COLUMN muted INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "entries", "filter_id", `ALTER TABLE entries ADD COLUMN filter_id INTEGER`); err != nil {
		return err
	}

	// Migration 22: 动作扩充（P2）与「保存筛选视图」
	//   entries.auto_translate / auto_summary —— 规则命中后打的条目级标记：
	//   打开这条时自动翻译 / 自动摘要（复用既有 SSE 通道，入库时不花 AI token）。
	//   filters.kind —— rule（命中执行动作）/ view（只筛条目、不写数据）。
	//   filters.last_error / last_error_at —— 规则执行失败的可见出口（webhook 投递失败、AI 判定失败）。
	if err := addColumnIfMissing(db, "entries", "auto_translate", `ALTER TABLE entries ADD COLUMN auto_translate INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "entries", "auto_summary", `ALTER TABLE entries ADD COLUMN auto_summary INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "filters", "kind", `ALTER TABLE filters ADD COLUMN kind TEXT NOT NULL DEFAULT 'rule'`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "filters", "last_error", `ALTER TABLE filters ADD COLUMN last_error TEXT`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "filters", "last_error_at", `ALTER TABLE filters ADD COLUMN last_error_at TEXT`); err != nil {
		return err
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_filters_kind ON filters(kind)`); err != nil {
		return fmt.Errorf("create filters kind index: %w", err)
	}

	// Migration 23: AI 条件（P3）的判定缓存 —— 同一条目同一个问题只问模型一次。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS entry_ai_judgements (
			id INTEGER PRIMARY KEY,
			entry_id INTEGER NOT NULL,
			question_hash TEXT NOT NULL,
			verdict INTEGER NOT NULL,
			model TEXT,
			created_at TEXT NOT NULL
		)
	`); err != nil {
		return fmt.Errorf("create entry_ai_judgements table: %w", err)
	}
	if _, err := db.Exec(`CREATE UNIQUE INDEX IF NOT EXISTS idx_entry_ai_judgements_unique ON entry_ai_judgements(entry_id, question_hash)`); err != nil {
		return fmt.Errorf("create entry_ai_judgements index: %w", err)
	}

	// Migration 24: 规则/视图的「范围」支持多选订阅（用户 11-16）。
	//   filters.scope_ids —— JSON 数组（订阅 id）；空 = 沿用 scope_id 的单个订阅/分类语义。
	//   所以老数据不用回填：scope_type='feed' 且 scope_ids 有值时按集合判定，否则仍看 scope_id。
	if err := addColumnIfMissing(db, "filters", "scope_ids", `ALTER TABLE filters ADD COLUMN scope_ids TEXT`); err != nil {
		return err
	}

	// Migration 25: 视图的「只在哪些内容类型下显示」与「自定义图标」（用户 11-5）。
	//   filters.content_types —— JSON 数组（article/picture/notification/social）；空 = 所有视图都显示（老行为）。
	//   filters.icon —— 图标：`builtin:<key>` / `emoji:<字符>` / `data:image/...`（上传后 128px 缩放，与头像同一套）。
	if err := addColumnIfMissing(db, "filters", "content_types", `ALTER TABLE filters ADD COLUMN content_types TEXT`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "filters", "icon", `ALTER TABLE filters ADD COLUMN icon TEXT`); err != nil {
		return err
	}

	// Migration 26: 代理按来源生效（用户 14 批）—— feeds / folders 各加两列：
	//   proxy_mode   NULL = 跟随上级（订阅 → 文件夹父级链 → 全局），1 = 走代理，0 = 直连
	//   proxy_config JSON（可空）= 这一层单独指定的一套代理；空 = 用全局那套
	// 新列全 NULL ⇒ 老数据行为零变化；解析顺序「订阅 → 文件夹（含父级链）→ 全局」，
	// 第一个非 NULL 说了算（见 internal/service/proxy_source_service.go）。
	// 注意：既有 GetProxyURL() 的语义一行没动，按来源取是另开的入口。
	if err := addColumnIfMissing(db, "feeds", "proxy_mode", `ALTER TABLE feeds ADD COLUMN proxy_mode INTEGER`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "feeds", "proxy_config", `ALTER TABLE feeds ADD COLUMN proxy_config TEXT`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "folders", "proxy_mode", `ALTER TABLE folders ADD COLUMN proxy_mode INTEGER`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "folders", "proxy_config", `ALTER TABLE folders ADD COLUMN proxy_config TEXT`); err != nil {
		return err
	}

	// Migration 28: 刷新失败退避（用户 22-4：「连续失败降频」）。
	//   feeds.refresh_fail_count —— 连续失败次数（成功一次就清零）；
	//   feeds.refresh_last_fail_at —— 最近一次失败时间（UTC，RFC3339）。
	//   定时刷新用这两列算「下次允许抓取」的时间点，连续失败的源自动降频，而不是每轮跟着陪跑。
	//   注意编号：26（代理）/ 27（MCP）被并行树占用，新的从 28 起。
	if err := addColumnIfMissing(db, "feeds", "refresh_fail_count", `ALTER TABLE feeds ADD COLUMN refresh_fail_count INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "feeds", "refresh_last_fail_at", `ALTER TABLE feeds ADD COLUMN refresh_last_fail_at TEXT`); err != nil {
		return err
	}

	// Migration 27: MCP（16 批 · 入向）—— 26 被「代理」那批占用，这里接 27。
	//   feeds.source_type —— 'rss'（默认）/ 'mcp'：这条订阅「怎么取」。老数据默认 rss ⇒ 行为零变化。
	//   feeds.mcp_config  —— 仅 source_type='mcp' 时有值：JSON（连接 id + 工具/资源 + 参数 + 五项字段映射 + 去重键）。
	//   mcp_servers       —— MCP 连接本体（建表不塞 KV：有连接状态/错误/计数，要被建源向导遍历与引用）。
	//   两列都有默认值（'rss' / NULL）⇒ 老库升级后一行不用改、一条行为也不变。
	if err := addColumnIfMissing(db, "feeds", "source_type", `ALTER TABLE feeds ADD COLUMN source_type TEXT NOT NULL DEFAULT 'rss'`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "feeds", "mcp_config", `ALTER TABLE feeds ADD COLUMN mcp_config TEXT`); err != nil {
		return err
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS mcp_servers (
			id INTEGER PRIMARY KEY,
			name TEXT NOT NULL,
			transport TEXT NOT NULL DEFAULT 'streamable-http',
			url TEXT NOT NULL,
			headers TEXT,
			auth_type TEXT NOT NULL DEFAULT 'none',
			enabled INTEGER NOT NULL DEFAULT 1,
			is_connected INTEGER NOT NULL DEFAULT 0,
			last_error TEXT,
			tool_count INTEGER NOT NULL DEFAULT 0,
			resource_count INTEGER NOT NULL DEFAULT 0,
			purposes TEXT NOT NULL DEFAULT 'ai',
			use_global_fetch INTEGER NOT NULL DEFAULT 1,
			fetch_timeout_seconds INTEGER,
			fetch_concurrency INTEGER,
			refresh_interval_minutes INTEGER,
			last_used_at TEXT,
			created_at TEXT NOT NULL,
			updated_at TEXT NOT NULL
		)
	`); err != nil {
		return fmt.Errorf("create mcp_servers table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_feeds_source_type ON feeds(source_type)`); err != nil {
		return fmt.Errorf("create idx_feeds_source_type: %w", err)
	}

	// Migration 28: MCP 口径扩大（16-10 SSE / 16-11 OAuth / 16-12 失败结构化）。
	// 27 已经在开发库副本上跑过，只许新增列，不许改 27 的任何东西。
	//   mcp_servers.last_transport      —— 上次成功的传输（transport='auto' 时优先试它，避免每轮重复探测）
	//   mcp_servers.oauth_*             —— OAuth token 一套（token 进库；出接口掩码；不进日志）
	//   mcp_servers.last_failure        —— 上次失败的结构化 JSON（桶/细分/建议/原始返回，供三处共用）
	// 全是新增可空列 ⇒ 老数据零变化。
	if err := addColumnIfMissing(db, "mcp_servers", "last_transport", `ALTER TABLE mcp_servers ADD COLUMN last_transport TEXT`); err != nil {
		return err
	}
	for _, column := range []string{
		"oauth_client_id", "oauth_client_secret", "oauth_access_token",
		"oauth_refresh_token", "oauth_expires_at", "oauth_token_type",
		"oauth_scope", "oauth_auth_server",
	} {
		if err := addColumnIfMissing(db, "mcp_servers", column, `ALTER TABLE mcp_servers ADD COLUMN `+column+` TEXT`); err != nil {
			return err
		}
	}
	if err := addColumnIfMissing(db, "mcp_servers", "last_failure", `ALTER TABLE mcp_servers ADD COLUMN last_failure TEXT`); err != nil {
		return err
	}

	// Migration 29: 智能代理的域记忆（50 批 2.2）。
	//   proxy_mode 加值 2=智能（同一列，无新列；见 model.ProxyModeSmart）—— 老值 0/1/NULL 全不受影响。
	//   proxy_domain_memory —— 智能 = 「先直连，不通走代理」，结论按目标域记住：
	//   直连成功记 direct；直连超时/失败而代理成功记 proxy。下次同域直接走记住的那条，不再每次先白等一次超时。
	//   记忆可清空（网络页入口）；没有改动任何既有表 ⇒ 老库升级零变化。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS proxy_domain_memory (
			host TEXT PRIMARY KEY,
			mode TEXT NOT NULL, -- 'direct' | 'proxy'
			updated_at TEXT NOT NULL
		)
	`); err != nil {
		return fmt.Errorf("create proxy_domain_memory table: %w", err)
	}

	// Migration 30: 列表/搜索性能 —— ORDER BY published_at DESC, id DESC 的排序索引。
	// List/Search 主查询都按 (published_at DESC, id DESC) 排序分页；此前无覆盖索引，
	// 全表扫 + TEMP B-TREE 排序（limit=50 也要拖全文 content/readable_content）。
	// 本迁移只加索引（CREATE IF NOT EXISTS，老库零风险）；content 截断见 EntryListFilter.ContentTruncate。
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_entries_published ON entries(published_at DESC, id DESC)`); err != nil {
		return fmt.Errorf("create idx_entries_published: %w", err)
	}
	// 单订阅列表（WHERE feed_id=? + 同上排序）：左前缀命中 feed_id 且行内有序，SEARCH 直出、无 TEMP B-TREE。
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_entries_feed_published ON entries(feed_id, published_at DESC, id DESC)`); err != nil {
		return fmt.Errorf("create idx_entries_feed_published: %w", err)
	}
	// 未读计数（WHERE read=0 GROUP BY feed_id）：(read, feed_id) 让查询变 COVERING INDEX、无需回表。
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_entries_read_feed ON entries(read, feed_id)`); err != nil {
		return fmt.Errorf("create idx_entries_read_feed: %w", err)
	}
	// 未读默认列表（WHERE read=0 AND muted=0 ORDER BY published_at DESC, id DESC）：
	// 副本 EXPLAIN 验证：无此索引时 SCAN entries USING INDEX idx_entries_published（全索引扫 + 逐行过滤）；
	// 加后 SEARCH ... USING INDEX (read=? AND muted=?)，行内已有序、无 TEMP B-TREE。
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_entries_unread_published ON entries(read, muted, published_at DESC, id DESC)`); err != nil {
		return fmt.Errorf("create idx_entries_unread_published: %w", err)
	}

	// Migration 31: 插件表（55 批插件模块）。
	// 本体只认「核心 = 阅读体验与管理」；Bark 推送 / RSSHub 适配这类特化能力做成内置插件，
	// 启停走这一行。启动时 EnsureBuiltin 把内置插件补进行，默认 enabled=1 ⇒ 行为零变化。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugins (
			id TEXT PRIMARY KEY,
			enabled INTEGER NOT NULL DEFAULT 1,
			installed_at TEXT NOT NULL,
			updated_at TEXT NOT NULL
		)
	`); err != nil {
		return fmt.Errorf("create plugins table: %w", err)
	}

	// Migration 32: 「推送」动作搬进 bark 插件（55 批）。
	//   filters.actions.notify=true → pluginActions[{plugin:"bark",action:"notify",config:{url:原 notifyUrl}}]
	//   notify.bark_url → 复制到 plugin.bark.url（旧键留着不删，回滚还用得着）
	// 只补不覆盖：用户后来在「设置 → 插件」里改过的地址，不能每次启动又被旧键盖回去
	// （DO NOTHING 而不是 DO UPDATE —— 迁移是补历史，不是每次启动重放）
	// 没有 notify 的规则一个字不动；解析不了的老数据跳过（迁移不能把规则搞坏）。
	if err := migrateNotifyToBarkPlugin(db); err != nil {
		return err
	}

	// Migration 33: RSSHub 适配搬进 rsshub 插件（55-18）。
	//   general.rsshub_base_url → plugin.rsshub.base_url
	//   general.rsshub_access_key → plugin.rsshub.access_key
	// 旧键留着不删；没配过就不写（不造空键）。
	if err := migrateRSSHubToPluginSettings(db); err != nil {
		return err
	}

	// Migration 34: 插件专属数据（56-17）—— 一张三段式 KV 表，插件自己起 collection 名放东西。
	// 本体不为每个插件各开一张表：插件是即装即用的（外部插件丢目录就上），
	// 它的存储需求不该逼着宿主改 schema。复合主键 (plugin_id, collection, key)
	// ⇒ 同键重写是覆盖不是插新行；索引支持「列/删整 collection」。
	if err := migratePluginData(db); err != nil {
		return err
	}

	// Migration 35: 删除「Demo 插件（样板）」的内置记录（56-36）。
	// Demo 已从内置插件清单移除；老实例库里可能还留着它的 plugins 行、设置与数据，
	// 不清掉设置页会挂一张点不动的空卡片。只删 id='demo'，外部插件同名也按 Demo 处理。
	if err := migrateRemoveDemoPlugin(db); err != nil {
		return err
	}

	// Migration 36: 逐条翻译状态（列表展示「翻译中 / 已完成 / 失败」+ 悬停看失败原因）。
	// 一条 (entry_id, is_readability, language) 一行，状态只有 translating/done/failed，
	// error 放失败原因供前端悬浮展示。纯结构变更，IF NOT EXISTS 幂等，老库升级零影响。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS ai_translation_status (
			entry_id INTEGER NOT NULL,
			is_readability INTEGER NOT NULL DEFAULT 0,
			language TEXT NOT NULL,
			status TEXT NOT NULL,          -- 'translating' | 'done' | 'failed'
			error TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL,
			PRIMARY KEY (entry_id, is_readability, language)
		)
	`); err != nil {
		return fmt.Errorf("create ai_translation_status table: %w", err)
	}

	// Migration 37: 记录翻译/摘要**用了哪个服务/模型**，供列表徽章悬停展示；
	// 并新增 ai_summary_status 表让列表也能显示 AI 摘要的「摘要中/已完成/失败」。
	if err := addColumnIfMissing(db, "ai_translation_status", "service",
		`ALTER TABLE ai_translation_status ADD COLUMN service TEXT NOT NULL DEFAULT ''`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "ai_translation_status", "provider",
		`ALTER TABLE ai_translation_status ADD COLUMN provider TEXT NOT NULL DEFAULT ''`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "ai_translation_status", "model",
		`ALTER TABLE ai_translation_status ADD COLUMN model TEXT NOT NULL DEFAULT ''`); err != nil {
		return err
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS ai_summary_status (
			entry_id INTEGER NOT NULL,
			is_readability INTEGER NOT NULL DEFAULT 0,
			language TEXT NOT NULL,
			status TEXT NOT NULL,          -- 'translating' | 'done' | 'failed'
			error TEXT NOT NULL DEFAULT '',
			provider TEXT NOT NULL DEFAULT '',
			model TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL,
			PRIMARY KEY (entry_id, is_readability, language)
		)
	`); err != nil {
		return fmt.Errorf("create ai_summary_status table: %w", err)
	}

	// Migration 38: 列表标题/摘要的批量译文缓存也记住用了哪个提供商/模型，
	// 供列表「摘要」徽标在缓存命中时仍能显示（迁移 37 只覆盖了 AI 摘要表）。
	if err := addColumnIfMissing(db, "ai_list_translations", "provider",
		`ALTER TABLE ai_list_translations ADD COLUMN provider TEXT NOT NULL DEFAULT ''`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "ai_list_translations", "model",
		`ALTER TABLE ai_list_translations ADD COLUMN model TEXT NOT NULL DEFAULT ''`); err != nil {
		return err
	}

	// Migration 39: 条目墓碑表。设置里的「清理文章缓存」删除「已读且未收藏」的条目时，
	// 只在这里记录一条**极小的指纹**（feed_id + hash + url，不含正文/标题），不软删整行。
	// 目的是阻止清理后的文章在下次刷新（源返回 200 且带 items，尤其「强制刷新」）时
	// 被当成新文章重新 INSERT、read 默认 0 又变回未读。同一 feed 同一文章再次入库时，
	// 仓储层会查这张表直接跳过。feed 删除时条目级联删掉，墓碑也随之 ON DELETE CASCADE 清理。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS entry_tombstones (
			feed_id    INTEGER NOT NULL,
			hash       TEXT NOT NULL,
			url        TEXT,
			created_at TEXT NOT NULL,
			PRIMARY KEY (feed_id, hash),
			FOREIGN KEY (feed_id) REFERENCES feeds(id) ON DELETE CASCADE
		);
		CREATE INDEX IF NOT EXISTS idx_entry_tombstones_feed_url ON entry_tombstones(feed_id, url);
	`); err != nil {
		return fmt.Errorf("create entry_tombstones table: %w", err)
	}

	// Migration 40: 侧栏拖动排序（1123）—— folders / feeds 各加 sort_order，列表改按它排。
	// 新列默认 0（新库空表无所谓）；升级老库时按「当前视觉顺序」回填 0..n-1，
	// 避免升级后侧栏顺序突变（folders 现按 name、feeds 现按 title 显示）。
	// 回填只做一次（migrateSortOrderBackfill 用 schema_migrations 记版本），
	// 否则每次启动都会把用户拖好的顺序覆盖回按名字排序。
	if err := addColumnIfMissing(db, "folders", "sort_order",
		`ALTER TABLE folders ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "feeds", "sort_order",
		`ALTER TABLE feeds ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	if err := migrateSortOrderBackfill(db); err != nil {
		return err
	}

	// Migration 41: 刷新降频与错峰（feed 级上次抓取时间 + RSS 连续无变化计数）。
	// last_fetched_at 记录该源最近一次真正发起抓取的时间（UTC RFC3339，可空）；
	// no_change_streak 记录 RSS 源连续「抓到了但内容没变化」的轮数，用于指数级降频。
	if err := addColumnIfMissing(db, "feeds", "last_fetched_at",
		`ALTER TABLE feeds ADD COLUMN last_fetched_at TEXT`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "feeds", "no_change_streak",
		`ALTER TABLE feeds ADD COLUMN no_change_streak INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}

	// Migration 42: 新内容类型 video（视频视图）。已经存过 appearance.content_types 的老用户，
	// 升级后要能看到「视频」——否则视频视图永远不进侧栏。只补一次（schema_migrations 记版本 42），
	// 补完之后用户仍可在「外观设置」里自己关掉。
	if err := migrateAppearanceAddVideo(db); err != nil {
		return err
	}

	// Migration 43: R18 内容标记（订阅级）—— feeds.is_r18，0=普通 1=R18 内容。
	// 视频视图先占了迁移 42，这里顺延为 43。
	// 遗留列：迁移 93 已把存量标记迁出到 r18guard 插件的 plugin_data，此后后端不再读写该列；
	// 列本身保留不删（老库 schema 兼容），不再有新代码写入。
	if err := addColumnIfMissing(db, "feeds", "is_r18", `ALTER TABLE feeds ADD COLUMN is_r18 INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}

	// Migration 44: 域记忆「代理结论」指数退避重探。
	// retry_count = 连续几次「过期重探直连仍失败、只好继续走代理」；TTL 按 30min·2^retry_count
	// 递增（封顶 24h）。这样 YouTube/X 这类本就该走代理的域，重探成本从每 30 分钟一次
	// 衰减到每天一次；而偶尔被误记成 proxy 的国内域仍能较快恢复直连。
	// 只加列（默认 0），老库零变化。
	if err := addColumnIfMissing(db, "proxy_domain_memory", "retry_count",
		`ALTER TABLE proxy_domain_memory ADD COLUMN retry_count INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}

	// Migration 45: 域名级代理规则（代理作用域）。
	// 与「订阅/文件夹覆盖」互补：规则按请求目标域名生效，不依赖 feedID，
	// 所以媒体下发、插件代抓、主题仓库等没有订阅上下文的出网路径也能被覆盖。
	// pattern 精确匹配或 "*.example.com" 通配；mode = direct / proxy / smart。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS proxy_rules (
			id           INTEGER PRIMARY KEY,
			pattern      TEXT NOT NULL COLLATE NOCASE UNIQUE,
			mode         TEXT NOT NULL,
			proxy_config TEXT,
			enabled      INTEGER NOT NULL DEFAULT 1,
			sort_order   INTEGER NOT NULL DEFAULT 0,
			created_at   TEXT NOT NULL,
			updated_at   TEXT NOT NULL
		);
		CREATE INDEX IF NOT EXISTS idx_proxy_rules_enabled ON proxy_rules(enabled, sort_order);
	`); err != nil {
		return fmt.Errorf("create proxy_rules table: %w", err)
	}

	// Migration 46: 搜索增强 A —— 新增纯文本检索字段 entries.search_text。
	// 把标题/正文/阅读全文/作者/链接压成一份纯文本单独存列，检索时只 LIKE 这一列，
	// 从而能整句命中被 <br/> 与标签切开的正文（旧实现直接 LIKE content，切片句子搜不到）。
	// 回填历史行是幂等的（只补 search_text 为空的行），崩溃后下次启动会自动补齐；
	// 之后靠 repository 的两条入库路径维护，不再每次启动全量重算。
	if err := migrateAddSearchText(db); err != nil {
		return err
	}

	// Migration 47: 评论 Cookie 从「按插件存」迁到「按站点存」（插件通用化契约 v2）。
	// plugin.bilicomments.bili_cookie → site.bilibili.cookie；
	// plugin.zhihucomments.zhihu_cookie → site.zhihu.cookie。
	// 只在目标键不存在时复制，幂等；**不删除旧键**（回滚旧版本仍要能读到）。
	if err := migratePluginCookiesToSiteCredentials(db); err != nil {
		return err
	}

	// Migration 48: 存量已装插件补记安装来源，默认 official（契约 v2 之前只有一个官方源）。
	// 幂等：目标键已存在（用户已在新版本装过）就不覆盖。
	if err := backfillPluginInstallSource(db); err != nil {
		return err
	}

	// Migration 49: 条目 AI 质量打分（issue #12）。每条 entry 一行，记录最近一次质量打分结果：
	// quality 0-100、category 分类、is_ad/ad_prob 推广判定、is_clickbait/clickbait_prob 标题党判定、
	// confidence 置信度、model/provider_name 打分用的模型与提供商、details 原始明细 JSON。
	// 供「质量打分」场景落库，列表徽章 / 过滤规则接入留待阶段二。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS entry_ai_quality (
			entry_id        INTEGER PRIMARY KEY,
			quality         INTEGER NOT NULL DEFAULT 0,
			category        TEXT NOT NULL DEFAULT '',
			is_ad           INTEGER NOT NULL DEFAULT 0,
			ad_prob         REAL NOT NULL DEFAULT 0,
			is_clickbait    INTEGER NOT NULL DEFAULT 0,
			clickbait_prob  REAL NOT NULL DEFAULT 0,
			confidence      REAL NOT NULL DEFAULT 0,
			model           TEXT NOT NULL DEFAULT '',
			provider_name   TEXT NOT NULL DEFAULT '',
			details         TEXT NOT NULL DEFAULT '',
			created_at      DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			updated_at      DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		);
	`); err != nil {
		return fmt.Errorf("create entry_ai_quality table: %w", err)
	}

	// Migration 50: 订阅级自动质量打分三态覆盖（issue #12 阶段三）：nil=跟随全局类型范围；1=强制开；0=强制关。
	if err := addColumnIfMissing(db, "feeds", "quality_auto_score", `ALTER TABLE feeds ADD COLUMN quality_auto_score INTEGER NULL`); err != nil {
		return err
	}

	// Migration 51: 音频播客（issue #13）。
	//   entries.enclosure_url / enclosure_type / duration_seconds —— RSS <enclosure type="audio/*"> 与 itunes:duration 落库；
	//   podcast_progress —— 单集收听进度（断点续播 / 列表进度条）。entry 删除时随外键级联清理。
	// 全是新增可空列 / 新表 ⇒ 老库升级零变化。
	if err := addColumnIfMissing(db, "entries", "enclosure_url", `ALTER TABLE entries ADD COLUMN enclosure_url TEXT`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "entries", "enclosure_type", `ALTER TABLE entries ADD COLUMN enclosure_type TEXT`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "entries", "duration_seconds", `ALTER TABLE entries ADD COLUMN duration_seconds INTEGER`); err != nil {
		return err
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS podcast_progress (
			entry_id INTEGER PRIMARY KEY,
			position REAL NOT NULL DEFAULT 0,
			duration REAL NOT NULL DEFAULT 0,
			updated_at TEXT NOT NULL,
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create podcast_progress table: %w", err)
	}

	// Migration 52: 阅读判定层 v1 —— entry_ai_decision 表。每条 entry 一行，记录最近一次阅读判定：
	// want（4 档得分的概率加权位置 Σ p_i·i/(n-1)）、skip_prob（命中画像「不想看」的 noul 概率）、
	// confidence、model、profile_hash（画像 SHA-256 前 16 位，用于判断判定是否过期）、decided_at。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS entry_ai_decision (
			entry_id      INTEGER PRIMARY KEY,
			want          REAL NOT NULL DEFAULT 0,
			skip_prob     REAL NOT NULL DEFAULT 0,
			confidence    REAL NOT NULL DEFAULT 0,
			model         TEXT NOT NULL DEFAULT '',
			profile_hash  TEXT NOT NULL DEFAULT '',
			decided_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		);
	`); err != nil {
		return fmt.Errorf("create entry_ai_decision table: %w", err)
	}

	// Migration 53: 规则范围「视图」改为内容类型视图（文章/图片/通知/社交媒体/视频/播客）。
	// filters.scope_view 存所选内容类型 key，或 `plugin:<plugin>:<id>`（可映射到内容类型的插件声明式视图）。
	// 旧 scope_id / scope_ids 不再承载「保存筛选视图 id」。
	if err := addColumnIfMissing(db, "filters", "scope_view", `ALTER TABLE filters ADD COLUMN scope_view TEXT`); err != nil {
		return err
	}

	// Migration 54: 折叠动作 —— entries.folded（默认列表隐藏，可在列表底部「查看折叠」回看）。
	// 与 muted 同口径：folded=1 的条目默认不出现在列表/搜索里；删除规则撤销时由 ResetFilterState 清零。
	if err := addColumnIfMissing(db, "entries", "folded", `ALTER TABLE entries ADD COLUMN folded INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}

	// Migration 55: 条目页「一句话摘要」缓存（列表卡片一行速读）。
	// 独立于 ai_summaries：不区分可读模式、永远基于源内容，按 (entry_id, language) 缓存一句话；
	// status 记录生成中 / 就绪 / 失败（列表据此显示占位或静默收起）。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS ai_entry_briefs (
			entry_id   INTEGER NOT NULL,
			language   TEXT NOT NULL,
			brief      TEXT NOT NULL DEFAULT '',
			status     TEXT NOT NULL DEFAULT 'ready',
			error      TEXT NOT NULL DEFAULT '',
			provider   TEXT NOT NULL DEFAULT '',
			model      TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL,
			PRIMARY KEY (entry_id, language)
		)
	`); err != nil {
		return fmt.Errorf("create ai_entry_briefs table: %w", err)
	}

	// Migration 56: 播客字幕（Podcasting 2.0 transcript + 语音识别生成）。
	//   podcast_transcript_sources —— RSS <podcast:transcript> 声明的来源（url/type/language/rel），
	//     入库时随条目刷新替换；支持同一集多格式/多语言。
	//   podcast_transcripts —— 已就绪字幕（source=feed/generated，segments JSON + 纯文本全文）。
	//   podcast_transcript_jobs —— 下载/生成任务状态（progress/step/error），成功后删除行；
	//     失败行保留供前端展示原因与重试；服务启动时把 restart 遗留的 processing 标为 failed。
	// 全是新表 ⇒ 老库升级零变化。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS podcast_transcript_sources (
			entry_id INTEGER NOT NULL,
			url TEXT NOT NULL,
			type TEXT NOT NULL DEFAULT '',
			language TEXT NOT NULL DEFAULT '',
			rel TEXT NOT NULL DEFAULT '',
			position INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (entry_id, url),
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create podcast_transcript_sources table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_podcast_transcript_sources_entry ON podcast_transcript_sources(entry_id, position)`); err != nil {
		return fmt.Errorf("create podcast_transcript_sources index: %w", err)
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS podcast_transcripts (
			entry_id INTEGER PRIMARY KEY,
			source TEXT NOT NULL DEFAULT 'feed',
			format TEXT NOT NULL DEFAULT '',
			language TEXT NOT NULL DEFAULT '',
			text TEXT NOT NULL DEFAULT '',
			segments TEXT NOT NULL DEFAULT '[]',
			model TEXT NOT NULL DEFAULT '',
			provider TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL,
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create podcast_transcripts table: %w", err)
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS podcast_transcript_jobs (
			entry_id INTEGER PRIMARY KEY,
			status TEXT NOT NULL DEFAULT 'processing',
			engine TEXT NOT NULL DEFAULT '',
			step TEXT NOT NULL DEFAULT '',
			progress INTEGER NOT NULL DEFAULT 0,
			error TEXT NOT NULL DEFAULT '',
			language TEXT NOT NULL DEFAULT '',
			model TEXT NOT NULL DEFAULT '',
			provider TEXT NOT NULL DEFAULT '',
			started_at TEXT NOT NULL,
			updated_at TEXT NOT NULL,
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create podcast_transcript_jobs table: %w", err)
	}

	// Migration 57: 字幕能力补齐（任务取消 + 双版本切换 + 老库来源检查）。
	//   podcast_transcript_jobs.token —— 每次占坑生成唯一 token，进度/完成/失败都带 token 条件，
	//     取消后旧协程无法覆盖随后启动的新任务；
	//   podcast_transcripts 主键改为 (entry_id, source) —— feed 与 generated 字幕同时保留，
	//     由 podcast_transcript_preferences 记录当前展示哪一版；
	//   podcast_transcript_source_checks —— 老库条目首次打开自动回填只尝试一次（无论有无字幕），
	//     避免没有 <podcast:transcript> 的播客每次打开都重复拉整份 RSS。
	if err := addColumnIfMissing(db, "podcast_transcript_jobs", "token", `ALTER TABLE podcast_transcript_jobs ADD COLUMN token TEXT NOT NULL DEFAULT ''`); err != nil {
		return err
	}
	if err := migratePodcastTranscriptsToVariants(db); err != nil {
		return err
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS podcast_transcript_preferences (
			entry_id INTEGER PRIMARY KEY,
			source TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL,
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create podcast_transcript_preferences table: %w", err)
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS podcast_transcript_source_checks (
			entry_id INTEGER PRIMARY KEY,
			checked_at TEXT NOT NULL,
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create podcast_transcript_source_checks table: %w", err)
	}

	// Migration 58: 播客字幕翻译。
	//   podcast_transcript_translations —— 按 (字幕来源 feed/generated, 目标语言, 模式 fast/polished)
	//     保存逐句译文（segments JSON 与字幕句下标一一对齐），可同时保留「翻译」「精翻」两份结果；
	//   podcast_transcript_translation_jobs —— 翻译任务状态（progress/step/error/token），
	//     完成后删除行，失败保留供前端展示与重试；与字幕识别任务分表，互不占用。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS podcast_transcript_translations (
			entry_id INTEGER NOT NULL,
			source TEXT NOT NULL,
			target_lang TEXT NOT NULL,
			mode TEXT NOT NULL,
			segments TEXT NOT NULL DEFAULT '[]',
			text TEXT NOT NULL DEFAULT '',
			provider TEXT NOT NULL DEFAULT '',
			model TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL,
			PRIMARY KEY (entry_id, source, target_lang, mode),
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create podcast_transcript_translations table: %w", err)
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS podcast_transcript_translation_jobs (
			entry_id INTEGER PRIMARY KEY,
			status TEXT NOT NULL DEFAULT 'processing',
			source TEXT NOT NULL DEFAULT '',
			target_lang TEXT NOT NULL DEFAULT '',
			mode TEXT NOT NULL DEFAULT '',
			step TEXT NOT NULL DEFAULT '',
			progress INTEGER NOT NULL DEFAULT 0,
			error TEXT NOT NULL DEFAULT '',
			provider TEXT NOT NULL DEFAULT '',
			model TEXT NOT NULL DEFAULT '',
			token TEXT NOT NULL DEFAULT '',
			started_at TEXT NOT NULL,
			updated_at TEXT NOT NULL,
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create podcast_transcript_translation_jobs table: %w", err)
	}

	// Migration 59: 字幕翻译实时进度与断点续翻。
	//   podcast_transcript_translations.complete —— 译文是否完整；取消时保存的部分译文标 0，
	//     下次同语言同模式再翻译会跳过已译句续翻，完成后置 1；
	//   podcast_transcript_translation_jobs.segments —— 任务进行中/失败时已译出的逐句快照，
	//     前端轮询据此实时显示译文，取消保存时也以它为准落库。
	if err := addColumnIfMissing(db, "podcast_transcript_translations", "complete", `ALTER TABLE podcast_transcript_translations ADD COLUMN complete INTEGER NOT NULL DEFAULT 1`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "podcast_transcript_translation_jobs", "segments", `ALTER TABLE podcast_transcript_translation_jobs ADD COLUMN segments TEXT NOT NULL DEFAULT '[]'`); err != nil {
		return err
	}

	// Migration 60: 收藏视图（外部平台「我的收藏」统一聚合）。
	//   favorites —— B站收藏夹 / 知乎收藏夹 / X 书签统一落库，(source, source_item_id) 唯一；
	//   站点凭证 —— 把旧的评论插件 Cookie 复制到统一键 site.<site>.cookie（只补不存在），
	//   以后 B站/知乎/X 的登录态都从这一个地方读（插件旧键仍然优先兼容）。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS favorites (
			id             INTEGER PRIMARY KEY,
			source         TEXT NOT NULL,
			source_item_id TEXT NOT NULL,
			title          TEXT NOT NULL DEFAULT '',
			url            TEXT NOT NULL DEFAULT '',
			author         TEXT NOT NULL DEFAULT '',
			author_url     TEXT NOT NULL DEFAULT '',
			cover_url      TEXT NOT NULL DEFAULT '',
			summary        TEXT NOT NULL DEFAULT '',
			folder         TEXT NOT NULL DEFAULT '',
			published_at   TEXT,
			saved_at       TEXT NOT NULL,
			source_meta    TEXT NOT NULL DEFAULT '{}',
			created_at     TEXT NOT NULL,
			updated_at     TEXT NOT NULL,
			UNIQUE(source, source_item_id)
		);
		CREATE INDEX IF NOT EXISTS idx_favorites_saved_at ON favorites(saved_at DESC);
		CREATE INDEX IF NOT EXISTS idx_favorites_source_saved ON favorites(source, saved_at DESC);
	`); err != nil {
		return fmt.Errorf("create favorites table: %w", err)
	}
	if _, err := db.Exec(`
		INSERT OR IGNORE INTO settings (key, value, updated_at)
		SELECT 'site.bilibili.cookie', value, updated_at FROM settings
		WHERE key = 'plugin.bilicomments.bili_cookie' AND TRIM(value) != '';
		INSERT OR IGNORE INTO settings (key, value, updated_at)
		SELECT 'site.zhihu.cookie', value, updated_at FROM settings
		WHERE key = 'plugin.zhihucomments.zhihu_cookie' AND TRIM(value) != '';
	`); err != nil {
		return fmt.Errorf("migrate site credentials: %w", err)
	}

	// Migration 61: 收藏内容形态（后续已扩展为 video / article / picture / podcast / notification / social / other）+ 手动标注来源。
	//   kind/kind_source 都是可空默认列；已存在的 auto 行按链接自动回填一次，
	//   手动标注（manual）的行不动。
	if err := addColumnIfMissing(db, "favorites", "kind", `ALTER TABLE favorites ADD COLUMN kind TEXT NOT NULL DEFAULT 'other'`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "favorites", "kind_source", `ALTER TABLE favorites ADD COLUMN kind_source TEXT NOT NULL DEFAULT 'auto'`); err != nil {
		return err
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_favorites_kind_saved ON favorites(kind, saved_at DESC)`); err != nil {
		return fmt.Errorf("create favorites kind index: %w", err)
	}
	if err := backfillFavoriteKinds(db); err != nil {
		return err
	}

	// Migration 62: 收藏条目自带的正文 HTML（知乎收藏接口会随条目返回 content），
	// 详情页优先读它，避免每次打开都去源站抓（源站风控时会 403）。
	if err := addColumnIfMissing(db, "favorites", "content", `ALTER TABLE favorites ADD COLUMN content TEXT NOT NULL DEFAULT ''`); err != nil {
		return err
	}

	// Migration 63: 收藏条目的来源账号归属（favorite_accounts）。
	//   favorites 的唯一键是 (source, source_item_id)，同一个收藏被同站多个账号同时收藏时
	//   仍只存一条，但通过关联表记到每个账号名下：第一栏「来源」下按账号筛选/计数。
	//   老库升级时按该来源当前第一个账号回填一次（之后每次同步会按实际抓取账号精确刷新）。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS favorite_accounts (
			favorite_id INTEGER NOT NULL,
			account_key TEXT NOT NULL,
			source      TEXT NOT NULL,
			created_at  TEXT NOT NULL,
			PRIMARY KEY (favorite_id, account_key),
			FOREIGN KEY (favorite_id) REFERENCES favorites(id) ON DELETE CASCADE
		);
		CREATE INDEX IF NOT EXISTS idx_favorite_accounts_account ON favorite_accounts(account_key, favorite_id);
		CREATE INDEX IF NOT EXISTS idx_favorite_accounts_source ON favorite_accounts(source);
	`); err != nil {
		return fmt.Errorf("create favorite_accounts table: %w", err)
	}
	if err := migrateBackfillFavoriteAccounts(db); err != nil {
		return err
	}

	// Migration 64: 收藏封面回填 —— 知乎收藏列表接口不返回 thumbnail/image_url 时
	// cover_url 为空，列表卡片就只剩占位图标；从随条目落库的正文 HTML 里取首图补上。
	// 幂等：只处理 cover_url 仍为空且正文里带 <img> 的行。
	if err := backfillFavoriteCovers(db); err != nil {
		return err
	}

	// Migration 65: 外观「分类视图」加入收藏（favorites）—— 老库已保存的
	// appearance.content_types 一次性补上；之后用户在设置里隐藏收藏不会被自动加回。
	if err := migrateAppearanceAddFavorites(db); err != nil {
		return err
	}

	// Migration 66: 收藏内容形态「音乐」并入「播客」——旧库 kind=music 的行迁成 podcast，
	// 保留 kind_source（手动标注仍是 manual）。幂等。
	if _, err := db.Exec(`UPDATE favorites SET kind = 'podcast' WHERE kind = 'music'`); err != nil {
		return fmt.Errorf("migrate favorite kind music to podcast: %w", err)
	}

	// Migration 67: 推荐视图 v1 —— 阅读反馈信号（entries）。
	//   not_interested：用户在条目菜单里点「不感兴趣」（可撤销；只从推荐候选剔除，正常列表仍显示）。
	//   read_completed：读完信号（正文滚到 ≥90% / 播客进度 ≥90%）；标回未读时随之清零。
	//   opened_at / open_count：打开详情的最近一次时间与累计次数（open 只统计，不进来源分权重）。
	// 全是新增列 + 默认值 ⇒ 老库升级零变化。
	if err := addColumnIfMissing(db, "entries", "not_interested", `ALTER TABLE entries ADD COLUMN not_interested INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "entries", "read_completed", `ALTER TABLE entries ADD COLUMN read_completed INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "entries", "opened_at", `ALTER TABLE entries ADD COLUMN opened_at DATETIME NULL`); err != nil {
		return err
	}
	if err := addColumnIfMissing(db, "entries", "open_count", `ALTER TABLE entries ADD COLUMN open_count INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}

	// Migration 68: 阅读判定主题名（推荐视图 v1 · T）—— entry_ai_decision.topic。
	// 命中画像里的哪一条主题（自动画像想看部分拆条后多问一个 choice 落库）；none/越界存空串。
	if err := addColumnIfMissing(db, "entry_ai_decision", "topic", `ALTER TABLE entry_ai_decision ADD COLUMN topic TEXT NOT NULL DEFAULT ''`); err != nil {
		return err
	}

	// Migration 69: 条目反馈「感兴趣」—— entries.interested。
	// 用户明确表达感兴趣（正信号 raw +4、clear +1）；点感兴趣/不感兴趣都会把条目标已读（read=1）。
	if err := addColumnIfMissing(db, "entries", "interested", `ALTER TABLE entries ADD COLUMN interested INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}

	// Migration 70: 外观「分类视图」加入播客（podcast）—— 老库已保存的
	// appearance.content_types 一次性补上；之后用户在设置里隐藏播客不会被自动加回。
	if err := migrateAppearanceAddPodcast(db); err != nil {
		return err
	}

	// Migration 71: 外观「分类视图」加入推荐（recommended）—— 老库已保存的
	// appearance.content_types 一次性补到最前；之后用户在设置里隐藏推荐不会被自动加回。
	if err := migrateAppearanceAddRecommended(db); err != nil {
		return err
	}

	// Migration 72: 收藏渐进式同步 —— favorite_scopes 持久化每个收藏夹/列表的
	// 总数、已加载数量、下一页游标与状态；favorites.scope_key 标记条目所属抓取范围，
	// 便于按范围清理已取消的收藏夹，并且后续同步只刷新首页、不重复拉旧页。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS favorite_scopes (
			id           INTEGER PRIMARY KEY,
			scope_key    TEXT NOT NULL UNIQUE,
			source       TEXT NOT NULL,
			account_key  TEXT NOT NULL,
			kind         TEXT NOT NULL,
			external_key TEXT NOT NULL DEFAULT '',
			folder       TEXT NOT NULL DEFAULT '',
			title        TEXT NOT NULL DEFAULT '',
			total        INTEGER NOT NULL DEFAULT 0,
			loaded       INTEGER NOT NULL DEFAULT 0,
			next_cursor  TEXT NOT NULL DEFAULT '',
			has_more     INTEGER NOT NULL DEFAULT 0,
			meta         TEXT NOT NULL DEFAULT '{}',
			last_error   TEXT NOT NULL DEFAULT '',
			synced_at    TEXT,
			loaded_at    TEXT,
			created_at   TEXT NOT NULL,
			updated_at   TEXT NOT NULL
		);
		CREATE INDEX IF NOT EXISTS idx_favorite_scopes_account ON favorite_scopes(source, account_key);
		CREATE INDEX IF NOT EXISTS idx_favorite_scopes_folder ON favorite_scopes(source, folder);
	`); err != nil {
		return fmt.Errorf("create favorite_scopes table: %w", err)
	}
	if err := addColumnIfMissing(db, "favorites", "scope_key", `ALTER TABLE favorites ADD COLUMN scope_key TEXT NOT NULL DEFAULT ''`); err != nil {
		return err
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_favorites_scope ON favorites(source, scope_key)`); err != nil {
		return fmt.Errorf("create favorites scope index: %w", err)
	}

	// Migration 73: 收藏范围-条目归属表 —— 同一收藏可以同时属于多个收藏夹/合集范围
	// （favorites.scope_key 单列只能记最近一次归属），清理某个已删除收藏夹或取消的条目时
	// 用归属表判断条目是否仍属于其它范围，避免误删。
	// 同时规范化旧版 B站收藏夹内合集的条目 ID / 范围键，并回填已有 scope_key 的归属。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS favorite_scope_items (
			favorite_id INTEGER NOT NULL,
			scope_key   TEXT NOT NULL,
			source      TEXT NOT NULL,
			created_at  TEXT NOT NULL,
			PRIMARY KEY (favorite_id, scope_key),
			FOREIGN KEY (favorite_id) REFERENCES favorites(id) ON DELETE CASCADE
		);
		CREATE INDEX IF NOT EXISTS idx_favorite_scope_items_scope ON favorite_scope_items(scope_key, favorite_id);
		CREATE INDEX IF NOT EXISTS idx_favorite_scope_items_source ON favorite_scope_items(source);
	`); err != nil {
		return fmt.Errorf("create favorite_scope_items table: %w", err)
	}
	if err := migrateLegacyBilibiliSeasonScopes(db); err != nil {
		return err
	}
	if err := migrateLegacyBilibiliSeasonItemIDs(db); err != nil {
		return err
	}
	if _, err := db.Exec(`
		INSERT OR IGNORE INTO favorite_scope_items (favorite_id, scope_key, source, created_at)
		SELECT id, scope_key, source, COALESCE(NULLIF(updated_at, ''), created_at)
		FROM favorites
		WHERE TRIM(scope_key) != ''
	`); err != nil {
		return fmt.Errorf("backfill favorite_scope_items: %w", err)
	}

	// Migration 74: 推荐视图 AI 场景拆分 —— 画像生成不再借「自动化」场景、阅读判定不再借「质量打分」场景；
	// 升级时把旧配置一次性复制到两个新场景（仅当新键还没写过），升级前后行为保持不变：
	//   - ai.scene_automation 非空（且不是 typesafe）→ 复制到 ai.scene_recommend_profile；
	//   - ai.scene_quality 指向 typesafe 提供商 → 复制到 ai.scene_recommend_judge（普通模型不复制，空 = 不判定）。
	if err := migrateRecommendAISceneDefaults(db); err != nil {
		return err
	}

	// Migration 75: 回填老条目正文首图缩略图 —— 老版本只认 item.Image / enclosure / media 标签，
	// 图片只在正文 HTML 里的订阅（如维基百科每日图片）thumbnail_url 一直为 NULL，图片视图筛选为空。
	// 与入库同口径从正文首图回填；已有缩略图不覆盖。幂等。
	if err := backfillEntryThumbnailsFromHTML(db); err != nil {
		return err
	}

	// 以下为插件子树新增的迁移（原编号 51/52 与 main 的 51-73 冲突，合并时顺延到 76/77）。
	// Migration 76: 插件授权（K0 · F3「声明不等于授权」）。
	// manifest 里的 permissions / network.hosts 只是插件的**申请**；给不给单独存这张表，
	// 由用户在插件页逐条开/关（或启用确认时一次性全量授予，见迁移 52 的 consent）。
	//   kind   = capability（能力词，如 theme.write / entries:read）| host（逐域名出网授权）
	//   source = migration（旧版本升级播种留下的历史行）| user（用户明确授予）
	// 没有这张表时宿主退回「声明即放行」的旧行为（见 service 层 allowedPermission）。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugin_grants (
			plugin_id   TEXT NOT NULL,
			kind        TEXT NOT NULL,
			value       TEXT NOT NULL,
			source      TEXT NOT NULL DEFAULT 'user',
			granted_at  TEXT NOT NULL DEFAULT '',
			granted_by  TEXT NOT NULL DEFAULT '',
			PRIMARY KEY (plugin_id, kind, value)
		)
	`); err != nil {
		return fmt.Errorf("create plugin_grants table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_grants_plugin ON plugin_grants(plugin_id)`); err != nil {
		return fmt.Errorf("create plugin_grants index: %w", err)
	}

	// plugin_grant_state：每个插件的权限同意态（与 plugin_grants 同一批）。
	// 原有 legacy / seeded_at / user_saved_at 是已废弃的升级播种链留下的列，随表保留、新代码不再读写；
	// 现役字段是迁移 52 追加的 consent（用户已确认过的声明快照 JSON）。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugin_grant_state (
			plugin_id     TEXT PRIMARY KEY,
			legacy        INTEGER NOT NULL DEFAULT 0,
			seeded_at     TEXT NOT NULL DEFAULT '',
			user_saved_at TEXT NOT NULL DEFAULT ''
		)
	`); err != nil {
		return fmt.Errorf("create plugin_grant_state table: %w", err)
	}

	// Migration 77: 插件权限同意态快照（consent）。
	// 记录「用户已确认过的声明快照」规范化 JSON：{"capabilities":[...],"hosts":[...]}。
	// 首次安装无快照 → 启用前要弹权限确认；市场更新新增声明权限 → 再确认；
	// 声明未变的停用再启用 → 不再重复弹。旧的 legacy/seeded_at/user_saved_at 列随表保留，
	// 新代码不再读写。
	if err := addColumnIfMissing(db, "plugin_grant_state", "consent",
		`ALTER TABLE plugin_grant_state ADD COLUMN consent TEXT NOT NULL DEFAULT ''`); err != nil {
		return fmt.Errorf("add plugin_grant_state.consent column: %w", err)
	}

	// Migration 79: 插件数据条目维度（P4-1）。
	// plugin_data 加 entry_id：0 = 插件级（旧数据原样保留），非 0 = 条目级；
	// 唯一键改为 (plugin_id, collection, entry_id, key)。整段幂等，重跑不丢数据。
	if err := migratePluginDataEntryScope(db); err != nil {
		return fmt.Errorf("migrate plugin_data entry scope: %w", err)
	}

	// Migration 78: 异步任务（P4-3）。插件可能耗时的工作在后台 worker 执行，宿主持久化任务记录，
	// 前端轮询状态 / 取消 / 读结果。input/output 是不透明 JSON（宿主不解释）；error 存失败原因。
	// 状态机：queued / running / done / failed / cancelled（见 sdk/plugin/task.go）。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugin_tasks (
			id          TEXT PRIMARY KEY,
			plugin_id   TEXT NOT NULL,
			handler     TEXT NOT NULL,
			status      TEXT NOT NULL DEFAULT 'queued',
			progress    INTEGER NOT NULL DEFAULT 0,
			input       TEXT NOT NULL DEFAULT '',
			output      TEXT NOT NULL DEFAULT '',
			error       TEXT NOT NULL DEFAULT '',
			created_at  TEXT NOT NULL,
			updated_at  TEXT NOT NULL,
			finished_at TEXT NOT NULL DEFAULT ''
		)
	`); err != nil {
		return fmt.Errorf("create plugin_tasks table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_tasks_plugin ON plugin_tasks(plugin_id)`); err != nil {
		return fmt.Errorf("create plugin_tasks index: %w", err)
	}

	// Migration 80: 收藏登录账号模型迁回收藏模块自有存储（favorite.cookie_accounts）。
	// 旧 site.<site>.cookies 数组 / site.<site>.cookie 单值 / legacy 插件设置键里的 Cookie
	// 一次性归并到新键；统一凭证层规范键 site.<site>.credentials 补齐 cookie 字段。幂等。
	if err := migrateFavoriteCookieAccounts(db); err != nil {
		return fmt.Errorf("migrate favorite cookie accounts: %w", err)
	}

	// Migration 81: 同步源通用设施（sync.source，插件化 Miniflux 地基）。
	// 四张表：游标/状态、远端 feed ↔ 本地 feed 映射、远端 entry ↔ 本地 entry 映射、用户状态回写 outbox。
	// 映射表对 feeds/entries 声明 ON DELETE CASCADE：删除订阅 / 清理条目缓存时映射与 outbox 自动联动清理，
	// 不留悬挂行。全部 CREATE TABLE IF NOT EXISTS，幂等。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugin_sync_state (
			plugin_id       TEXT PRIMARY KEY,
			cursor          TEXT NOT NULL DEFAULT '',
			last_sync_at    TEXT NOT NULL DEFAULT '',
			last_attempt_at TEXT NOT NULL DEFAULT '',
			last_error      TEXT NOT NULL DEFAULT '',
			last_warning    TEXT NOT NULL DEFAULT '',
			updated_at      TEXT NOT NULL DEFAULT ''
		)
	`); err != nil {
		return fmt.Errorf("create plugin_sync_state table: %w", err)
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugin_sync_feeds (
			plugin_id       TEXT NOT NULL,
			remote_feed_key TEXT NOT NULL,
			feed_id         INTEGER NOT NULL,
			created_at      TEXT NOT NULL,
			PRIMARY KEY (plugin_id, remote_feed_key),
			UNIQUE (feed_id),
			FOREIGN KEY (feed_id) REFERENCES feeds(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create plugin_sync_feeds table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_sync_feeds_plugin ON plugin_sync_feeds(plugin_id)`); err != nil {
		return fmt.Errorf("create plugin_sync_feeds index: %w", err)
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugin_sync_entries (
			plugin_id        TEXT NOT NULL,
			remote_entry_key TEXT NOT NULL,
			entry_id         INTEGER NOT NULL,
			feed_id          INTEGER NOT NULL,
			created_at       TEXT NOT NULL,
			remote_read      INTEGER NOT NULL DEFAULT 0,
			remote_starred   INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (plugin_id, remote_entry_key),
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE,
			FOREIGN KEY (feed_id) REFERENCES feeds(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create plugin_sync_entries table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_sync_entries_plugin_feed ON plugin_sync_entries(plugin_id, feed_id)`); err != nil {
		return fmt.Errorf("create plugin_sync_entries index: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_sync_entries_plugin_entry ON plugin_sync_entries(plugin_id, entry_id)`); err != nil {
		return fmt.Errorf("create plugin_sync_entries entry index: %w", err)
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugin_sync_outbox (
			plugin_id  TEXT NOT NULL,
			entry_id   INTEGER NOT NULL,
			action     TEXT NOT NULL,
			created_at TEXT NOT NULL,
			updated_at TEXT NOT NULL,
			attempts   INTEGER NOT NULL DEFAULT 0,
			last_error TEXT NOT NULL DEFAULT '',
			PRIMARY KEY (plugin_id, entry_id),
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create plugin_sync_outbox table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_sync_outbox_plugin ON plugin_sync_outbox(plugin_id)`); err != nil {
		return fmt.Errorf("create plugin_sync_outbox index: %w", err)
	}

	// Migration 82: 插件网络代抓的「用户显式放行主机」（受控私网）。
	// manifest.network.hosts 是插件声明的主机后缀；这张表存用户在插件页显式新增的完整 origin
	// （scheme://host[:port]），仅用于放行解析到 loopback / 私网 / 链路本地 / ULA 的目标；
	// 云元数据地址永远不在放行范围内。卸载插件时按 plugin_id 级联清理。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugin_net_user_hosts (
			plugin_id  TEXT NOT NULL,
			origin     TEXT NOT NULL,
			created_at TEXT NOT NULL,
			PRIMARY KEY (plugin_id, origin)
		)
	`); err != nil {
		return fmt.Errorf("create plugin_net_user_hosts table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_net_user_hosts_plugin ON plugin_net_user_hosts(plugin_id)`); err != nil {
		return fmt.Errorf("create plugin_net_user_hosts index: %w", err)
	}

	// Migration 83: outbox 拆成 status / star 两维度独立排队。
	// 旧 PK (plugin_id, entry_id) 让同一条目先已读再星标（或反向）互相覆盖，未发出的维度永远不回写；
	// 新表 PK (plugin_id, entry_id, kind)，kind ∈ status|star，action 在 kind 内 last-wins。
	// 事务内重建表并保留旧库已有行（按 action 归 kind），级联删除约束保留；检测到 kind 列已存在则跳过，幂等。
	if err := migrateOutboxSplitKind(db); err != nil {
		return fmt.Errorf("migrate outbox split kind: %w", err)
	}

	// Migration 84: feeds 增 sync_fields 列（同步源托管订阅的额外字段 id → 原始文本值，JSON）。
	// 旧行 NULL ⇒ 仓储层读成 nil；宿主不解析内容，只原样透传。幂等。
	if err := addColumnIfMissing(db, "feeds", "sync_fields", "ALTER TABLE feeds ADD COLUMN sync_fields TEXT"); err != nil {
		return fmt.Errorf("add feeds.sync_fields column: %w", err)
	}

	// Migration 85: 同步条目映射改为通用多对一（同一本地 entry 可被同一插件多个远端 entry key 映射）。
	// 重建 plugin_sync_entries：去掉 UNIQUE(entry_id)，新增 remote_read/remote_starred（各别名最近一次已知远端状态，
	// 从 entries.read/starred 回填），保留级联外键，补 (plugin_id, entry_id) 索引。
	// 检测到 remote_read 列已存在则整体跳过（幂等）；清空游标只发生在真正重建的那一次。
	if err := migrateSyncEntriesMultiAlias(db); err != nil {
		return fmt.Errorf("migrate sync entries multi alias: %w", err)
	}

	// Migration 86: 同步源脱离记录（本地托管订阅转换为本地 RSS 后的 durable exclusion）。
	// 记录 plugin_id + remote_feed_key + feed_id：对账时同 remote key 直接忽略、同 URL 不接管、
	// 远端缺失不删除本地订阅；local feed 删除时随外键级联清理。幂等（CREATE TABLE IF NOT EXISTS）。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugin_sync_detached_feeds (
			plugin_id       TEXT NOT NULL,
			remote_feed_key TEXT NOT NULL,
			feed_id         INTEGER NOT NULL,
			detached_at     TEXT NOT NULL DEFAULT '',
			PRIMARY KEY (plugin_id, remote_feed_key),
			UNIQUE (feed_id),
			FOREIGN KEY (feed_id) REFERENCES feeds(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create plugin_sync_detached_feeds table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_sync_detached_feeds_plugin ON plugin_sync_detached_feeds(plugin_id)`); err != nil {
		return fmt.Errorf("create plugin_sync_detached_feeds index: %w", err)
	}

	// Migration 87: 轻量订阅元数据同步的独立状态列（last_feeds_sync_at / last_feeds_error）。
	// 与整轮 pull 的 last_sync_at / last_error / cursor / last_attempt_at 完全独立：
	// 轻量同步成功只推进 last_feeds_sync_at，失败只写 last_feeds_error，不污染主同步状态。幂等。
	if err := addColumnIfMissing(db, "plugin_sync_state", "last_feeds_sync_at", "ALTER TABLE plugin_sync_state ADD COLUMN last_feeds_sync_at TEXT NOT NULL DEFAULT ''"); err != nil {
		return fmt.Errorf("add plugin_sync_state.last_feeds_sync_at column: %w", err)
	}
	if err := addColumnIfMissing(db, "plugin_sync_state", "last_feeds_error", "ALTER TABLE plugin_sync_state ADD COLUMN last_feeds_error TEXT NOT NULL DEFAULT ''"); err != nil {
		return fmt.Errorf("add plugin_sync_state.last_feeds_error column: %w", err)
	}

	// Migration 88: feeds.article_mode 三态正文打开方式（NULL 跟随全局 / reader 阅读模式 / rss 显示原文 / site 原文网站）。
	// 旧列 reader_mode 保留兼容并回填：1→reader，0→rss；之后由仓储与服务保持两列同步。
	if err := addColumnIfMissing(db, "feeds", "article_mode", `ALTER TABLE feeds ADD COLUMN article_mode TEXT`); err != nil {
		return fmt.Errorf("add feeds.article_mode column: %w", err)
	}
	if _, err := db.Exec(`UPDATE feeds SET article_mode = CASE WHEN reader_mode = 1 THEN 'reader' WHEN reader_mode = 0 THEN 'rss' END WHERE article_mode IS NULL AND reader_mode IS NOT NULL`); err != nil {
		return fmt.Errorf("backfill feeds.article_mode: %w", err)
	}

	// Migration 89: feeds.icon_badge_path 订阅图标右下角小徽标文件名。
	// 由实现 FeedIconWithBadgeProvider 的插件（如 GitHub 头像）同时提供主图标与徽标 URL，宿主下载保存；
	// 旧行 NULL = 无小徽标。幂等。
	if err := addColumnIfMissing(db, "feeds", "icon_badge_path", `ALTER TABLE feeds ADD COLUMN icon_badge_path TEXT`); err != nil {
		return fmt.Errorf("add feeds.icon_badge_path column: %w", err)
	}

	// Migration 90: 宿主只读分享拆为官方插件后清理旧的 share_links 表（幂等）。
	// 说明：旧 #26 分支曾在本地 migrations 里占用过 88（share_links）；合入 main 后 88 归 feeds.article_mode，
	// 89 归 feeds.icon_badge_path，旧库无论停在旧 88 还是新 88，都由本迁移统一清理 share_links（历史表不保留）。
	if _, err := db.Exec(`DROP TABLE IF EXISTS share_links`); err != nil {
		return fmt.Errorf("drop legacy share_links table: %w", err)
	}

	// Migration 91: 订阅图标角标的通用化与订阅级覆盖（SDK 0.1.9）。
	// - feeds.icon_badge_overrides：订阅级覆盖 JSON（{enabled?,scope?,visibility?}），NULL = 跟随全局；
	// - feeds.plugin_badges：通用 FeedBadgeProvider 给这条订阅命中的 manifest.badges 徽标键 JSON 数组
	//   （"<pluginId>:<badgeId>"）。两列都幂等追加，旧行保持 NULL。
	if err := addColumnIfMissing(db, "feeds", "icon_badge_overrides", `ALTER TABLE feeds ADD COLUMN icon_badge_overrides TEXT`); err != nil {
		return fmt.Errorf("add feeds.icon_badge_overrides column: %w", err)
	}
	if err := addColumnIfMissing(db, "feeds", "plugin_badges", `ALTER TABLE feeds ADD COLUMN plugin_badges TEXT`); err != nil {
		return fmt.Errorf("add feeds.plugin_badges column: %w", err)
	}

	// Migration 92: feeds.badge_states 动态徽标状态 JSON（徽标键 → {label?,description?,revision?,changedAt?}）。
	// 插件返回的动态文案 / 版本与宿主观测到的最近变化时间；同时容纳同步源新条目触发的 sync:<pluginId> 变化时间。
	if err := addColumnIfMissing(db, "feeds", "badge_states", `ALTER TABLE feeds ADD COLUMN badge_states TEXT`); err != nil {
		return fmt.Errorf("add feeds.badge_states column: %w", err)
	}

	// Migration 93: 外观「分类视图」加入「全部视图」（allview）—— 老库已保存的
	// appearance.content_types 一次性把 allview 插到 favorites 之前（无 favorites 则追加末尾）；
	// 之后用户在设置里隐藏全部视图不会被自动加回。
	if err := migrateAppearanceAddAllview(db); err != nil {
		return err
	}

	// Migration 94: 宿主 R18 专属标记迁出 → r18guard 插件的 plugin_data（幂等，不覆盖插件后来改的值）。
	if err := migrateR18MarkedToPlugin(db); err != nil {
		return fmt.Errorf("migrate r18 marked to plugin: %w", err)
	}

	// Migration 95: 内置免 key 翻译通道整体插件化 —— 把 settings 里的旧内置名映射为固定插件通道引用。
	if err := migrateTranslateChannelsToPlugins(db); err != nil {
		return fmt.Errorf("migrate translate channels to plugins: %w", err)
	}

	// Migration 96: 收藏来源插件化 —— 条目展示元数据（stats_json）+ 旧内置来源数据重键。
	//   - favorites.stats_json：插件随条目返回的结构化计数（点赞/收藏/转发/评论/星标等）JSON 原文；
	//     空串 = 无统计；同步时插件未返回则保留旧值（仓储层 CASE WHEN 兜底）。
	//   - 旧内置来源（bilibili / zhihu / x）历史条目、账号归属、范围记录、同步状态与公开账号
	//     重键到插件来源键（<pluginId>.<sourceId>）；幂等：已是新键的行不动。
	if err := addColumnIfMissing(db, "favorites", "stats_json", `ALTER TABLE favorites ADD COLUMN stats_json TEXT NOT NULL DEFAULT ''`); err != nil {
		return fmt.Errorf("add favorites.stats_json column: %w", err)
	}
	if err := migrateFavoriteSourceRekey(db); err != nil {
		return err
	}

	// Migration 97: 收藏 AI 译文 / 摘要缓存。
	//   favorite_ai_translations：标题 / 摘要 / 正文译文，按 (favorite_id, language) 唯一；
	//   favorite_ai_summaries：AI 摘要，按 (favorite_id, language) 唯一。
	//   source_hash = 输入纯文本哈希，原文变化后缓存自动失效；收藏被删除时由仓储层清表。
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS favorite_ai_translations (
			favorite_id INTEGER NOT NULL,
			language    TEXT NOT NULL,
			source_hash TEXT NOT NULL DEFAULT '',
			title       TEXT NOT NULL DEFAULT '',
			summary     TEXT NOT NULL DEFAULT '',
			content     TEXT NOT NULL DEFAULT '',
			updated_at  TEXT NOT NULL,
			PRIMARY KEY (favorite_id, language)
		)
	`); err != nil {
		return fmt.Errorf("create favorite_ai_translations table: %w", err)
	}
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS favorite_ai_summaries (
			favorite_id INTEGER NOT NULL,
			language    TEXT NOT NULL,
			source_hash TEXT NOT NULL DEFAULT '',
			summary     TEXT NOT NULL DEFAULT '',
			updated_at  TEXT NOT NULL,
			PRIMARY KEY (favorite_id, language)
		)
	`); err != nil {
		return fmt.Errorf("create favorite_ai_summaries table: %w", err)
	}

	return nil
}

// favoriteSourceRekey 旧内置来源键 → 插件来源键（插件 id 与描述符 id 用点号拼接）。
var favoriteSourceRekey = map[string]string{
	"bilibili": "bilibilifavorites.bilibili",
	"zhihu":    "zhihufavorites.zhihu",
	"x":        "xfavorites.x",
}

// migrateFavoriteSourceRekey 把旧内置来源的历史收藏 / 账号归属 / 范围记录 / 同步状态 / 公开账号
// 重键到插件来源键。幂等：每条 UPDATE 只命中仍是旧键的行；重复执行不会二次改写。
func migrateFavoriteSourceRekey(db *sql.DB) error {
	rekey := func(old, fresh string) error {
		stmt, err := db.Prepare(`UPDATE favorites SET source = ? WHERE source = ?`)
		if err != nil {
			return err
		}
		defer stmt.Close()
		if _, err := stmt.Exec(fresh, old); err != nil {
			return err
		}
		stmt2, err := db.Prepare(`UPDATE favorite_accounts SET source = ? WHERE source = ?`)
		if err != nil {
			return err
		}
		defer stmt2.Close()
		if _, err := stmt2.Exec(fresh, old); err != nil {
			return err
		}
		stmt3, err := db.Prepare(`UPDATE favorite_scopes SET source = ? WHERE source = ?`)
		if err != nil {
			return err
		}
		defer stmt3.Close()
		if _, err := stmt3.Exec(fresh, old); err != nil {
			return err
		}
		stmt4, err := db.Prepare(`UPDATE favorite_scope_items SET source = ? WHERE source = ?`)
		if err != nil {
			return err
		}
		defer stmt4.Close()
		if _, err := stmt4.Exec(fresh, old); err != nil {
			return err
		}
		// 同步状态存在 settings 表，键前缀 favorites.sync.<source>；重键改名旧键 → 新键。
		rows, err := db.Query(`SELECT key, value FROM settings WHERE key = ?`, "favorites.sync."+old)
		if err != nil {
			return err
		}
		type row struct{ key, value string }
		oldRows := make([]row, 0)
		for rows.Next() {
			var r row
			if err := rows.Scan(&r.key, &r.value); err != nil {
				rows.Close()
				return err
			}
			oldRows = append(oldRows, r)
		}
		rows.Close()
		for _, r := range oldRows {
			if _, err := db.Exec(`DELETE FROM settings WHERE key = ?`, r.key); err != nil {
				return err
			}
			if _, err := db.Exec(`INSERT OR IGNORE INTO settings (key, value, updated_at) VALUES (?, ?, ?)`,
				"favorites.sync."+fresh, r.value, time.Now().Format("2006-01-02 15:04:05")); err != nil {
				return err
			}
		}
		return nil
	}
	for old, fresh := range favoriteSourceRekey {
		if err := rekey(old, fresh); err != nil {
			return fmt.Errorf("rekey favorite source %s: %w", old, err)
		}
	}
	// 公开账号清单存在 settings 表 favorites.public_accounts（[]FavoritePublicAccount JSON），
	// 逐条把 source 字段重键；读改写在 Go 侧做，SQLite 不便原地改数组元素。
	rows, err := db.Query(`SELECT key, value FROM settings WHERE key = 'favorites.public_accounts'`)
	if err != nil {
		return err
	}
	type publicAccount struct {
		ID     string   `json:"id"`
		Source string   `json:"source"`
		Input  string   `json:"input"`
		Label  string   `json:"label"`
		Name   string   `json:"name,omitempty"`
		Avatar string   `json:"avatar,omitempty"`
		UID    string   `json:"uid,omitempty"`
		Routes []string `json:"routes"`
	}
	accountRows := make([]string, 0)
	for rows.Next() {
		var key, value string
		if err := rows.Scan(&key, &value); err != nil {
			rows.Close()
			return err
		}
		accountRows = append(accountRows, value)
	}
	rows.Close()
	for _, raw := range accountRows {
		var accounts []publicAccount
		if err := json.Unmarshal([]byte(raw), &accounts); err != nil {
			continue // 坏 JSON 不动，留给上层兜底
		}
		changed := false
		for i := range accounts {
			if fresh, ok := favoriteSourceRekey[accounts[i].Source]; ok {
				accounts[i].Source = fresh
				changed = true
			}
		}
		if !changed {
			continue
		}
		encoded, err := json.Marshal(accounts)
		if err != nil {
			return err
		}
		if _, err := db.Exec(`UPDATE settings SET value = ?, updated_at = ? WHERE key = 'favorites.public_accounts'`,
			string(encoded), time.Now().Format("2006-01-02 15:04:05")); err != nil {
			return err
		}
	}
	// Migration 98: 语义检索（issue #23）的普通状态表 entry_embeddings。
	// 向量本体存在 vec0 虚拟表 vec_entries（列维度是 DDL 的一部分，只能按当前模型维度在运行时建/重建，
	// 所以不在这里建；见 repository/embedding_repository.go）；本表只记模型 / 维度 / 内容哈希 / 状态。
	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS entry_embeddings (
		entry_id     INTEGER PRIMARY KEY,
		model        TEXT NOT NULL,
		dim          INTEGER NOT NULL,
		content_hash TEXT NOT NULL DEFAULT '',
		status       TEXT NOT NULL DEFAULT 'ok',
		error        TEXT NOT NULL DEFAULT '',
		updated_at   TEXT NOT NULL
	)`); err != nil {
		return fmt.Errorf("create entry_embeddings table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_entry_embeddings_status ON entry_embeddings(status)`); err != nil {
		return fmt.Errorf("create entry_embeddings status index: %w", err)
	}

	// Migration 99: 推荐反馈信号与 Jev 受控标签库（借鉴 NewsNest / Syntopica / Horizon）。
	//   entry_signals —— 推荐曝光与停留时长，独立表避免给 entries 的每一条 SELECT 加列；
	//   tags / entry_tags —— 受控标签资产（candidate → active 门槛、别名、合并归档）。
	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS entry_signals (
		entry_id      INTEGER PRIMARY KEY,
		shown_count   INTEGER NOT NULL DEFAULT 0,
		last_shown_at TEXT,
		dwell_ms      INTEGER NOT NULL DEFAULT 0,
		FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
	)`); err != nil {
		return fmt.Errorf("create entry_signals table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_entry_signals_last_shown ON entry_signals(last_shown_at)`); err != nil {
		return fmt.Errorf("create entry_signals last shown index: %w", err)
	}
	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS tags (
		id            INTEGER PRIMARY KEY,
		name          TEXT NOT NULL,
		slug          TEXT NOT NULL UNIQUE,
		type          TEXT NOT NULL DEFAULT 'topic',
		aliases       TEXT NOT NULL DEFAULT '[]',
		description   TEXT NOT NULL DEFAULT '',
		ref_count     INTEGER NOT NULL DEFAULT 0,
		status        TEXT NOT NULL DEFAULT 'candidate',
		merged_into   INTEGER,
		preference    TEXT NOT NULL DEFAULT '',
		first_seen_at TEXT NOT NULL,
		created_at    TEXT NOT NULL,
		updated_at    TEXT NOT NULL
	)`); err != nil {
		return fmt.Errorf("create tags table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_tags_status ON tags(status)`); err != nil {
		return fmt.Errorf("create tags status index: %w", err)
	}
	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS entry_tags (
		entry_id   INTEGER NOT NULL,
		tag_id     INTEGER NOT NULL,
		source     TEXT NOT NULL DEFAULT 'jev',
		confidence REAL NOT NULL DEFAULT 1,
		created_at TEXT NOT NULL,
		PRIMARY KEY (entry_id, tag_id),
		FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE,
		FOREIGN KEY (tag_id) REFERENCES tags(id) ON DELETE CASCADE
	)`); err != nil {
		return fmt.Errorf("create entry_tags table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_entry_tags_tag ON entry_tags(tag_id)`); err != nil {
		return fmt.Errorf("create entry_tags tag index: %w", err)
	}

	// Migration 100: 阅读画像学习补齐隐式信号时间——停留更新时间 last_dwell_at 让
	// 「24h 且有新信号才重学」能感知长停留；不加 entries 列，避免每条条目 SELECT 变宽。
	if err := addColumnIfMissing(db, "entry_signals", "last_dwell_at", `ALTER TABLE entry_signals ADD COLUMN last_dwell_at TEXT`); err != nil {
		return err
	}

	// Migration 101: 统一推荐策略配套持久化（不新增平行规则表）。
	//   profile_learn_runs —— 画像学习快照（长期画像 / 短期变化 / 样本与漂移报告），用于历史与回滚；
	//   recommend_constraints —— 少看约束（tag / author / feed 三维度，软降权 ×0.5，替代旧手动档位与自动强负传播）。
	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS profile_learn_runs (
		id         INTEGER PRIMARY KEY AUTOINCREMENT,
		ran_at     TEXT NOT NULL,
		trigger    TEXT NOT NULL DEFAULT 'auto',
		learned    TEXT NOT NULL DEFAULT '',
		short_term TEXT NOT NULL DEFAULT '',
		report     TEXT NOT NULL DEFAULT '{}',
		created_at TEXT NOT NULL
	)`); err != nil {
		return fmt.Errorf("create profile_learn_runs table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_profile_learn_runs_ran_at ON profile_learn_runs(ran_at DESC, id DESC)`); err != nil {
		return fmt.Errorf("create profile_learn_runs index: %w", err)
	}
	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS recommend_constraints (
		id         INTEGER PRIMARY KEY AUTOINCREMENT,
		dimension  TEXT NOT NULL,
		value      TEXT NOT NULL,
		label      TEXT NOT NULL DEFAULT '',
		created_at TEXT NOT NULL,
		expires_at TEXT NOT NULL,
		revoked_at TEXT
	)`); err != nil {
		return fmt.Errorf("create recommend_constraints table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_recommend_constraints_dim_value ON recommend_constraints(dimension, value)`); err != nil {
		return fmt.Errorf("create recommend_constraints index: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_recommend_constraints_expires ON recommend_constraints(expires_at)`); err != nil {
		return fmt.Errorf("create recommend_constraints expires index: %w", err)
	}
	// entries.more_like：显式正向事件（卡片「更多 → 多看这类」）；置真时 read=1、清 not_interested/interested。
	if err := addColumnIfMissing(db, "entries", "more_like", `ALTER TABLE entries ADD COLUMN more_like INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}

	return nil
}

// migrateSyncEntriesMultiAlias 重建 plugin_sync_entries 支持多对一映射（见 Migration 85 注释）。
// 已迁移库（remote_read 列存在）直接返回；旧库在事务内重建并回填远端状态，同时一次性清空同步游标，
// 让下次同步对当前数据做首轮全量拉取，补建历史被跳过的重复映射。
func migrateSyncEntriesMultiAlias(db *sql.DB) error {
	rows, err := db.Query(`SELECT name FROM pragma_table_info('plugin_sync_entries')`)
	if err != nil {
		return fmt.Errorf("inspect sync entries columns: %w", err)
	}
	hasRemoteState := false
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			rows.Close()
			return fmt.Errorf("scan sync entries column: %w", err)
		}
		if name == "remote_read" {
			hasRemoteState = true
		}
	}
	rows.Close()
	if hasRemoteState {
		return nil
	}

	tx, err := db.Begin()
	if err != nil {
		return fmt.Errorf("begin sync entries multi-alias migration: %w", err)
	}
	defer tx.Rollback()

	if _, err := tx.Exec(`
		CREATE TABLE plugin_sync_entries_new (
			plugin_id        TEXT NOT NULL,
			remote_entry_key TEXT NOT NULL,
			entry_id         INTEGER NOT NULL,
			feed_id          INTEGER NOT NULL,
			created_at       TEXT NOT NULL,
			remote_read      INTEGER NOT NULL DEFAULT 0,
			remote_starred   INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (plugin_id, remote_entry_key),
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE,
			FOREIGN KEY (feed_id) REFERENCES feeds(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create sync_entries_new table: %w", err)
	}
	if _, err := tx.Exec(`
		INSERT INTO plugin_sync_entries_new
			(plugin_id, remote_entry_key, entry_id, feed_id, created_at, remote_read, remote_starred)
		SELECT m.plugin_id, m.remote_entry_key, m.entry_id, m.feed_id, m.created_at,
			COALESCE(e.read, 0), COALESCE(e.starred, 0)
		FROM plugin_sync_entries m
		LEFT JOIN entries e ON e.id = m.entry_id
	`); err != nil {
		return fmt.Errorf("copy sync entries rows: %w", err)
	}
	// 旧表索引随表删除；先显式 DROP 已知索引，避免重建后的索引名冲突。
	if _, err := tx.Exec(`DROP INDEX IF EXISTS idx_plugin_sync_entries_plugin_feed`); err != nil {
		return fmt.Errorf("drop old sync_entries feed index: %w", err)
	}
	if _, err := tx.Exec(`DROP INDEX IF EXISTS idx_plugin_sync_entries_plugin_entry`); err != nil {
		return fmt.Errorf("drop old sync_entries entry index: %w", err)
	}
	if _, err := tx.Exec(`DROP TABLE plugin_sync_entries`); err != nil {
		return fmt.Errorf("drop old sync_entries table: %w", err)
	}
	if _, err := tx.Exec(`ALTER TABLE plugin_sync_entries_new RENAME TO plugin_sync_entries`); err != nil {
		return fmt.Errorf("rename sync_entries_new: %w", err)
	}
	if _, err := tx.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_sync_entries_plugin_feed ON plugin_sync_entries(plugin_id, feed_id)`); err != nil {
		return fmt.Errorf("recreate sync_entries feed index: %w", err)
	}
	if _, err := tx.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_sync_entries_plugin_entry ON plugin_sync_entries(plugin_id, entry_id)`); err != nil {
		return fmt.Errorf("recreate sync_entries entry index: %w", err)
	}
	// 一次性清空游标：让下次同步做首轮全量拉取，补建历史被唯一约束跳过的重复 key 映射并自愈。
	// 仅在本次真正重建表的分支执行；已迁移库重复 Migrate/重启不会再清空游标。
	if _, err := tx.Exec(`UPDATE plugin_sync_state SET cursor = ''`); err != nil {
		return fmt.Errorf("reset sync state cursor: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit sync entries multi-alias migration: %w", err)
	}
	return nil
}

// migrateOutboxSplitKind 重建 plugin_sync_outbox：新增 kind 维度列与三元组主键。
// 已有行按 action 归 kind（read/unread→status，star/unstar→star）；检测到 kind 列已存在直接跳过。
func migrateOutboxSplitKind(db *sql.DB) error {
	rows, err := db.Query(`SELECT name FROM pragma_table_info('plugin_sync_outbox')`)
	if err != nil {
		return fmt.Errorf("inspect outbox columns: %w", err)
	}
	hasKind := false
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			rows.Close()
			return fmt.Errorf("scan outbox column: %w", err)
		}
		if name == "kind" {
			hasKind = true
		}
	}
	rows.Close()
	if hasKind {
		return nil
	}

	tx, err := db.Begin()
	if err != nil {
		return fmt.Errorf("begin outbox kind migration: %w", err)
	}
	defer tx.Rollback()

	if _, err := tx.Exec(`
		CREATE TABLE plugin_sync_outbox_new (
			plugin_id  TEXT NOT NULL,
			entry_id   INTEGER NOT NULL,
			kind       TEXT NOT NULL,
			action     TEXT NOT NULL,
			created_at TEXT NOT NULL,
			updated_at TEXT NOT NULL,
			attempts   INTEGER NOT NULL DEFAULT 0,
			last_error TEXT NOT NULL DEFAULT '',
			PRIMARY KEY (plugin_id, entry_id, kind),
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create outbox_new table: %w", err)
	}
	if _, err := tx.Exec(`
		INSERT INTO plugin_sync_outbox_new (plugin_id, entry_id, kind, action, created_at, updated_at, attempts, last_error)
		SELECT plugin_id, entry_id,
			CASE WHEN action IN ('star', 'unstar') THEN 'star' ELSE 'status' END,
			action, created_at, updated_at, attempts, last_error
		FROM plugin_sync_outbox
	`); err != nil {
		return fmt.Errorf("copy outbox rows: %w", err)
	}
	// 旧表删除时其索引一并移除；先显式 DROP 旧索引，避免重建后的索引名冲突。
	if _, err := tx.Exec(`DROP INDEX IF EXISTS idx_plugin_sync_outbox_plugin`); err != nil {
		return fmt.Errorf("drop old outbox index: %w", err)
	}
	if _, err := tx.Exec(`DROP TABLE plugin_sync_outbox`); err != nil {
		return fmt.Errorf("drop old outbox table: %w", err)
	}
	if _, err := tx.Exec(`ALTER TABLE plugin_sync_outbox_new RENAME TO plugin_sync_outbox`); err != nil {
		return fmt.Errorf("rename outbox_new: %w", err)
	}
	if _, err := tx.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_sync_outbox_plugin ON plugin_sync_outbox(plugin_id)`); err != nil {
		return fmt.Errorf("recreate outbox index: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit outbox kind migration: %w", err)
	}
	return nil
}

// migrateLegacyBilibiliSeasonScopes 把旧版「收藏夹内合集」的 4 段范围键
// season:<folderID>:<seasonID>:<ownerMid> 归一并到规范键 season:<ownerMid>:<seasonID>，
// 与「收藏的合集」共享同一条范围，避免同一合集重复入库。幂等。
func migrateLegacyBilibiliSeasonScopes(db *sql.DB) error {
	rows, err := db.Query(`SELECT id, scope_key, account_key, external_key FROM favorite_scopes WHERE kind = 'bilibili_season' AND external_key LIKE 'season:%'`)
	if err != nil {
		return fmt.Errorf("select legacy bilibili season scopes: %w", err)
	}
	type legacyScope struct {
		id         int64
		scopeKey   string
		accountKey string
		external   string
	}
	var pending []legacyScope
	for rows.Next() {
		var row legacyScope
		if err := rows.Scan(&row.id, &row.scopeKey, &row.accountKey, &row.external); err != nil {
			rows.Close()
			return fmt.Errorf("scan legacy bilibili season scope: %w", err)
		}
		parts := strings.Split(row.external, ":")
		if len(parts) != 4 || parts[0] != "season" {
			continue
		}
		if _, err := strconv.ParseInt(parts[1], 10, 64); err != nil {
			continue
		}
		if _, err := strconv.ParseInt(parts[2], 10, 64); err != nil {
			continue
		}
		if _, err := strconv.ParseInt(parts[3], 10, 64); err != nil {
			continue
		}
		pending = append(pending, row)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return fmt.Errorf("iterate legacy bilibili season scopes: %w", err)
	}
	rows.Close()
	for _, row := range pending {
		parts := strings.Split(row.external, ":")
		// 旧键 season:<folderID>:<seasonID>:<ownerMid> → 规范键 season:<ownerMid>:<seasonID>
		canonicalExternal := fmt.Sprintf("season:%s:%s", parts[3], parts[2])
		canonicalKey := row.accountKey + "|bilibili_season|" + canonicalExternal
		if canonicalKey == row.scopeKey {
			continue
		}
		var existingID int64
		err := db.QueryRow(`SELECT id FROM favorite_scopes WHERE scope_key = ?`, canonicalKey).Scan(&existingID)
		switch err {
		case nil:
			if _, err := db.Exec(`
				INSERT OR IGNORE INTO favorite_scope_items (favorite_id, scope_key, source, created_at)
				SELECT favorite_id, ?, source, created_at FROM favorite_scope_items WHERE scope_key = ?
			`, canonicalKey, row.scopeKey); err != nil {
				return fmt.Errorf("merge legacy season scope links: %w", err)
			}
			if _, err := db.Exec(`DELETE FROM favorite_scope_items WHERE scope_key = ?`, row.scopeKey); err != nil {
				return fmt.Errorf("delete legacy season scope links: %w", err)
			}
			if _, err := db.Exec(`UPDATE favorites SET scope_key = ? WHERE scope_key = ?`, canonicalKey, row.scopeKey); err != nil {
				return fmt.Errorf("update legacy season favorite scope: %w", err)
			}
			if _, err := db.Exec(`DELETE FROM favorite_scopes WHERE id = ?`, row.id); err != nil {
				return fmt.Errorf("delete duplicate legacy season scope: %w", err)
			}
		case sql.ErrNoRows:
			if _, err := db.Exec(`
				INSERT OR IGNORE INTO favorite_scope_items (favorite_id, scope_key, source, created_at)
				SELECT favorite_id, ?, source, created_at FROM favorite_scope_items WHERE scope_key = ?
			`, canonicalKey, row.scopeKey); err != nil {
				return fmt.Errorf("move legacy season scope links: %w", err)
			}
			if _, err := db.Exec(`DELETE FROM favorite_scope_items WHERE scope_key = ?`, row.scopeKey); err != nil {
				return fmt.Errorf("delete moved legacy season scope links: %w", err)
			}
			if _, err := db.Exec(`UPDATE favorites SET scope_key = ? WHERE scope_key = ?`, canonicalKey, row.scopeKey); err != nil {
				return fmt.Errorf("move legacy season favorite scope: %w", err)
			}
			if _, err := db.Exec(`UPDATE favorite_scopes SET scope_key = ?, external_key = ? WHERE id = ?`, canonicalKey, canonicalExternal, row.id); err != nil {
				return fmt.Errorf("rename legacy season scope: %w", err)
			}
		default:
			return fmt.Errorf("lookup canonical season scope: %w", err)
		}
	}
	return nil
}

// migrateLegacyBilibiliSeasonItemIDs 把旧版收藏夹内合集条目 ID
// <folderID>:season:<seasonID>:<aid|bvid> 规范成 season:<seasonID>:<aid|bvid>，
// 与「收藏的合集」使用同一 ID；与规范条目重复时合并账号/范围归属后删除旧行。幂等。
func migrateLegacyBilibiliSeasonItemIDs(db *sql.DB) error {
	rows, err := db.Query(`SELECT id, source_item_id FROM favorites WHERE source = 'bilibili' AND source_item_id LIKE '%:season:%' AND source_item_id NOT LIKE 'season:%'`)
	if err != nil {
		return fmt.Errorf("select legacy bilibili season items: %w", err)
	}
	type legacyItem struct {
		id        int64
		itemID    string
		canonical string
	}
	var pending []legacyItem
	for rows.Next() {
		var row legacyItem
		if err := rows.Scan(&row.id, &row.itemID); err != nil {
			rows.Close()
			return fmt.Errorf("scan legacy bilibili season item: %w", err)
		}
		idx := strings.Index(row.itemID, ":season:")
		if idx <= 0 {
			continue
		}
		if _, err := strconv.ParseInt(row.itemID[:idx], 10, 64); err != nil {
			continue
		}
		row.canonical = row.itemID[idx+1:]
		pending = append(pending, row)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return fmt.Errorf("iterate legacy bilibili season items: %w", err)
	}
	rows.Close()
	for _, row := range pending {
		var existingID int64
		err := db.QueryRow(`SELECT id FROM favorites WHERE source = 'bilibili' AND source_item_id = ?`, row.canonical).Scan(&existingID)
		switch err {
		case nil:
			if _, err := db.Exec(`
				INSERT OR IGNORE INTO favorite_accounts (favorite_id, account_key, source, created_at)
				SELECT ?, account_key, source, created_at FROM favorite_accounts WHERE favorite_id = ?
			`, existingID, row.id); err != nil {
				return fmt.Errorf("merge legacy season item account links: %w", err)
			}
			if _, err := db.Exec(`
				INSERT OR IGNORE INTO favorite_scope_items (favorite_id, scope_key, source, created_at)
				SELECT ?, scope_key, source, created_at FROM favorite_scope_items WHERE favorite_id = ?
			`, existingID, row.id); err != nil {
				return fmt.Errorf("merge legacy season item scope links: %w", err)
			}
			if _, err := db.Exec(`DELETE FROM favorite_accounts WHERE favorite_id = ?`, row.id); err != nil {
				return fmt.Errorf("delete legacy season item account links: %w", err)
			}
			if _, err := db.Exec(`DELETE FROM favorite_scope_items WHERE favorite_id = ?`, row.id); err != nil {
				return fmt.Errorf("delete legacy season item scope links: %w", err)
			}
			if _, err := db.Exec(`DELETE FROM favorites WHERE id = ?`, row.id); err != nil {
				return fmt.Errorf("delete duplicate legacy season item: %w", err)
			}
		case sql.ErrNoRows:
			if _, err := db.Exec(`UPDATE favorites SET source_item_id = ? WHERE id = ?`, row.canonical, row.id); err != nil {
				return fmt.Errorf("canonicalize legacy season item id: %w", err)
			}
		default:
			return fmt.Errorf("lookup canonical season item: %w", err)
		}
	}
	return nil
}

// backfillFavoriteKinds 给历史收藏（kind_source = auto）补自动分类；幂等，手动标注不动。
func backfillFavoriteKinds(db *sql.DB) error {
	rows, err := db.Query(`SELECT id, source, url, title, summary FROM favorites WHERE kind_source = 'auto'`)
	if err != nil {
		return fmt.Errorf("select favorites for kind backfill: %w", err)
	}
	type row struct {
		id                          int64
		source, url, title, summary string
	}
	var pending []row
	for rows.Next() {
		var r row
		if err := rows.Scan(&r.id, &r.source, &r.url, &r.title, &r.summary); err != nil {
			rows.Close()
			return fmt.Errorf("scan favorite for kind backfill: %w", err)
		}
		pending = append(pending, r)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return fmt.Errorf("iterate favorites for kind backfill: %w", err)
	}
	rows.Close()
	for _, r := range pending {
		kind := model.ClassifyFavoriteKind(r.source, r.url, r.title, r.summary)
		if _, err := db.Exec(`UPDATE favorites SET kind = ? WHERE id = ? AND kind_source = 'auto'`, kind, r.id); err != nil {
			return fmt.Errorf("backfill favorite %d kind: %w", r.id, err)
		}
	}
	return nil
}

// migratePodcastTranscriptsToVariants 把迁移 54 的「每集一行」字幕表升级为
// 主键 (entry_id, source) 的双版本表；已是新结构时直接跳过，可重复执行。
func migratePodcastTranscriptsToVariants(db *sql.DB) error {
	rows, err := db.Query(`SELECT name, pk FROM pragma_table_info('podcast_transcripts')`)
	if err != nil {
		return fmt.Errorf("inspect podcast_transcripts schema: %w", err)
	}
	defer rows.Close()
	hasSourcePK := false
	tableExists := false
	for rows.Next() {
		var name string
		var pk int
		if err := rows.Scan(&name, &pk); err != nil {
			return fmt.Errorf("scan podcast_transcripts schema: %w", err)
		}
		tableExists = true
		if name == "source" && pk > 0 {
			hasSourcePK = true
		}
	}
	if err := rows.Err(); err != nil {
		return err
	}
	if !tableExists || hasSourcePK {
		return nil
	}

	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	if _, err := tx.Exec(`DROP TABLE IF EXISTS podcast_transcripts_migrating`); err != nil {
		return err
	}
	if _, err := tx.Exec(`
		CREATE TABLE podcast_transcripts_migrating (
			entry_id INTEGER NOT NULL,
			source TEXT NOT NULL DEFAULT 'feed',
			format TEXT NOT NULL DEFAULT '',
			language TEXT NOT NULL DEFAULT '',
			text TEXT NOT NULL DEFAULT '',
			segments TEXT NOT NULL DEFAULT '[]',
			model TEXT NOT NULL DEFAULT '',
			provider TEXT NOT NULL DEFAULT '',
			updated_at TEXT NOT NULL,
			PRIMARY KEY (entry_id, source),
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)
	`); err != nil {
		return fmt.Errorf("create podcast_transcripts_migrating table: %w", err)
	}
	if _, err := tx.Exec(`
		INSERT OR REPLACE INTO podcast_transcripts_migrating
			(entry_id, source, format, language, text, segments, model, provider, updated_at)
		SELECT entry_id,
		       CASE WHEN source IN ('feed', 'generated') THEN source ELSE 'feed' END,
		       format, language, text, segments, model, provider, updated_at
		FROM podcast_transcripts
	`); err != nil {
		return fmt.Errorf("copy podcast_transcripts rows: %w", err)
	}
	if _, err := tx.Exec(`DROP TABLE podcast_transcripts`); err != nil {
		return fmt.Errorf("drop old podcast_transcripts: %w", err)
	}
	if _, err := tx.Exec(`ALTER TABLE podcast_transcripts_migrating RENAME TO podcast_transcripts`); err != nil {
		return fmt.Errorf("rename podcast_transcripts_migrating: %w", err)
	}
	return tx.Commit()
}

// migrateAddSearchText 为 entries 增加 search_text 列（迁移 46），并回填缺失的历史行。
//
// 崩溃安全：把「列是否存在」与「是否需要回填」分开判断，不再「列存在就直接返回」。
//   - 列不存在 → ALTER 加列（SQLite 的 ALTER 原子生效）；
//   - 回填只挑「search_text 为空且源字段非空」的行，与「本次是否刚加列」无关。
//
// 这样若 ALTER 已提交、回填事务尚未提交时进程崩溃，下次启动仍会把空值补上；
// 已回填的行因 search_text 非空不会被重复处理，也就不会每次启动都全量重算。
func migrateAddSearchText(db *sql.DB) error {
	var count int
	if err := db.QueryRow(
		`SELECT COUNT(*) FROM pragma_table_info('entries') WHERE name = 'search_text'`,
	).Scan(&count); err != nil {
		return fmt.Errorf("check entries search_text column: %w", err)
	}
	if count == 0 {
		if _, err := db.Exec(`ALTER TABLE entries ADD COLUMN search_text TEXT NOT NULL DEFAULT ''`); err != nil {
			return fmt.Errorf("add entries search_text column: %w", err)
		}
	}

	return backfillMissingSearchText(db)
}

// backfillMissingSearchText 只回填 search_text 仍为空、但至少有一个非空源字段的行。
// 幂等：回填后 search_text 非空，不会被再次选中；源字段全空的行本就没有可检索文本，跳过。
func backfillMissingSearchText(db *sql.DB) error {
	type backfillRow struct {
		id       int64
		title    string
		content  string
		readable string
		author   string
		url      string
	}

	rows, err := db.Query(`
		SELECT id,
		       COALESCE(title, ''),
		       COALESCE(content, ''),
		       COALESCE(readable_content, ''),
		       COALESCE(author, ''),
		       COALESCE(url, '')
		FROM entries
		WHERE search_text = ''
		  AND (
		    COALESCE(title, '') <> ''
		    OR COALESCE(content, '') <> ''
		    OR COALESCE(readable_content, '') <> ''
		    OR COALESCE(author, '') <> ''
		    OR COALESCE(url, '') <> ''
		  )`)
	if err != nil {
		return fmt.Errorf("select entries for search_text backfill: %w", err)
	}

	var pending []backfillRow
	for rows.Next() {
		var r backfillRow
		if err := rows.Scan(&r.id, &r.title, &r.content, &r.readable, &r.author, &r.url); err != nil {
			rows.Close()
			return fmt.Errorf("scan entry for search_text backfill: %w", err)
		}
		pending = append(pending, r)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return fmt.Errorf("iterate entries for search_text backfill: %w", err)
	}
	rows.Close()

	if len(pending) == 0 {
		return nil
	}

	tx, err := db.Begin()
	if err != nil {
		return fmt.Errorf("begin search_text backfill: %w", err)
	}
	defer tx.Rollback()

	stmt, err := tx.Prepare(`UPDATE entries SET search_text = ? WHERE id = ?`)
	if err != nil {
		return fmt.Errorf("prepare search_text backfill: %w", err)
	}
	defer stmt.Close()

	for _, r := range pending {
		searchText := textutil.BuildSearchText(r.title, r.content, r.readable, r.author, r.url)
		if _, err := stmt.Exec(searchText, r.id); err != nil {
			return fmt.Errorf("update search_text for entry %d: %w", r.id, err)
		}
	}

	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit search_text backfill: %w", err)
	}
	return nil
}

// backfillPluginInstallSource 迁移 48：给存量「官方七件套」补 plugin.<id>.source=official。
//
// 只给契约 v2 之前随官方市场发行的 7 个官方插件兜底；其余（用户自己上传/本地装的）
// 一律不写，交给 tierForSource 按 source 为空判定为 local，避免本地插件被误标成「官方」。
func backfillPluginInstallSource(db *sql.DB) error {
	now := time.Now().UTC().Format(time.RFC3339)
	_, err := db.Exec(`
		INSERT INTO settings (key, value, updated_at)
		SELECT 'plugin.' || p.id || '.source', 'official', ?
		FROM plugins p
		WHERE p.id IN ('bark','rsshub','bilicomments','youtubecomments','zhihucomments','githubavatar','wechatread')
		  AND NOT EXISTS (
			SELECT 1 FROM settings s WHERE s.key = 'plugin.' || p.id || '.source'
		)
	`, now)
	if err != nil {
		return fmt.Errorf("backfill plugin install source: %w", err)
	}
	return nil
}

// migratePluginCookiesToSiteCredentials 迁移 47：把老版本按插件 id 存的站点 Cookie
// 复制到 site.<site>.<field>（跨插件共享），幂等且保留旧键。
func migratePluginCookiesToSiteCredentials(db *sql.DB) error {
	pairs := [][2]string{
		{"plugin.bilicomments.bili_cookie", "site.bilibili.cookie"},
		{"plugin.zhihucomments.zhihu_cookie", "site.zhihu.cookie"},
	}
	tx, err := db.Begin()
	if err != nil {
		return fmt.Errorf("begin site credential migration: %w", err)
	}
	defer tx.Rollback()
	now := time.Now().UTC().Format(time.RFC3339)
	for _, pair := range pairs {
		oldKey, newKey := pair[0], pair[1]
		if _, err := tx.Exec(`
			INSERT INTO settings (key, value, updated_at)
			SELECT ?, value, ?
			FROM settings
			WHERE key = ? AND value <> '' AND value <> ?
			ON CONFLICT(key) DO NOTHING
		`, newKey, now, oldKey, "••••••••"); err != nil {
			return fmt.Errorf("migrate %s to %s: %w", oldKey, newKey, err)
		}
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit site credential migration: %w", err)
	}
	return nil
}

// migrateAppearanceAddVideo 把 "video" 追加进已保存的 appearance.content_types（迁移 42）。
// 没存过该键（新装用户）不用管：GetAppearanceSettings 的默认值已含 video。
func migrateAppearanceAddVideo(db *sql.DB) error {
	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS schema_migrations (
		version    INTEGER PRIMARY KEY,
		applied_at TEXT NOT NULL
	)`); err != nil {
		return fmt.Errorf("create schema_migrations: %w", err)
	}

	var applied int
	if err := db.QueryRow(`SELECT COUNT(*) FROM schema_migrations WHERE version = 42`).Scan(&applied); err != nil {
		return fmt.Errorf("check appearance video migration: %w", err)
	}
	if applied > 0 {
		return nil
	}

	tx, err := db.Begin()
	if err != nil {
		return fmt.Errorf("begin appearance video migration: %w", err)
	}
	defer tx.Rollback()

	var raw string
	err = tx.QueryRow(`SELECT value FROM settings WHERE key = 'appearance.content_types'`).Scan(&raw)
	if err != nil && err != sql.ErrNoRows {
		return fmt.Errorf("read appearance content types: %w", err)
	}
	if err == nil && raw != "" {
		var list []string
		if json.Unmarshal([]byte(raw), &list) == nil {
			has := false
			for _, v := range list {
				if v == "video" {
					has = true
					break
				}
			}
			if !has {
				// 按默认顺序 (article, social, picture, video, notification) 插入：
				// 放在 notification 前，避免老用户和新用户的侧栏顺序不一致。
				ordered := make([]string, 0, len(list)+1)
				inserted := false
				for _, v := range list {
					if !inserted && v == "notification" {
						ordered = append(ordered, "video")
						inserted = true
					}
					ordered = append(ordered, v)
				}
				if !inserted {
					ordered = append(ordered, "video")
				}
				list = ordered
				payload, marshalErr := json.Marshal(list)
				if marshalErr != nil {
					return fmt.Errorf("marshal appearance content types: %w", marshalErr)
				}
				if _, err := tx.Exec(
					`UPDATE settings SET value = ?, updated_at = ? WHERE key = 'appearance.content_types'`,
					string(payload), time.Now().UTC().Format(time.RFC3339),
				); err != nil {
					return fmt.Errorf("update appearance content types: %w", err)
				}
			}
		}
	}

	if _, err := tx.Exec(
		`INSERT OR IGNORE INTO schema_migrations (version, applied_at) VALUES (42, ?)`,
		time.Now().UTC().Format(time.RFC3339),
	); err != nil {
		return fmt.Errorf("record appearance video migration: %w", err)
	}

	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit appearance video migration: %w", err)
	}
	return nil
}

// migrateSortOrderBackfill 按迁移前的视觉顺序回填 folders / feeds 的 sort_order（迁移 40）。
//
// 迁移前：folders 列表 `ORDER BY name`、feeds 列表 `ORDER BY title`。为了升级后侧栏顺序
// 与升级前一致，这里用窗口函数按「当前分组 + 当前排序」生成 0..n-1 的序号：
//   - folders 按 parent_id 分区、分区内按 name（再按 id 兜底保证唯一稳定）；
//   - feeds 按 folder_id 分区、分区内按 title（再按 id 兜底）。
//
// COALESCE(parent_id, -1) / COALESCE(folder_id, -1)：把「根目录 / 未归类」（NULL）也当成
// 一个分区，而不是被 NULL 拆散，从而保持这些条目原本按名字排的相对顺序。
//
// 只回填一次：用户之后拖出来的顺序不能被下次启动的回填覆盖，用 schema_migrations 记版本 40。
func migrateSortOrderBackfill(db *sql.DB) error {
	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS schema_migrations (
		version    INTEGER PRIMARY KEY,
		applied_at TEXT NOT NULL
	)`); err != nil {
		return fmt.Errorf("create schema_migrations: %w", err)
	}

	var applied int
	if err := db.QueryRow(`SELECT COUNT(*) FROM schema_migrations WHERE version = 40`).Scan(&applied); err != nil {
		return fmt.Errorf("check sort_order migration: %w", err)
	}
	if applied > 0 {
		return nil
	}

	tx, err := db.Begin()
	if err != nil {
		return fmt.Errorf("begin sort_order migration: %w", err)
	}
	defer tx.Rollback()

	if _, err := tx.Exec(`
		UPDATE folders
		SET sort_order = ranked.rn
		FROM (
			SELECT id AS rid,
			       ROW_NUMBER() OVER (
			           PARTITION BY COALESCE(parent_id, -1)
			           ORDER BY name, id
			       ) - 1 AS rn
			FROM folders
		) AS ranked
		WHERE folders.id = ranked.rid
	`); err != nil {
		return fmt.Errorf("backfill folder sort_order: %w", err)
	}

	if _, err := tx.Exec(`
		UPDATE feeds
		SET sort_order = ranked.rn
		FROM (
			SELECT id AS rid,
			       ROW_NUMBER() OVER (
			           PARTITION BY COALESCE(folder_id, -1)
			           ORDER BY title, id
			       ) - 1 AS rn
			FROM feeds
		) AS ranked
		WHERE feeds.id = ranked.rid
	`); err != nil {
		return fmt.Errorf("backfill feed sort_order: %w", err)
	}

	if _, err := tx.Exec(`INSERT INTO schema_migrations (version, applied_at) VALUES (40, ?)`,
		time.Now().UTC().Format(time.RFC3339)); err != nil {
		return fmt.Errorf("mark sort_order migration: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit sort_order migration: %w", err)
	}
	return nil
}

// migrateRemoveDemoPlugin 清掉 Demo 样板插件的残留（迁移 35），只执行一次。
// 其余迁移都是幂等的结构变更，但这条是删数据：如果每次启动都跑，会把用户后来装的
// 外部插件 id="demo" 的设置与数据一起抹掉。用 schema_migrations 记版本，跑过就跳过。
func migrateRemoveDemoPlugin(db *sql.DB) error {
	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS schema_migrations (
		version    INTEGER PRIMARY KEY,
		applied_at TEXT NOT NULL
	)`); err != nil {
		return fmt.Errorf("create schema_migrations: %w", err)
	}

	var applied int
	if err := db.QueryRow(`SELECT COUNT(*) FROM schema_migrations WHERE version = 35`).Scan(&applied); err != nil {
		return fmt.Errorf("check demo plugin migration: %w", err)
	}
	if applied > 0 {
		return nil
	}

	tx, err := db.Begin()
	if err != nil {
		return fmt.Errorf("begin demo plugin migration: %w", err)
	}
	defer tx.Rollback()
	for _, stmt := range []string{
		`DELETE FROM plugin_data WHERE plugin_id = 'demo'`,
		`DELETE FROM settings WHERE key LIKE 'plugin.demo.%'`,
		`DELETE FROM plugins WHERE id = 'demo'`,
	} {
		if _, err := tx.Exec(stmt); err != nil {
			return fmt.Errorf("remove demo plugin residue: %w", err)
		}
	}
	if _, err := tx.Exec(`INSERT INTO schema_migrations (version, applied_at) VALUES (35, ?)`,
		time.Now().UTC().Format(time.RFC3339)); err != nil {
		return fmt.Errorf("mark demo plugin migration: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit demo plugin migration: %w", err)
	}
	return nil
}

// migratePluginData 建插件专属数据表（迁移 34）。
// 建表 + 索引都是 IF NOT EXISTS，重跑幂等（已有数据一个字节不动）。
func migratePluginData(db *sql.DB) error {
	if _, err := db.Exec(`
		CREATE TABLE IF NOT EXISTS plugin_data (
			plugin_id  TEXT NOT NULL,
			collection TEXT NOT NULL,
			key        TEXT NOT NULL,
			value      TEXT NOT NULL,
			updated_at INTEGER NOT NULL,
			PRIMARY KEY (plugin_id, collection, key)
		)
	`); err != nil {
		return fmt.Errorf("create plugin_data table: %w", err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_data_collection ON plugin_data (plugin_id, collection)`); err != nil {
		return fmt.Errorf("create idx_plugin_data_collection: %w", err)
	}
	return nil
}

// migratePluginDataEntryScope 幂等地给 plugin_data 补条目维度（迁移 79）。
// 旧库：补 entry_id 列（默认 0，旧数据全部落在插件级），再把主键重建为
// (plugin_id, collection, entry_id, key)；新库同样经过这段，结构一次到位。
func migratePluginDataEntryScope(db *sql.DB) error {
	if err := addColumnIfMissing(db, "plugin_data", "entry_id",
		`ALTER TABLE plugin_data ADD COLUMN entry_id INTEGER NOT NULL DEFAULT 0`); err != nil {
		return err
	}
	// entry_id 已经在主键里（pragma pk 标记 > 0）⇒ 表重建过了，直接跳过。
	var pkFlag int
	if err := db.QueryRow(`SELECT pk FROM pragma_table_info('plugin_data') WHERE name = 'entry_id'`).
		Scan(&pkFlag); err != nil {
		return fmt.Errorf("inspect plugin_data.entry_id primary key: %w", err)
	}
	if pkFlag > 0 {
		return nil
	}

	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

	if _, err := tx.Exec(`
		CREATE TABLE plugin_data__entry_scope (
			plugin_id  TEXT NOT NULL,
			collection TEXT NOT NULL,
			entry_id   INTEGER NOT NULL DEFAULT 0,
			key        TEXT NOT NULL,
			value      TEXT NOT NULL,
			updated_at INTEGER NOT NULL,
			PRIMARY KEY (plugin_id, collection, entry_id, key)
		)`); err != nil {
		return fmt.Errorf("create plugin_data entry_scope table: %w", err)
	}
	if _, err := tx.Exec(`
		INSERT INTO plugin_data__entry_scope
		SELECT plugin_id, collection, entry_id, key, value, updated_at FROM plugin_data`); err != nil {
		return fmt.Errorf("copy plugin_data rows to entry_scope table: %w", err)
	}
	if _, err := tx.Exec(`DROP TABLE plugin_data`); err != nil {
		return fmt.Errorf("drop old plugin_data table: %w", err)
	}
	if _, err := tx.Exec(`ALTER TABLE plugin_data__entry_scope RENAME TO plugin_data`); err != nil {
		return fmt.Errorf("rename entry_scope table to plugin_data: %w", err)
	}
	if _, err := tx.Exec(`CREATE INDEX IF NOT EXISTS idx_plugin_data_collection ON plugin_data (plugin_id, collection, entry_id)`); err != nil {
		return fmt.Errorf("recreate plugin_data collection index: %w", err)
	}
	return tx.Commit()
}

// migrateRSSHubToPluginSettings 把本体通用设置里的 RSSHub 实例配置复制到插件键（迁移 33）。
// 只补不覆盖：插件键已有值（用户在新界面里改过）就一个字不动 —— 与迁移 32 的
// 「老键每次启动回写」不同，这里 DO NOTHING。
func migrateRSSHubToPluginSettings(db *sql.DB) error {
	copies := []struct{ from, to string }{
		{"general.rsshub_base_url", "plugin.rsshub.base_url"},
		{"general.rsshub_access_key", "plugin.rsshub.access_key"},
	}
	now := time.Now().UTC().Format(time.RFC3339)
	for _, c := range copies {
		var oldValue string
		if err := db.QueryRow(`SELECT value FROM settings WHERE key = ?`, c.from).Scan(&oldValue); err != nil {
			continue // 没配过：不写空键
		}
		if strings.TrimSpace(oldValue) == "" {
			continue
		}
		if _, err := db.Exec(`
			INSERT INTO settings (key, value, updated_at) VALUES (?, ?, ?)
			ON CONFLICT(key) DO NOTHING
		`, c.to, oldValue, now); err != nil {
			return fmt.Errorf("copy %s: %w", c.from, err)
		}
	}
	return nil
}

// migrateNotifyToBarkPlugin 把本体「推送」动作改写成 bark 插件引用（迁移 32）。
func migrateNotifyToBarkPlugin(db *sql.DB) error {
	var oldURL string
	if err := db.QueryRow(`SELECT value FROM settings WHERE key = 'notify.bark_url'`).Scan(&oldURL); err == nil {
		oldURL = strings.TrimSpace(oldURL)
	}
	if oldURL != "" {
		now := time.Now().UTC().Format(time.RFC3339)
		if _, err := db.Exec(`
			INSERT INTO settings (key, value, updated_at) VALUES ('plugin.bark.url', ?, ?)
			ON CONFLICT(key) DO NOTHING
		`, oldURL, now); err != nil {
			return fmt.Errorf("copy notify.bark_url: %w", err)
		}
	}

	rows, err := db.Query(`SELECT id, actions FROM filters`)
	if err != nil {
		return fmt.Errorf("load filters: %w", err)
	}
	type rewrite struct {
		id      int64
		actions string
	}
	var pending []rewrite
	for rows.Next() {
		var item rewrite
		if err := rows.Scan(&item.id, &item.actions); err != nil {
			rows.Close()
			return err
		}
		var legacy struct {
			model.FilterActions
			// 55-13：notify / notifyUrl 已从本体模型删除，但迁移必须还能读懂老库里的这两个键
			Notify    bool   `json:"notify"`
			NotifyURL string `json:"notifyUrl"`
		}
		if err := json.Unmarshal([]byte(item.actions), &legacy); err != nil {
			continue // 老数据解析不了：不动它
		}
		if !legacy.Notify {
			continue
		}
		// 已经迁过（幂等）：pluginActions 里已有 bark.notify 就不再叠
		migrated := false
		for _, ref := range legacy.PluginActions {
			// 历史迁移：早期 bark 内置动作的唯一 id 就是 "bark"，这里只做旧数据整形，保留。
			if ref.Plugin == "bark" && ref.Action == "notify" {
				migrated = true
			}
		}
		if migrated {
			continue
		}
		// 先保留整份原始 JSON 对象，再叠上规范化后的模型字段：
		// 老库若还有模型不认识的键（其它工具写的标记等），不能在迁移里被静默丢掉。
		var raw map[string]json.RawMessage
		if err := json.Unmarshal([]byte(item.actions), &raw); err != nil {
			continue
		}
		url := legacy.NotifyURL
		actions := legacy.FilterActions
		actions.PluginActions = append(actions.PluginActions, model.PluginActionRef{
			Plugin: "bark", Action: "notify", Config: map[string]string{"url": url},
		})
		canonical, err := json.Marshal(actions)
		if err != nil {
			continue
		}
		var merged map[string]json.RawMessage
		if err := json.Unmarshal(canonical, &merged); err != nil {
			continue
		}
		for key, value := range raw {
			if _, known := merged[key]; !known {
				merged[key] = value
			}
		}
		delete(merged, "notify")
		delete(merged, "notifyUrl")
		updated, err := json.Marshal(merged)
		if err != nil {
			continue
		}
		pending = append(pending, rewrite{id: item.id, actions: string(updated)})
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return err
	}
	rows.Close()

	for _, item := range pending {
		if _, err := db.Exec(`UPDATE filters SET actions = ? WHERE id = ?`, item.actions, item.id); err != nil {
			return fmt.Errorf("rewrite filter %d actions: %w", item.id, err)
		}
	}
	return nil
}

// addColumnIfMissing 幂等地加列（pragma_table_info 守卫），用于增量迁移。
func addColumnIfMissing(db *sql.DB, table string, column string, statement string) error {
	var count int
	if err := db.QueryRow(`
		SELECT COUNT(*) FROM pragma_table_info(?) WHERE name = ?
	`, table, column).Scan(&count); err != nil {
		return fmt.Errorf("check %s %s column: %w", table, column, err)
	}
	if count > 0 {
		return nil
	}
	if _, err := db.Exec(statement); err != nil {
		return fmt.Errorf("add %s %s column: %w", table, column, err)
	}
	return nil
}

type dedupeEntry struct {
	id        int64
	feedID    int64
	url       string
	title     string
	content   string
	read      int
	starred   int
	updatedAt time.Time
}

type dedupeGroup struct {
	keep       dedupeEntry
	hasKeep    bool
	readMax    int
	starredMax int
	duplicate  []int64
}

func migrateEntryHashDeduplication(db *sql.DB) error {
	var hashIndexCount int
	if err := db.QueryRow(
		`SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = 'idx_entries_feed_hash'`,
	).Scan(&hashIndexCount); err != nil {
		return fmt.Errorf("check idx_entries_feed_hash: %w", err)
	}
	if hashIndexCount > 0 {
		return nil
	}

	exists, err := hasColumn(db, "entries", "hash")
	if err != nil {
		return fmt.Errorf("check hash column: %w", err)
	}
	if !exists {
		if _, err := db.Exec(`ALTER TABLE entries ADD COLUMN hash TEXT NOT NULL DEFAULT ''`); err != nil {
			return fmt.Errorf("add hash column: %w", err)
		}
	}

	tx, err := db.Begin()
	if err != nil {
		return fmt.Errorf("begin tx: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	if err := mergeHistoricalEntries(tx); err != nil {
		return err
	}
	if err := backfillEntryHash(tx); err != nil {
		return err
	}
	if err := ensureHashUniqueness(tx); err != nil {
		return err
	}
	if _, err := tx.Exec(`DROP INDEX IF EXISTS idx_entries_feed_url`); err != nil {
		return fmt.Errorf("drop idx_entries_feed_url: %w", err)
	}
	if _, err := tx.Exec(`CREATE UNIQUE INDEX IF NOT EXISTS idx_entries_feed_hash ON entries(feed_id, hash)`); err != nil {
		return fmt.Errorf("create idx_entries_feed_hash: %w", err)
	}

	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit tx: %w", err)
	}
	return nil
}

func hasColumn(db *sql.DB, table string, column string) (bool, error) {
	var count int
	if err := db.QueryRow(
		fmt.Sprintf(`SELECT COUNT(*) FROM pragma_table_info('%s') WHERE name = ?`, table),
		column,
	).Scan(&count); err != nil {
		return false, err
	}
	return count > 0, nil
}

func mergeHistoricalEntries(tx *sql.Tx) error {
	rows, err := tx.Query(`
		SELECT id, feed_id, url, title, content, read, starred, updated_at
		FROM entries
	`)
	if err != nil {
		return fmt.Errorf("query entries for merge: %w", err)
	}
	defer rows.Close()

	groups := make(map[string]*dedupeGroup)
	for rows.Next() {
		var (
			entry        dedupeEntry
			urlStr       sql.NullString
			titleStr     sql.NullString
			contentStr   sql.NullString
			updatedAtStr string
		)
		if err := rows.Scan(
			&entry.id,
			&entry.feedID,
			&urlStr,
			&titleStr,
			&contentStr,
			&entry.read,
			&entry.starred,
			&updatedAtStr,
		); err != nil {
			return fmt.Errorf("scan entry for merge: %w", err)
		}
		entry.url = strings.TrimSpace(urlStr.String)
		entry.title = strings.TrimSpace(titleStr.String)
		entry.content = strings.TrimSpace(contentStr.String)
		entry.updatedAt, _ = time.Parse(time.RFC3339, updatedAtStr)

		groupKey := fmt.Sprintf("%d|%s", entry.feedID, legacyMergeKey(entry))
		group, ok := groups[groupKey]
		if !ok {
			groups[groupKey] = &dedupeGroup{
				keep:       entry,
				hasKeep:    true,
				readMax:    entry.read,
				starredMax: entry.starred,
			}
			continue
		}

		if entry.read > group.readMax {
			group.readMax = entry.read
		}
		if entry.starred > group.starredMax {
			group.starredMax = entry.starred
		}

		if chooseAsKeep(entry, group.keep) {
			group.duplicate = append(group.duplicate, group.keep.id)
			group.keep = entry
		} else {
			group.duplicate = append(group.duplicate, entry.id)
		}
	}
	if err := rows.Err(); err != nil {
		return fmt.Errorf("iterate entries for merge: %w", err)
	}

	for _, group := range groups {
		if !group.hasKeep || len(group.duplicate) == 0 {
			continue
		}

		if group.keep.read != group.readMax || group.keep.starred != group.starredMax {
			if _, err := tx.Exec(
				`UPDATE entries SET read = ?, starred = ? WHERE id = ?`,
				group.readMax,
				group.starredMax,
				group.keep.id,
			); err != nil {
				return fmt.Errorf("update merged entry state: %w", err)
			}
		}

		for _, duplicateID := range group.duplicate {
			if err := moveEntryCaches(tx, duplicateID, group.keep.id); err != nil {
				return err
			}
		}

		if err := deleteEntriesByID(tx, group.duplicate); err != nil {
			return err
		}
	}

	return nil
}

func moveEntryCaches(tx *sql.Tx, fromID int64, toID int64) error {
	tables := []string{"ai_summaries", "ai_translations", "ai_list_translations"}
	for _, table := range tables {
		updateQuery := fmt.Sprintf(`UPDATE OR IGNORE %s SET entry_id = ? WHERE entry_id = ?`, table)
		if _, err := tx.Exec(updateQuery, toID, fromID); err != nil {
			return fmt.Errorf("update %s entry_id: %w", table, err)
		}

		deleteQuery := fmt.Sprintf(`DELETE FROM %s WHERE entry_id = ?`, table)
		if _, err := tx.Exec(deleteQuery, fromID); err != nil {
			return fmt.Errorf("delete %s duplicate rows: %w", table, err)
		}
	}
	return nil
}

func deleteEntriesByID(tx *sql.Tx, ids []int64) error {
	if len(ids) == 0 {
		return nil
	}

	// Keep each statement below SQLite variable limits.
	const batchSize = 500
	for start := 0; start < len(ids); start += batchSize {
		end := start + batchSize
		if end > len(ids) {
			end = len(ids)
		}

		chunk := ids[start:end]
		args := make([]interface{}, 0, len(chunk))
		placeholders := make([]string, 0, len(chunk))
		for _, id := range chunk {
			args = append(args, id)
			placeholders = append(placeholders, "?")
		}

		query := fmt.Sprintf(`DELETE FROM entries WHERE id IN (%s)`, strings.Join(placeholders, ","))
		if _, err := tx.Exec(query, args...); err != nil {
			return fmt.Errorf("delete duplicate entries: %w", err)
		}
	}
	return nil
}

func backfillEntryHash(tx *sql.Tx) error {
	rows, err := tx.Query(`SELECT id, url, title, content FROM entries WHERE hash = ''`)
	if err != nil {
		return fmt.Errorf("query entries for hash backfill: %w", err)
	}
	defer rows.Close()

	for rows.Next() {
		var (
			id       int64
			urlStr   sql.NullString
			titleStr sql.NullString
			bodyStr  sql.NullString
		)
		if err := rows.Scan(&id, &urlStr, &titleStr, &bodyStr); err != nil {
			return fmt.Errorf("scan entry for hash backfill: %w", err)
		}

		link := strings.TrimSpace(urlStr.String)
		title := strings.TrimSpace(titleStr.String)
		content := strings.TrimSpace(bodyStr.String)

		var hash string
		switch {
		case link != "":
			hash = hashHex(link)
		case title != "" || content != "":
			hash = hashHex(title + content)
		default:
			hash = hashHex(fmt.Sprintf("legacy-entry-id:%d", id))
		}

		if _, err := tx.Exec(`UPDATE entries SET hash = ? WHERE id = ?`, hash, id); err != nil {
			return fmt.Errorf("update entry hash: %w", err)
		}
	}

	if err := rows.Err(); err != nil {
		return fmt.Errorf("iterate entries for hash backfill: %w", err)
	}

	return nil
}

func ensureHashUniqueness(tx *sql.Tx) error {
	var duplicateGroups int
	if err := tx.QueryRow(`
		SELECT COUNT(*) FROM (
			SELECT feed_id, hash, COUNT(*) AS c
			FROM entries
			GROUP BY feed_id, hash
			HAVING c > 1
		)
	`).Scan(&duplicateGroups); err != nil {
		return fmt.Errorf("check hash uniqueness: %w", err)
	}
	if duplicateGroups > 0 {
		return fmt.Errorf("found %d duplicate (feed_id, hash) groups after merge", duplicateGroups)
	}
	return nil
}

func legacyMergeKey(entry dedupeEntry) string {
	if entry.url != "" {
		return "url:" + urlutil.StripFragment(entry.url)
	}
	if entry.title != "" || entry.content != "" {
		return "content:" + entry.title + "\n" + entry.content
	}
	return fmt.Sprintf("id:%d", entry.id)
}

func chooseAsKeep(candidate dedupeEntry, current dedupeEntry) bool {
	if candidate.updatedAt.After(current.updatedAt) {
		return true
	}
	if candidate.updatedAt.Equal(current.updatedAt) && candidate.id > current.id {
		return true
	}
	return false
}

func hashHex(input string) string {
	return hashutil.SHA256Hex(input)
}

func migrationMarkerSet(db *sql.DB, key string) bool {
	var count int
	if err := db.QueryRow(`SELECT COUNT(*) FROM settings WHERE key = ?`, key).Scan(&count); err != nil {
		return false
	}
	return count > 0
}

func setMigrationMarker(db *sql.DB, key string) error {
	now := time.Now().UTC().Format(time.RFC3339)
	_, err := db.Exec(`INSERT OR IGNORE INTO settings (key, value, updated_at) VALUES (?, ?, ?)`, key, "1", now)
	return err
}

// migrateR18MarkedToPlugin（Migration 94）把老库里 is_r18=1 的订阅 id 按升序迁出到 r18guard 插件的 plugin_data：
// 宿主从此不再读写 R18 专属标记，整卡模糊等装饰判定由插件接管。迁移只跑一次（marker 防重）；
// 目标数据行若已被插件自己改过，本迁移不覆盖。is_r18 列本身保留为 legacy 列，不再由后端读写。
func migrateR18MarkedToPlugin(db *sql.DB) error {
	const marker = "migration.r18_marked_to_r18guard"
	if migrationMarkerSet(db, marker) {
		return nil
	}

	rows, err := db.Query(`SELECT id FROM feeds WHERE is_r18 = 1 ORDER BY id ASC`)
	if err != nil {
		return fmt.Errorf("read r18 marked feeds: %w", err)
	}
	var ids []int64
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return fmt.Errorf("scan feed id: %w", err)
		}
		ids = append(ids, id)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return fmt.Errorf("iterate r18 marked feeds: %w", err)
	}

	if len(ids) > 0 {
		var existing int
		if err := db.QueryRow(
			`SELECT COUNT(*) FROM plugin_data WHERE plugin_id = 'r18guard' AND collection = 'feeds' AND entry_id = 0 AND key = 'marked'`,
		).Scan(&existing); err != nil {
			return fmt.Errorf("check existing plugin data: %w", err)
		}
		if existing == 0 {
			marked := make([]string, 0, len(ids))
			for _, id := range ids {
				marked = append(marked, strconv.FormatInt(id, 10))
			}
			payload, err := json.Marshal(marked)
			if err != nil {
				return fmt.Errorf("marshal r18 ids: %w", err)
			}
			_, err = db.Exec(
				`INSERT INTO plugin_data (plugin_id, collection, entry_id, key, value, updated_at) VALUES ('r18guard', 'feeds', 0, 'marked', ?, ?)`,
				string(payload), time.Now().Unix(),
			)
			if err != nil {
				return fmt.Errorf("write plugin data: %w", err)
			}
		}
	}

	return setMigrationMarker(db, marker)
}

func backfillCookieAccountID(cookie string) string {
	sum := sha1.Sum([]byte(cookie))
	return "ck_" + hex.EncodeToString(sum[:6])
}

// migrateBackfillFavoriteAccounts 给升级前的收藏补账号归属：按该来源当前配置的
// 第一个 Cookie 账号（或公开主页来源）建关联；只跑一次，后续由收藏同步精确刷新。
func migrateBackfillFavoriteAccounts(db *sql.DB) error {
	const marker = "migration.favorite_accounts_backfill"
	if migrationMarkerSet(db, marker) {
		return nil
	}
	settings := make(map[string]string)
	rows, err := db.Query(`SELECT key, value FROM settings WHERE key LIKE 'site.%' OR key IN ('favorites.public_accounts', 'plugin.bilicomments.bili_cookie', 'plugin.zhihucomments.zhihu_cookie')`)
	if err != nil {
		return fmt.Errorf("read settings for favorite account backfill: %w", err)
	}
	for rows.Next() {
		var key, value string
		if err := rows.Scan(&key, &value); err != nil {
			rows.Close()
			return fmt.Errorf("scan setting for favorite account backfill: %w", err)
		}
		settings[key] = value
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return err
	}
	rows.Close()

	sourceRows, err := db.Query(`SELECT DISTINCT source FROM favorites`)
	if err != nil {
		return fmt.Errorf("query favorite sources for account backfill: %w", err)
	}
	var sources []string
	for sourceRows.Next() {
		var source string
		if err := sourceRows.Scan(&source); err != nil {
			sourceRows.Close()
			return err
		}
		sources = append(sources, source)
	}
	if err := sourceRows.Err(); err != nil {
		sourceRows.Close()
		return err
	}
	sourceRows.Close()

	now := time.Now().UTC().Format(time.RFC3339)
	for _, source := range sources {
		accountKey := backfillFavoriteAccountKey(source, settings)
		if accountKey == "" {
			continue
		}
		if _, err := db.Exec(`
			INSERT OR IGNORE INTO favorite_accounts (favorite_id, account_key, source, created_at)
			SELECT id, ?, source, ? FROM favorites WHERE source = ?
		`, accountKey, now, source); err != nil {
			return fmt.Errorf("backfill favorite account links for %s: %w", source, err)
		}
	}
	return setMigrationMarker(db, marker)
}

func backfillFavoriteAccountKey(source string, settings map[string]string) string {
	type storedAccount struct {
		ID     string `json:"id"`
		Cookie string `json:"cookie"`
	}
	if raw := strings.TrimSpace(settings["site."+source+".cookies"]); raw != "" {
		var accounts []storedAccount
		if json.Unmarshal([]byte(raw), &accounts) == nil {
			for _, account := range accounts {
				if strings.TrimSpace(account.Cookie) == "" {
					continue
				}
				if id := strings.TrimSpace(account.ID); id != "" {
					return id
				}
				return backfillCookieAccountID(account.Cookie)
			}
		}
	}
	if raw := strings.TrimSpace(settings["site."+source+".cookie"]); raw != "" {
		return backfillCookieAccountID(raw)
	}
	legacyKeys := map[string]string{
		"bilibili": "plugin.bilicomments.bili_cookie",
		"zhihu":    "plugin.zhihucomments.zhihu_cookie",
	}
	if key := legacyKeys[source]; key != "" {
		if raw := strings.TrimSpace(settings[key]); raw != "" {
			return backfillCookieAccountID(raw)
		}
	}
	if raw := strings.TrimSpace(settings["favorites.public_accounts"]); raw != "" {
		var accounts []struct {
			ID     string `json:"id"`
			Source string `json:"source"`
		}
		if json.Unmarshal([]byte(raw), &accounts) == nil {
			for _, account := range accounts {
				if account.Source == source && strings.TrimSpace(account.ID) != "" {
					return account.ID
				}
			}
		}
	}
	return ""
}

// migrateFavoriteCookieAccounts 把升级前散落在旧站点凭证键里的收藏登录账号归并到收藏模块
// 自有存储 favorite.cookie_accounts（账号列表/主账号标记/昵称头像/来源等收藏模型字段）。
// 旧键：site.<site>.cookies（JSON 数组）、site.<site>.cookie（单值）、legacy 插件设置键。
// 同时把 cookie 补齐到统一凭证层规范键 site.<site>.credentials。只补不存在的记录，幂等。
func migrateFavoriteCookieAccounts(db *sql.DB) error {
	const marker = "migration.favorite_cookie_accounts"
	if migrationMarkerSet(db, marker) {
		return nil
	}
	rows, err := db.Query(`SELECT key, value FROM settings WHERE key LIKE 'site.%' OR key IN ('plugin.bilicomments.bili_cookie', 'plugin.zhihucomments.zhihu_cookie')`)
	if err != nil {
		return fmt.Errorf("read settings for favorite cookie accounts: %w", err)
	}
	settings := make(map[string]string)
	for rows.Next() {
		var key, value string
		if err := rows.Scan(&key, &value); err != nil {
			rows.Close()
			return fmt.Errorf("scan setting for favorite cookie accounts: %w", err)
		}
		settings[key] = value
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return fmt.Errorf("iterate settings for favorite cookie accounts: %w", err)
	}
	rows.Close()

	legacyKeys := map[string]string{
		"bilibili": "plugin.bilicomments.bili_cookie",
		"zhihu":    "plugin.zhihucomments.zhihu_cookie",
	}
	sources := []string{"bilibili", "zhihu", "x"}

	type storedAccount struct {
		Site           string `json:"site"`
		ID             string `json:"id"`
		Label          string `json:"label,omitempty"`
		Name           string `json:"name,omitempty"`
		Avatar         string `json:"avatar,omitempty"`
		Cookie         string `json:"cookie"`
		Source         string `json:"source,omitempty"`
		Primary        bool   `json:"primary"`
		ProfileChecked bool   `json:"profileChecked,omitempty"`
	}

	var all []storedAccount
	for _, source := range sources {
		var accounts []storedAccount
		if raw := strings.TrimSpace(settings["site."+source+".cookies"]); raw != "" {
			_ = json.Unmarshal([]byte(raw), &accounts)
		}
		if len(accounts) == 0 {
			switch {
			case strings.TrimSpace(settings["site."+source+".cookie"]) != "":
				raw := strings.TrimSpace(settings["site."+source+".cookie"])
				accounts = []storedAccount{{ID: backfillCookieAccountID(raw), Cookie: raw}}
			}
			if key, ok := legacyKeys[source]; ok && len(accounts) == 0 {
				if raw := strings.TrimSpace(settings[key]); raw != "" {
					accounts = []storedAccount{{ID: backfillCookieAccountID(raw), Cookie: raw, Source: "plugin"}}
				}
			}
		}
		seen := make(map[string]bool)
		for i, account := range accounts {
			account.Cookie = strings.TrimSpace(account.Cookie)
			if account.Cookie == "" {
				continue
			}
			if account.ID == "" {
				account.ID = backfillCookieAccountID(account.Cookie)
			}
			if seen[account.Cookie] {
				continue
			}
			seen[account.Cookie] = true
			account.Site = source
			account.Primary = account.Primary || i == 0
			all = append(all, account)
		}
		// 统一凭证层规范键补齐 cookie 字段（旧单值/旧数组第一个账号）。
		if len(accounts) > 0 {
			cookie := strings.TrimSpace(accounts[0].Cookie)
			if cookie != "" {
				fields := map[string]string{}
				if raw := strings.TrimSpace(settings["site."+source+".credentials"]); raw != "" {
					_ = json.Unmarshal([]byte(raw), &fields)
				}
				if fields == nil {
					fields = map[string]string{}
				}
				if fields["cookie"] == "" {
					fields["cookie"] = cookie
				}
				if data, err := json.Marshal(fields); err == nil {
					now := time.Now().UTC().Format(time.RFC3339)
					_, _ = db.Exec(`
						INSERT INTO settings (key, value, updated_at) VALUES (?, ?, ?)
						ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
					`, "site."+source+".credentials", string(data), now)
				}
			}
		}
	}

	if len(all) > 0 {
		data, err := json.Marshal(all)
		if err != nil {
			return fmt.Errorf("marshal favorite cookie accounts: %w", err)
		}
		now := time.Now().UTC().Format(time.RFC3339)
		// 只补不存在的新键：已有收藏模型记录不被迁移覆盖。
		_, err = db.Exec(`
			INSERT OR IGNORE INTO settings (key, value, updated_at) VALUES (?, ?, ?)
		`, "favorite.cookie_accounts", string(data), now)
		if err != nil {
			return fmt.Errorf("insert favorite cookie accounts: %w", err)
		}
	}
	return setMigrationMarker(db, marker)
}

var favoriteHTMLImagePattern = regexp.MustCompile(`(?i)<img[^>]+src=["']([^"']+)["']`)

func favoriteCoverFromHTML(content string) string {
	match := favoriteHTMLImagePattern.FindStringSubmatch(content)
	if len(match) < 2 {
		return ""
	}
	cover := html.UnescapeString(strings.TrimSpace(match[1]))
	if strings.HasPrefix(cover, "//") {
		cover = "https:" + cover
	}
	if strings.HasPrefix(cover, "http://") {
		cover = "https://" + strings.TrimPrefix(cover, "http://")
	}
	return cover
}

func backfillFavoriteCovers(db *sql.DB) error {
	rows, err := db.Query(`SELECT id, content FROM favorites WHERE TRIM(cover_url) = '' AND content LIKE '%<img%'`)
	if err != nil {
		return fmt.Errorf("query favorites for cover backfill: %w", err)
	}
	type pendingCover struct {
		id    int64
		cover string
	}
	var pending []pendingCover
	for rows.Next() {
		var id int64
		var content string
		if err := rows.Scan(&id, &content); err != nil {
			rows.Close()
			return fmt.Errorf("scan favorite for cover backfill: %w", err)
		}
		if cover := favoriteCoverFromHTML(content); cover != "" {
			pending = append(pending, pendingCover{id: id, cover: cover})
		}
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return err
	}
	rows.Close()
	for _, item := range pending {
		if _, err := db.Exec(`UPDATE favorites SET cover_url = ? WHERE id = ? AND TRIM(cover_url) = ''`, item.cover, item.id); err != nil {
			return fmt.Errorf("backfill favorite %d cover: %w", item.id, err)
		}
	}
	return nil
}

// backfillEntryThumbnailsFromHTML 扫描缩略图为空、正文含 <img> 的条目，按与入库同口径
// （正文首图 + //→https:、http://→https://、HTML 实体解码、相对路径按条目链接解析）回填
// thumbnail_url。已有缩略图不覆盖；UPDATE 语句再带一次空值守卫，重复执行幂等。
func backfillEntryThumbnailsFromHTML(db *sql.DB) error {
	rows, err := db.Query(`SELECT id, url, content FROM entries WHERE (thumbnail_url IS NULL OR TRIM(thumbnail_url) = '') AND content LIKE '%<img%'`)
	if err != nil {
		return fmt.Errorf("query entries for thumbnail backfill: %w", err)
	}
	type pendingThumb struct {
		id    int64
		thumb string
	}
	var pending []pendingThumb
	for rows.Next() {
		var id int64
		var entryURL, content sql.NullString
		if err := rows.Scan(&id, &entryURL, &content); err != nil {
			rows.Close()
			return fmt.Errorf("scan entry for thumbnail backfill: %w", err)
		}
		if img := urlutil.ExtractFirstImageHTML(content.String, entryURL.String); img != "" {
			pending = append(pending, pendingThumb{id: id, thumb: img})
		}
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return err
	}
	rows.Close()
	for _, item := range pending {
		if _, err := db.Exec(`UPDATE entries SET thumbnail_url = ? WHERE id = ? AND (thumbnail_url IS NULL OR TRIM(thumbnail_url) = '')`, item.thumb, item.id); err != nil {
			return fmt.Errorf("backfill entry %d thumbnail: %w", item.id, err)
		}
	}
	return nil
}

func migrateAppearanceAddFavorites(db *sql.DB) error {
	const marker = "migration.appearance_add_favorites"
	if migrationMarkerSet(db, marker) {
		return nil
	}
	var raw string
	err := db.QueryRow(`SELECT value FROM settings WHERE key = 'appearance.content_types'`).Scan(&raw)
	if err == nil && strings.TrimSpace(raw) != "" {
		var contentTypes []string
		if json.Unmarshal([]byte(raw), &contentTypes) == nil {
			found := false
			for _, item := range contentTypes {
				if item == "favorites" {
					found = true
					break
				}
			}
			if !found && len(contentTypes) > 0 {
				contentTypes = append(contentTypes, "favorites")
				if payload, err := json.Marshal(contentTypes); err == nil {
					now := time.Now().UTC().Format(time.RFC3339)
					if _, err := db.Exec(`UPDATE settings SET value = ?, updated_at = ? WHERE key = 'appearance.content_types'`, string(payload), now); err != nil {
						return fmt.Errorf("add favorites to appearance content types: %w", err)
					}
				}
			}
		}
	} else if err != nil && err != sql.ErrNoRows {
		return err
	}
	return setMigrationMarker(db, marker)
}

func migrateAppearanceAddPodcast(db *sql.DB) error {
	const marker = "migration.appearance_add_podcast"
	if migrationMarkerSet(db, marker) {
		return nil
	}
	var raw string
	err := db.QueryRow(`SELECT value FROM settings WHERE key = 'appearance.content_types'`).Scan(&raw)
	if err == nil && strings.TrimSpace(raw) != "" {
		var contentTypes []string
		if json.Unmarshal([]byte(raw), &contentTypes) == nil {
			found := false
			for _, item := range contentTypes {
				if item == "podcast" {
					found = true
					break
				}
			}
			if !found && len(contentTypes) > 0 {
				contentTypes = append(contentTypes, "podcast")
				if payload, err := json.Marshal(contentTypes); err == nil {
					now := time.Now().UTC().Format(time.RFC3339)
					if _, err := db.Exec(`UPDATE settings SET value = ?, updated_at = ? WHERE key = 'appearance.content_types'`, string(payload), now); err != nil {
						return fmt.Errorf("add podcast to appearance content types: %w", err)
					}
				}
			}
		}
	} else if err != nil && err != sql.ErrNoRows {
		return err
	}
	return setMigrationMarker(db, marker)
}

func migrateRecommendAISceneDefaults(db *sql.DB) error {
	const marker = "migration.recommend_ai_scene_defaults"
	if migrationMarkerSet(db, marker) {
		return nil
	}
	readValue := func(key string) (string, bool, error) {
		var value string
		err := db.QueryRow(`SELECT value FROM settings WHERE key = ?`, key).Scan(&value)
		if err == sql.ErrNoRows {
			return "", false, nil
		}
		if err != nil {
			return "", false, fmt.Errorf("read setting %s: %w", key, err)
		}
		return value, true, nil
	}
	// 新键已经写过（哪怕是空串 = 用户显式选择不判定/跟随）就不覆盖。
	copyIfAbsent := func(dst, srcKey, srcValue string) error {
		if _, exists, err := readValue(dst); err != nil {
			return err
		} else if exists {
			return nil
		}
		now := time.Now().UTC().Format(time.RFC3339)
		if _, err := db.Exec(`INSERT INTO settings (key, value, updated_at) VALUES (?, ?, ?)`, dst, srcValue, now); err != nil {
			return fmt.Errorf("copy %s to %s: %w", srcKey, dst, err)
		}
		return nil
	}
	// 场景值是否指向清单里的 TypeSafe 提供商（"provider:<id>" / "provider:<id>#<model>"）。
	usesTypeSafe := func(sceneValue string) (bool, error) {
		after, ok := strings.CutPrefix(strings.TrimSpace(sceneValue), "provider:")
		if !ok {
			return false, nil
		}
		id := after
		if i := strings.Index(after, "#"); i >= 0 {
			id = after[:i]
		}
		id = strings.TrimSpace(id)
		if id == "" {
			return false, nil
		}
		raw, exists, err := readValue("ai.providers")
		if err != nil || !exists || strings.TrimSpace(raw) == "" {
			return false, err
		}
		var providers []struct {
			ID       string `json:"id"`
			Provider string `json:"provider"`
		}
		if err := json.Unmarshal([]byte(raw), &providers); err != nil {
			return false, nil
		}
		for _, item := range providers {
			if item.ID == id {
				return item.Provider == "typesafe", nil
			}
		}
		return false, nil
	}

	// 推荐 · 画像生成：旧行为 = 跟随「自动化」场景（空 = 跟随当前使用，无需复制）。
	if value, ok, err := readValue("ai.scene_automation"); err != nil {
		return err
	} else if ok && strings.TrimSpace(value) != "" {
		typeSafe, err := usesTypeSafe(value)
		if err != nil {
			return err
		}
		if !typeSafe {
			if err := copyIfAbsent("ai.scene_recommend_profile", "ai.scene_automation", value); err != nil {
				return err
			}
		}
	}

	// 推荐 · 阅读判定：旧行为 = 借「质量打分」场景且只有 TypeSafe 才会真正判定。
	if value, ok, err := readValue("ai.scene_quality"); err != nil {
		return err
	} else if ok && strings.TrimSpace(value) != "" {
		typeSafe, err := usesTypeSafe(value)
		if err != nil {
			return err
		}
		if typeSafe {
			if err := copyIfAbsent("ai.scene_recommend_judge", "ai.scene_quality", value); err != nil {
				return err
			}
		}
	}

	return setMigrationMarker(db, marker)
}

func migrateAppearanceAddRecommended(db *sql.DB) error {
	const marker = "migration.appearance_add_recommended"
	if migrationMarkerSet(db, marker) {
		return nil
	}
	var raw string
	err := db.QueryRow(`SELECT value FROM settings WHERE key = 'appearance.content_types'`).Scan(&raw)
	if err == nil && strings.TrimSpace(raw) != "" {
		var contentTypes []string
		if json.Unmarshal([]byte(raw), &contentTypes) == nil {
			found := false
			for _, item := range contentTypes {
				if item == "recommended" {
					found = true
					break
				}
			}
			if !found && len(contentTypes) > 0 {
				// 推荐保持现状放在最前，其余项相对顺序不变。
				updated := make([]string, 0, len(contentTypes)+1)
				updated = append(updated, "recommended")
				updated = append(updated, contentTypes...)
				if payload, err := json.Marshal(updated); err == nil {
					now := time.Now().UTC().Format(time.RFC3339)
					if _, err := db.Exec(`UPDATE settings SET value = ?, updated_at = ? WHERE key = 'appearance.content_types'`, string(payload), now); err != nil {
						return fmt.Errorf("add recommended to appearance content types: %w", err)
					}
				}
			}
		}
	} else if err != nil && err != sql.ErrNoRows {
		return err
	}
	return setMigrationMarker(db, marker)
}

// migrateAppearanceAddAllview Migration 93：给老库已保存的 appearance.content_types 一次性补上
// 「全部视图」（allview）。allview 插在 favorites 正上方（与默认顺序一致）；列表里没有 favorites
// 时追加到末尾；其余项相对顺序不变。幂等：marker 落下后即使用户之后隐藏 allview 也不会被加回；
// 设置不存在时不新建列表，只落 marker。
func migrateAppearanceAddAllview(db *sql.DB) error {
	const marker = "migration.appearance_add_allview"
	if migrationMarkerSet(db, marker) {
		return nil
	}
	var raw string
	err := db.QueryRow(`SELECT value FROM settings WHERE key = 'appearance.content_types'`).Scan(&raw)
	if err == nil && strings.TrimSpace(raw) != "" {
		var contentTypes []string
		if json.Unmarshal([]byte(raw), &contentTypes) == nil {
			found := false
			for _, item := range contentTypes {
				if item == "allview" {
					found = true
					break
				}
			}
			if !found && len(contentTypes) > 0 {
				// allview 插到 favorites 之前；没有 favorites 则追加到末尾。其余项相对顺序不变。
				updated := make([]string, 0, len(contentTypes)+1)
				inserted := false
				for _, item := range contentTypes {
					if !inserted && item == "favorites" {
						updated = append(updated, "allview")
						inserted = true
					}
					updated = append(updated, item)
				}
				if !inserted {
					updated = append(updated, "allview")
				}
				if payload, err := json.Marshal(updated); err == nil {
					now := time.Now().UTC().Format(time.RFC3339)
					if _, err := db.Exec(`UPDATE settings SET value = ?, updated_at = ? WHERE key = 'appearance.content_types'`, string(payload), now); err != nil {
						return fmt.Errorf("add allview to appearance content types: %w", err)
					}
				}
			}
		}
	} else if err != nil && err != sql.ErrNoRows {
		return err
	}
	return setMigrationMarker(db, marker)
}

// migrateTranslateChannelsToPlugins 把旧内置免 key 翻译通道名（google / youdao / microsoft / bilibili）
// 映射为固定官方插件通道引用（plugin:<pluginId>.<providerId>）。
// 覆盖 settings 的 ai.translate_channels（JSON 数组）与 ai.translate_channel（单值）：
// 保序去重，无法映射的内置名 / 未知项丢弃；数组全无效写回 []；仅有旧单值时同步写进数组保持选中。
// 幂等：已是 plugin: 引用原样保留，第二次跑不产生变化。
func migrateTranslateChannelsToPlugins(db *sql.DB) error {
	const marker = "migration.translate_channels_plugins"
	if migrationMarkerSet(db, marker) {
		return nil
	}

	const (
		keyChannels = "ai.translate_channels"
		keyChannel  = "ai.translate_channel"
	)
	legacyMap := map[string]string{
		"google":    "plugin:google-translate.google",
		"youdao":    "plugin:youdao-translate.youdao",
		"microsoft": "plugin:microsoft-translate.microsoft",
		"bilibili":  "plugin:bilibili-translate.bilibili",
	}
	normalize := func(value string) string {
		value = strings.TrimSpace(value)
		if value == "" {
			return ""
		}
		if strings.HasPrefix(value, "plugin:") {
			return value
		}
		return legacyMap[value]
	}

	read := func(key string) (string, bool, error) {
		var raw string
		err := db.QueryRow(`SELECT value FROM settings WHERE key = ?`, key).Scan(&raw)
		if err == sql.ErrNoRows {
			return "", false, nil
		}
		if err != nil {
			return "", false, err
		}
		return raw, true, nil
	}

	arrayRaw, arrayExists, err := read(keyChannels)
	if err != nil {
		return fmt.Errorf("read ai.translate_channels: %w", err)
	}
	var array []string
	if arrayExists && strings.TrimSpace(arrayRaw) != "" {
		_ = json.Unmarshal([]byte(arrayRaw), &array)
	}
	legacyRaw, legacyExists, err := read(keyChannel)
	if err != nil {
		return fmt.Errorf("read ai.translate_channel: %w", err)
	}
	legacy := normalize(legacyRaw)

	seen := make(map[string]bool, len(array)+1)
	migratedArray := make([]string, 0, len(array)+1)
	for _, item := range array {
		mapped := normalize(item)
		if mapped == "" || seen[mapped] {
			continue
		}
		seen[mapped] = true
		migratedArray = append(migratedArray, mapped)
	}
	if legacy != "" && !seen[legacy] {
		migratedArray = append(migratedArray, legacy)
	}

	now := time.Now().UTC().Format(time.RFC3339)
	upsert := func(key, value string) error {
		_, err := db.Exec(
			`INSERT INTO settings (key, value, updated_at) VALUES (?, ?, ?)
			 ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
			key, value, now)
		return err
	}

	arrayPayload, err := json.Marshal(migratedArray)
	if err != nil {
		return fmt.Errorf("marshal translate channels: %w", err)
	}
	// 全新安装（两个键都不存在）不写 []，避免压掉之后的目录默认值。
	if arrayExists || len(migratedArray) > 0 {
		if err := upsert(keyChannels, string(arrayPayload)); err != nil {
			return fmt.Errorf("write ai.translate_channels: %w", err)
		}
	}
	if legacyExists {
		if err := upsert(keyChannel, legacy); err != nil {
			return fmt.Errorf("write ai.translate_channel: %w", err)
		}
	}
	return setMigrationMarker(db, marker)
}
