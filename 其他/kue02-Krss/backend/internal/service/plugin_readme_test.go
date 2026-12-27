package service_test

import (
	"context"
	"errors"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

// FetchPluginReadme 只接受 raw.githubusercontent.com 的 https 地址，别的一律拒绝，
// 避免变成任意站点代理。
func TestFetchPluginReadme_RejectsForeignHosts(t *testing.T) {
	svc := service.NewPluginService(nil, nil, nil).(interface {
		FetchPluginReadme(context.Context, string) (string, error)
	})
	for _, u := range []string{
		"https://evil.example.com/README.md",
		"http://raw.githubusercontent.com/kue02/krss-plugins/main/README.md",
		"https://github.com/kue02/krss-plugins/blob/main/README.md",
		"file:///etc/passwd",
		"",
	} {
		_, err := svc.FetchPluginReadme(context.Background(), u)
		require.True(t, errors.Is(err, service.ErrPluginReadmeUnavailable), "url=%q", u)
	}
}
