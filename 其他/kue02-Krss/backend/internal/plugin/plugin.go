// Package plugin 插件模块：本体（核心 = 阅读体验与管理）与「特化优化」之间的契约层。
//
// 形态（v1，已拍板）：进程内注册表 + 内置插件。每个内置插件在自己的包里 init() 自注册，
// main.go 用一条 blank import 登记；启停是 plugins 表一行。不提供 .so / 子进程运行时加载
// （项目无 CGO，且自用单实例看不到收益）——「怎么加一个插件」见 docs/dev/插件模块.md。
package plugin

import (
	"context"
	"errors"
	"fmt"
	"strings"

	"krss/backend/internal/model"
)

// Meta 插件元信息（manifest 的 Go 形态）。
type Meta struct {
	ID          string `json:"id"`          // "bark" —— 全局唯一，规则引用它
	Name        string `json:"name"`        // "Bark 推送"
	Description string `json:"description"` // 一句话说明这个插件干什么
	Version     string `json:"version"`
	Builtin     bool   `json:"builtin"` // true = 随二进制分发（不可卸载，只能停用）
	// Transport 插件形态：builtin（编译进二进制）| http（外部进程，即装即用，55-7b）。
	// 空值在 registry 输出侧兜底成 "builtin"（老内置插件不改自己的 Meta）。
	Transport string `json:"transport,omitempty"`
	// DefaultEnabled 首次安装（表里没记录）时的启用位；nil = 默认启用（55-7a）。
	// 稳定能力（bark/rsshub）留 nil ⇒ 老实例升级后行为零变化；样板/实验插件设 false。
	DefaultEnabled *bool `json:"defaultEnabled,omitempty"`
	// Permissions 是插件向宿主申请的数据能力；只对**外部插件**生效。
	// 合法值：entries:read / entries:full / feeds:read / filters:read / data / export / network / ui:custom。
	Permissions []string `json:"permissions,omitempty"`
	// Network 插件出网策略（manifest 的 network 段）。nil / inherit = 跟随域名规则与全局设置。
	Network *NetworkConfig `json:"network,omitempty"`
}

// NetworkConfig 插件 manifest 的网络策略。插件只能声明「怎么走」（模式），
// 不能指定具体节点 —— 节点仍由宿主设置页管理，避免插件把流量偷偷导去别处。
type NetworkConfig struct {
	// Proxy 取值：inherit（默认）| direct | proxy | smart。
	Proxy string `json:"proxy,omitempty"`
}

// 插件网络策略取值。
const (
	NetworkProxyInherit = "inherit"
	NetworkProxyDirect  = "direct"
	NetworkProxyProxy   = "proxy"
	NetworkProxySmart   = "smart"
)

// NormalizeNetworkConfig 把 manifest 里写的 network 段归一化；未知值按 inherit 处理。
func NormalizeNetworkConfig(c *NetworkConfig) *NetworkConfig {
	if c == nil {
		return nil
	}
	switch strings.ToLower(strings.TrimSpace(c.Proxy)) {
	case NetworkProxyDirect:
		return &NetworkConfig{Proxy: NetworkProxyDirect}
	case NetworkProxyProxy:
		return &NetworkConfig{Proxy: NetworkProxyProxy}
	case NetworkProxySmart:
		return &NetworkConfig{Proxy: NetworkProxySmart}
	default:
		return nil
	}
}

// NetworkProxyMode 读插件声明的出网模式；未声明/未知一律 inherit。
func NetworkProxyMode(c *NetworkConfig) string {
	if c == nil {
		return NetworkProxyInherit
	}
	switch strings.ToLower(strings.TrimSpace(c.Proxy)) {
	case NetworkProxyDirect, NetworkProxyProxy, NetworkProxySmart:
		return strings.ToLower(strings.TrimSpace(c.Proxy))
	default:
		return NetworkProxyInherit
	}
}

// Transport 插件形态取值（Meta.Transport）。
const (
	TransportBuiltin = "builtin" // 编译进 krss 二进制：改代码才需重启
	TransportHTTP    = "http"    // 外部进程 + Unix socket：即装即用（55-7b）
)

// Field 插件声明的一个配置字段（设置段与规则动作共用；前端按 Type 动态渲染）。
type Field struct {
	Key         string   `json:"key"`
	Label       string   `json:"label"`
	Type        string   `json:"type"` // "text" | "secret" | "select" | "bool"
	Required    bool     `json:"required"`
	Placeholder string   `json:"placeholder,omitempty"`
	Help        string   `json:"help,omitempty"`
	Options     []Option `json:"options,omitempty"`
}

type Option struct {
	Value string `json:"value"`
	Label string `json:"label"`
}

// SettingsSection 插件往设置弹窗贡献的一段（标题 + 字段）。
type SettingsSection struct {
	ID     string  `json:"id"`
	Title  string  `json:"title"`
	Fields []Field `json:"fields"`
}

