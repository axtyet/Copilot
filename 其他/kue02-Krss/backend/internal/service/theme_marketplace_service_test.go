package service_test

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

// buildFakeVSIX 在内存里构造一个假的 .vsix（zip）：含 extension/package.json
// 以及它 contributes.themes 引用的主题文件。
//
// 三条贡献：
//   - 普通主题：path=./themes/dark.json（文件里带 UTF-8 BOM，用于验证去 BOM）
//   - 纯 include 主题：path 为空、include 非空 → HasInclude=true、Contents 为空
//   - 图标主题：path=./themes/icons.json（Import 不做图标过滤，照常返回）
func buildFakeVSIX(t *testing.T) []byte {
	t.Helper()

	packageJSON := `{
  "name": "test-theme",
  "displayName": "Test Theme",
  "contributes": {
    "themes": [
      {"label": "Dark Plus", "uiTheme": "vs-dark", "path": "./themes/dark.json"},
      {"label": "Base Include", "uiTheme": "vs", "path": "", "include": "./themes/base.json"},
      {"label": "Icon Theme", "uiTheme": "vs-dark", "path": "./themes/icons.json"}
    ]
  }
}`

	// dark.json 前置 UTF-8 BOM，验证 stripBOM。
	darkJSON := "\uFEFF" + `{"name":"dark-plus","colors":{"editor.background":"#000000"}}`
	iconsJSON := `{"iconDefinitions":{"_file":"file.svg"}}`

	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)

	write := func(name, content string) {
		w, err := zw.Create(name)
		require.NoError(t, err)
		_, err = w.Write([]byte(content))
		require.NoError(t, err)
	}

	write("extension/package.json", packageJSON)
	write("extension/themes/dark.json", darkJSON)
	write("extension/themes/icons.json", iconsJSON)

	require.NoError(t, zw.Close())
	return buf.Bytes()
}

// galleryRequestBody 解析 Gallery 请求体，供 stub 分辨「搜索」还是「解析扩展」。
type galleryRequestBody struct {
	Flags   int `json:"flags"`
	Filters []struct {
		Criteria []struct {
			FilterType int    `json:"filterType"`
			Value      string `json:"value"`
		} `json:"criteria"`
		PageNumber int `json:"pageNumber"`
		PageSize   int `json:"pageSize"`
		SortBy     int `json:"sortBy"`
	} `json:"filters"`
}

// TestThemeMarketplaceImport 覆盖 Import：解析 gallery → 下载 vsix → 解包取主题。
func TestThemeMarketplaceImport(t *testing.T) {
	vsix := buildFakeVSIX(t)

	resolveJSON := `{
  "results": [{
    "extensions": [{
      "publisher": {"publisherName": "acme", "displayName": "Acme"},
      "extensionName": "test-theme",
      "versions": [{
        "files": [
          {"assetType": "Microsoft.VisualStudio.Services.Icons.Default", "source": "https://example.test/icon.png"},
          {"assetType": "Microsoft.VisualStudio.Services.VSIXPackage", "source": "__VSIX_URL__"}
        ]
      }]
    }]
  }]
}`

	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			// vsix 下载
			require.Contains(t, r.Header.Get("User-Agent"), "Krss")
			w.Header().Set("Content-Type", "application/octet-stream")
			_, _ = w.Write(vsix)
			return
		}

		// Gallery POST：只接受 flags=914 的「解析扩展」请求
		require.Equal(t, http.MethodPost, r.Method)
		require.Contains(t, r.Header.Get("Accept"), "api-version=3.0-preview.1")
		var body galleryRequestBody
		require.NoError(t, json.NewDecoder(r.Body).Decode(&body))
		require.Equal(t, 914, body.Flags, "解析扩展应使用 flags=914")
		require.Len(t, body.Filters, 1)
		require.Len(t, body.Filters[0].Criteria, 1)
		require.Equal(t, 7, body.Filters[0].Criteria[0].FilterType, "应按 ExtensionName(7) 解析")
		require.Equal(t, "acme.test-theme", body.Filters[0].Criteria[0].Value)

		out := bytes.ReplaceAll([]byte(resolveJSON), []byte("__VSIX_URL__"), []byte(srv.URL+"/vsix.zip"))
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(out)
	}))
	defer srv.Close()

	svc := service.NewThemeMarketplaceService(nil).
		WithGalleryURL(srv.URL).
		WithHTTPClient(srv.Client())

	result, err := svc.Import(context.Background(), "acme.test-theme")
	require.NoError(t, err)
	require.Equal(t, "acme.test-theme", result.ExtensionID)
	require.Len(t, result.Themes, 3, "三条贡献都应返回（Import 不做图标过滤）")

	// 普通主题
	require.Equal(t, "Dark Plus", result.Themes[0].Label)
	require.Equal(t, "vs-dark", result.Themes[0].UITheme)
	require.False(t, result.Themes[0].HasInclude)
	require.NotContains(t, result.Themes[0].Contents, "\uFEFF", "BOM 应被去掉")
	require.JSONEq(t, `{"name":"dark-plus","colors":{"editor.background":"#000000"}}`, result.Themes[0].Contents)

	// 纯 include 主题
	require.Equal(t, "Base Include", result.Themes[1].Label)
	require.True(t, result.Themes[1].HasInclude, "include 主题应标记 hasInclude")
	require.Empty(t, result.Themes[1].Contents, "include 主题没有独立内容")

	// 图标主题（Import 照常返回）
	require.Equal(t, "Icon Theme", result.Themes[2].Label)
	require.False(t, result.Themes[2].HasInclude)
	require.Contains(t, result.Themes[2].Contents, "iconDefinitions")
}

