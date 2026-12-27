package service

import (
	"context"
	"fmt"
	"net/url"

	"github.com/kue02/krss/sdk/model"
)

// IsHashFilenameForTest exposes hash filename check for tests.
func IsHashFilenameForTest(filename string) bool {
	return isHashFilename(filename)
}

// ExtractIconURLsForTest exposes HTML `<link rel="icon">` extraction for tests（25-2）。
func ExtractIconURLsForTest(baseURL string, page []byte) []string {
	base, err := url.Parse(baseURL)
	if err != nil {
		return nil
	}
	return extractIconURLs(base, page)
}

// IsValidIconPathForTest exposes icon path validation for tests.
func IsValidIconPathForTest(iconPath string) bool {
	return isValidIconPath(iconPath)
}

// DetectImageFormatExtForTest exposes image format detection for tests.
func DetectImageFormatExtForTest(data []byte) (string, error) {
	format, err := detectImageFormat(data)
	if err != nil {
		return "", err
	}
	return format.ext, nil
}

// FetchIconsForFeedsForTest exposes icon fetching for feeds in tests.
func FetchIconsForFeedsForTest(svc IconService, ctx context.Context, feeds []model.Feed) error {
	impl, ok := svc.(*iconService)
	if !ok {
		return fmt.Errorf("invalid icon service")
	}
	impl.fetchIconsForFeeds(ctx, feeds)
	return nil
}

// DownloadIconWithFreshClientForTest exposes fresh-client download for tests.
// feedID 传 0 = 走全局代理（老行为）。
func DownloadIconWithFreshClientForTest(svc IconService, ctx context.Context, iconURL, cookie string, retryCount int, feedID int64) error {
	impl, ok := svc.(*iconService)
	if !ok {
		return fmt.Errorf("invalid icon service")
	}
	_, err := impl.downloadIconWithFreshClient(ctx, iconURL, cookie, retryCount, feedID)
	return err
}

// BuildDDGFaviconURLForTest exposes the DuckDuckGo favicon URL builder for tests.
// See: fix: Add DuckDuckGo Favicon API as fallback
func BuildDDGFaviconURLForTest(svc IconService, siteURL string) string {
	impl, ok := svc.(*iconService)
	if !ok {
		return ""
	}
	return impl.buildDDGFaviconURL(siteURL)
}

// BuildLocalFaviconURLForTest exposes the local favicon URL builder for tests.
func BuildLocalFaviconURLForTest(svc IconService, siteURL string) string {
	impl, ok := svc.(*iconService)
	if !ok {
		return ""
	}
	return impl.buildLocalFaviconURL(siteURL)
}

// BuildFaviconURLForTest exposes the Google favicon URL builder for tests.
func BuildFaviconURLForTest(svc IconService, siteURL string) string {
	impl, ok := svc.(*iconService)
	if !ok {
		return ""
	}
	return impl.buildFaviconURL(siteURL)
}
