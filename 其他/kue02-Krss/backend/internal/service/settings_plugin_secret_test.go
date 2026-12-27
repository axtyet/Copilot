package service_test

import (
	"testing"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// fakeBark 模拟曾经的 bark 内置插件：只声明一条 secret 设置（plugin.bark.url）。
// 7 个内置插件已迁到外部仓（P2 cutover），主仓不再有它们的 init 注册；
// 用这个桩把「插件密钥必须进导出排除名单」的铁闸继续钉住。
type fakeBark struct{}

func (fakeBark) Meta() plugin.Meta {
	return plugin.Meta{ID: "bark", Name: "Bark 推送", Version: "0.0.1"}
}
func (fakeBark) Actions() []plugin.Action { return nil }
func (fakeBark) SettingsSections() []plugin.SettingsSection {
	return []plugin.SettingsSection{{
		ID:    "bark",
		Title: "Bark",
		Fields: []plugin.Field{
			{Key: "url", Label: "推送地址", Type: "secret"},
		},
	}}
}
func (fakeBark) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (fakeBark) FetchClassifiers() []plugin.FetchClassifier { return nil }

// 铁闸：任何插件声明为 secret 的设置键，都必须出现在导出排除名单里 ——
// 插件密钥（Bark 推送地址等）不许进导出文件。新增插件密钥时忘了同步
// excludedSettingKeys()，这条测试会直接红。
func TestExcludedSettingKeys_CoverPluginSecrets(t *testing.T) {
	excluded := make(map[string]bool)
	for _, key := range service.ExcludedSettingKeysForTest() {
		excluded[key] = true
	}

	p := fakeBark{}
	checked := 0
	for _, section := range p.SettingsSections() {
		for _, key := range plugin.SecretKeys(p.Meta(), section.Fields) {
			checked++
			assert.Truef(t, excluded[key], "插件 %s 的密钥 %s 没进 excludedSettingKeys()", p.Meta().ID, key)
		}
	}
	for _, action := range p.Actions() {
		for _, key := range plugin.SecretKeys(p.Meta(), action.Fields()) {
			checked++
			assert.Truef(t, excluded[key], "插件 %s 的密钥 %s 没进 excludedSettingKeys()", p.Meta().ID, key)
		}
	}
	require.Positive(t, checked, "一个 secret 字段都没扫到 ⇒ 测试没在验真东西")
	require.True(t, excluded["plugin.bark.url"], "bark 的推送地址是 secret，必须在排除名单里")
}

// 反向：名单里的插件键不能是死键（插件改名 / 字段改名后留下的幽灵键会误导用户）。
func TestExcludedSettingKeys_PluginKeysAreDeclaredSecrets(t *testing.T) {
	p := fakeBark{}
	declared := make(map[string]bool)
	for _, section := range p.SettingsSections() {
		for _, key := range plugin.SecretKeys(p.Meta(), section.Fields) {
			declared[key] = true
		}
	}
	for _, action := range p.Actions() {
		for _, key := range plugin.SecretKeys(p.Meta(), action.Fields()) {
			declared[key] = true
		}
	}

	for _, key := range service.ExcludedSettingKeysForTest() {
		if len(key) <= len("plugin.") || key[:len("plugin.")] != "plugin." {
			continue
		}
		assert.Truef(t, declared[key], "排除名单里的 %s 没有任何插件声明为 secret（死键）", key)
	}
}
