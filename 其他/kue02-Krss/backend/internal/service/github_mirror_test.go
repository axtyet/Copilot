package service

import (
	"testing"

	"github.com/stretchr/testify/require"
)

func TestGithubURLCandidates(t *testing.T) {
	t.Setenv("KRSS_GITHUB_MIRRORS", "https://gh-proxy.com/,https://ghfast.top")
	got := githubURLCandidates("https://github.com/o/r/releases/download/v1/a.zip")
	require.Equal(t, []string{
		"https://github.com/o/r/releases/download/v1/a.zip",
		"https://gh-proxy.com/https://github.com/o/r/releases/download/v1/a.zip",
		"https://ghfast.top/https://github.com/o/r/releases/download/v1/a.zip",
	}, got)
	// 非 GitHub 地址不套镜像（自建镜像/内网源保持原样）。
	require.Equal(t, []string{"http://127.0.0.1:8080/registry.json"},
		githubURLCandidates("http://127.0.0.1:8080/registry.json"))
}

func TestGithubMirrorPrefixes_OffAndDefault(t *testing.T) {
	t.Setenv("KRSS_GITHUB_MIRRORS", "off")
	require.Empty(t, githubMirrorPrefixes())
	// 未设置时用内置默认（gh-proxy.com），保证「网不通自动走镜像」开箱可用。
	t.Setenv("KRSS_GITHUB_MIRRORS", "")
	require.Empty(t, githubMirrorPrefixes())
}
