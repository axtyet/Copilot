package service

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"

	"krss/backend/pkg/network"
)

// VS Code Marketplace 主题「搜索 + 导入」服务（只取配色）。
//
// 参考 Hermes 的纯 Node 实现（MIT）移植：用 Gallery ExtensionQuery 接口搜索 / 解析
// 扩展最新版本，下载 .vsix（本质是个 zip），只把 package.json 里 contributes.themes
// 引用的主题 JSON 文本取出来，全程不执行任何主题代码。
//
// 出网统一走 network.ClientFactory（继承代理设置），国内访问 marketplace 需要代理。

const (
	// defaultThemeGalleryURL 线上 Gallery 查询地址；测试可用 WithGalleryURL 指向 httptest。
	defaultThemeGalleryURL = "https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery"
	// themeVSIXAssetType 扩展包资源类型标识。
	themeVSIXAssetType = "Microsoft.VisualStudio.Services.VSIXPackage"
	// themeMaxVSIXBytes 下载的 .vsix 上限（主题包很小，40MB 已是极宽松的防呆）。
	themeMaxVSIXBytes = 40 << 20
	// themeMaxEntryBytes 单个 zip 条目解压后上限：主题是 JSON，16MB 足够宽松，
	// 同时防 zip 炸弹（小体积 deflate 解压成超大文本）。
	themeMaxEntryBytes = 16 << 20
	// themeMaxThemes 单次导入的主题数上限，防止 manifest 列出成千上万条重复条目。
	themeMaxThemes = 64
	// themeMaxTotalExtractBytes 单次导入所有条目解压后的总字节上限：
	// 单个条目已有 16MB 上限，但恶意扩展可在 manifest 里列 64 条各膨胀到 16MB，
	// 峰值可达 ~1GB 常驻内存；这里再加一道总量闸，防解压炸弹被重复列举膨胀。
	themeMaxTotalExtractBytes = 64 << 20
	// themeMarketplaceTimeout 出网超时。
	themeMarketplaceTimeout = 20 * time.Second
	// themeMarketplaceUserAgent 正常 UA，避免被网关拒。
	themeMarketplaceUserAgent = "Krss-ThemeMarketplace"
)

// themeIDRe 合法的 marketplace 扩展 id：`publisher.extension`，只允许单词字符与连字符。
var themeIDRe = regexp.MustCompile(`^[\w-]+\.[\w-]+$`)

// themeIconTextRe 文案里出现这些词就当成图标类主题过滤掉（Gallery 的 Themes 类目
// 混着文件图标 / 产品图标主题，没有仅配色的类目，只能靠标签 + 文案粗略过滤）。
var themeIconTextRe = regexp.MustCompile(`(?i)\b(icon theme|file icons?|product icons?|icon pack|fileicons)\b`)

// ErrThemeMarketplaceUpstream 请求 Gallery / 下载 vsix / 解包失败 —— handler 回 502。
var ErrThemeMarketplaceUpstream = errors.New("theme marketplace upstream failed")

// ThemeSearchItem 搜索结果里的一条主题卡片（不含下载内容）。
type ThemeSearchItem struct {
	ExtensionID string `json:"extensionId"`
	DisplayName string `json:"displayName"`
	Publisher   string `json:"publisher"`
	Description string `json:"description"`
	Installs    int64  `json:"installs"`
}

// ImportedTheme 从 vsix 里取出的一个主题（Contents 是主题 JSON 原文）。
type ImportedTheme struct {
	Label      string `json:"label"`
	UITheme    string `json:"uiTheme"`
	HasInclude bool   `json:"hasInclude"`
	Contents   string `json:"contents"`
}

// ThemeImportResult 一次导入的结果。
type ThemeImportResult struct {
	ExtensionID string          `json:"extensionId"`
	Themes      []ImportedTheme `json:"themes"`
}

// ThemeMarketplaceService 主题商店搜索 / 导入服务。
type ThemeMarketplaceService struct {
	httpClient *http.Client
	galleryURL string
}

// WithGalleryURL 覆盖 Gallery 查询地址（测试指向 httptest）。
func (s *ThemeMarketplaceService) WithGalleryURL(base string) *ThemeMarketplaceService {
	if strings.TrimSpace(base) != "" {
		s.galleryURL = base
	}
	return s
}

// WithHTTPClient 覆盖出网客户端（测试注入 httptest 的 client）。
func (s *ThemeMarketplaceService) WithHTTPClient(client *http.Client) *ThemeMarketplaceService {
	if client != nil {
		s.httpClient = client
	}
	return s
}

