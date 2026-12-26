package selfupdate

import (
	"archive/tar"
	"compress/gzip"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"

	"krss/backend/internal/config"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

const (
	// downloadTimeout 单个运行包下载的总超时（几十 MB 的包在慢网/代理下也够用）。
	downloadTimeout = 30 * time.Minute
	// maxPackageBytes 运行包大小硬上限（manifest 声明的大小也受它约束）。
	maxPackageBytes = 512 << 20
	// maxExtractBytes 解包后总大小上限，防止压缩炸弹。
	maxExtractBytes = 1 << 30
	// selfCheckTimeout 执行新二进制 --version 的超时。
	selfCheckTimeout = 20 * time.Second
	// restartDelay 让 HTTP 响应先写完再触发优雅退出（SIGTERM）。
	restartDelay = 300 * time.Millisecond

	tempDownloadPrefix = ".download-"
	tempExtractPrefix  = ".extract-"
	tempTrashPrefix    = ".trash-"
)

var (
	// ErrInstallInProgress 已有安装在进行，拒绝并发操作。
	ErrInstallInProgress = errors.New("update install already in progress")
	// ErrInstallNotRunning 当前没有进行中的安装（取消请求来晚了/重复取消）。
	ErrInstallNotRunning = errors.New("no update install in progress")
	// ErrCancelTooLate 安装已不在下载阶段（校验/解包/备份/切换/重启），不再允许取消。
	ErrCancelTooLate = errors.New("update install can no longer be cancelled")
	// ErrInstallCancelled 安装被用户取消（内部信号：最终状态回到 idle，不记失败）。
	ErrInstallCancelled = errors.New("update install cancelled")
)

// InstallerConfig 更新器依赖的环境（由 service 装配时传入）。
type InstallerConfig struct {
	DataDir        string
	CurrentVersion string
	CurrentCommit  string
	CurrentBuiltAt string
	DBPath         string
	DB             *sql.DB
	Arch           string
	// AllowedHosts 下载 URL（含重定向每一跳）允许的主机名白名单。
	AllowedHosts []string
	// AllowHTTP 仅本地模拟 / 自建 http 源时打开；GitHub 模式必须 HTTPS。
	AllowHTTP     bool
	ClientFactory *network.ClientFactory
	// Restart 触发进程优雅退出（默认给自己发 os.Interrupt，由 main 的信号处理走正常关停）；
	// 测试里可注入空函数。
	Restart func()
}

// InstallPlan 一次安装动作需要的全部输入。
type InstallPlan struct {
	Manifest Manifest
	Asset    ManifestAsset
	AssetURL string
	// ForceProxyURL 非空时下载强制走这个代理，绕开域名规则与智能档（直连探测/域记忆）。
	// 空串 = 沿用客户端工厂的默认代理策略。
	ForceProxyURL string
}

// BinaryVersion 是 `krss-server --version` 的输出。
type BinaryVersion struct {
	Version       string `json:"version"`
	Commit        string `json:"commit"`
	BuiltAt       string `json:"builtAt"`
	Channel       string `json:"channel"`
	SchemaVersion int    `json:"schemaVersion"`
}

// Installer 负责下载、校验、解包、备份与切换（单飞：同一时刻只允许一个动作）。
type Installer struct {
	cfg InstallerConfig

	mu      sync.Mutex
	running bool
	// phase 当前安装阶段（与 update-state.env 的 STATE 同步）；Cancel 据它判断是否已来不及取消。
	phase  string
	cancel context.CancelFunc
}

// NewInstaller 创建更新器。
func NewInstaller(cfg InstallerConfig) *Installer {
	if cfg.Arch == "" {
		cfg.Arch = runtime.GOARCH
	}
	if cfg.DBPath == "" {
		cfg.DBPath = filepath.Join(cfg.DataDir, "krss.db")
	}
	if cfg.Restart == nil {
		cfg.Restart = defaultRestart
	}
	return &Installer{cfg: cfg}
}

func defaultRestart() {
	// 交给 main 里已有的 SIGINT/SIGTERM 处理做优雅关停（router.Shutdown 等），
	// 进程退出后由容器的 restart 策略拉起 entrypoint 按新 current 启动。
	if p, err := os.FindProcess(os.Getpid()); err == nil {
		_ = p.Signal(os.Interrupt)
	}
}

// Running 是否正在安装/回滚。
func (i *Installer) Running() bool {
	i.mu.Lock()
	defer i.mu.Unlock()
	return i.running
}

// ValidateDownloadURL 校验下载地址：协议 + 主机白名单（重定向每一跳都会调它）。
func ValidateDownloadURL(raw string, allowedHosts []string, allowHTTP bool) error {
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" {
		return fmt.Errorf("invalid download url %q", raw)
	}
	switch u.Scheme {
	case "https":
	case "http":
		if !allowHTTP {
			return fmt.Errorf("insecure download url: %s", raw)
		}
	default:
		return fmt.Errorf("unsupported download scheme %q", u.Scheme)
	}
	host := strings.ToLower(u.Hostname())
	for _, h := range allowedHosts {
		if host == strings.ToLower(strings.TrimSpace(h)) {
			return nil
		}
	}
	return fmt.Errorf("download host not allowed: %s", host)
}

