package config

import (
	"os"
	"path/filepath"
	"strings"
)

const (
	AppName = "Krss"
	AppRepo = "https://github.com/kue02/Krss"
)

// 构建期通过 -ldflags -X 注入的版本信息（见 docker/Dockerfile 与 scripts/package-release.sh）。
// 本地 go build 不传 -X 时保持这里的默认值。
var (
	AppVersion   = "1.5.0"
	AppCommit    = ""
	AppBuildTime = ""
	// AppChannel 是这份构建自身的来源通道：stable（tag 正式发布）或 dev（main 推送的滚动构建）。
	// 用户选择的「更新通道」是另一回事，存在 settings 表的 update.channel 键里。
	AppChannel = "stable"
)

// KrssUserAgent identifies as Krss RSS reader
var KrssUserAgent = "Mozilla/5.0 (compatible; " + AppName + "/" + AppVersion + "; +" + AppRepo + ")"

// Chrome headers for TLS fingerprinting (must match azuretls Chrome profile version)
const (
	ChromeUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36"
	ChromeSecChUa   = `"Google Chrome";v="135", "Chromium";v="135", "Not-A.Brand";v="8"`
)

// DefaultUserAgent for RSS fetching
var DefaultUserAgent = KrssUserAgent

type Config struct {
	Addr          string
	DBPath        string
	DataDir       string
	StaticDir     string
	LogLevel      string
	EnableSwagger bool
	PprofAddr     string
	// UpdateMode 为 "managed" 表示进程由容器引导器从数据卷里拉起（entrypoint 注入），
	// 才允许在软件内自更新。本机 go run / 裸机二进制的值为空：不显示也不接受更新操作。
	UpdateMode string
	// UpdateBaseURL 非空时更新检查/下载走静态源：{base}/{channel}/manifest.json 与同目录资产
	// （本地模拟演练、自建镜像源用）；为空走 GitHub Release。
	UpdateBaseURL string
	// UpdateFeedURL 静态更新 feed 根地址（可含 {channel} 占位符；为空按 AppRepo 派生
	// jsDelivr / raw.githubusercontent.com 候选）。仅在 UpdateBaseURL 为空时生效。
	UpdateFeedURL string
}

func Load() Config {
	addr := os.Getenv("KRSS_ADDR")
	if addr == "" {
		addr = ":8090"
	}
	dataDir := os.Getenv("KRSS_DATA_DIR")
	if dataDir == "" {
		dataDir = "./data"
	}
	path := os.Getenv("KRSS_DB_PATH")
	if path == "" {
		path = filepath.Join(dataDir, "krss.db")
	}
	staticDir := os.Getenv("KRSS_STATIC_DIR")
	if staticDir == "" {
		staticDir = detectStaticDir()
	}

	logLevel := os.Getenv("KRSS_LOG_LEVEL")
	if logLevel == "" {
		logLevel = "info"
	}

	enableSwagger := os.Getenv("KRSS_SWAGGER") == "true"
	pprofAddr := os.Getenv("KRSS_PPROF_ADDR")
	if os.Getenv("KRSS_ENABLE_PPROF") == "true" && pprofAddr == "" {
		pprofAddr = "127.0.0.1:6060"
	}

	return Config{
		Addr:          addr,
		DBPath:        filepath.Clean(path),
		DataDir:       filepath.Clean(dataDir),
		StaticDir:     filepath.Clean(staticDir),
		LogLevel:      logLevel,
		EnableSwagger: enableSwagger,
		PprofAddr:     pprofAddr,
		UpdateMode:    os.Getenv("KRSS_UPDATE_MODE"),
		UpdateBaseURL: strings.TrimRight(strings.TrimSpace(os.Getenv("KRSS_UPDATE_BASE_URL")), "/"),
		UpdateFeedURL: strings.TrimRight(strings.TrimSpace(os.Getenv("KRSS_UPDATE_FEED_URL")), "/"),
	}
}

func detectStaticDir() string {
	candidates := []string{
		"./frontend/dist",
		"../frontend/dist",
	}
	for _, candidate := range candidates {
		indexPath := filepath.Join(candidate, "index.html")
		if info, err := os.Stat(indexPath); err == nil && !info.IsDir() {
			return candidate
		}
	}
	return "./frontend/dist"
}