// NewThemeMarketplaceService 创建主题商店服务。出网默认用 clientFactory 建
// （继承代理设置）；clientFactory 为空时退化为 http.DefaultClient（仅供测试路径）。
func NewThemeMarketplaceService(cf *network.ClientFactory) *ThemeMarketplaceService {
	s := &ThemeMarketplaceService{
		galleryURL: defaultThemeGalleryURL,
	}
	if cf != nil {
		s.httpClient = cf.NewHTTPClient(context.Background(), themeMarketplaceTimeout)
	}
	return s
}

// ---- Gallery 请求 / 响应结构 ----

type galleryCriterion struct {
	FilterType int    `json:"filterType"`
	Value      string `json:"value"`
}

type galleryFilter struct {
	Criteria   []galleryCriterion `json:"criteria"`
	PageNumber int                `json:"pageNumber"`
	PageSize   int                `json:"pageSize"`
	SortBy     int                `json:"sortBy,omitempty"`
	SortOrder  int                `json:"sortOrder"`
}

type galleryQueryRequest struct {
	Filters []galleryFilter `json:"filters"`
	Flags   int             `json:"flags"`
}

type galleryStatistic struct {
	StatisticName string  `json:"statisticName"`
	Value         float64 `json:"value"`
}

type galleryFile struct {
	AssetType string `json:"assetType"`
	Source    string `json:"source"`
}

type galleryVersion struct {
	Files []galleryFile `json:"files"`
}

type galleryPublisher struct {
	PublisherName string `json:"publisherName"`
	DisplayName   string `json:"displayName"`
}

type galleryExtension struct {
	Publisher        galleryPublisher   `json:"publisher"`
	ExtensionName    string             `json:"extensionName"`
	DisplayName      string             `json:"displayName"`
	ShortDescription string             `json:"shortDescription"`
	Tags             []string           `json:"tags"`
	Statistics       []galleryStatistic `json:"statistics"`
	Versions         []galleryVersion   `json:"versions"`
}

type galleryResult struct {
	Extensions []galleryExtension `json:"extensions"`
}

type galleryQueryResponse struct {
	Results []galleryResult `json:"results"`
}