func (p *InstallPlan) validate(arch string, allowedHosts []string, allowHTTP bool) error {
	if err := p.Manifest.Validate(); err != nil {
		return err
	}
	if p.Asset.Arch != arch {
		return fmt.Errorf("asset arch %s does not match runtime %s", p.Asset.Arch, arch)
	}
	if p.Asset.Size > maxPackageBytes {
		return fmt.Errorf("asset too large: %d bytes", p.Asset.Size)
	}
	asset, ok := p.Manifest.AssetFor(arch)
	if !ok || !asset.equal(p.Asset) {
		return fmt.Errorf("asset is not part of manifest")
	}
	if err := ValidateDownloadURL(p.AssetURL, allowedHosts, allowHTTP); err != nil {
		return err
	}
	return nil
}

func (a ManifestAsset) equal(b ManifestAsset) bool {
	return a.Arch == b.Arch && a.Name == b.Name && a.Size == b.Size && strings.EqualFold(a.SHA256, b.SHA256)
}

// Start 异步开始安装：写完初始状态即返回；失败原因写进 update-state.env（STATE=failed + ERROR）。
func (i *Installer) Start(plan InstallPlan) error {
	if err := plan.validate(i.cfg.Arch, i.cfg.AllowedHosts, i.cfg.AllowHTTP); err != nil {
		return err
	}
	if i.cfg.DB == nil {
		return errors.New("database handle is not configured")
	}

	runCtx, cancel := context.WithCancel(context.Background())
	i.mu.Lock()
	if i.running {
		i.mu.Unlock()
		cancel()
		return ErrInstallInProgress
	}
	i.running = true
	i.phase = StateDownloading
	i.cancel = cancel
	i.mu.Unlock()

	initial := UpdateStatus{
		State:         StateDownloading,
		Progress:      0,
		TotalBytes:    plan.Asset.Size,
		TargetVersion: plan.Manifest.Version,
	}
	if err := i.writeStatus(initial); err != nil {
		cancel()
		i.mu.Lock()
		i.running = false
		i.phase = ""
		i.cancel = nil
		i.mu.Unlock()
		return fmt.Errorf("write update state: %w", err)
	}

	go func() {
		err := i.run(runCtx, plan)
		if err != nil && (errors.Is(err, ErrInstallCancelled) || errors.Is(err, context.Canceled)) {
			// 用户取消：锁内一次完成「清运行态 + 写 idle」，保证前端看到 idle 立刻重新 Apply 时
			// 不会吃到 ErrInstallInProgress，也不会被旧 goroutine 的 defer 误清掉新运行态。
			// 临时文件由 run 的 defer 清理。
			cancel()
			i.mu.Lock()
			i.running = false
			i.phase = ""
			i.cancel = nil
			_ = i.writeStatus(UpdateStatus{
				State:         StateIdle,
				TargetVersion: plan.Manifest.Version,
			})
			i.mu.Unlock()
			logger.Info("self-update cancelled",
				"module", "service", "action", "self-update", "resource", "update",
				"result", "cancelled", "target", plan.Manifest.Version)
			return
		}
		// 其它路径（成功/失败）：保持「状态写完后清理运行态」的顺序，由 defer 收尾。
		defer func() {
			cancel()
			i.mu.Lock()
			i.running = false
			i.phase = ""
			i.cancel = nil
			i.mu.Unlock()
		}()
		if err != nil {
			logger.Error("self-update failed",
				"module", "service", "action", "self-update", "resource", "update",
				"result", "failed", "target", plan.Manifest.Version, "error", err)
			i.setFailed(plan.Manifest.Version, plan.Asset.Size, err)
		}
	}()
	return nil
}

