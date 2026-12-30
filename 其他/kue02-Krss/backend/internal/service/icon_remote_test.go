package service_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"image"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"
)

func remoteTestPNG(t *testing.T) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 16, 16))
	for x := 0; x < 16; x++ {
		for y := 0; y < 16; y++ {
			img.Set(x, y, color.RGBA{R: 10, G: 20, B: 30, A: 255})
		}
	}
	var buf bytes.Buffer
	require.NoError(t, png.Encode(&buf, img))
	return buf.Bytes()
}

func TestSaveRemoteIcon_ValidAndHash(t *testing.T) {
	dir := t.TempDir()
	svc := service.NewIconService(dir, nil, nil, nil)
	defer svc.Close()

	data := remoteTestPNG(t)
	sum := sha256.Sum256(data)
	hash := hex.EncodeToString(sum[:8])
	name, err := svc.SaveRemoteIcon(7, hash, "image/png", data)
	require.NoError(t, err)
	require.Equal(t, "remote-"+hash+".png", name)
	_, statErr := os.Stat(filepath.Join(dir, "icons", name))
	require.NoError(t, statErr)
	require.Equal(t, hash, svc.RemoteIconHash(name))

	// 不传 hash 也能落盘（文件名取实际内容哈希）。
	name2, err := svc.SaveRemoteIcon(8, "", "image/png", data)
	require.NoError(t, err)
	require.Equal(t, name, name2)

	// 非远端图标路径/文件缺失时不算远端图标。
	require.Empty(t, svc.RemoteIconHash("example.com.png"))
	require.Empty(t, svc.RemoteIconHash("remote-"+hash+".png-missing"))
}

func TestSaveRemoteIcon_RejectsInvalid(t *testing.T) {
	dir := t.TempDir()
	svc := service.NewIconService(dir, nil, nil, nil)
	defer svc.Close()

	data := remoteTestPNG(t)
	_, err := svc.SaveRemoteIcon(1, "", "image/png", nil)
	require.Error(t, err)
	_, err = svc.SaveRemoteIcon(1, "", "text/plain", data)
	require.Error(t, err)
	_, err = svc.SaveRemoteIcon(1, "", "image/png", []byte("<html><script>alert(1)</script></html>"))
	require.Error(t, err, "非图片字节即使 MIME 声称 image/png 也必须拒绝")
	_, err = svc.SaveRemoteIcon(1, "0000000000000000", "image/png", data)
	require.Error(t, err, "hash 与内容不一致必须拒绝")
	_, err = svc.SaveRemoteIcon(1, "", "image/png", make([]byte, (2<<20)+1))
	require.Error(t, err, "超过 2MiB 必须拒绝")
	entries, readErr := os.ReadDir(filepath.Join(dir, "icons"))
	if readErr == nil {
		require.Empty(t, entries, "被拒绝的图标不得落盘")
	}
}

func TestFetchAndSaveIconForFeed_DoesNotOverwriteRemoteIcon(t *testing.T) {
	dir := t.TempDir()
	data := remoteTestPNG(t)
	sum := sha256.Sum256(data)
	hash := hex.EncodeToString(sum[:8])

	repo := &feedRepoStub{}
	svc := service.NewIconService(dir, repo, nil, nil)
	defer svc.Close()
	name, err := svc.SaveRemoteIcon(9, hash, "image/png", data)
	require.NoError(t, err)

	iconPath := name
	repo.getByIDFn = func(context.Context, int64) (model.Feed, error) {
		return model.Feed{ID: 9, IconPath: &iconPath}, nil
	}
	// 即便调用方要按 favicon/RSS 图抓取，也应直接保留远端图标，不覆盖、不出网。
	got, badge, err := svc.FetchAndSaveIconForFeed(context.Background(), 9, "https://example.com/feed-image.png", "https://example.com")
	require.NoError(t, err)
	require.Equal(t, name, got)
	require.Empty(t, badge)
	// 远端图标文件缺失时不可按 favicon 兜底重建同名文件。
	require.NoError(t, os.Remove(filepath.Join(dir, "icons", name)))
	require.NoError(t, svc.EnsureIconForFeed(context.Background(), 9, name, "https://example.com"))
	_, statErr := os.Stat(filepath.Join(dir, "icons", name))
	require.True(t, os.IsNotExist(statErr))
}
