package repository

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"time"

	"github.com/kue02/krss/sdk/model"
)

// ErrTranscriptJobNotActive 占坑任务已被取消或被新任务替换，旧协程不能再写结果。
var ErrTranscriptJobNotActive = errors.New("transcript job is no longer active")

// PodcastTranscriptRepository 持久化播客字幕来源、已就绪字幕与异步任务状态（迁移 50/51）。
type PodcastTranscriptRepository interface {
	GetTranscript(ctx context.Context, entryID int64, source string) (*model.PodcastTranscript, error)
	// ListTranscripts 返回某集已保存的全部字幕版本（feed / generated）。
	ListTranscripts(ctx context.Context, entryID int64) ([]model.PodcastTranscript, error)
	GetActiveTranscriptSource(ctx context.Context, entryID int64) (string, error)
	SetActiveTranscriptSource(ctx context.Context, entryID int64, source string) error
	GetTranscriptSources(ctx context.Context, entryID int64) ([]model.PodcastTranscriptSource, error)
	// ReplaceTranscriptSources 整体替换某集字幕来源（供老库单集回填）。
	ReplaceTranscriptSources(ctx context.Context, entryID int64, sources []model.PodcastTranscriptSource) error
	// HasTranscriptSourceCheck 记录这集是否已做过老库来源回填尝试，避免无字幕播客每次打开都拉 RSS。
	HasTranscriptSourceCheck(ctx context.Context, entryID int64) (bool, error)
	MarkTranscriptSourceCheck(ctx context.Context, entryID int64) error
	GetTranscriptJob(ctx context.Context, entryID int64) (*model.PodcastTranscriptJob, error)
	// ClaimTranscriptJob 原子占坑：同一集同时只允许一个任务运行。
	// 已存在 processing 任务时返回 false；failed/cancelled 行允许被新任务覆盖。
	ClaimTranscriptJob(ctx context.Context, job model.PodcastTranscriptJob) (bool, error)
	UpdateTranscriptJob(ctx context.Context, entryID int64, token, step string, progress int) error
	// CompleteTranscriptJob 在一个事务里校验占坑 token、写入对应版本字幕、设为当前版本并删除任务行。
	CompleteTranscriptJob(ctx context.Context, transcript model.PodcastTranscript, token string) error
	FailTranscriptJob(ctx context.Context, entryID int64, token, errMsg string) error
	// CancelTranscriptJob 把运行中的任务标为 cancelled；返回是否确实取消了一个 processing 任务。
	CancelTranscriptJob(ctx context.Context, entryID int64) (bool, error)
	// FailStaleTranscriptJobs 服务启动时把重启前遗留的 processing 任务标为失败。
	FailStaleTranscriptJobs(ctx context.Context) error

	// —— 字幕翻译（迁移 52）——
	GetTranslation(ctx context.Context, entryID int64, source, targetLang, mode string) (*model.PodcastTranscriptTranslation, error)
	// ListTranslations 返回某集某字幕来源下全部已保存译文（不同目标语言 / 模式）。
	ListTranslations(ctx context.Context, entryID int64, source string) ([]model.PodcastTranscriptTranslation, error)
	GetTranslationJob(ctx context.Context, entryID int64) (*model.PodcastTranscriptTranslationJob, error)
	ClaimTranslationJob(ctx context.Context, job model.PodcastTranscriptTranslationJob) (bool, error)
	UpdateTranslationJob(ctx context.Context, entryID int64, token, step string, progress int, segments []string) error
	// SaveTranslation 保存一份（可能是未完成的）译文；用于取消时保存已译部分，不校验任务 token。
	SaveTranslation(ctx context.Context, translation model.PodcastTranscriptTranslation) error
	CompleteTranslationJob(ctx context.Context, translation model.PodcastTranscriptTranslation, token string) error
	FailTranslationJob(ctx context.Context, entryID int64, token, errMsg string) error
	CancelTranslationJob(ctx context.Context, entryID int64) (bool, error)
	FailStaleTranslationJobs(ctx context.Context) error
}

type podcastTranscriptRepository struct {
	db *sql.DB
}

