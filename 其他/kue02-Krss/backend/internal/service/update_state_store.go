package service

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"time"

	"krss/backend/internal/selfupdate"
)

// updateStateFileName 检查更新的 API 配额状态持久化文件（data 卷内；裸机无 dataDir 时只留内存）。
const updateStateFileName = "update-check-state.json"

// updateLastBodyMaxBytes 持久化 LastBody 的上限：超限不存 body 并清 ETag（见 applyListBody），
// 避免 304 回放半截 JSON；同时避免异常响应体把状态文件撑到不可读。
const updateLastBodyMaxBytes = 1 << 20

// updateChannelState 单个更新通道的 API 配额状态。
// 目的：跨重启保留 ETag（304 不占配额）、限流冷却截止时间与最近一次成功结果
// （限流期间 stale-while-limited 回退）。
type updateChannelState struct {
	// ETag 最近一次 API 列表响应的 ETag，下次请求带 If-None-Match。
	ETag string `json:"etag,omitempty"`
	// LastBody 最近一次 API 列表成功响应的原始 JSON（304 时回放，避免重复解码失败）。
	LastBody string `json:"lastBody,omitempty"`
	// LastInfo 最近一次成功检查组装出的 UpdateInfo（限流冷却期无内存缓存时兜底回放）。
	LastInfo *UpdateInfo `json:"lastInfo,omitempty"`
	// CooldownUntil 限流冷却截止时间：此时间之前绝不再打 GitHub API。
	CooldownUntil time.Time `json:"cooldownUntil,omitempty"`
	// ResetAt GitHub 响应头给出的配额重置时间（随错误回给前端展示）。
	ResetAt time.Time `json:"resetAt,omitempty"`
}

// updateCheckStateFile 状态文件顶层结构。
type updateCheckStateFile struct {
	Channels map[string]updateChannelState `json:"channels"`
}

// updateStateStore 进程内缓存 + 可选文件持久化的 API 配额状态仓。
// 假设后端单实例运行（一个进程持有 data 卷）：状态文件的串行写由进程内互斥锁保证；
// 多实例并发写同一状态文件不在设计范围内。
type updateStateStore struct {
	mu       sync.Mutex
	dataDir  string
	filePath string
	state    updateCheckStateFile
	loaded   bool
}

func newUpdateStateStore(dataDir string) *updateStateStore {
	s := &updateStateStore{dataDir: dataDir}
	if dataDir != "" {
		s.filePath = filepath.Join(dataDir, updateStateFileName)
	}
	return s
}

// loadLocked 懒加载状态文件（失败按空状态处理，不影响检查主流程）；调用方必须已持锁。
func (s *updateStateStore) loadLocked() {
	if s.loaded {
		return
	}
	s.loaded = true
	if s.filePath == "" {
		return
	}
	raw, err := os.ReadFile(s.filePath)
	if err != nil {
		return
	}
	var f updateCheckStateFile
	if err := json.Unmarshal(raw, &f); err != nil {
		return
	}
	if f.Channels != nil {
		s.state.Channels = f.Channels
	}
}

// channel 返回某通道的状态副本（不存在返回零值）。
func (s *updateStateStore) channel(channel string) updateChannelState {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	if s.state.Channels == nil {
		return updateChannelState{}
	}
	return s.state.Channels[channel]
}

// mutate 持锁改某通道状态并持久化：快照、序列化、原子写都在同一把锁内串行完成，
// 避免两个 goroutine 并发改完各自回写、后写覆盖新状态。persist 失败不回滚内存状态
// （内存态优先，文件只是跨重启兜底）。
func (s *updateStateStore) mutate(channel string, fn func(*updateChannelState)) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	if s.state.Channels == nil {
		s.state.Channels = map[string]updateChannelState{}
	}
	cur := s.state.Channels[channel]
	fn(&cur)
	s.state.Channels[channel] = cur
	s.persistLocked()
}

// persistLocked 持锁原子写状态文件；dataDir 为空（裸机）时跳过。
func (s *updateStateStore) persistLocked() {
	if s.filePath == "" {
		return
	}
	raw, err := json.MarshalIndent(s.state, "", "  ")
	if err != nil {
		return
	}
	_ = selfupdate.WriteAtomic(s.filePath, raw, 0o644)
}

// saveSuccess 一次检查成功后：记录组装结果并清掉冷却。
// ETag/LastBody 只在本次来源真的带回值时覆盖：feed/静态源路径不带 API 列表 ETag，
// 不能把 API 路径上次持久化的 ETag/body 清空（否则回退 API 不再带 If-None-Match）。
func (s *updateStateStore) saveSuccess(channel, etag, body string, info *UpdateInfo) {
	s.mutate(channel, func(c *updateChannelState) {
		applyListBody(c, etag, body)
		c.LastInfo = cloneUpdateInfo(info)
		c.CooldownUntil = time.Time{}
		c.ResetAt = time.Time{}
	})
}

// saveListState 只持久化 API 列表 ETag/原始 body（供下次 304 回放），不触碰最近成功结果与冷却。
// 用于「本次检查因 release 缺 manifest 失败、但 API 列表本身成功」的 dev 通道分支：
// 列表状态仍然要落盘，否则下次检查又得带全量请求打匿名配额。
func (s *updateStateStore) saveListState(channel, etag, body string) {
	s.mutate(channel, func(c *updateChannelState) {
		applyListBody(c, etag, body)
	})
}

// applyListBody 按上限写入 ETag/LastBody：响应体超限时不存 body，并同时清掉 ETag——
// 否则 304 会回放被截断的半截 JSON，解码必然失败。入参为空时不覆盖既有值
// （feed/静态源路径不带 API 列表状态，不能把 API 路径上次持久化的值清空）。
func applyListBody(c *updateChannelState, etag, body string) {
	if len(body) > updateLastBodyMaxBytes {
		c.ETag = ""
		c.LastBody = ""
		return
	}
	if etag != "" {
		c.ETag = etag
	}
	if body != "" {
		c.LastBody = body
	}
}

// saveCooldown 一次限流后：记录冷却截止与重置时间；保留旧成功结果供 stale 回放。
func (s *updateStateStore) saveCooldown(channel string, cooldownUntil, resetAt time.Time) {
	s.mutate(channel, func(c *updateChannelState) {
		c.CooldownUntil = cooldownUntil
		c.ResetAt = resetAt
	})
}

// cooldownActive 当前是否处于限流冷却期；返回重置时间与持久化的旧成功结果（stale 回放用）。
func (s *updateStateStore) cooldownActive(channel string, now time.Time) (bool, time.Time, *UpdateInfo) {
	st := s.channel(channel)
	if st.CooldownUntil.IsZero() || !now.Before(st.CooldownUntil) {
		return false, time.Time{}, nil
	}
	return true, st.ResetAt, st.LastInfo
}