// Cancel 取消正在进行的安装：仅 downloading 阶段允许取消；
// 进入校验 / 解包 / 备份 / 切换 / 重启任何后续阶段都返回 ErrCancelTooLate，
// 避免取消留下未引用的版本目录或半截备份。
// 这只是发出取消信号，最终状态由后台 goroutine 清理后写回 idle。
func (i *Installer) Cancel() error {
	i.mu.Lock()
	defer i.mu.Unlock()
	if !i.running {
		return ErrInstallNotRunning
	}
	if i.phase != StateDownloading {
		return ErrCancelTooLate
	}
	if i.cancel != nil {
		i.cancel()
	}
	return nil
}

func (i *Installer) run(ctx context.Context, plan InstallPlan) error {
	versionsDir := VersionsDir(i.cfg.DataDir)
	if err := os.MkdirAll(versionsDir, 0o755); err != nil {
		return fmt.Errorf("create versions dir: %w", err)
	}
	if err := os.MkdirAll(BackupsDir(i.cfg.DataDir), 0o755); err != nil {
		return fmt.Errorf("create backups dir: %w", err)
	}
	i.cleanTempDirs()

	// 1) 下载 + 边下边算 sha256（download 内校验大小与哈希）
	archivePath := filepath.Join(versionsDir, tempDownloadPrefix+randomSuffix())
	defer os.Remove(archivePath)
	if err := i.download(ctx, plan, archivePath); err != nil {
		if ctx.Err() != nil {
			return ErrInstallCancelled
		}
		return fmt.Errorf("download: %w", err)
	}

	// 2) 校验阶段（哈希已在下载时核对完）
	if err := i.advancePhase(ctx, plan, StateVerifying, 100, plan.Asset.Size); err != nil {
		return err
	}

	// 3) 解包到临时目录 + 自检
	if err := i.advancePhase(ctx, plan, StateExtracting, 100, plan.Asset.Size); err != nil {
		return err
	}
	extractDir := filepath.Join(versionsDir, tempExtractPrefix+randomSuffix())
	moved := false
	defer func() {
		if !moved {
			_ = os.RemoveAll(extractDir)
		}
	}()
	if err := os.MkdirAll(extractDir, 0o755); err != nil {
		return fmt.Errorf("create extract dir: %w", err)
	}
	if err := ExtractRuntimePackage(archivePath, extractDir); err != nil {
		if ctx.Err() != nil {
			return ErrInstallCancelled
		}
		return fmt.Errorf("extract: %w", err)
	}
	if ctx.Err() != nil {
		return ErrInstallCancelled
	}
	// 解包后立即跑新二进制 --version 自检：核对版本/提交/schema（noexec 挂载卷也会在这里暴露）。
	bv, err := CheckBinaryVersion(filepath.Join(extractDir, "krss-server"))
	if err != nil {
		return fmt.Errorf("self-check: %w", err)
	}
	if bv.Version != plan.Manifest.Version {
		return fmt.Errorf("self-check: binary version %q != manifest %q", bv.Version, plan.Manifest.Version)
	}
	if plan.Manifest.Commit != "" && bv.Commit != plan.Manifest.Commit {
		return fmt.Errorf("self-check: binary commit %q != manifest %q", bv.Commit, plan.Manifest.Commit)
	}
	if bv.SchemaVersion != plan.Manifest.SchemaVersion {
		return fmt.Errorf("self-check: binary schema %d != manifest %d", bv.SchemaVersion, plan.Manifest.SchemaVersion)
	}
	if ctx.Err() != nil {
		return ErrInstallCancelled
	}

	// 落位成正式版本目录（同文件系统 rename 原子；若同版本目录已存在则先挪走再替换）。
	targetDir := filepath.Join(versionsDir, plan.Manifest.Version)
	if _, err := os.Stat(targetDir); err == nil {
		trash := filepath.Join(versionsDir, tempTrashPrefix+randomSuffix())
		if err := os.Rename(targetDir, trash); err != nil {
			return fmt.Errorf("replace existing version dir: %w", err)
		}
		_ = os.RemoveAll(trash)
	}
	if err := os.Rename(extractDir, targetDir); err != nil {
		return fmt.Errorf("install version dir: %w", err)
	}
	moved = true

	// 4) 备份数据库（VACUUM INTO 一致性快照；必须在切 current 之前完成）
	if err := i.advancePhase(ctx, plan, StateBackingUp, 100, plan.Asset.Size); err != nil {
		return err
	}
	backupPath, err := BackupDatabase(ctx, i.cfg.DB, BackupsDir(i.cfg.DataDir), i.cfg.CurrentVersion)
	if err != nil {
		if ctx.Err() != nil {
			return ErrInstallCancelled
		}
		return fmt.Errorf("backup database: %w", err)
	}
	i.pruneBackups(3)

	// 5) 切换：.selfmanaged → update-pending.env → current 指针。
	// advancePhase 在锁内校验未取消并把 phase 置为 switching：这之后 Cancel 会返回 ErrCancelTooLate，
	// 保证不会出现「已经开始改 current 却被取消」的半切换状态。
	if err := i.advancePhase(ctx, plan, StateSwitching, 100, plan.Asset.Size); err != nil {
		return err
	}
	if err := i.armSwitch(plan.Manifest.Version, backupPath); err != nil {
		return fmt.Errorf("switch version: %w", err)
	}
	i.pruneVersions(plan.Manifest.Version, 3)

	// 6) 重启（信号触发优雅关停，容器 restart 策略拉起 entrypoint）。
	i.triggerRestart(ctx, plan)
	return nil
}

