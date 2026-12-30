package service

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

func TestPluginDirSize_ExcludesRuntimeArtifactsAndSymlinks(t *testing.T) {
	root := t.TempDir()
	pluginDir := filepath.Join(root, "demo")
	require.NoError(t, os.MkdirAll(filepath.Join(pluginDir, ".home"), 0o755))
	require.NoError(t, os.MkdirAll(filepath.Join(pluginDir, "tmp"), 0o755))
	require.NoError(t, os.MkdirAll(filepath.Join(pluginDir, "assets"), 0o755))

	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "plugin"), []byte("1234"), 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "assets", "icon.txt"), []byte("12345"), 0o644))
	// 运行时缓存 / 日志 / socket 不计入静态占用。
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, ".home", "cache"), []byte(strings.Repeat("h", 100)), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "tmp", "scratch"), []byte(strings.Repeat("t", 200)), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "plugin.log"), []byte(strings.Repeat("l", 50)), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "plugin.sock"), []byte(strings.Repeat("s", 10)), 0o644))
	// 符号链接不跟随，避免把插件目录外的文件算进来。
	outside := filepath.Join(root, "outside.txt")
	require.NoError(t, os.WriteFile(outside, []byte(strings.Repeat("o", 1000)), 0o644))
	require.NoError(t, os.Symlink(outside, filepath.Join(pluginDir, "link.txt")))

	require.Equal(t, int64(9), pluginDirSize(pluginDir))
}

func TestPluginDirSize_OnlyExcludesRootRuntimeArtifacts(t *testing.T) {
	root := t.TempDir()
	pluginDir := filepath.Join(root, "demo")
	require.NoError(t, os.MkdirAll(filepath.Join(pluginDir, "assets", "tmp"), 0o755))
	require.NoError(t, os.MkdirAll(filepath.Join(pluginDir, "assets", ".home"), 0o755))
	require.NoError(t, os.MkdirAll(filepath.Join(pluginDir, "tmp"), 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "tmp", "runtime"), []byte("skip"), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "assets", "tmp", "keep1"), []byte("1234"), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "assets", ".home", "keep2"), []byte("12345"), 0o644))
	// 嵌套的 plugin.log / plugin.sock 是插件静态资源，不是运行时产物，要计入。
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "assets", "plugin.log"), []byte("123"), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "assets", "plugin.sock"), []byte("12"), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "plugin.log"), []byte("skip"), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "plugin.sock"), []byte("skip"), 0o644))

	require.Equal(t, int64(4+5+3+2), pluginDirSize(pluginDir))
}

func TestPluginDirSize_SkipsUnreadableDirectoryAndKeepsSiblings(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root 忽略目录权限位")
	}
	root := t.TempDir()
	pluginDir := filepath.Join(root, "demo")
	blocked := filepath.Join(pluginDir, "blocked")
	require.NoError(t, os.MkdirAll(blocked, 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(blocked, "secret"), []byte("12345"), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "keep"), []byte("123"), 0o644))
	require.NoError(t, os.Chmod(blocked, 0o000))
	t.Cleanup(func() { _ = os.Chmod(blocked, 0o755) })

	require.Equal(t, int64(3), pluginDirSize(pluginDir))
}

func TestPluginServiceSizeBytes(t *testing.T) {
	root := t.TempDir()
	pluginDir := filepath.Join(root, "demo")
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "plugin.json"), []byte("123456"), 0o644))

	svc := &pluginService{host: &PluginHost{dir: root}}
	require.Equal(t, int64(6), svc.PluginSizeBytes("demo"))
	require.Zero(t, svc.PluginSizeBytes(""))
	require.Zero(t, svc.PluginSizeBytes(".."))
	require.Zero(t, svc.PluginSizeBytes("../demo"))
	require.Zero(t, svc.PluginSizeBytes("missing"))

	// 目录根 mtime 变化后缓存失效并重算。
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, "extra"), []byte("12345"), 0o644))
	later := time.Now().Add(2 * time.Second)
	require.NoError(t, os.Chtimes(pluginDir, later, later))
	require.Equal(t, int64(11), svc.PluginSizeBytes("demo"))

	var nilSvc *pluginService
	require.Zero(t, nilSvc.PluginSizeBytes("demo"))
}
