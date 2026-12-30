package service

import (
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// pluginSizeCacheEntry 单个插件目录的大小缓存，按目录根 mtime 失效。
type pluginSizeCacheEntry struct {
	modTime time.Time
	size    int64
}

// PluginSizeBytes 已安装外部插件的静态占用（字节）。
//
// 统计 plugins/<id>/ 下的普通文件，排除运行时产物（.home/、tmp/、plugin.log、plugin.sock），
// 不跟随符号链接；内置插件没有独立目录，调用方按 builtin 自行展示「随宿主」。
func (s *pluginService) PluginSizeBytes(id string) int64 {
	if s == nil || s.host == nil {
		return 0
	}
	id = strings.TrimSpace(id)
	if id == "" || id == "." || id == ".." || strings.ContainsAny(id, "/\\") {
		return 0
	}
	root := filepath.Join(s.host.Dir(), id)
	info, err := os.Lstat(root)
	if err != nil || info.Mode()&os.ModeSymlink != 0 || !info.IsDir() {
		return 0
	}
	modTime := info.ModTime()
	if cached, ok := s.sizeCache.Load(root); ok {
		if entry, ok := cached.(pluginSizeCacheEntry); ok && entry.modTime.Equal(modTime) {
			return entry.size
		}
	}
	size := pluginDirSize(root)
	s.sizeCache.Store(root, pluginSizeCacheEntry{modTime: modTime, size: size})
	return size
}

// pluginDirSize 计算插件目录的静态文件总字节数；目录不存在或不是目录返回 0。
func pluginDirSize(root string) int64 {
	info, err := os.Lstat(root)
	if err != nil || info.Mode()&os.ModeSymlink != 0 || !info.IsDir() {
		return 0
	}
	var total int64
	_ = filepath.WalkDir(root, func(path string, d fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			if d != nil && d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if path == root {
			return nil
		}
		name := d.Name()
		atRoot := filepath.Dir(path) == root
		if d.IsDir() {
			// 只有插件根目录下的 HOME / 临时目录是运行时缓存；静态资源里同名的 assets/tmp 等要算进本体。
			if atRoot && (name == ".home" || name == "tmp") {
				return fs.SkipDir
			}
			return nil
		}
		if atRoot && (name == pluginLogFile || name == pluginSocketFile) {
			return nil
		}
		if d.Type()&os.ModeSymlink != 0 {
			return nil
		}
		if fi, err := d.Info(); err == nil && fi.Mode().IsRegular() {
			total += fi.Size()
		}
		return nil
	})
	return total
}
