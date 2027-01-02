// Command plugin-sandbox-view 是最小的「沙箱自绘视图」示例。
//
// 它演示的形态是：宿主没有现成的界面形状（自绘列表 / 看板 / 看板工具条），插件用一个
// 沙箱 iframe 把整页 UI 自己画出来。Go 侧只声明身份与自带页面资源；页面里的查询、
// 标已读 / 星标、跳宿主设置全部经沙箱 bridge（同源 iframe）走宿主接口，进程不直接碰
// 条目数据。
//
// 编译：go build -o plugin-sandbox-view .
// 打包：zip -r plugin-sandbox-view.zip plugin.json plugin-sandbox-view
// 安装：Krss → 设置 → 插件 →「添加插件」，选中 zip。
package main

import (
	"context"
	"embed"
	"io/fs"
	"log"

	"github.com/kue02/krss/sdk"
	"github.com/kue02/krss/sdk/plugin"
)

const pluginID = "plugin-sandbox-view"

//go:embed ui
var uiAssets embed.FS

// Plugin 实现 plugin.Plugin；本示例没有自动化动作 / 设置段 / 阅读期加工 / 失败归类。
type Plugin struct{}

func (Plugin) Meta() plugin.Meta {
	return plugin.Meta{
		ID:          pluginID,
		Name:        "自绘页示例",
		Version:     "0.0.1",
		Description: "最小沙箱自绘视图示例：查条目、标已读 / 星标、跳宿主设置",
		Transport:   plugin.TransportHTTP,
		SDKVersion:  "0.2.0",
		Permissions: []string{
			plugin.PermissionUICustom, // 自绘页入口（/ui/ 沙箱资源）的承诺
			plugin.PermissionEntriesRead,
			plugin.PermissionEntriesWrite,
		},
	}
}

func (Plugin) Actions() []plugin.Action             { return nil }
func (Plugin) SettingsSections() []plugin.SettingsSection { return nil }
func (Plugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (Plugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

// UIAssets 返回去掉 ui/ 前缀的页面资源 FS（index.html / app.js / style.css）。
func (Plugin) UIAssets() fs.FS {
	sub, err := fs.Sub(uiAssets, "ui")
	if err != nil {
		log.Printf("plugin-sandbox-view: 读取 ui/ 资源失败：%v", err)
		return nil
	}
	return sub
}

func main() {
	if err := sdk.Serve(context.Background(), Plugin{}); err != nil {
		log.Fatalf("plugin-sandbox-view: %v", err)
	}
}