// TestThemeMarketplaceImportInvalidID 非法 id 直接 400（ErrInvalid）。
func TestThemeMarketplaceImportInvalidID(t *testing.T) {
	svc := service.NewThemeMarketplaceService(nil)
	_, err := svc.Import(context.Background(), "not-a-valid-id")
	require.Error(t, err)
	require.ErrorIs(t, err, service.ErrInvalid)
}

// TestThemeMarketplaceImportNotFound 解析不到扩展 → ErrNotFound（handler 映射 404）。
func TestThemeMarketplaceImportNotFound(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"results":[{"extensions":[]}]}`))
	}))
	defer srv.Close()

	svc := service.NewThemeMarketplaceService(nil).
		WithGalleryURL(srv.URL).
		WithHTTPClient(srv.Client())

	_, err := svc.Import(context.Background(), "acme.missing")
	require.Error(t, err)
	require.ErrorIs(t, err, service.ErrNotFound)
}

// TestThemeMarketplaceSearch 覆盖 Search：过滤图标类主题、映射 installs、limit 生效。
func TestThemeMarketplaceSearch(t *testing.T) {
	searchJSON := `{
  "results": [{
    "extensions": [
      {
        "publisher": {"publisherName": "acme", "displayName": "Acme Inc"},
        "extensionName": "cool-theme",
        "displayName": "Cool Theme",
        "shortDescription": "A nice color theme",
        "tags": ["theme"],
        "statistics": [{"statisticName": "install", "value": 1234}]
      },
      {
        "publisher": {"publisherName": "acme", "displayName": ""},
        "extensionName": "file-icons",
        "displayName": "File Icons",
        "shortDescription": "icons for your files",
        "tags": ["icon-theme"],
        "statistics": [{"statisticName": "install", "value": 9999}]
      },
      {
        "publisher": {"publisherName": "acme", "displayName": ""},
        "extensionName": "product-icons",
        "displayName": "Product Icons",
        "shortDescription": "a product icon theme pack",
        "tags": ["theme"],
        "statistics": [{"statisticName": "install", "value": 500}]
      },
      {
        "publisher": {"publisherName": "acme", "displayName": ""},
        "extensionName": "another-theme",
        "displayName": "Another Theme",
        "shortDescription": "second color theme",
        "tags": [],
        "statistics": [{"statisticName": "install", "value": 42}]
      }
    ]
  }]
}`

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, http.MethodPost, r.Method)
		var body galleryRequestBody
		require.NoError(t, json.NewDecoder(r.Body).Decode(&body))
		require.Equal(t, 772, body.Flags, "搜索应使用 flags=772")
		require.Len(t, body.Filters, 1)
		// 13 = 三条固定 criteria；带 q 时多一条 SearchText(10)。
		require.GreaterOrEqual(t, len(body.Filters[0].Criteria), 3)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(searchJSON))
	}))
	defer srv.Close()

	svc := service.NewThemeMarketplaceService(nil).
		WithGalleryURL(srv.URL).
		WithHTTPClient(srv.Client())

	items, err := svc.Search(context.Background(), "theme", 10)
	require.NoError(t, err)
	require.Len(t, items, 2, "两条图标类主题应被过滤")

	require.Equal(t, "acme.cool-theme", items[0].ExtensionID)
	require.Equal(t, "Cool Theme", items[0].DisplayName)
	require.Equal(t, "Acme Inc", items[0].Publisher)
	require.Equal(t, "A nice color theme", items[0].Description)
	require.Equal(t, int64(1234), items[0].Installs)

	// 第二条 publisher.displayName 为空 → 回退 publisherName。
	require.Equal(t, "acme.another-theme", items[1].ExtensionID)
	require.Equal(t, "acme", items[1].Publisher)
	require.Equal(t, int64(42), items[1].Installs)

	// limit 生效：只要 1 条。
	items, err = svc.Search(context.Background(), "", 1)
	require.NoError(t, err)
	require.Len(t, items, 1)
}
