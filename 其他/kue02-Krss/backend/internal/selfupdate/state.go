package selfupdate

import (
	"bufio"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// data 卷内的文件名（与 docker/entrypoint.sh 约定一致，改一边必须同步另一边）。
const (
	CurrentFileName  = "current"
	VersionsDirName  = "versions"
	BackupsDirName   = "backups"
	PendingFileName  = "update-pending.env"
	ResultFileName   = "update-result.env"
	StateFileName    = "update-state.env"
	MarkerFileName   = ".selfmanaged"
)

// 更新阶段（写入 update-state.env 的 STATE，给 UI 轮询）。
const (
	StateIdle        = "idle"
	StateDownloading = "downloading"
	StateVerifying   = "verifying"
	StateExtracting  = "extracting"
	StateBackingUp   = "backing_up"
	StateSwitching   = "switching"
	StateRestarting  = "restarting"
	StateFailed      = "failed"
)

// 上次更新结果（update-result.env 的 RESULT）。
const (
	ResultOK         = "ok"
	ResultRolledBack = "rolled_back"
	ResultFailed     = "failed"
)

// PendingUpdate 对应 update-pending.env：切换中的版本、尝试次数与更新前备份。
type PendingUpdate struct {
	From    string
	To      string
	Attempt int
	Backup  string
	DB      string
}

// UpdateResult 上次更新/回滚的结果（update-result.env）。
type UpdateResult struct {
	Result    string
	From      string
	To        string
	Reason    string
	Backup    string
	UpdatedAt string
}

// UpdateStatus 更新器当前阶段（update-state.env），UI 轮询它显示进度/错误。
type UpdateStatus struct {
	State           string
	Progress        int
	DownloadedBytes int64
	TotalBytes      int64
	TargetVersion   string
	Error           string
	UpdatedAt       string
}

// Path helpers.

func VersionsDir(dataDir string) string { return filepath.Join(dataDir, VersionsDirName) }
func BackupsDir(dataDir string) string  { return filepath.Join(dataDir, BackupsDirName) }
func CurrentPath(dataDir string) string { return filepath.Join(dataDir, CurrentFileName) }
func PendingPath(dataDir string) string { return filepath.Join(dataDir, PendingFileName) }
func ResultPath(dataDir string) string  { return filepath.Join(dataDir, ResultFileName) }
func StatePath(dataDir string) string   { return filepath.Join(dataDir, StateFileName) }
func MarkerPath(dataDir string) string  { return filepath.Join(dataDir, MarkerFileName) }

// ReadEnvFile 读 KEY=value 文件（空行与 # 注释忽略；值取第一个 = 后面的全部内容）。
// 文件不存在返回空 map，不报错。不做 shell 展开，也不 source。
func ReadEnvFile(path string) map[string]string {
	out := map[string]string{}
	f, err := os.Open(path)
	if err != nil {
		return out
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 4096), 1<<20)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		key, val, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		out[strings.TrimSpace(key)] = strings.TrimSpace(val)
	}
	return out
}

// WriteEnvFile 按给定顺序原子写 KEY=value 文件（同目录临时文件 + rename）。
func WriteEnvFile(path string, pairs [][2]string) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	var b strings.Builder
	for _, kv := range pairs {
		// 值里不允许换行：环境文件是一行一个键值，换行会注入额外键。
		if strings.ContainsAny(kv[1], "\r\n") {
			return fmt.Errorf("env value for %s contains newline", kv[0])
		}
		fmt.Fprintf(&b, "%s=%s\n", kv[0], kv[1])
	}
	tmp, err := os.CreateTemp(dir, "."+filepath.Base(path)+".tmp-*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	if _, err := tmp.WriteString(b.String()); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Chmod(0o644); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	if err := os.Rename(tmpName, path); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	return nil
}

// WriteAtomic 写一个小文件（临时文件 + rename），给 current 指针与 .selfmanaged 用。
func WriteAtomic(path string, content []byte, perm os.FileMode) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, "."+filepath.Base(path)+".tmp-*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	if _, err := tmp.Write(content); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Chmod(perm); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	if err := os.Rename(tmpName, path); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	return nil
}

