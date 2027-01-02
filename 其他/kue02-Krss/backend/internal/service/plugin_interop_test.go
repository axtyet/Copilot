package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// 插件间互调 + 自定义能力 key 的 service 层门禁测试。夹具是进程内假插件 + 真注册表 + 真授权仓储。

// interopPlugin 进程内假插件：按 keys 登记能力，可配置失败 / 阻塞 / 延迟 / 下一跳互调。
type interopPlugin struct {
	meta  plugin.Meta
	keys  []string
	calls []plugin.CapabilityRequest
	fail  error
	delay time.Duration
	block bool
	// callsMu 保护 calls 并发追加（并发互调测试下多个 goroutine 同打一个假插件）。
	callsMu sync.Mutex
	// svc / nextTarget / nextKey 模拟真实插件 handler 收到派发后再经互调通道跳下一跳：
	// 下一跳复用 handler 收到的 ctx（链状态随 ctx 跨跳累积）。
	svc        service.PluginGrantsService
	nextTarget string
	nextKey    string
}

func (p *interopPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *interopPlugin) Actions() []plugin.Action                   { return nil }
func (p *interopPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *interopPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *interopPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

func (p *interopPlugin) RegisterCapabilities(_ context.Context, r *plugin.CapabilityRegistrar) error {
	for _, key := range p.keys {
		key := key
		if err := r.Register(key, func(ctx context.Context, req plugin.CapabilityRequest) (plugin.CapabilityResult, error) {
			p.callsMu.Lock()
			p.calls = append(p.calls, req)
			p.callsMu.Unlock()
			if p.block {
				<-ctx.Done()
				return plugin.CapabilityResult{}, ctx.Err()
			}
			if p.delay > 0 {
				select {
				case <-time.After(p.delay):
				case <-ctx.Done():
					return plugin.CapabilityResult{}, ctx.Err()
				}
			}
			if p.fail != nil {
				return plugin.CapabilityResult{}, p.fail
			}
			if p.nextTarget != "" {
				if _, err := p.svc.InvokePluginCapabilityFrom(ctx, p.meta.ID, p.nextTarget, p.nextKey, nil); err != nil {
					return plugin.CapabilityResult{}, err
				}
			}
			return plugin.CapabilityResult{Payload: json.RawMessage(`{"ok":true}`)}, nil
		}); err != nil {
			return err
		}
	}
	return nil
}

type interopFixture struct {
	svc service.PluginGrantsService
	reg *plugin.Registry
}

func newInteropFixture(t *testing.T, plugins ...*interopPlugin) *interopFixture {
	t.Helper()
	reg := plugin.NewRegistry()
	for _, p := range plugins {
		require.NoError(t, reg.Register(p))
	}
	svc, ok := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(),
		service.WithPluginGrantRepo(repository.NewPluginGrantRepository(testutil.NewTestDB(t))),
	).(service.PluginGrantsService)
	require.True(t, ok, "service 必须实现 PluginGrantsService")
	for _, p := range plugins {
		p.svc = svc
	}
	return &interopFixture{svc: svc, reg: reg}
}

func (f *interopFixture) grant(t *testing.T, pluginID string, caps ...string) {
	t.Helper()
	_, err := f.svc.SetPluginGrants(context.Background(), pluginID, caps, nil, nil, "user")
	require.NoError(t, err)
}

// ---- 自定义 key 直接派发门禁 ----

// TestInvokeCapability_CustomKeySuccess 自定义 key 已声明 + 已授权 ⇒ 派发成功。
func TestInvokeCapability_CustomKeySuccess(t *testing.T) {
	ctx := context.Background()
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Name: " Bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, b)
	f.grant(t, "bark", "bark.notify")

	res, err := f.svc.InvokeCapability(ctx, "bark", "bark.notify", json.RawMessage(`{"level":"info"}`))
	require.NoError(t, err)
	require.JSONEq(t, `{"ok":true}`, string(res.Payload))
	require.Len(t, b.calls, 1)
	require.JSONEq(t, `{"level":"info"}`, string(b.calls[0].Payload))
}