// Plugin 一个插件。四个扩展点都可以返回空 —— 声明什么能力就拿什么启用理由。
type Plugin interface {
	Meta() Meta
	// Actions 自动化（过滤规则）的动作扩展点；引擎按 (Meta.ID, Action.ID) dispatch。
	Actions() []Action
	// SettingsSections 设置弹窗「插件」页里渲染的段。
	SettingsSections() []SettingsSection
	// EntryProcessors 阅读期处理（对某类订阅源的特别优化；挂在条目详情读取路径）。
	EntryProcessors() []EntryProcessor
	// FetchClassifiers 抓取失败归类（返回空串 = 不认这次失败，交给下一家）。
	FetchClassifiers() []FetchClassifier
}

// ActionRequest 一次命中递给动作执行器的上下文（与 webhook 投递同源）。
type ActionRequest struct {
	Filter model.Filter
	Feed   model.Feed
	Entry  model.Entry
	// Config 规则里存的该动作配置（各插件在自己 Fields() 里声明形状）。
	Config map[string]string
}

// Action 自动化规则的动作扩展点（Bark 推送是第一个真实实现）。
type Action interface {
	ID() string
	Label() string
	Fields() []Field
	Execute(ctx context.Context, req ActionRequest) error
}

// 插件调用失败的两类原因（56-34）。区分它们是为了给界面回对的 HTTP 码：
//   - 联系不上插件（进程没起 / socket 连不上 / 超时 / 报文坏了）→ 502，重试或看日志；
//   - 插件回话但报了错（「先选中文字」「地址没填」）→ 4xx，用户改一下就能过。
var (
	// ErrTransport 宿主联系不上插件。
	ErrTransport = errors.New("plugin transport failed")
	// ErrPluginError 插件正常收到了请求、回了错误（不是网关故障）。
	ErrPluginError = errors.New("plugin returned an error")
)

// ActionTester 可选接口：动作能自己发一条测试（Bark 的「发送测试推送」搬过来）。
type ActionTester interface {
	Test(ctx context.Context) error
}

// EntryProcessor 阅读体验扩展点：对某类订阅源的特别优化落在这一层。
// Matches 决定要不要跑；Process 返回处理后的条目。出错由调用方兜底（返回原条目）。
//
// ctx 由宿主按「单个插件」注入超时（读路径不能被一个卡死的插件拖住），插件必须尊重取消：
// 阻塞等待 / 网络请求都要能随 ctx.Done() 返回，否则宿主仍会被同步调用卡住。
type EntryProcessor interface {
	ID() string
	Matches(feed model.Feed, entry model.Entry) bool
	Process(ctx context.Context, entry model.Entry) (model.Entry, error)
}

// FetchClassifier 抓取失败归类扩展点（RSSHub 错误页是第一个真实实现）。
type FetchClassifier interface {
	ID() string
	// Classify 把一次失败归成用户可读的原因；空串 = 不认，调用方按原样透传。
	Classify(ctx context.Context, feed model.Feed, statusCode int, bodyHead []byte, fetchErr error) string
}

// SettingsStore 插件设置存储的最小面（repository.SettingsRepository 天然满足它）。
type SettingsStore interface {
	Get(ctx context.Context, key string) (*model.Setting, error)
	Set(ctx context.Context, key, value string) error
	Delete(ctx context.Context, key string) error
}

// Settings 插件侧设置助手：键统一加 plugin.<插件 id>. 前缀，插件不许碰别人的键。
type Settings struct {
	PluginID string
	Store    SettingsStore
}

func (s Settings) fullKey(key string) string {
	return "plugin." + s.PluginID + "." + key
}

// Get 读一个插件设置；没配过返回空串（不区分「没配」与「配了空」）。
func (s Settings) Get(ctx context.Context, key string) string {
	if s.Store == nil || strings.TrimSpace(key) == "" {
		return ""
	}
	setting, err := s.Store.Get(ctx, s.fullKey(key))
	if err != nil || setting == nil {
		return ""
	}
	return strings.TrimSpace(setting.Value)
}

func (s Settings) Set(ctx context.Context, key, value string) error {
	if s.Store == nil {
		return fmt.Errorf("plugin %s: settings store 未安装", s.PluginID)
	}
	return s.Store.Set(ctx, s.fullKey(key), value)
}

// SecretKeys 返回该插件设置里属凭证的完整键（导出设置时要排除；守门测试用它）。
// 约定：字段 Type=secret 的完整键 = plugin.<id>.<field key>。
func SecretKeys(meta Meta, fields []Field) []string {
	out := make([]string, 0, len(fields))
	for _, f := range fields {
		if f.Type == "secret" {
			out = append(out, "plugin."+meta.ID+"."+f.Key)
		}
	}
	return out
}

// Default 包级默认注册表（内置插件 init() 时往里注册；main.go 拿它接线）。
var Default = NewRegistry()

// MustRegister 向 Default 注册，失败即 panic（启动期硬失败）。
func MustRegister(p Plugin) {
	if err := Default.Register(p); err != nil {
		panic(err)
	}
}
