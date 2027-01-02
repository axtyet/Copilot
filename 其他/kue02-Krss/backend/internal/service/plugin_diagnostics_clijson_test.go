package service

import (
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
)

func issueCodes(issues []PluginDiagnosticIssue) map[string]bool {
	out := make(map[string]bool, len(issues))
	for _, iss := range issues {
		out[iss.Code] = true
	}
	return out
}

// TestDiagnostics_NetworkWithoutHosts 声明了 network 权限却没列 network.hosts 时，
// 出一条 warning（conformance 同口径；宿主代抓与子进程出网都需要明确主机边界）。
func TestDiagnostics_NetworkWithoutHosts(t *testing.T) {
	svc := &pluginService{}
	item := plugin.CatalogItem{Meta: plugin.Meta{ID: "p", Transport: plugin.TransportHTTP}}
	diag := &PluginDiagnostics{
		Permissions: PluginDiagnosticsPermission{
			Declared:      []string{plugin.PermissionNetwork},
			HostsDeclared: nil,
		},
	}
	issues := svc.buildDiagnosticIssues(item, diag)
	require.True(t, issueCodes(issues)[DiagnosticPermissionNetworkWithoutHosts])
}

// TestDiagnostics_NetworkWithHosts 已声明 hosts 时不重复报 network_without_hosts。
func TestDiagnostics_NetworkWithHosts(t *testing.T) {
	svc := &pluginService{}
	item := plugin.CatalogItem{Meta: plugin.Meta{ID: "p", Transport: plugin.TransportHTTP}}
	diag := &PluginDiagnostics{
		Permissions: PluginDiagnosticsPermission{
			Declared:      []string{plugin.PermissionNetwork},
			HostsDeclared: []string{"example.com"},
		},
	}
	issues := svc.buildDiagnosticIssues(item, diag)
	require.False(t, issueCodes(issues)[DiagnosticPermissionNetworkWithoutHosts])
}

// TestDiagnostics_CliChildUnmanaged cli-json 轨额外出 info 提示：宿主拦不住子进程出网，
// network / hosts 仅声明 + 授权口径，不造假成「宿主已拦截」。
func TestDiagnostics_CliChildUnmanaged(t *testing.T) {
	svc := &pluginService{}

	cliItem := plugin.CatalogItem{Meta: plugin.Meta{ID: "p", Transport: plugin.TransportCLIJSON}}
	cliIssues := svc.buildDiagnosticIssues(cliItem, &PluginDiagnostics{})
	require.True(t, issueCodes(cliIssues)[DiagnosticCliChildUnmanaged])

	httpItem := plugin.CatalogItem{Meta: plugin.Meta{ID: "p", Transport: plugin.TransportHTTP}}
	httpIssues := svc.buildDiagnosticIssues(httpItem, &PluginDiagnostics{})
	require.False(t, issueCodes(httpIssues)[DiagnosticCliChildUnmanaged])
}
