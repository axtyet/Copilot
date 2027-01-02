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
	"krss/backend/internal/service"
)

// 互调审计的 service 层断言：必需字段齐全、结果 / 原因码归类正确、payload 秘密串与目标
// 错误消息绝不进审计；并发下每跳一条、环形缓冲有界。

type interopAuditReader interface {
	InteropAudit(callerID, targetID string, limit int) []service.InteropAuditEntry
}

func (f *interopFixture) auditEntries(t *testing.T, caller, target string, limit ...int) []service.InteropAuditEntry {
	t.Helper()
	r, ok := f.svc.(interopAuditReader)
	require.True(t, ok, "service 必须实现 InteropAudit 查询")
	l := 100
	if len(limit) > 0 {
		l = limit[0]
	}
	return r.InteropAudit(caller, target, l)
}

// auditJSON 序列化全部审计记录（断言秘密串 / 错误消息不泄漏用）。
func auditJSON(t *testing.T, entries []service.InteropAuditEntry) string {
	t.Helper()
	b, err := json.Marshal(entries)
	require.NoError(t, err)
	return string(b)
}

// TestInteropAudit_Success 成功调用：ok 记录，调用方 / 目标 / key / 深度 / 载荷长度 / 耗时齐全；
// payload 里的秘密 token 不进审计。
func TestInteropAudit_Success(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)
	f.grant(t, "bark", "bark.notify")

	const secretToken = "tok-secret-7f3a9c21"
	payload := json.RawMessage(`{"token":"` + secretToken + `","msg":"hi"}`)

	res, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", payload)
	require.NoError(t, err)
	require.JSONEq(t, `{"ok":true}`, string(res.Payload))

	entries := f.auditEntries(t, "alpha", "bark")
	require.Len(t, entries, 1)
	e := entries[0]
	require.Equal(t, "ok", e.Outcome)
	require.Equal(t, "alpha", e.Caller)
	require.Equal(t, "bark", e.Target)
	require.Equal(t, "bark.notify", e.Key)
	require.Equal(t, 0, e.Depth)
	require.Equal(t, len(payload), e.PayloadBytes)
	require.GreaterOrEqual(t, e.ElapsedMs, int64(0))
	require.NotEmpty(t, e.Time)
	require.Empty(t, e.Reason)

	blob := auditJSON(t, entries)
	require.NotContains(t, blob, secretToken, "payload 秘密串不得进审计")
	require.NotContains(t, blob, `"msg"`, "payload 字段名 / 内容不落审计")
}

// TestInteropAudit_CallerForbidden 调用方没授权 plugin.invoke ⇒ rejected / caller_forbidden。
func TestInteropAudit_CallerForbidden(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha"}} // 没声明 plugin.invoke
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "bark", "bark.notify")

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginInteropForbidden)

	entries := f.auditEntries(t, "alpha", "bark")
	require.Len(t, entries, 1)
	require.Equal(t, "rejected", entries[0].Outcome)
	require.Equal(t, "caller_forbidden", entries[0].Reason)
}

// TestInteropAudit_CallerNotFound 调用方未注册 ⇒ rejected / caller_not_found。
func TestInteropAudit_CallerNotFound(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	f := newInteropFixture(t, a)

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "ghost", "alpha", "alpha.ping", nil)
	require.ErrorIs(t, err, service.ErrPluginNotFound)

	entries := f.auditEntries(t, "ghost", "alpha")
	require.Len(t, entries, 1)
	require.Equal(t, "rejected", entries[0].Outcome)
	require.Equal(t, "caller_not_found", entries[0].Reason)
}

// TestInteropAudit_SelfCall 自调用 ⇒ rejected / cycle。
func TestInteropAudit_SelfCall(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	f := newInteropFixture(t, a)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "alpha", "alpha.nothing", nil)
	require.ErrorIs(t, err, service.ErrPluginInteropCycle)

	entries := f.auditEntries(t, "alpha", "alpha")
	require.Len(t, entries, 1)
	require.Equal(t, "rejected", entries[0].Outcome)
	require.Equal(t, "cycle", entries[0].Reason)
}

// TestInteropAudit_TargetNotFound 目标未注册 ⇒ rejected / target_not_found。
func TestInteropAudit_TargetNotFound(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	f := newInteropFixture(t, a)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "ghost", "ghost.ping", nil)
	require.ErrorIs(t, err, service.ErrPluginNotFound)

	entries := f.auditEntries(t, "alpha", "ghost")
	require.Len(t, entries, 1)
	require.Equal(t, "rejected", entries[0].Outcome)
	require.Equal(t, "target_not_found", entries[0].Reason)
}