// triggerRestart 写入 restarting 状态并触发重启。此时 current 已经切换成功，
// 重启阶段状态文件写失败只记 warning、不得中止 Restart()，避免出现「版本已切却报更新失败」。
func (i *Installer) triggerRestart(ctx context.Context, plan InstallPlan) {
	if err := i.advancePhase(ctx, plan, StateRestarting, 100, plan.Asset.Size); err != nil {
		logger.Warn("self-update: write restarting state failed, continuing restart",
			"module", "service", "action", "self-update", "resource", "update",
			"target", plan.Manifest.Version, "error", err)
	}
	time.Sleep(restartDelay)
	i.cfg.Restart()
}

func (i *Installer) writeStatus(st UpdateStatus) error {
	return WriteStatus(i.cfg.DataDir, st)
}

// advancePhase 进入下一阶段：在锁内检查取消信号并同步 phase（与 Cancel 互斥），
// 再写状态文件。已取消时返回 ErrInstallCancelled，调用方据此中止后续步骤。
func (i *Installer) advancePhase(ctx context.Context, plan InstallPlan, state string, progress int, downloaded int64) error {
	i.mu.Lock()
	defer i.mu.Unlock()
	if ctx.Err() != nil {
		return ErrInstallCancelled
	}
	i.phase = state
	return i.writeStatus(UpdateStatus{
		State:           state,
		Progress:        progress,
		DownloadedBytes: downloaded,
		TotalBytes:      plan.Asset.Size,
		TargetVersion:   plan.Manifest.Version,
	})
}

func (i *Installer) writeProgress(plan InstallPlan, downloaded int64, state string) {
	progress := 0
	if plan.Asset.Size > 0 {
		progress = int(downloaded * 100 / plan.Asset.Size)
	}
	if progress > 99 && state == StateDownloading {
		progress = 99
	}
	_ = i.writeStatus(UpdateStatus{
		State:           state,
		Progress:        progress,
		DownloadedBytes: downloaded,
		TotalBytes:      plan.Asset.Size,
		TargetVersion:   plan.Manifest.Version,
	})
}