// doGalleryQuery POST 一次 ExtensionQuery，返回解析后的响应。
func (s *ThemeMarketplaceService) doGalleryQuery(ctx context.Context, payload galleryQueryRequest) (*galleryQueryResponse, error) {
	body, err := json.Marshal(payload)
	if err != nil {
		return nil, fmt.Errorf("%w: marshal request: %v", ErrThemeMarketplaceUpstream, err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.galleryURL, bytes.NewReader(body))
	if err != nil {
		return nil, fmt.Errorf("%w: build request: %v", ErrThemeMarketplaceUpstream, err)
	}
	req.Header.Set("Accept", "application/json;api-version=3.0-preview.1")
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", themeMarketplaceUserAgent)

	resp, err := s.client().Do(req)
	if err != nil {
		return nil, fmt.Errorf("%w: gallery request: %v", ErrThemeMarketplaceUpstream, err)
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, fmt.Errorf("%w: gallery responded %d", ErrThemeMarketplaceUpstream, resp.StatusCode)
	}

	// Gallery 响应是结构化小 JSON，限一个宽松上限防止异常体量。
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil {
		return nil, fmt.Errorf("%w: read gallery body: %v", ErrThemeMarketplaceUpstream, err)
	}

	var out galleryQueryResponse
	if err := json.Unmarshal(raw, &out); err != nil {
		return nil, fmt.Errorf("%w: decode gallery body: %v", ErrThemeMarketplaceUpstream, err)
	}
	return &out, nil
}

// client 返回可用的出网客户端。
func (s *ThemeMarketplaceService) client() *http.Client {
	if s.httpClient != nil {
		return s.httpClient
	}
	return http.DefaultClient
}

// Search 在 Themes 类目下搜索主题扩展；空 query 返回最热门的一批。
func (s *ThemeMarketplaceService) Search(ctx context.Context, query string, limit int) ([]ThemeSearchItem, error) {
	if limit <= 0 {
		limit = 20
	}
	if limit < 1 {
		limit = 1
	}
	if limit > 40 {
		limit = 40
	}

	text := strings.TrimSpace(query)
	criteria := []galleryCriterion{
		{FilterType: 8, Value: "Microsoft.VisualStudio.Code"}, // Target
		{FilterType: 5, Value: "Themes"},                      // Category
		{FilterType: 12, Value: "4096"},                       // Exclude unpublished (0x1000)
	}
	if text != "" {
		criteria = append(criteria, galleryCriterion{FilterType: 10, Value: text}) // SearchText
	}

	pageSize := limit * 2
	if pageSize > 50 {
		pageSize = 50
	}

	resp, err := s.doGalleryQuery(ctx, galleryQueryRequest{
		Filters: []galleryFilter{{
			Criteria:   criteria,
			PageNumber: 1,
			PageSize:   pageSize,
			SortBy:     4, // InstallCount
			SortOrder:  0, // Descending
		}},
		Flags: 772, // IncludeStatistics | IncludeLatestVersionOnly | IncludeCategoryAndTags
	})
	if err != nil {
		return nil, err
	}

	var extensions []galleryExtension
	if len(resp.Results) > 0 {
		extensions = resp.Results[0].Extensions
	}

	items := make([]ThemeSearchItem, 0, limit)
	for _, ext := range extensions {
		if themeLooksLikeIcon(ext) {
			continue
		}
		items = append(items, mapSearchItem(ext))
		if len(items) >= limit {
			break
		}
	}
	return items, nil
}

// mapSearchItem 把 Gallery 扩展映射成搜索卡片。
func mapSearchItem(ext galleryExtension) ThemeSearchItem {
	publisher := ext.Publisher.PublisherName
	displayPublisher := strings.TrimSpace(ext.Publisher.DisplayName)
	if displayPublisher == "" {
		displayPublisher = publisher
	}

	var installs int64
	for _, stat := range ext.Statistics {
		if stat.StatisticName == "install" {
			installs = int64(stat.Value + 0.5)
			break
		}
	}

	displayName := strings.TrimSpace(ext.DisplayName)
	if displayName == "" {
		displayName = ext.ExtensionName
	}

	return ThemeSearchItem{
		ExtensionID: publisher + "." + ext.ExtensionName,
		DisplayName: displayName,
		Publisher:   displayPublisher,
		Description: ext.ShortDescription,
		Installs:    installs,
	}
}

// themeLooksLikeIcon 判断扩展是否是图标类主题（要过滤掉）。
func themeLooksLikeIcon(ext galleryExtension) bool {
	for _, tag := range ext.Tags {
		lower := strings.ToLower(strings.TrimSpace(tag))
		if lower == "icon-theme" || lower == "product-icon-theme" {
			return true
		}
	}
	text := strings.ToLower(ext.DisplayName + " " + ext.ShortDescription)
	return themeIconTextRe.MatchString(text)
}

// Import 解析并下载指定扩展的 vsix，取出它贡献的配色主题。
func (s *ThemeMarketplaceService) Import(ctx context.Context, extensionID string) (*ThemeImportResult, error) {
	id := strings.TrimSpace(extensionID)
	if !themeIDRe.MatchString(id) {
		return nil, fmt.Errorf("%w: expected a marketplace id like publisher.extension", ErrInvalid)
	}

	vsixURL, err := s.resolveExtension(ctx, id)
	if err != nil {
		return nil, err
	}

	vsix, err := s.downloadVSIX(ctx, vsixURL)
	if err != nil {
		return nil, err
	}

	themes, err := extractThemesFromVSIX(vsix)
	if err != nil {
		return nil, err
	}

	return &ThemeImportResult{ExtensionID: id, Themes: themes}, nil
}

// resolveExtension 通过 Gallery 找到该扩展最新版本的 vsix 下载地址。
func (s *ThemeMarketplaceService) resolveExtension(ctx context.Context, id string) (string, error) {
	resp, err := s.doGalleryQuery(ctx, galleryQueryRequest{
		Filters: []galleryFilter{{
			Criteria:   []galleryCriterion{{FilterType: 7, Value: id}}, // ExtensionName
			PageNumber: 1,
			PageSize:   1,
		}},
		Flags: 914, // IncludeFiles | IncludeVersionProperties | IncludeAssetUri | IncludeCategoryAndTags | IncludeLatestVersionOnly
	})
	if err != nil {
		return "", err
	}

	if len(resp.Results) == 0 || len(resp.Results[0].Extensions) == 0 {
		return "", fmt.Errorf("%w: extension %q not found on the marketplace", ErrNotFound, id)
	}
	ext := resp.Results[0].Extensions[0]
	if len(ext.Versions) == 0 {
		return "", fmt.Errorf("%w: extension %q has no published versions", ErrNotFound, id)
	}

	for _, file := range ext.Versions[0].Files {
		if file.AssetType == themeVSIXAssetType && strings.TrimSpace(file.Source) != "" {
			return file.Source, nil
		}
	}
	return "", fmt.Errorf("%w: no downloadable package for %q", ErrNotFound, id)
}

// downloadVSIX 下载 vsix，限制体积 ≤ 40MB。
func (s *ThemeMarketplaceService) downloadVSIX(ctx context.Context, url string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, fmt.Errorf("%w: build vsix request: %v", ErrThemeMarketplaceUpstream, err)
	}
	req.Header.Set("User-Agent", themeMarketplaceUserAgent)

	resp, err := s.client().Do(req)
	if err != nil {
		return nil, fmt.Errorf("%w: download vsix: %v", ErrThemeMarketplaceUpstream, err)
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, fmt.Errorf("%w: vsix responded %d", ErrThemeMarketplaceUpstream, resp.StatusCode)
	}

	data, err := io.ReadAll(io.LimitReader(resp.Body, themeMaxVSIXBytes+1))
	if err != nil {
		return nil, fmt.Errorf("%w: read vsix: %v", ErrThemeMarketplaceUpstream, err)
	}
	if len(data) > themeMaxVSIXBytes {
		return nil, fmt.Errorf("%w: vsix exceeds %d bytes", ErrThemeMarketplaceUpstream, themeMaxVSIXBytes)
	}
	return data, nil
}

