package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

// 白盒测试：深度上限阈值在 service 包内部，黑盒套件触达不到，放这里跑边界分支。

type internalInteropPlugin struct {
	meta plugin.Meta
	keys []string
}

func (p *internalInteropPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *internalInteropPlugin) Actions() []plugin.Action                   { return nil }
func (p *internalInteropPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *internalInteropPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *internalInteropPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

func (p *internalInteropPlugin) RegisterCapabilities(_ context.Context, r *plugin.CapabilityRegistrar) error {
	for _, key := range p.keys {
		key := key
		if err := r.Register(key, func(context.Context, plugin.CapabilityRequest) (plugin.CapabilityResult, error) {
			return plugin.CapabilityResult{Payload: json.RawMessage(`{"ok":true}`)}, nil
		}); err != nil {
			return err
		}
	}
	return nil
}

func TestInterop_DepthExceeded_Internal(t *testing.T) {
	reg := plugin.NewRegistry()
	a := &internalInteropPlugin{meta: plugin.Meta{ID: "alpha", Permissions: []string{plugin.PermissionPluginInvoke}}}
	b := &internalInteropPlugin{
		meta: plugin.Meta{ID: "bark", Provides: []string{"bark.notify"}},
		keys: []string{"bark.notify"},
	}
	require.NoError(t, reg.Register(a))
	require.NoError(t, reg.Register(b))

	svc := NewPluginService(reg, nil, nil,
		WithPluginGrantRepo(repository.NewPluginGrantRepository(testutil.NewTestDB(t))),
	).(*pluginService)

	_, err := svc.SetPluginGrants(context.Background(), "alpha", []string{plugin.PermissionPluginInvoke}, nil, nil, "user")
	require.NoError(t, err)
	_, err = svc.SetPluginGrants(context.Background(), "bark", []string{"bark.notify"}, nil, nil, "user")
	require.NoError(t, err)

	old := maxInteropDepth
	defer func() { maxInteropDepth = old }()
	maxInteropDepth = 0

	_, err = svc.InvokePluginCapabilityFrom(context.Background(), "alpha", "bark", "bark.notify", nil)
	require.ErrorIs(t, err, ErrPluginInteropDepthExceeded)

	entries := svc.interopAudit.audit("", "", 10)
	require.Len(t, entries, 1)
	require.Equal(t, "rejected", entries[0].Outcome)
	require.Equal(t, "depth_exceeded", entries[0].Reason)
	require.Equal(t, "alpha", entries[0].Caller)
	require.Equal(t, "bark", entries[0].Target)
}

// TestClassifyInteropTargetError 目标侧错误归类：哨兵 → 稳定结果 / 原因码；%w 包裹后仍可命中。
func TestClassifyInteropTargetError(t *testing.T) {
	tests := []struct {
		name    string
		err     error
		outcome string
		reason  string
	}{
		{"not found", ErrPluginNotFound, interopAuditOutcomeRejected, reasonTargetNotFound},
		{"disabled", ErrPluginDisabled, interopAuditOutcomeRejected, reasonTargetDisabled},
		{"unknown capability", ErrPluginCapabilityUnknown, interopAuditOutcomeRejected, reasonCapabilityUnknown},
		{"undeclared", ErrPluginCapabilityUndeclared, interopAuditOutcomeRejected, reasonCapabilityUndeclared},
		{"not granted", ErrPluginCapabilityNotGranted, interopAuditOutcomeRejected, reasonTargetNotGranted},
		{"unreachable", ErrPluginUnreachable, interopAuditOutcomeError, reasonUnreachable},
		{"timeout", context.DeadlineExceeded, interopAuditOutcomeError, reasonTimeout},
		{"canceled", context.Canceled, interopAuditOutcomeError, reasonCanceled},
		{"other", errors.New("boom"), interopAuditOutcomeError, reasonTargetError},
		{"wrapped", fmt.Errorf("wrap: %w", ErrPluginUnreachable), interopAuditOutcomeError, reasonUnreachable},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			outcome, reason := classifyInteropTargetError(tt.err)
			require.Equal(t, tt.outcome, outcome)
			require.Equal(t, tt.reason, reason)
		})
	}
}