// TestInvokeCapability_CustomKeyUndeclared 注册表登记了，但 manifest.provides 没声明 ⇒ 404 未声明。
func TestInvokeCapability_CustomKeyUndeclared(t *testing.T) {
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark"}, // Provides 为空
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, b)
	_, err := f.svc.InvokeCapability(context.Background(), "bark", "bark.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginCapabilityUndeclared)
	require.Empty(t, b.calls)
}

// TestInvokeCapability_CustomKeyForeignNamespace 挂在别的插件命名空间下 ⇒ 未知能力，不越权。
func TestInvokeCapability_CustomKeyForeignNamespace(t *testing.T) {
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"other.notify"}},
		keys: []string{"other.notify"},
	}
	f := newInteropFixture(t, b)
	_, err := f.svc.InvokeCapability(context.Background(), "bark", "other.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginCapabilityUnknown)
	require.Empty(t, b.calls)
}

// TestInvokeCapability_CustomKeyNotGranted 已声明但没授权 ⇒ 403。
func TestInvokeCapability_CustomKeyNotGranted(t *testing.T) {
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, b)

	_, err := f.svc.InvokeCapability(context.Background(), "bark", "bark.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	require.Empty(t, b.calls)
}

// TestInvokeCapability_CustomKeyMalformed 既不是内置词也不是合法自定义 key ⇒ 未知。
func TestInvokeCapability_CustomKeyMalformed(t *testing.T) {
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify", "theme.write!"},
	}
	f := newInteropFixture(t, b)
	for _, key := range []string{"bark", "theme.write!", "bark/notify", "bark:notify"} {
		_, err := f.svc.InvokeCapability(context.Background(), "bark", key, nil)
		require.ErrorIs(t, err, service.ErrPluginCapabilityUnknown, "非法 key %q", key)
	}
	require.Empty(t, b.calls)
}

// TestInvokeCapability_BuiltinWordUnchanged 内置词门禁行为不变（与既有 trim 测试互补钉一条）。
func TestInvokeCapability_BuiltinWordUnchanged(t *testing.T) {
	b := &interopPlugin{
		meta: plugin.Meta{ID: "builtin-p", Permissions: []string{plugin.PermissionThemeWrite}},
		keys: []string{plugin.PermissionThemeWrite},
	}
	f := newInteropFixture(t, b)

	_, err := f.svc.InvokeCapability(context.Background(), "builtin-p", plugin.PermissionThemeWrite, nil)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted, "未授权仍 403")

	f.grant(t, "builtin-p", plugin.PermissionThemeWrite)
	res, err := f.svc.InvokeCapability(context.Background(), "builtin-p", plugin.PermissionThemeWrite, nil)
	require.NoError(t, err)
	require.JSONEq(t, `{"ok":true}`, string(res.Payload))
}

// ---- 插件间互调（A 调 B） ----

// TestInterop_Success A 声明并授权 plugin.invoke，B 已声明 + 授权自定义能力 ⇒ 成功。
func TestInterop_Success(t *testing.T) {
	ctx := context.Background()
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)
	f.grant(t, "bark", "bark.notify")

	res, err := f.svc.InvokePluginCapabilityFrom(ctx, "alpha", "bark", "bark.notify", json.RawMessage(`{"x":1}`))
	require.NoError(t, err)
	require.JSONEq(t, `{"ok":true}`, string(res.Payload))
	require.Len(t, b.calls, 1)
	require.Empty(t, a.calls)
}

// TestInterop_TargetDisabled 目标插件停用 ⇒ 拒绝（不能绕过启用开关）。
func TestInterop_TargetDisabled(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)
	f.grant(t, "bark", "bark.notify")
	// 授权保存会经 ensureBuiltin 用仓储状态覆盖注册表启停位，停用必须排在授权之后再落。
	require.True(t, f.reg.SetEnabled("bark", false))

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginDisabled)
	require.Empty(t, b.calls)
}

// TestInterop_CallerForbidden 调用方没声明 plugin.invoke ⇒ 403。
func TestInterop_CallerForbidden(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha"}} // 没声明 plugin.invoke
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "bark", "bark.notify")

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginInteropForbidden)
	require.Empty(t, b.calls)
}

