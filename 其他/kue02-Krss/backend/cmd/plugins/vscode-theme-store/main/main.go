// Command vscode-theme-store 外部插件「VS Code 主题商店」的进程入口。
//
// 装：
//
//	go build -o vscode-theme-store ./cmd/plugins/vscode-theme-store/main
//	cp vscode-theme-store cmd/plugins/vscode-theme-store/plugin.json "$KRSS_DATA_DIR/plugins/vscode-theme-store/"
//
// 宿主 4~5 秒内发现并 spawn；启用后「设置 → 外观」里出现入口。
// 插件自己跑不起来（要宿主注入 KRSS_PLUGIN_SOCKET/TOKEN），这正是外部插件的前提。
// 插件不碰网络：出网一律由宿主代抓（域名白名单 + 逐域名授权 + 限速 + 审计）。
package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/kue02/krss/sdk"

	vscodethemestore "krss/backend/cmd/plugins/vscode-theme-store"
	"krss/backend/pkg/logger"
)

func main() {
	logger.Init(logger.ParseLevel(os.Getenv("KRSS_PLUGIN_LOG_LEVEL")))

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	if err := sdk.Serve(ctx, vscodethemestore.New()); err != nil {
		logger.Error("vscode-theme-store exited", "module", "vscode-theme-store", "action", "serve", "result", "failed", "error", err)
		os.Exit(1)
	}
}