func NewPodcastTranscriptRepository(db *sql.DB) PodcastTranscriptRepository {
	return &podcastTranscriptRepository{db: db}
}

func (r *podcastTranscriptRepository) GetTranscript(ctx context.Context, entryID int64, source string) (*model.PodcastTranscript, error) {
	row := r.db.QueryRowContext(
		ctx,
		`SELECT entry_id, source, format, language, text, segments, model, provider, updated_at
		 FROM podcast_transcripts WHERE entry_id = ? AND source = ?`,
		entryID,
		source,
	)
	t, err := scanTranscript(row)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, err
	}
	return t, nil
}

type transcriptScanner interface {
	Scan(dest ...interface{}) error
}

func scanTranscript(s transcriptScanner) (*model.PodcastTranscript, error) {
	var (
		t           model.PodcastTranscript
		segmentsRaw string
		updatedAt   string
	)
	if err := s.Scan(
		&t.EntryID, &t.Source, &t.Format, &t.Language, &t.Text, &segmentsRaw, &t.Model, &t.Provider, &updatedAt,
	); err != nil {
		return nil, err
	}
	if segmentsRaw != "" {
		if err := json.Unmarshal([]byte(segmentsRaw), &t.Segments); err != nil {
			t.Segments = nil
		}
	}
	if t.Segments == nil {
		t.Segments = []model.PodcastTranscriptSegment{}
	}
	t.UpdatedAt, _ = parseTime(updatedAt)
	return &t, nil
}