// ReadCurrentVersion 读 data/current 指针文件（不存在返回空串）。
func ReadCurrentVersion(dataDir string) string {
	b, err := os.ReadFile(CurrentPath(dataDir))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

// WriteCurrentVersion 原子更新 data/current 指针。
func WriteCurrentVersion(dataDir, version string) error {
	if !IsSafeVersion(version) {
		return fmt.Errorf("invalid version for current pointer: %q", version)
	}
	return WriteAtomic(CurrentPath(dataDir), []byte(version+"\n"), 0o644)
}

// ReadPending 读 update-pending.env；文件不存在返回 (nil, false, nil)。
func ReadPending(dataDir string) (*PendingUpdate, bool, error) {
	path := PendingPath(dataDir)
	if _, err := os.Stat(path); err != nil {
		if os.IsNotExist(err) {
			return nil, false, nil
		}
		return nil, false, err
	}
	env := ReadEnvFile(path)
	attempt := 0
	if raw := env["ATTEMPT"]; raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 0 {
			return nil, false, fmt.Errorf("invalid ATTEMPT in %s: %q", PendingFileName, raw)
		}
		attempt = n
	}
	return &PendingUpdate{
		From:    env["FROM"],
		To:      env["TO"],
		Attempt: attempt,
		Backup:  env["BACKUP"],
		DB:      env["DB"],
	}, true, nil
}

// WritePending 写 update-pending.env。
func WritePending(dataDir string, p PendingUpdate) error {
	return WriteEnvFile(PendingPath(dataDir), [][2]string{
		{"FROM", p.From},
		{"TO", p.To},
		{"ATTEMPT", strconv.Itoa(p.Attempt)},
		{"BACKUP", p.Backup},
		{"DB", p.DB},
	})
}

// ReadResult 读 update-result.env；不存在返回 nil。
func ReadResult(dataDir string) *UpdateResult {
	path := ResultPath(dataDir)
	if _, err := os.Stat(path); err != nil {
		return nil
	}
	env := ReadEnvFile(path)
	if env["RESULT"] == "" {
		return nil
	}
	return &UpdateResult{
		Result:    env["RESULT"],
		From:      env["FROM"],
		To:        env["TO"],
		Reason:    env["REASON"],
		Backup:    env["BACKUP"],
		UpdatedAt: env["UPDATED_AT"],
	}
}

// WriteResult 写 update-result.env。
func WriteResult(dataDir string, r UpdateResult) error {
	updatedAt := r.UpdatedAt
	if updatedAt == "" {
		updatedAt = time.Now().UTC().Format(time.RFC3339)
	}
	return WriteEnvFile(ResultPath(dataDir), [][2]string{
		{"RESULT", r.Result},
		{"FROM", r.From},
		{"TO", r.To},
		{"REASON", r.Reason},
		{"BACKUP", r.Backup},
		{"UPDATED_AT", updatedAt},
	})
}

// ReadStatus 读 update-state.env；不存在返回 State=idle。
func ReadStatus(dataDir string) UpdateStatus {
	st := UpdateStatus{State: StateIdle}
	if _, err := os.Stat(StatePath(dataDir)); err != nil {
		return st
	}
	env := ReadEnvFile(StatePath(dataDir))
	if env["STATE"] != "" {
		st.State = env["STATE"]
	}
	st.Progress, _ = strconv.Atoi(env["PROGRESS"])
	st.DownloadedBytes, _ = strconv.ParseInt(env["DOWNLOADED"], 10, 64)
	st.TotalBytes, _ = strconv.ParseInt(env["TOTAL"], 10, 64)
	st.TargetVersion = env["TARGET"]
	st.Error = env["ERROR"]
	st.UpdatedAt = env["UPDATED_AT"]
	return st
}

// WriteStatus 写 update-state.env。
func WriteStatus(dataDir string, st UpdateStatus) error {
	updatedAt := st.UpdatedAt
	if updatedAt == "" {
		updatedAt = time.Now().UTC().Format(time.RFC3339)
	}
	if st.State == "" {
		st.State = StateIdle
	}
	return WriteEnvFile(StatePath(dataDir), [][2]string{
		{"STATE", st.State},
		{"PROGRESS", strconv.Itoa(st.Progress)},
		{"DOWNLOADED", strconv.FormatInt(st.DownloadedBytes, 10)},
		{"TOTAL", strconv.FormatInt(st.TotalBytes, 10)},
		{"TARGET", st.TargetVersion},
		{"ERROR", st.Error},
		{"UPDATED_AT", updatedAt},
	})
}