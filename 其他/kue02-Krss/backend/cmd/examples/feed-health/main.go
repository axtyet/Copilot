// Command feed-health 示例插件「订阅源健康检查」的独立进程入口（外部插件）。
//
// 装：go build -o feed-health ./cmd/examples/feed-health
//
//	cp feed-health cmd/examples/feedhealth/plugin.json "$KRSS_DATA_DIR/plugins/feed-health/"
//
// 宿主 4~5 秒内发现并 spawn；启用后「设置 → 通用」里出现入口。
// 插件不碰网络：出网一律由宿主代抓（域名白名单 + 逐域名授权 + 限速 + 审计）。
package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/kue02/krss/sdk"
	"krss/backend/cmd/examples/feedhealth"
	"krss/backend/pkg/logger"
)

func main() {
	logger.Init(logger.ParseLevel(os.Getenv("KRSS_PLUGIN_LOG_LEVEL")))

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	if err := sdk.Serve(ctx, feedhealth.New()); err != nil {
		logger.Error("feed-health exited", "module", "feed-health", "action", "serve", "result", "failed", "error", err)
		os.Exit(1)
	}
}