func (r *podcastTranscriptRepository) ListTranscripts(ctx context.Context, entryID int64) ([]model.PodcastTranscript, error) {
	rows, err := r.db.QueryContext(
		ctx,
		`SELECT entry_id, source, format, language, text, segments, model, provider, updated_at
		 FROM podcast_transcripts WHERE entry_id = ?
		 ORDER BY CASE source WHEN 'feed' THEN 0 WHEN 'generated' THEN 1 ELSE 2 END, source ASC`,
		entryID,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	out := make([]model.PodcastTranscript, 0, 2)
	for rows.Next() {
		t, err := scanTranscript(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, *t)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

func (r *podcastTranscriptRepository) GetActiveTranscriptSource(ctx context.Context, entryID int64) (string, error) {
	var source string
	err := r.db.QueryRowContext(
		ctx,
		`SELECT source FROM podcast_transcript_preferences WHERE entry_id = ?`,
		entryID,
	).Scan(&source)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return "", nil
		}
		return "", err
	}
	return source, nil
}

func (r *podcastTranscriptRepository) SetActiveTranscriptSource(ctx context.Context, entryID int64, source string) error {
	_, err := r.db.ExecContext(
		ctx,
		`INSERT INTO podcast_transcript_preferences (entry_id, source, updated_at)
		 VALUES (?, ?, ?)
		 ON CONFLICT(entry_id) DO UPDATE SET source = excluded.source, updated_at = excluded.updated_at`,
		entryID,
		source,
		formatTime(time.Now()),
	)
	return err
}

func (r *podcastTranscriptRepository) GetTranscriptSources(ctx context.Context, entryID int64) ([]model.PodcastTranscriptSource, error) {
	return queryTranscriptSources(ctx, r.db, entryID)
}

func queryTranscriptSources(ctx context.Context, db dbtx, entryID int64) ([]model.PodcastTranscriptSource, error) {
	rows, err := db.QueryContext(
		ctx,
		`SELECT url, type, language, rel FROM podcast_transcript_sources
		 WHERE entry_id = ? ORDER BY position ASC, url ASC`,
		entryID,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	out := make([]model.PodcastTranscriptSource, 0, 2)
	for rows.Next() {
		var s model.PodcastTranscriptSource
		if err := rows.Scan(&s.URL, &s.Type, &s.Language, &s.Rel); err != nil {
			return nil, err
		}
		out = append(out, s)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

func (r *podcastTranscriptRepository) ReplaceTranscriptSources(ctx context.Context, entryID int64, sources []model.PodcastTranscriptSource) error {
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	if _, err := tx.ExecContext(ctx, `DELETE FROM podcast_transcript_sources WHERE entry_id = ?`, entryID); err != nil {
		return err
	}
	for i, source := range sources {
		if _, err := tx.ExecContext(
			ctx,
			`INSERT INTO podcast_transcript_sources (entry_id, url, type, language, rel, position) VALUES (?, ?, ?, ?, ?, ?)`,
			entryID, source.URL, source.Type, source.Language, source.Rel, i,
		); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func (r *podcastTranscriptRepository) HasTranscriptSourceCheck(ctx context.Context, entryID int64) (bool, error) {
	var count int
	if err := r.db.QueryRowContext(
		ctx,
		`SELECT COUNT(*) FROM podcast_transcript_source_checks WHERE entry_id = ?`,
		entryID,
	).Scan(&count); err != nil {
		return false, err
	}
	return count > 0, nil
}

func (r *podcastTranscriptRepository) MarkTranscriptSourceCheck(ctx context.Context, entryID int64) error {
	_, err := r.db.ExecContext(
		ctx,
		`INSERT INTO podcast_transcript_source_checks (entry_id, checked_at) VALUES (?, ?)
		 ON CONFLICT(entry_id) DO UPDATE SET checked_at = excluded.checked_at`,
		entryID,
		formatTime(time.Now()),
	)
	return err
}

func (r *podcastTranscriptRepository) GetTranscriptJob(ctx context.Context, entryID int64) (*model.PodcastTranscriptJob, error) {
	var (
		j                    model.PodcastTranscriptJob
		startedAt, updatedAt string
	)
	err := r.db.QueryRowContext(
		ctx,
		`SELECT entry_id, status, engine, step, progress, error, language, model, provider, token, started_at, updated_at
		 FROM podcast_transcript_jobs WHERE entry_id = ?`,
		entryID,
	).Scan(&j.EntryID, &j.Status, &j.Engine, &j.Step, &j.Progress, &j.Error, &j.Language, &j.Model, &j.Provider, &j.Token, &startedAt, &updatedAt)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, err
	}
	if j.Status == "cancelled" {
		// 已取消的任务对前端等价于「没有任务」；保留行是为了让旧协程无法再写结果，
		// 下次占坑会覆盖它。
		return nil, nil
	}
	j.StartedAt, _ = parseTime(startedAt)
	j.UpdatedAt, _ = parseTime(updatedAt)
	return &j, nil
}

func (r *podcastTranscriptRepository) ClaimTranscriptJob(ctx context.Context, job model.PodcastTranscriptJob) (bool, error) {
	now := formatTime(time.Now())
	started := job.StartedAt
	if started.IsZero() {
		started = time.Now()
	}
	res, err := r.db.ExecContext(
		ctx,
		`INSERT INTO podcast_transcript_jobs
		   (entry_id, status, engine, step, progress, error, language, model, provider, token, started_at, updated_at)
		 VALUES (?, 'processing', ?, ?, ?, '', ?, ?, ?, ?, ?, ?)
		 ON CONFLICT(entry_id) DO UPDATE SET
		   status = 'processing',
		   engine = excluded.engine,
		   step = excluded.step,
		   progress = excluded.progress,
		   error = '',
		   language = excluded.language,
		   model = excluded.model,
		   provider = excluded.provider,
		   token = excluded.token,
		   started_at = excluded.started_at,
		   updated_at = excluded.updated_at
		 WHERE podcast_transcript_jobs.status <> 'processing'`,
		job.EntryID,
		job.Engine,
		job.Step,
		job.Progress,
		job.Language,
		job.Model,
		job.Provider,
		job.Token,
		formatTime(started),
		now,
	)
	if err != nil {
		return false, err
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return false, err
	}
	return affected > 0, nil
}

func (r *podcastTranscriptRepository) UpdateTranscriptJob(ctx context.Context, entryID int64, token, step string, progress int) error {
	if progress < 0 {
		progress = 0
	}
	if progress > 100 {
		progress = 100
	}
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE podcast_transcript_jobs SET step = ?, progress = ?, updated_at = ?
		 WHERE entry_id = ? AND token = ? AND status = 'processing'`,
		step,
		progress,
		formatTime(time.Now()),
		entryID,
		token,
	)
	return err
}

func (r *podcastTranscriptRepository) CompleteTranscriptJob(ctx context.Context, transcript model.PodcastTranscript, token string) error {
	segments, err := json.Marshal(transcript.Segments)
	if err != nil {
		return err
	}
	if transcript.UpdatedAt.IsZero() {
		transcript.UpdatedAt = time.Now()
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

	// 先校验并删除任务行：取消（status=cancelled）或被新任务替换（token 变了）时拒绝写结果。
	res, err := tx.ExecContext(
		ctx,
		`DELETE FROM podcast_transcript_jobs
		 WHERE entry_id = ? AND token = ? AND status = 'processing'`,
		transcript.EntryID,
		token,
	)
	if err != nil {
		return err
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return err
	}
	if affected == 0 {
		return ErrTranscriptJobNotActive
	}

	_, err = tx.ExecContext(
		ctx,
		`INSERT INTO podcast_transcripts
		   (entry_id, source, format, language, text, segments, model, provider, updated_at)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
		 ON CONFLICT(entry_id, source) DO UPDATE SET
		   format = excluded.format,
		   language = excluded.language,
		   text = excluded.text,
		   segments = excluded.segments,
		   model = excluded.model,
		   provider = excluded.provider,
		   updated_at = excluded.updated_at`,
		transcript.EntryID,
		transcript.Source,
		transcript.Format,
		transcript.Language,
		transcript.Text,
		string(segments),
		transcript.Model,
		transcript.Provider,
		formatTime(transcript.UpdatedAt),
	)
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(
		ctx,
		`INSERT INTO podcast_transcript_preferences (entry_id, source, updated_at)
		 VALUES (?, ?, ?)
		 ON CONFLICT(entry_id) DO UPDATE SET source = excluded.source, updated_at = excluded.updated_at`,
		transcript.EntryID,
		transcript.Source,
		formatTime(transcript.UpdatedAt),
	); err != nil {
		return err
	}
	return tx.Commit()
}

func (r *podcastTranscriptRepository) FailTranscriptJob(ctx context.Context, entryID int64, token, errMsg string) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE podcast_transcript_jobs SET status = 'failed', error = ?, updated_at = ?
		 WHERE entry_id = ? AND token = ? AND status = 'processing'`,
		errMsg,
		formatTime(time.Now()),
		entryID,
		token,
	)
	return err
}

func (r *podcastTranscriptRepository) CancelTranscriptJob(ctx context.Context, entryID int64) (bool, error) {
	res, err := r.db.ExecContext(
		ctx,
		`UPDATE podcast_transcript_jobs SET status = 'cancelled', error = '', updated_at = ?
		 WHERE entry_id = ? AND status = 'processing'`,
		formatTime(time.Now()),
		entryID,
	)
	if err != nil {
		return false, err
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return false, err
	}
	return affected > 0, nil
}

func (r *podcastTranscriptRepository) FailStaleTranscriptJobs(ctx context.Context) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE podcast_transcript_jobs
		 SET status = 'failed', error = 'Interrupted by service restart. Please retry.', updated_at = ?
		 WHERE status = 'processing'`,
		formatTime(time.Now()),
	)
	return err
}

func (r *podcastTranscriptRepository) GetTranslation(ctx context.Context, entryID int64, source, targetLang, mode string) (*model.PodcastTranscriptTranslation, error) {
	row := r.db.QueryRowContext(
		ctx,
		`SELECT entry_id, source, target_lang, mode, segments, text, provider, model, complete, updated_at
		 FROM podcast_transcript_translations WHERE entry_id = ? AND source = ? AND target_lang = ? AND mode = ?`,
		entryID, source, targetLang, mode,
	)
	t, err := scanTranslation(row)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, err
	}
	return t, nil
}

func (r *podcastTranscriptRepository) ListTranslations(ctx context.Context, entryID int64, source string) ([]model.PodcastTranscriptTranslation, error) {
	rows, err := r.db.QueryContext(
		ctx,
		`SELECT entry_id, source, target_lang, mode, segments, text, provider, model, complete, updated_at
		 FROM podcast_transcript_translations WHERE entry_id = ? AND source = ?
		 ORDER BY updated_at DESC`,
		entryID, source,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]model.PodcastTranscriptTranslation, 0, 2)
	for rows.Next() {
		item, err := scanTranslation(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, *item)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

func scanTranslation(s transcriptScanner) (*model.PodcastTranscriptTranslation, error) {
	var (
		t           model.PodcastTranscriptTranslation
		segmentsRaw string
		updatedAt   string
		complete    int
	)
	if err := s.Scan(
		&t.EntryID, &t.Source, &t.TargetLang, &t.Mode, &segmentsRaw, &t.Text, &t.Provider, &t.Model, &complete, &updatedAt,
	); err != nil {
		return nil, err
	}
	t.Complete = complete != 0
	if segmentsRaw != "" {
		if err := json.Unmarshal([]byte(segmentsRaw), &t.Segments); err != nil {
			t.Segments = nil
		}
	}
	if t.Segments == nil {
		t.Segments = []string{}
	}
	t.UpdatedAt, _ = parseTime(updatedAt)
	return &t, nil
}

func (r *podcastTranscriptRepository) GetTranslationJob(ctx context.Context, entryID int64) (*model.PodcastTranscriptTranslationJob, error) {
	var (
		j                    model.PodcastTranscriptTranslationJob
		startedAt, updatedAt string
	)
	var segmentsRaw string
	err := r.db.QueryRowContext(
		ctx,
		`SELECT entry_id, status, source, target_lang, mode, step, progress, error, provider, model, segments, token, started_at, updated_at
		 FROM podcast_transcript_translation_jobs WHERE entry_id = ?`,
		entryID,
	).Scan(
		&j.EntryID, &j.Status, &j.Source, &j.TargetLang, &j.Mode, &j.Step, &j.Progress,
		&j.Error, &j.Provider, &j.Model, &segmentsRaw, &j.Token, &startedAt, &updatedAt,
	)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, err
	}
	if j.Status == "cancelled" {
		return nil, nil
	}
	j.Segments = []string{}
	if segmentsRaw != "" {
		if err := json.Unmarshal([]byte(segmentsRaw), &j.Segments); err != nil {
			j.Segments = []string{}
		}
	}
	j.StartedAt, _ = parseTime(startedAt)
	j.UpdatedAt, _ = parseTime(updatedAt)
	return &j, nil
}

func (r *podcastTranscriptRepository) ClaimTranslationJob(ctx context.Context, job model.PodcastTranscriptTranslationJob) (bool, error) {
	now := formatTime(time.Now())
	started := job.StartedAt
	if started.IsZero() {
		started = time.Now()
	}
	segments := job.Segments
	if segments == nil {
		segments = []string{}
	}
	segmentsRaw, err := json.Marshal(segments)
	if err != nil {
		return false, err
	}
	res, err := r.db.ExecContext(
		ctx,
		`INSERT INTO podcast_transcript_translation_jobs
		   (entry_id, status, source, target_lang, mode, step, progress, error, provider, model, segments, token, started_at, updated_at)
		 VALUES (?, 'processing', ?, ?, ?, ?, ?, '', ?, ?, ?, ?, ?, ?)
		 ON CONFLICT(entry_id) DO UPDATE SET
		   status = 'processing',
		   source = excluded.source,
		   target_lang = excluded.target_lang,
		   mode = excluded.mode,
		   step = excluded.step,
		   progress = excluded.progress,
		   error = '',
		   provider = excluded.provider,
		   model = excluded.model,
		   segments = excluded.segments,
		   token = excluded.token,
		   started_at = excluded.started_at,
		   updated_at = excluded.updated_at
		 WHERE podcast_transcript_translation_jobs.status <> 'processing'`,
		job.EntryID, job.Source, job.TargetLang, job.Mode, job.Step, job.Progress,
		job.Provider, job.Model, string(segmentsRaw), job.Token, formatTime(started), now,
	)
	if err != nil {
		return false, err
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return false, err
	}
	return affected > 0, nil
}

func (r *podcastTranscriptRepository) UpdateTranslationJob(ctx context.Context, entryID int64, token, step string, progress int, segments []string) error {
	if progress < 0 {
		progress = 0
	}
	if progress > 100 {
		progress = 100
	}
	if segments == nil {
		segments = []string{}
	}
	segmentsRaw, err := json.Marshal(segments)
	if err != nil {
		return err
	}
	_, err = r.db.ExecContext(
		ctx,
		`UPDATE podcast_transcript_translation_jobs SET step = ?, progress = ?, segments = ?, updated_at = ?
		 WHERE entry_id = ? AND token = ? AND status = 'processing'`,
		step, progress, string(segmentsRaw), formatTime(time.Now()), entryID, token,
	)
	return err
}

// sqlExecer 同时兼容 *sql.DB 与 *sql.Tx。
type sqlExecer interface {
	ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
}

func upsertTranslation(ctx context.Context, exec sqlExecer, translation model.PodcastTranscriptTranslation, complete bool) error {
	segments, err := json.Marshal(translation.Segments)
	if err != nil {
		return err
	}
	if translation.UpdatedAt.IsZero() {
		translation.UpdatedAt = time.Now()
	}
	completeInt := 0
	if complete {
		completeInt = 1
	}
	_, err = exec.ExecContext(
		ctx,
		`INSERT INTO podcast_transcript_translations
		   (entry_id, source, target_lang, mode, segments, text, provider, model, complete, updated_at)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		 ON CONFLICT(entry_id, source, target_lang, mode) DO UPDATE SET
		   segments = excluded.segments,
		   text = excluded.text,
		   provider = excluded.provider,
		   model = excluded.model,
		   complete = excluded.complete,
		   updated_at = excluded.updated_at`,
		translation.EntryID, translation.Source, translation.TargetLang, translation.Mode,
		string(segments), translation.Text, translation.Provider, translation.Model,
		completeInt, formatTime(translation.UpdatedAt),
	)
	return err
}

func (r *podcastTranscriptRepository) SaveTranslation(ctx context.Context, translation model.PodcastTranscriptTranslation) error {
	return upsertTranslation(ctx, r.db, translation, translation.Complete)
}

func (r *podcastTranscriptRepository) CompleteTranslationJob(ctx context.Context, translation model.PodcastTranscriptTranslation, token string) error {
	if translation.UpdatedAt.IsZero() {
		translation.UpdatedAt = time.Now()
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

	res, err := tx.ExecContext(
		ctx,
		`DELETE FROM podcast_transcript_translation_jobs
		 WHERE entry_id = ? AND token = ? AND status = 'processing'`,
		translation.EntryID, token,
	)
	if err != nil {
		return err
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return err
	}
	if affected == 0 {
		return ErrTranscriptJobNotActive
	}
	if err := upsertTranslation(ctx, tx, translation, true); err != nil {
		return err
	}
	return tx.Commit()
}

func (r *podcastTranscriptRepository) FailTranslationJob(ctx context.Context, entryID int64, token, errMsg string) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE podcast_transcript_translation_jobs SET status = 'failed', error = ?, updated_at = ?
		 WHERE entry_id = ? AND token = ? AND status = 'processing'`,
		errMsg, formatTime(time.Now()), entryID, token,
	)
	return err
}

func (r *podcastTranscriptRepository) CancelTranslationJob(ctx context.Context, entryID int64) (bool, error) {
	res, err := r.db.ExecContext(
		ctx,
		`UPDATE podcast_transcript_translation_jobs SET status = 'cancelled', error = '', updated_at = ?
		 WHERE entry_id = ? AND status = 'processing'`,
		formatTime(time.Now()), entryID,
	)
	if err != nil {
		return false, err
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return false, err
	}
	return affected > 0, nil
}

func (r *podcastTranscriptRepository) FailStaleTranslationJobs(ctx context.Context) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE podcast_transcript_translation_jobs
		 SET status = 'failed', error = 'Interrupted by service restart. Please retry.', updated_at = ?
		 WHERE status = 'processing'`,
		formatTime(time.Now()),
	)
	return err
}