func (i *Installer) setFailed(target string, total int64, cause error) {
	st := ReadStatus(i.cfg.DataDir)
	st.State = StateFailed
	st.Error = cause.Error()
	st.TargetVersion = target
	if st.TotalBytes == 0 {
		st.TotalBytes = total
	}
	st.UpdatedAt = ""
	_ = WriteStatus(i.cfg.DataDir, st)
}

func (i *Installer) newDownloadClient(ctx context.Context, forcedProxyURL string) (*http.Client, error) {
	var base *http.Client
	switch {
	case i.cfg.ClientFactory != nil:
		if forcedProxyURL != "" {
			// 「使用代理下载」：绕开域名规则与智能档，固定走用户配置的全局代理。
			c, err := i.cfg.ClientFactory.NewHTTPClientWithForcedProxy(ctx, forcedProxyURL, 0)
			if err != nil {
				return nil, err
			}
			base = c
		} else {
			// timeout=0：整体超时交给 ctx（30 分钟），避免大包在慢网被 10s 掐断。
			base = i.cfg.ClientFactory.NewHTTPClient(ctx, 0)
		}
	case forcedProxyURL != "":
		c, err := network.NewClientFactory(nil, nil).NewHTTPClientWithForcedProxy(ctx, forcedProxyURL, 0)
		if err != nil {
			return nil, err
		}
		base = c
	default:
		base = &http.Client{}
	}
	// 复制一份再挂 CheckRedirect，避免改到工厂共享/测试注入的 client。
	c := *base
	c.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		if len(via) >= 10 {
			return errors.New("too many redirects")
		}
		// GitHub Release 资产会 302 到 objects.githubusercontent.com / release-assets.githubusercontent.com，逐跳校验。
		return ValidateDownloadURL(req.URL.String(), i.cfg.AllowedHosts, i.cfg.AllowHTTP)
	}
	return &c, nil
}

func (i *Installer) download(ctx context.Context, plan InstallPlan, dest string) error {
	ctx, cancel := context.WithTimeout(ctx, downloadTimeout)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, plan.AssetURL, nil)
	if err != nil {
		return fmt.Errorf("build request: %w", err)
	}
	req.Header.Set("User-Agent", config.KrssUserAgent)
	// api.github.com 的 release asset 接口要 Accept: application/octet-stream 才返回二进制内容，
	// 否则回的是附件元数据 JSON；其他下载源（github.com / 静态源）会忽略这个头。
	req.Header.Set("Accept", "application/octet-stream")

	client, err := i.newDownloadClient(ctx, plan.ForceProxyURL)
	if err != nil {
		return fmt.Errorf("build download client: %w", err)
	}
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("request asset: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 256))
		return fmt.Errorf("http %d: %s", resp.StatusCode, strings.TrimSpace(string(body)))
	}
	if resp.ContentLength > 0 && resp.ContentLength != plan.Asset.Size {
		return fmt.Errorf("size mismatch: server %d != manifest %d", resp.ContentLength, plan.Asset.Size)
	}

	f, err := os.OpenFile(dest, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644)
	if err != nil {
		return fmt.Errorf("create temp file: %w", err)
	}
	closed := false
	defer func() {
		if !closed {
			_ = f.Close()
		}
	}()

	hasher := sha256.New()
	buf := make([]byte, 64*1024)
	var written int64
	lastFlush := time.Now()
	for {
		n, readErr := resp.Body.Read(buf)
		if n > 0 {
			written += int64(n)
			if written > plan.Asset.Size {
				return fmt.Errorf("asset larger than manifest size %d", plan.Asset.Size)
			}
			if _, err := f.Write(buf[:n]); err != nil {
				return fmt.Errorf("write temp file: %w", err)
			}
			_, _ = hasher.Write(buf[:n])
			if time.Since(lastFlush) >= 500*time.Millisecond {
				lastFlush = time.Now()
				i.writeProgress(plan, written, StateDownloading)
			}
		}
		if readErr == io.EOF {
			break
		}
		if readErr != nil {
			return fmt.Errorf("read response: %w", readErr)
		}
	}
	if err := f.Close(); err != nil {
		return fmt.Errorf("close temp file: %w", err)
	}
	closed = true
	if written != plan.Asset.Size {
		return fmt.Errorf("downloaded %d bytes != manifest size %d", written, plan.Asset.Size)
	}
	sum := hex.EncodeToString(hasher.Sum(nil))
	if !strings.EqualFold(sum, plan.Asset.SHA256) {
		return fmt.Errorf("sha256 mismatch: got %s, want %s", sum, plan.Asset.SHA256)
	}
	return nil
}

