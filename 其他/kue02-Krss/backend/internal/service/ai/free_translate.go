package ai

import "strings"

// 翻译通道标识工具。
//
// 内置免 key 通道（google / youdao / microsoft / bilibili）已整体插件化，宿主不再自带任何
// HTTP 翻译实现；设置里的翻译通道全部是插件引用，格式 plugin:<pluginId>.<providerId>。
// 本文件只保留通道名的解析 / 拼装 / 归一 / 旧值迁移等纯工具函数，不出网。

// PluginTranslateChannelPrefix 插件翻译通道的字符串前缀：plugin:<pluginId>.<providerId>。
const PluginTranslateChannelPrefix = "plugin:"

// ParsePluginTranslateChannel 解析插件翻译通道引用；格式不对 / 有空段返回 ok=false。
// 约定 pluginId 与 providerId 都不含 "."（插件包 id 由校验正则约束，provider id 同源）。
func ParsePluginTranslateChannel(channel string) (pluginID, providerID string, ok bool) {
	channel = strings.TrimSpace(channel)
	if !strings.HasPrefix(channel, PluginTranslateChannelPrefix) {
		return "", "", false
	}
	rest := strings.TrimPrefix(channel, PluginTranslateChannelPrefix)
	dot := strings.Index(rest, ".")
	if dot <= 0 || dot >= len(rest)-1 {
		return "", "", false
	}
	pluginID = strings.TrimSpace(rest[:dot])
	providerID = strings.TrimSpace(rest[dot+1:])
	if pluginID == "" || providerID == "" || strings.Contains(providerID, ".") {
		return "", "", false
	}
	return pluginID, providerID, true
}

// MakePluginTranslateChannel 拼一个插件翻译通道引用。
func MakePluginTranslateChannel(pluginID, providerID string) string {
	return PluginTranslateChannelPrefix + strings.TrimSpace(pluginID) + "." + strings.TrimSpace(providerID)
}

// IsPluginTranslateChannel 判断通道名是不是合法的插件翻译通道引用。
func IsPluginTranslateChannel(channel string) bool {
	_, _, ok := ParsePluginTranslateChannel(channel)
	return ok
}

// IsTranslateChannel 判断某个通道名是不是受支持的翻译通道（现在只有插件通道）。
func IsTranslateChannel(channel string) bool {
	return IsPluginTranslateChannel(channel)
}

// NormalizeTranslateChannels 归一翻译通道列表：只接受插件通道，
// 过滤未知 / 空项并去重，保持原有顺序。
func NormalizeTranslateChannels(channels []string) []string {
	if len(channels) == 0 {
		return nil
	}
	seen := make(map[string]struct{}, len(channels))
	out := make([]string, 0, len(channels))
	for _, c := range channels {
		c = strings.TrimSpace(c)
		if !IsTranslateChannel(c) {
			continue
		}
		if _, ok := seen[c]; ok {
			continue
		}
		seen[c] = struct{}{}
		out = append(out, c)
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

// EffectiveTranslateChannels 计算实际要轮询的通道列表：
//   - 新键（数组）归一后非空 → 直接用它（尊重用户勾选与顺序）；
//   - 否则若有合法旧单值 → 只保留该单值；
//   - 否则返回 nil（由上层决定默认值 / 关闭）。
func EffectiveTranslateChannels(configured []string, legacy string) []string {
	if normalized := NormalizeTranslateChannels(configured); len(normalized) > 0 {
		return normalized
	}
	legacy = strings.TrimSpace(legacy)
	if IsTranslateChannel(legacy) {
		return []string{legacy}
	}
	return nil
}

// legacyTranslateChannelMigration 旧内置免 key 通道名 → 官方插件通道引用的固定映射。
// 与插件仓 google-translate / youdao-translate / microsoft-translate / bilibili-translate
// 四个官方插件的 pluginId 与 providerId 一一对应。
var legacyTranslateChannelMigration = map[string]string{
	"google":    MakePluginTranslateChannel("google-translate", "google"),
	"youdao":    MakePluginTranslateChannel("youdao-translate", "youdao"),
	"microsoft": MakePluginTranslateChannel("microsoft-translate", "microsoft"),
	"bilibili": MakePluginTranslateChannel("bilibili-translate", "bilibili"),
}

// LegacyTranslateChannelMigration 把旧的内置免 key 通道名映射为固定插件通道引用。
// 已是 plugin: 引用原样返回（归一化空白）；未知 / 空值返回空串（调用方据此丢弃该项）。
func LegacyTranslateChannelMigration(value string) string {
	value = strings.TrimSpace(value)
	if value == "" {
		return ""
	}
	if IsPluginTranslateChannel(value) {
		return value
	}
	if mapped, ok := legacyTranslateChannelMigration[value]; ok {
		return mapped
	}
	return ""
}
