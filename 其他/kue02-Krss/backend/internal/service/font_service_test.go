package service_test

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

// woff2 文件头 "wOF2" + 少量填充，足以让魔数嗅探通过。
func woff2Bytes(extra int) []byte {
	b := make([]byte, 4+extra)
	copy(b, []byte("wOF2"))
	return b
}

func TestFontService_SaveListDelete(t *testing.T) {
	dataDir := t.TempDir()
	svc := service.NewFontService(dataDir)

	// 空目录：List 返回空切片而非报错。
	fonts, err := svc.List()
	require.NoError(t, err)
	require.Empty(t, fonts)

	saved, err := svc.Save("我的字体.woff2", bytes.NewReader(woff2Bytes(100)))
	require.NoError(t, err)
	require.Equal(t, "我的字体.woff2", saved.ID)
	require.Equal(t, "我的字体", saved.Name)
	require.Equal(t, "woff2", saved.Format)
	require.Equal(t, int64(104), saved.Size)
	require.Equal(t, "/fonts/%E6%88%91%E7%9A%84%E5%AD%97%E4%BD%93.woff2", saved.URL)

	// 磁盘上确实存在。
	path, err := svc.GetPath(saved.ID)
	require.NoError(t, err)
	require.FileExists(t, path)

	list, err := svc.List()
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.Equal(t, saved.ID, list[0].ID)

	// 同名再传 → 冲突。
	_, err = svc.Save("我的字体.woff2", bytes.NewReader(woff2Bytes(10)))
	require.ErrorIs(t, err, service.ErrFontExists)

	// 删除，再删 → NotFound。
	require.NoError(t, svc.Delete(saved.ID))
	require.ErrorIs(t, svc.Delete(saved.ID), service.ErrFontNotFound)
}

func TestFontService_RejectsBadInput(t *testing.T) {
	svc := service.NewFontService(t.TempDir())

	// 非字体魔数。
	_, err := svc.Save("fake.woff2", bytes.NewReader([]byte("not a font at all")))
	require.ErrorIs(t, err, service.ErrFontUnsupported)

	// 空文件。
	_, err = svc.Save("empty.ttf", bytes.NewReader(nil))
	require.ErrorIs(t, err, service.ErrFontUnsupported)

	// 目录穿越：GetPath 只接受纯文件名。
	_, err = svc.GetPath("../../etc/passwd")
	require.ErrorIs(t, err, service.ErrFontNotFound)
	_, err = svc.GetPath("sub/dir.woff2")
	require.ErrorIs(t, err, service.ErrFontNotFound)
}

func TestFontService_DetectsFormatFromMagic(t *testing.T) {
	svc := service.NewFontService(t.TempDir())

	cases := []struct {
		name   string
		magic  string
		format string
		ext    string
	}{
		{"a.woff2", "wOF2", "woff2", ".woff2"},
		{"b.woff", "wOFF", "woff", ".woff"},
		{"c.otf", "OTTO", "opentype", ".otf"},
		{"d.ttf", "true", "truetype", ".ttf"},
	}
	for _, tc := range cases {
		b := append([]byte(tc.magic), make([]byte, 8)...)
		// 扩展名故意写错，应被魔数纠正为规范扩展名。
		saved, err := svc.Save("file.wrongext", bytes.NewReader(b))
		require.NoError(t, err, tc.name)
		require.Equal(t, tc.format, saved.Format)
		require.Equal(t, tc.ext, filepath.Ext(saved.ID))
	}
}

func TestFontService_TooLarge(t *testing.T) {
	svc := service.NewFontService(t.TempDir())
	big := make([]byte, service.MaxFontBytes+16)
	copy(big, []byte("wOF2"))
	_, err := svc.Save("big.woff2", bytes.NewReader(big))
	require.ErrorIs(t, err, service.ErrFontTooLarge)

	// 失败不应留下半截文件。
	entries, _ := os.ReadDir(filepath.Join(svc.Dir()))
	for _, e := range entries {
		require.NotContains(t, e.Name(), ".upload-")
	}
}

func TestFontService_ListIgnoresNonFonts(t *testing.T) {
	dataDir := t.TempDir()
	require.NoError(t, os.MkdirAll(filepath.Join(dataDir, "fonts"), 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(dataDir, "fonts", "README.txt"), []byte("hi"), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(dataDir, "fonts", "real.woff2"), woff2Bytes(4), 0o644))

	svc := service.NewFontService(dataDir)
	fonts, err := svc.List()
	require.NoError(t, err)
	require.Len(t, fonts, 1)
	require.Equal(t, "real.woff2", fonts[0].ID)
}