// armSwitch 准备切换：先写 .selfmanaged（entrypoint 只在有 marker 时认 current），
// 再写 update-pending.env（FROM/TO/ATTEMPT=0/BACKUP/DB），最后原子改 current 指针。
func (i *Installer) armSwitch(to, backupPath string) error {
	marker := MarkerPath(i.cfg.DataDir)
	if _, err := os.Stat(marker); err != nil {
		if err := WriteAtomic(marker, []byte(time.Now().UTC().Format(time.RFC3339)+"\n"), 0o644); err != nil {
			return fmt.Errorf("write selfmanaged marker: %w", err)
		}
	}
	pending := PendingUpdate{
		From:    i.cfg.CurrentVersion,
		To:      to,
		Attempt: 0,
		Backup:  backupPath,
		DB:      i.cfg.DBPath,
	}
	if err := WritePending(i.cfg.DataDir, pending); err != nil {
		return fmt.Errorf("write pending file: %w", err)
	}
	if err := WriteCurrentVersion(i.cfg.DataDir, to); err != nil {
		return fmt.Errorf("write current pointer: %w", err)
	}
	return nil
}

func dirHasRuntime(dir string) bool {
	if st, err := os.Stat(filepath.Join(dir, "krss-server")); err != nil || st.IsDir() {
		return false
	}
	if st, err := os.Stat(filepath.Join(dir, "dist", "index.html")); err != nil || st.IsDir() {
		return false
	}
	return true
}