// themePackageManifest package.json 里我们关心的部分。
type themePackageManifest struct {
	Contributes struct {
		Themes []themeContribution `json:"themes"`
	} `json:"contributes"`
}

type themeContribution struct {
	Label   string `json:"label"`
	UITheme string `json:"uiTheme"`
	Path    string `json:"path"`
	Include string `json:"include"`
}

// extractThemesFromVSIX 从 vsix（zip）里读出 package.json 并抽取出所有主题。
func extractThemesFromVSIX(data []byte) ([]ImportedTheme, error) {
	reader, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return nil, fmt.Errorf("%w: open vsix zip: %v", ErrThemeMarketplaceUpstream, err)
	}

	files := make(map[string]*zip.File, len(reader.File))
	for _, f := range reader.File {
		files[f.Name] = f
	}

	remaining := int64(themeMaxTotalExtractBytes)

	pkgFile, ok := files["extension/package.json"]
	if !ok {
		return nil, fmt.Errorf("%w: package manifest missing from the extension", ErrThemeMarketplaceUpstream)
	}

	pkgBytes, err := readZipEntry(pkgFile, min(themeMaxEntryBytes, remaining))
	if err != nil {
		return nil, fmt.Errorf("%w: read package.json: %v", ErrThemeMarketplaceUpstream, err)
	}
	remaining -= int64(len(pkgBytes))

	var manifest themePackageManifest
	if err := json.Unmarshal(pkgBytes, &manifest); err != nil {
		return nil, fmt.Errorf("%w: decode package.json: %v", ErrThemeMarketplaceUpstream, err)
	}
	if len(manifest.Contributes.Themes) == 0 {
		return nil, fmt.Errorf("%w: extension contributes no themes", ErrThemeMarketplaceUpstream)
	}

	themes := make([]ImportedTheme, 0, len(manifest.Contributes.Themes))
	for _, contrib := range manifest.Contributes.Themes {
		if len(themes) >= themeMaxThemes {
			break
		}

		// 纯 include 主题（path 为空）：没有独立文件，标记 hasInclude 让上层知道要走 include。
		if strings.TrimSpace(contrib.Path) == "" {
			themes = append(themes, ImportedTheme{
				Label:      themeLabel(contrib),
				UITheme:    contrib.UITheme,
				HasInclude: true,
				Contents:   "",
			})
			continue
		}

		if remaining <= 0 {
			// 总解压预算用尽：不再解压后续条目，防止 zip 炸弹被重复列举膨胀。
			break
		}
		entryName := "extension/" + strings.TrimPrefix(strings.TrimPrefix(contrib.Path, "./"), "/")
		entryFile, ok := files[entryName]
		if !ok {
			continue
		}
		limit := min(themeMaxEntryBytes, remaining)
		contents, err := readZipEntry(entryFile, limit)
		if err != nil {
			// 单个条目坏掉跳过，不因此让整次导入失败；失败也按上限扣预算，防重复列举。
			remaining -= limit
			continue
		}
		remaining -= int64(len(contents))

		themes = append(themes, ImportedTheme{
			Label:      themeLabel(contrib),
			UITheme:    contrib.UITheme,
			HasInclude: strings.TrimSpace(contrib.Include) != "",
			Contents:   stripBOM(string(contents)),
		})
	}

	return themes, nil
}

// themeLabel 主题名：label 为空时回退到通用名。
func themeLabel(contrib themeContribution) string {
	if label := strings.TrimSpace(contrib.Label); label != "" {
		return label
	}
	return "VS Code Theme"
}

// readZipEntry 读取单个 zip 条目，解压后上限 maxBytes。
func readZipEntry(f *zip.File, maxBytes int64) ([]byte, error) {
	rc, err := f.Open()
	if err != nil {
		return nil, err
	}
	defer rc.Close()

	data, err := io.ReadAll(io.LimitReader(rc, maxBytes+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > maxBytes {
		return nil, fmt.Errorf("zip entry %q exceeds %d bytes", f.Name, maxBytes)
	}
	return data, nil
}

// stripBOM 去掉 UTF-8 BOM 并确保是合法 UTF-8（非法字节按替换字符处理）。
func stripBOM(s string) string {
	s = strings.TrimPrefix(s, "\uFEFF")
	if !utf8.ValidString(s) {
		s = strings.ToValidUTF8(s, "\uFFFD")
	}
	return s
}