// TestInterop_TargetUndeclared 目标没声明这个 key ⇒ 未声明。
func TestInterop_TargetUndeclared(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{meta: plugin.Meta{ID: "bark"}, keys: []string{"bark.notify"}}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginCapabilityUndeclared)
	require.Empty(t, b.calls)
}

// TestInterop_SelfCall 自调用（A 调 A）⇒ 成环拒绝。
func TestInterop_SelfCall(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	f := newInteropFixture(t, a)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "alpha", "alpha.nothing", nil)
	require.ErrorIs(t, err, service.ErrPluginInteropCycle)
}

// TestInterop_TargetTimeout 目标阻塞、上游 ctx 到期 ⇒ 错误带回（不可达 / 超时）。
func TestInterop_TargetTimeout(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{
		meta:  plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys:  []string{"bark.notify"},
		block: true,
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)
	f.grant(t, "bark", "bark.notify")

	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	_, err := f.svc.InvokePluginCapabilityFrom(ctx, "alpha", "bark", "bark.notify", nil)
	require.Error(t, err)
	require.True(t, errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled),
		"应带 ctx 到期错误: %v", err)
}

// TestInterop_ErrorPropagates 目标 handler 报错原样带回，消息附 target 便于诊断。
func TestInterop_ErrorPropagates(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
		fail: errors.New("boom"),
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)
	f.grant(t, "bark", "bark.notify")

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.Error(t, err)
	require.Contains(t, err.Error(), "boom")
	require.Contains(t, err.Error(), "target=bark")
}

// ---- 跨跳调用链（链状态随 ctx 跨插件累积，不是每跳归零） ----

// TestInterop_CrossHopCycle A→B→C→A 成环：第三跳目标 alpha 已在链上 ⇒ 成环拒绝。
// 链路在假插件 handler 内递归走 InvokePluginCapabilityFrom，ctx 携带的链状态逐跳累积。
func TestInterop_CrossHopCycle(t *testing.T) {
	a := &interopPlugin{
		meta:       plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}, Provides: []string{"alpha.ping"}},
		keys:       []string{"alpha.ping"},
		nextTarget: "bark", nextKey: "bark.notify",
	}
	b := &interopPlugin{
		meta:       plugin.Meta{ID: "bark", Permissions: []string{plugin.PermissionPluginInvoke}, Provides: []string{"bark.notify"}},
		keys:       []string{"bark.notify"},
		nextTarget: "charlie", nextKey: "charlie.ping",
	}
	c := &interopPlugin{
		meta:       plugin.Meta{ID: "charlie", Permissions: []string{plugin.PermissionPluginInvoke}, Provides: []string{"charlie.ping"}},
		keys:       []string{"charlie.ping"},
		nextTarget: "alpha", nextKey: "alpha.ping",
	}
	f := newInteropFixture(t, a, b, c)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke, "alpha.ping")
	f.grant(t, "bark", plugin.PermissionPluginInvoke, "bark.notify")
	f.grant(t, "charlie", plugin.PermissionPluginInvoke, "charlie.ping")

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginInteropCycle)
}

// TestInterop_CrossHopDepthExceeded A→B→C→D→E→F→G：第 6 跳超过 5 跳上限 ⇒ 深度超限拒绝。
func TestInterop_CrossHopDepthExceeded(t *testing.T) {
	ids := []string{"alpha", "bark", "charlie", "delta", "echo", "fox", "golf"}
	plugins := make([]*interopPlugin, len(ids))
	for i, id := range ids {
		p := &interopPlugin{
			meta: plugin.Meta{ID: id, Permissions: []string{plugin.PermissionPluginInvoke}, Provides: []string{id + ".ping"}},
			keys: []string{id + ".ping"},
			svc:  nil, // 下面统一挂
		}
		if i+1 < len(ids) {
			p.nextTarget, p.nextKey = ids[i+1], ids[i+1]+".ping"
		}
		plugins[i] = p
	}
	f := newInteropFixture(t, plugins...)
	for _, p := range plugins {
		p.svc = f.svc
		f.grant(t, p.meta.ID, plugin.PermissionPluginInvoke, p.meta.ID+".ping")
	}

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.ping", nil)
	require.ErrorIs(t, err, service.ErrPluginInteropDepthExceeded)
}
