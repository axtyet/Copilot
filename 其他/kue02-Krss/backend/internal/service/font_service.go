//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"unicode/utf8"
)

// 字体文件体量上限（30MB）。正常网页字体远小于此，超过基本是传错文件。
const MaxFontBytes int64 = 30 << 20

// fonts 目录是唯一的存储位置：既接受用户直接往挂载目录丢文件，也接受后台上传。
// 上传与目录两条入口共用同一套扫描 / 服务路径，避免两套真相。
var (
	// ErrFontNotFound 请求的字体不存在（或文件名非法）。
	ErrFontNotFound = errors.New("字体不存在")
	// ErrFontExists 同名（同存储文件名）字体已存在。
	ErrFontExists = errors.New("同名字体已存在")
	// ErrFontTooLarge 上传文件超过 MaxFontBytes。
	ErrFontTooLarge = errors.New("字体文件过大")
	// ErrFontUnsupported 扩展名或文件头不是受支持的字体格式。
	ErrFontUnsupported = errors.New("不支持的字体格式（仅支持 woff2/woff/ttf/otf）")
	// ErrFontBadName 文件名清洗后为空。
	ErrFontBadName = errors.New("字体文件名无效")
)

// fontFormat 描述一种受支持的字体格式。
type fontFormat struct {
	format string // 前端 @font-face 的 format 值
	ext    string // 规范扩展名（含点）
}

// supportedExts 扩展名（小写）→ 格式。
var supportedExts = map[string]fontFormat{
	".woff2": {"woff2", ".woff2"},
	".woff":  {"woff", ".woff"},
	".ttf":   {"truetype", ".ttf"},
	".otf":   {"opentype", ".otf"},
}

// LocalFont 是一个已就绪的自托管字体。
type LocalFont struct {
	ID     string `json:"id"`     // 存储文件名，即 /fonts/:id 的 id
	Name   string `json:"name"`   // 展示名（去扩展名）
	File   string `json:"file"`   // 与 ID 相同，保留给前端 @font-face 使用
	Format string `json:"format"` // woff2 / woff / truetype / opentype
	Size   int64  `json:"size"`   // 字节数
	URL    string `json:"url"`    // 相对地址 /fonts/<urlencode(id)>
}

// FontService 管理 $KRSS_DATA_DIR/fonts 下的自托管字体。
type FontService interface {
	// List 扫描字体目录，按展示名排序返回。
	List() ([]LocalFont, error)
	// Dir 返回字体目录的绝对/配置路径。
	Dir() string
	// GetPath 把 id 解析成磁盘绝对路径（防穿越）；id 对应文件不存在时返回 ErrFontNotFound。
	GetPath(id string) (string, error)
	// Save 把 r 写入字体目录；fileName 提供展示名与扩展名，文件头用于校验真实格式。
	Save(fileName string, r io.Reader) (LocalFont, error)
	// Delete 删除 id 对应的字体文件。
	Delete(id string) error
}

type fontService struct {
	dataDir string
	dir     string
}

// NewFontService 构造字体服务；字体目录固定在 dataDir/fonts，无需初始化即可用（写时按需创建）。
func NewFontService(dataDir string) FontService {
	return &fontService{dataDir: dataDir, dir: filepath.Join(dataDir, "fonts")}
}

func (s *fontService) Dir() string { return s.dir }

func (s *fontService) List() ([]LocalFont, error) {
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return []LocalFont{}, nil
		}
		return nil, err
	}
	fonts := make([]LocalFont, 0, len(entries))
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		f, ok := supportedExts[strings.ToLower(filepath.Ext(e.Name()))]
		if !ok {
			continue // 忽略非字体文件（README、.DS_Store 等）
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		fonts = append(fonts, LocalFont{
			ID:     e.Name(),
			Name:   strings.TrimSuffix(e.Name(), filepath.Ext(e.Name())),
			File:   e.Name(),
			Format: f.format,
			Size:   info.Size(),
			URL:    "/fonts/" + url.PathEscape(e.Name()),
		})
	}
	sort.Slice(fonts, func(i, j int) bool {
		return strings.ToLower(fonts[i].Name) < strings.ToLower(fonts[j].Name)
	})
	return fonts, nil
}

func (s *fontService) GetPath(id string) (string, error) {
	name := filepath.Base(strings.TrimSpace(id))
	if !isFontName(name) {
		return "", ErrFontNotFound
	}
	full := filepath.Join(s.dir, name)
	// 二次确认仍在字体目录内（防 filepath.Base 之外的意外）。
	if filepath.Dir(full) != filepath.Clean(s.dir) {
		return "", ErrFontNotFound
	}
	if _, err := os.Stat(full); err != nil {
		return "", ErrFontNotFound
	}
	return full, nil
}