// TestInteropAudit_TargetDisabled 目标停用 ⇒ rejected / target_disabled。
func TestInteropAudit_TargetDisabled(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)
	f.grant(t, "bark", "bark.notify")
	require.True(t, f.reg.SetEnabled("bark", false))

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginDisabled)

	entries := f.auditEntries(t, "alpha", "bark")
	require.Len(t, entries, 1)
	require.Equal(t, "rejected", entries[0].Outcome)
	require.Equal(t, "target_disabled", entries[0].Reason)
}

// TestInteropAudit_TargetUndeclared 目标 manifest 未声明 ⇒ rejected / capability_undeclared。
func TestInteropAudit_TargetUndeclared(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{meta: plugin.Meta{ID: "bark"}, keys: []string{"bark.notify"}}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginCapabilityUndeclared)

	entries := f.auditEntries(t, "alpha", "bark")
	require.Len(t, entries, 1)
	require.Equal(t, "rejected", entries[0].Outcome)
	require.Equal(t, "capability_undeclared", entries[0].Reason)
}

// TestInteropAudit_TargetNotGranted 目标能力未授权 ⇒ rejected / target_not_granted。
func TestInteropAudit_TargetNotGranted(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)
	// bark 的 bark.notify 不授权

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)

	entries := f.auditEntries(t, "alpha", "bark")
	require.Len(t, entries, 1)
	require.Equal(t, "rejected", entries[0].Outcome)
	require.Equal(t, "target_not_granted", entries[0].Reason)
}

// TestInteropAudit_TargetTimeout 目标阻塞、ctx 到期 ⇒ error / timeout。
func TestInteropAudit_TargetTimeout(t *testing.T) {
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

	entries := f.auditEntries(t, "alpha", "bark")
	require.Len(t, entries, 1)
	require.Equal(t, "error", entries[0].Outcome)
	require.Equal(t, "timeout", entries[0].Reason)
}

// TestInteropAudit_TargetError 目标 handler 报错 ⇒ error / target_error；
// 插件回传的错误消息文本不进审计。
func TestInteropAudit_TargetError(t *testing.T) {
	const boom = "boom-secret-detail"
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
		fail: errors.New(boom),
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)
	f.grant(t, "bark", "bark.notify")

	_, err := f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.Error(t, err)

	entries := f.auditEntries(t, "alpha", "bark")
	require.Len(t, entries, 1)
	require.Equal(t, "error", entries[0].Outcome)
	require.Equal(t, "target_error", entries[0].Reason)
	require.NotContains(t, auditJSON(t, entries), boom, "目标错误消息不得进审计")
}

// TestInteropAudit_CrossHopCycle 跨跳成环：每跳各落一条，depth 逐跳递增，拒绝跳标 cycle；
// 不在入口重复落整条链。
func TestInteropAudit_CrossHopCycle(t *testing.T) {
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

	entries := f.auditEntries(t, "", "")
	require.Len(t, entries, 3, "三跳各一条，不重复落链")
	// 记录在各跳 defer 里落盘：内层跳先完成先落，audit 新的在前 ⇒ entries 顺序为
	// alpha→bark（depth 0）、bark→charlie（depth 1）、charlie→alpha（拒绝跳，depth 2）。
	require.Equal(t, "alpha", entries[0].Caller)
	require.Equal(t, "bark", entries[0].Target)
	require.Equal(t, 0, entries[0].Depth)
	require.Equal(t, "bark", entries[1].Caller)
	require.Equal(t, "charlie", entries[1].Target)
	require.Equal(t, 1, entries[1].Depth)
	require.Equal(t, "charlie", entries[2].Caller)
	require.Equal(t, "alpha", entries[2].Target)
	require.Equal(t, "cycle", entries[2].Reason)
	require.Equal(t, 2, entries[2].Depth)
}

// TestInteropAudit_Concurrent 并发互调：每跳一条，计数与 goroutine 数一致，无并发竞争。
func TestInteropAudit_Concurrent(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)
	f.grant(t, "bark", "bark.notify")

	const n = 20
	var wg sync.WaitGroup
	wg.Add(n)
	for i := 0; i < n; i++ {
		go func() {
			defer wg.Done()
			_, _ = f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
		}()
	}
	wg.Wait()

	entries := f.auditEntries(t, "alpha", "bark")
	require.Len(t, entries, n)
	for _, e := range entries {
		require.Equal(t, "ok", e.Outcome)
	}
}

// TestInteropAudit_RingBounded 记录数超过环形缓冲上限后只保留最近的一批，不无限增长。
func TestInteropAudit_RingBounded(t *testing.T) {
	a := &interopPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &interopPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	f := newInteropFixture(t, a, b)
	f.grant(t, "alpha", plugin.PermissionPluginInvoke)
	f.grant(t, "bark", "bark.notify")

	for i := 0; i < 220; i++ {
		_, _ = f.svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	}
	entries := f.auditEntries(t, "", "", 1000)
	require.LessOrEqual(t, len(entries), 200, "环形缓冲有界")
	require.NotEmpty(t, entries)
}
