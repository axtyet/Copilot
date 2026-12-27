// Command hello-menu 是最小的外部插件示例：条目右键菜单里多一项「打个招呼」。
//
// 它不读库、不发网络、不存数据，只演示一个插件最少要写哪几样东西：
//
//	Meta()          插件身份（id 决定目录名与数据隔离）
//	Actions()       动作（自动化规则可引用，界面直调也走它）
//	Contributions() 在哪个界面挂点、显示什么文字（声明式，宿主用自家组件渲染）
//	Invoke          界面点下去时宿主调用它
//
// 编译：go build -o hello-menu .
// 打包：zip -r hello-menu.zip plugin.json hello-menu
// 安装：Krss → 设置 → 插件 →「添加插件」，选中 zip。
package main

import (
	"context"
	"fmt"
	"log"

	"github.com/kue02/krss/sdk"
	"github.com/kue02/krss/sdk/plugin"
)

const pluginID = "hello-menu"

// Plugin 实现 plugin.Plugin：Meta / Actions / SettingsSections / EntryProcessors / FetchClassifiers。
type Plugin struct{}

func (Plugin) Meta() plugin.Meta {
	return plugin.Meta{
		ID:          pluginID,
		Name:        "打个招呼",
		Version:     "0.0.1",
		Description: "最小外部插件示例（条目右键菜单一项）",
		Transport:   plugin.TransportHTTP,
		Permissions: []string{plugin.PermissionEntriesRead},
		// 构建所用 SDK 版本；宿主安装/更新时据此校验兼容性。缺省 = 旧插件，不拦截。
		SDKVersion: "0.1.3",
	}
}

func (Plugin) Actions() []plugin.Action { return []plugin.Action{helloAction{}} }

func (Plugin) SettingsSections() []plugin.SettingsSection { return nil }
func (Plugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (Plugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

// Contributions 声明「条目右键菜单里加一项」。Plugin 字段由宿主注入，这里不填。
func (Plugin) Contributions() []plugin.Contribution {
	return []plugin.Contribution{{
		ID:        "hi",
		Surface:   plugin.SurfaceEntryContextMenu,
		Action:    "hi",
		Label:     "打个招呼",
		Icon:      "sparkles", // 宿主图标白名单里的名字，认不出就不画
		Selection: plugin.SelectionSingle,
	}}
}

type helloAction struct{}

func (helloAction) ID() string                                          { return "hi" }
func (helloAction) Label() string                                       { return "打个招呼" }
func (helloAction) Fields() []plugin.Field                              { return nil }
func (helloAction) Execute(context.Context, plugin.ActionRequest) error { return nil }

// Invoke 界面点下去时走这里：返回的 message 会被宿主弹成提示。
func (helloAction) Invoke(_ context.Context, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
	entryID := ""
	if len(req.Selection.EntryIDs) > 0 {
		entryID = fmt.Sprint(req.Selection.EntryIDs[0])
	}
	return plugin.InvokeResult{
		Message: fmt.Sprintf("你好，条目 %s", entryID),
		Level:   "success",
	}, nil
}

func main() {
	if err := sdk.Serve(context.Background(), Plugin{}); err != nil {
		log.Fatalf("hello-menu: %v", err)
	}
}