func (s *fontService) Save(fileName string, r io.Reader) (LocalFont, error) {
	head := make([]byte, 4)
	n, err := io.ReadFull(r, head)
	if err != nil && !errors.Is(err, io.ErrUnexpectedEOF) && !errors.Is(err, io.EOF) {
		return LocalFont{}, err
	}
	head = head[:n]
	format, ok := detectFontFormat(head)
	if !ok {
		return LocalFont{}, ErrFontUnsupported
	}

	base := sanitizeFontBaseName(fileName)
	if base == "" {
		return LocalFont{}, ErrFontBadName
	}
	storeName := base + format.ext

	if err := os.MkdirAll(s.dir, 0o755); err != nil {
		return LocalFont{}, err
	}
	full := filepath.Join(s.dir, storeName)
	if _, err := os.Stat(full); err == nil {
		return LocalFont{}, ErrFontExists
	}

	// 先写临时文件再 rename，避免半截文件被 List 扫到。
	tmp, err := os.CreateTemp(s.dir, ".upload-*")
	if err != nil {
		return LocalFont{}, err
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)

	if _, err := tmp.Write(head); err != nil {
		tmp.Close()
		return LocalFont{}, err
	}
	// 已读 head 之外的剩余字节；限制总量，超限即中止。
	remain, err := io.Copy(tmp, io.LimitReader(r, MaxFontBytes-int64(len(head))+1))
	if err != nil {
		tmp.Close()
		return LocalFont{}, err
	}
	if int64(len(head))+remain > MaxFontBytes {
		tmp.Close()
		return LocalFont{}, ErrFontTooLarge
	}
	if err := tmp.Close(); err != nil {
		return LocalFont{}, err
	}
	if err := os.Rename(tmpName, full); err != nil {
		return LocalFont{}, err
	}
	info, err := os.Stat(full)
	if err != nil {
		return LocalFont{}, err
	}
	return LocalFont{
		ID:     storeName,
		Name:   base,
		File:   storeName,
		Format: format.format,
		Size:   info.Size(),
		URL:    "/fonts/" + url.PathEscape(storeName),
	}, nil
}

func (s *fontService) Delete(id string) error {
	full, err := s.GetPath(id)
	if err != nil {
		return err
	}
	if err := os.Remove(full); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return ErrFontNotFound
		}
		return err
	}
	return nil
}

// isFontName 判断是否是受支持的字体文件名（无路径、有受支持扩展名）。
func isFontName(name string) bool {
	if name == "" || name == "." || name == ".." {
		return false
	}
	if name != filepath.Base(name) || strings.ContainsAny(name, `/\`) {
		return false
	}
	_, ok := supportedExts[strings.ToLower(filepath.Ext(name))]
	return ok
}

// sanitizeFontBaseName 从上传文件名取出安全的展示名（去目录、去扩展名、去控制字符），
// 保留中文等多字节字符；限制 120 个字符。
func sanitizeFontBaseName(fileName string) string {
	base := filepath.Base(strings.TrimSpace(fileName))
	base = strings.TrimSuffix(base, filepath.Ext(base))
	var b strings.Builder
	for _, r := range base {
		switch {
		case r < 0x20 || r == 0x7f:
			continue
		case r == '/' || r == '\\' || r == ':' || r == '*' || r == '?' || r == '"' || r == '<' || r == '>' || r == '|':
			b.WriteRune('_')
		default:
			b.WriteRune(r)
		}
	}
	out := strings.Trim(b.String(), " .")
	if utf8.RuneCountInString(out) > 120 {
		out = string([]rune(out)[:120])
	}
	return out
}

// detectFontFormat 依据文件头魔数识别真实格式（不信任扩展名）。
func detectFontFormat(head []byte) (fontFormat, bool) {
	if len(head) < 4 {
		return fontFormat{}, false
	}
	switch {
	case string(head[:4]) == "wOF2":
		return supportedExts[".woff2"], true
	case string(head[:4]) == "wOFF":
		return supportedExts[".woff"], true
	case string(head[:4]) == "OTTO":
		return supportedExts[".otf"], true
	case string(head[:4]) == "true", string(head[:4]) == "ttcf", string(head[:4]) == "typ1":
		return supportedExts[".ttf"], true
	case head[0] == 0x00 && head[1] == 0x01 && head[2] == 0x00 && head[3] == 0x00:
		return supportedExts[".ttf"], true
	}
	return fontFormat{}, false
}

// FontContentType 返回字体文件对应的 Content-Type。
func FontContentType(name string) string {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".woff2":
		return "font/woff2"
	case ".woff":
		return "font/woff"
	case ".ttf":
		return "font/ttf"
	case ".otf":
		return "font/otf"
	}
	return "application/octet-stream"
}

// fontServiceString 仅用于日志/调试。
func (s *fontService) String() string { return fmt.Sprintf("fontService(%s)", s.dir) }