// ExtractRuntimePackage 安全解包运行包（tar.gz）到 destDir：
// 只接受 krss-server 与 dist/** 的普通文件/目录；拒绝绝对路径、..、符号/硬链接与设备文件。
func ExtractRuntimePackage(archivePath, destDir string) error {
	f, err := os.Open(archivePath)
	if err != nil {
		return err
	}
	defer f.Close()
	gz, err := gzip.NewReader(f)
	if err != nil {
		return fmt.Errorf("open gzip: %w", err)
	}
	defer gz.Close()

	tr := tar.NewReader(gz)
	var total int64
	for {
		hdr, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return fmt.Errorf("read tar: %w", err)
		}

		name := strings.TrimPrefix(hdr.Name, "./")
		if name == "" || name == "." {
			continue
		}
		if strings.HasPrefix(name, "/") || strings.Contains(name, `\`) {
			return fmt.Errorf("unsafe path in package: %q", hdr.Name)
		}
		clean := path.Clean(name)
		if clean == ".." || strings.HasPrefix(clean, "../") {
			return fmt.Errorf("unsafe path in package: %q", hdr.Name)
		}
		allowed := clean == "krss-server" || clean == "dist" || strings.HasPrefix(clean, "dist/")
		if !allowed {
			return fmt.Errorf("unexpected entry in package: %q", hdr.Name)
		}
		target := filepath.Join(destDir, filepath.FromSlash(clean))
		// 双保险：清理后的目标必须在 destDir 之下。
		rel, err := filepath.Rel(destDir, target)
		if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			return fmt.Errorf("unsafe path in package: %q", hdr.Name)
		}

		switch hdr.Typeflag {
		case tar.TypeDir:
			if err := os.MkdirAll(target, 0o755); err != nil {
				return err
			}
		case tar.TypeReg:
			if clean == "krss-server" && hdr.Size > maxExtractBytes {
				return fmt.Errorf("krss-server too large: %d", hdr.Size)
			}
			total += hdr.Size
			if total > maxExtractBytes {
				return fmt.Errorf("package expands beyond %d bytes", int64(maxExtractBytes))
			}
			if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
				return err
			}
			mode := os.FileMode(0o644)
			if clean == "krss-server" {
				mode = 0o755
			}
			out, err := os.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
			if err != nil {
				return err
			}
			if _, err := io.CopyN(out, tr, hdr.Size); err != nil {
				_ = out.Close()
				return fmt.Errorf("extract %s: %w", clean, err)
			}
			if err := out.Close(); err != nil {
				return err
			}
		default:
			return fmt.Errorf("unsupported tar entry type %d for %q", hdr.Typeflag, hdr.Name)
		}
	}

	if st, err := os.Stat(filepath.Join(destDir, "krss-server")); err != nil || st.IsDir() {
		return errors.New("package missing krss-server")
	}
	if err := os.Chmod(filepath.Join(destDir, "krss-server"), 0o755); err != nil {
		return err
	}
	if st, err := os.Stat(filepath.Join(destDir, "dist", "index.html")); err != nil || st.IsDir() {
		return errors.New("package missing dist/index.html")
	}
	return nil
}

// CheckBinaryVersion 执行 `<serverPath> --version` 并解析 JSON 输出。
func CheckBinaryVersion(serverPath string) (*BinaryVersion, error) {
	ctx, cancel := context.WithTimeout(context.Background(), selfCheckTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, serverPath, "--version")
	out, err := cmd.Output()
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			return nil, fmt.Errorf("run --version: %w: %s", err, strings.TrimSpace(string(exitErr.Stderr)))
		}
		return nil, fmt.Errorf("run --version: %w", err)
	}
	var bv BinaryVersion
	if err := json.Unmarshal([]byte(strings.TrimSpace(string(out))), &bv); err != nil {
		return nil, fmt.Errorf("decode --version output: %w", err)
	}
	if bv.Version == "" {
		return nil, errors.New("--version output missing version")
	}
	return &bv, nil
}

// BackupDatabase 用 VACUUM INTO 生成一致性快照（不是 cp，避免 WAL 下拷到半个事务）。
func BackupDatabase(ctx context.Context, db *sql.DB, backupsDir, fromVersion string) (string, error) {
	if db == nil {
		return "", errors.New("database handle is nil")
	}
	if err := os.MkdirAll(backupsDir, 0o755); err != nil {
		return "", err
	}
	safeFrom := strings.Map(func(r rune) rune {
		ok := (r >= '0' && r <= '9') || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || r == '.' || r == '-' || r == '+'
		if ok {
			return r
		}
		return '_'
	}, fromVersion)
	if safeFrom == "" {
		safeFrom = "unknown"
	}
	now := time.Now().UTC()
	backupPath := filepath.Join(backupsDir, fmt.Sprintf("krss-%s-%s.db", safeFrom, now.Format("20060102-150405")))
	if _, err := os.Stat(backupPath); err == nil {
		// 同一秒内重复备份：加毫秒后缀避免 VACUUM INTO 撞到已存在文件。
		backupPath = filepath.Join(backupsDir, fmt.Sprintf("krss-%s-%s-%03d.db", safeFrom, now.Format("20060102-150405"), now.Nanosecond()/1e6))
	}
	quoted := strings.ReplaceAll(backupPath, "'", "''")
	if _, err := db.ExecContext(ctx, fmt.Sprintf("VACUUM INTO '%s'", quoted)); err != nil {
		return "", fmt.Errorf("VACUUM INTO: %w", err)
	}
	return backupPath, nil
}

// UserVersion 读 SQLite 的 PRAGMA user_version（当前库的结构版本）。
func UserVersion(ctx context.Context, db *sql.DB) (int, error) {
	var v int
	if err := db.QueryRowContext(ctx, `PRAGMA user_version`).Scan(&v); err != nil {
		return 0, err
	}
	return v, nil
}

func (i *Installer) pruneBackups(keep int) {
	dir := BackupsDir(i.cfg.DataDir)
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	type item struct {
		name string
		mod  time.Time
	}
	var items []item
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".db") {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		items = append(items, item{name: e.Name(), mod: info.ModTime()})
	}
	sort.Slice(items, func(a, b int) bool { return items[a].mod.After(items[b].mod) })
	for idx := keep; idx < len(items); idx++ {
		_ = os.Remove(filepath.Join(dir, items[idx].name))
	}
}

// pruneVersions 保留 target + 当前运行版本，再用最近的其它版本补足到 keep 个，其余删除。
func (i *Installer) pruneVersions(target string, keep int) {
	dir := VersionsDir(i.cfg.DataDir)
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	type item struct {
		name string
		mod  time.Time
	}
	var items []item
	for _, e := range entries {
		name := e.Name()
		if !e.IsDir() || strings.HasPrefix(name, ".") {
			continue
		}
		if !dirHasRuntime(filepath.Join(dir, name)) {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		items = append(items, item{name: name, mod: info.ModTime()})
	}
	sort.Slice(items, func(a, b int) bool { return items[a].mod.After(items[b].mod) })
	kept := map[string]bool{target: true, i.cfg.CurrentVersion: true}
	for _, it := range items {
		if kept[it.name] {
			continue
		}
		if len(kept) < keep {
			kept[it.name] = true
			continue
		}
		_ = os.RemoveAll(filepath.Join(dir, it.name))
	}
}

func (i *Installer) cleanTempDirs() {
	dir := VersionsDir(i.cfg.DataDir)
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, e := range entries {
		name := e.Name()
		if strings.HasPrefix(name, tempDownloadPrefix) || strings.HasPrefix(name, tempExtractPrefix) || strings.HasPrefix(name, tempTrashPrefix) {
			_ = os.RemoveAll(filepath.Join(dir, name))
		}
	}
}

func randomSuffix() string {
	var b [6]byte
	if _, err := rand.Read(b[:]); err != nil {
		return fmt.Sprintf("%d", time.Now().UnixNano())
	}
	return hex.EncodeToString(b[:])
}

// MarkBootSuccess 由 main 在 HTTP 监听成功后调用：
//   - 有 pending：说明这是被拉起的新版本且启动成功 → 写 result=ok、删 pending、状态回 idle；
//   - 无 pending 但状态卡在中间阶段：说明切换前进程就退出了 → 状态自愈为 idle（保留上次结果）。
func MarkBootSuccess(dataDir string) {
	pending, ok, err := ReadPending(dataDir)
	if err != nil {
		logger.Warn("self-update: read pending failed", "module", "service", "action", "self-update-confirm", "resource", "update", "result", "failed", "error", err)
	}
	if ok && pending != nil {
		if err := WriteResult(dataDir, UpdateResult{
			Result: ResultOK,
			From:   pending.From,
			To:     pending.To,
			Backup: pending.Backup,
		}); err != nil {
			logger.Error("self-update: write result failed", "module", "service", "action", "self-update-confirm", "resource", "update", "result", "failed", "error", err)
		}
		if err := os.Remove(PendingPath(dataDir)); err != nil && !os.IsNotExist(err) {
			logger.Error("self-update: remove pending failed", "module", "service", "action", "self-update-confirm", "resource", "update", "result", "failed", "error", err)
		}
		st := ReadStatus(dataDir)
		if pending.To != "" {
			st.TargetVersion = pending.To
		}
		st.State = StateIdle
		st.Progress = 100
		st.Error = ""
		st.UpdatedAt = ""
		_ = WriteStatus(dataDir, st)
		logger.Info("self-update confirmed", "module", "service", "action", "self-update-confirm", "resource", "update", "result", "ok", "from", pending.From, "to", pending.To)
		return
	}

	st := ReadStatus(dataDir)
	switch st.State {
	case StateDownloading, StateVerifying, StateExtracting, StateBackingUp, StateSwitching, StateRestarting:
		st.State = StateIdle
		st.Error = ""
		st.UpdatedAt = ""
		_ = WriteStatus(dataDir, st)
	}
}
