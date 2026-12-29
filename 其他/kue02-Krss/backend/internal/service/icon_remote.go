package service

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"krss/backend/pkg/logger"
)

const (
	// remoteIconPrefix 同步源插件下发的远端图标文件名前缀（区别于 favicon 的域名/hash 命名）。
	remoteIconPrefix = "remote-"
	// maxRemoteIconBytes 单张远端图标解码后的字节上限（足够覆盖 Miniflux 常见几百 KB 的 ICO）。
	maxRemoteIconBytes = 2 << 20
)

var remoteIconFilenamePattern = regexp.MustCompile(`^remote-([0-9a-f]{16})\.(png|ico|svg|jpg|jpeg|gif)$`)

// isRemoteIconPath 判断 icon_path 是否是同步源写入的远端图标文件名。
func isRemoteIconPath(iconPath string) bool {
	return remoteIconHashFromName(iconPath) != ""
}

// remoteIconHashFromName 从 remote-<hash>.<ext> 文件名提取内容哈希；非远端图标返回空串。
func remoteIconHashFromName(iconPath string) string {
	name := filepath.Base(strings.TrimSpace(iconPath))
	if name == "." || name == string(filepath.Separator) {
		return ""
	}
	m := remoteIconFilenamePattern.FindStringSubmatch(name)
	if len(m) != 3 {
		return ""
	}
	return m[1]
}

// RemoteIconHash 返回仍存在的远端图标文件的内容哈希；文件缺失/非远端图标返回空串。
func (s *iconService) RemoteIconHash(iconPath string) string {
	hash := remoteIconHashFromName(iconPath)
	if hash == "" {
		return ""
	}
	name := filepath.Base(strings.TrimSpace(iconPath))
	if _, err := os.Stat(filepath.Join(s.dataDir, "icons", name)); err != nil {
		return ""
	}
	return hash
}

// SaveRemoteIcon 校验远端图标（大小 / MIME / 实际图片格式）后落盘，返回确定性文件名。
// 文件名由内容哈希决定，同一张图重复保存幂等；旧文件不主动删除（可能被其它订阅共用）。
func (s *iconService) SaveRemoteIcon(feedID int64, hash, mimeType string, data []byte) (string, error) {
	if len(data) == 0 {
		return "", fmt.Errorf("remote icon is empty")
	}
	if len(data) > maxRemoteIconBytes {
		return "", fmt.Errorf("remote icon too large: %d bytes (max %d)", len(data), maxRemoteIconBytes)
	}
	mimeType = strings.ToLower(strings.TrimSpace(mimeType))
	if !strings.HasPrefix(mimeType, "image/") {
		return "", fmt.Errorf("remote icon mime type is not an image")
	}
	format, err := detectImageFormat(data)
	if err != nil {
		return "", fmt.Errorf("remote icon is not a valid image: %w", err)
	}
	sum := sha256.Sum256(data)
	actualHash := hex.EncodeToString(sum[:8])
	if hash = strings.ToLower(strings.TrimSpace(hash)); hash != "" && hash != actualHash {
		return "", fmt.Errorf("remote icon hash mismatch")
	}
	filename := remoteIconPrefix + actualHash + "." + format.ext
	iconsDir := filepath.Join(s.dataDir, "icons")
	if err := os.MkdirAll(iconsDir, 0o755); err != nil {
		return "", fmt.Errorf("create icons dir: %w", err)
	}
	if err := os.WriteFile(filepath.Join(iconsDir, filename), data, 0o644); err != nil {
		return "", fmt.Errorf("write remote icon: %w", err)
	}
	logger.Info("remote icon saved", "module", "service", "action", "save", "resource", "icon", "result", "ok", "feed_id", feedID, "filename", filename, "bytes", len(data), "format", format.ext)
	return filename, nil
}
