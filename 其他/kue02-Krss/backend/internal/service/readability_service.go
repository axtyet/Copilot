//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"strings"
	"time"

	readability "codeberg.org/readeck/go-readability/v2"
	"github.com/Noooste/azuretls-client"
	"golang.org/x/net/html"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/config"
	"krss/backend/internal/repository"
	"krss/backend/internal/textutil"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

const (
	readabilityTimeout = 30 * time.Second
	// readabilityPluginTimeout 单个正文抽取插件的时限（插件不得拖住阅读）。
	readabilityPluginTimeout = 5 * time.Second
)

type ReadabilityService interface {
	FetchReadableContent(ctx context.Context, entryID int64) (string, error)
	// FetchReadableContentForce 忽略已有正文缓存，重新抓取并覆盖缓存（「强制获取」）。
	FetchReadableContentForce(ctx context.Context, entryID int64) (string, error)
	// FetchOriginalSite 返回一份可由 Krss 同源托管的原站 HTML（仅当有插件接管该站点）。
	FetchOriginalSite(ctx context.Context, entryID int64) (string, error)
	// FetchReadableFromURL 直接按 URL + Cookie 抓取并抽正文 HTML（不读写条目缓存），
	// 供收藏视图按需把收藏的原文加载成阅读视图。
	FetchReadableFromURL(ctx context.Context, rawURL, cookie string) (string, error)
	// WithPlugins 装上插件注册表：正文抽取前后先问插件（特化站点优化）。
	WithPlugins(registry *plugin.Registry) ReadabilityService
	// WithReplaceGate 接上 Replaces 授权门禁：未授权接管核心设施的插件不被调用。
	// 不接线 = 旧行为（声明即放行）。
	WithReplaceGate(gate ReplaceGate) ReadabilityService
	// WithPipeline 接上流水线编排器：extract 阶段插件清洗 / 改写阅读模式正文。
	WithPipeline(p *PipelineRunner) ReadabilityService
	Close()
}

// ReplaceGate 核心设施替换（Replaces）的授权查询门禁。宿主在对应接管点调用，
// 未授权的声明不接管该链路；未声明的既有插件不受影响。
// 当前接入两条阅读链路：正文抽取（core.readability，ReadabilityExtractor）与
// 查看原文站点接管（core.readability，OriginalSiteRenderer）。后者与正文抽取同属
// 阅读链路，复用同一个 core.readability 目标词（官方 wechatread 也是用这一条声明
// 同时提供 extractor 与 renderer），不另设目标词。
type ReplaceGate interface {
	ReplaceGranted(ctx context.Context, pluginID, target string) bool
}

type readabilityService struct {
	entries       repository.EntryRepository
	clientFactory *network.ClientFactory
	anubis        AnubisSolver
	plugins       *plugin.Registry
	replaceGate   ReplaceGate
	pipeline      *PipelineRunner
}

// WithPlugins 装上插件注册表：正文抽取前先问插件（特化站点优化），未命中再回退 go-readability。
// 用 builder 而不是加构造参数：既有测试调用点零改动，nil 就是老行为。
func (s *readabilityService) WithPlugins(registry *plugin.Registry) ReadabilityService {
	s.plugins = registry
	return s
}

// WithReplaceGate 接上 Replaces 授权门禁（builder；不接线保持旧行为）。
func (s *readabilityService) WithReplaceGate(gate ReplaceGate) ReadabilityService {
	s.replaceGate = gate
	return s
}

// WithPipeline 接上流水线编排器：阅读模式抽出正文后，extract 阶段插件可清洗 / 改写正文 HTML。
// builder；不接线保持旧行为（零回归）。
func (s *readabilityService) WithPipeline(p *PipelineRunner) ReadabilityService {
	s.pipeline = p
	return s
}

func NewReadabilityService(entries repository.EntryRepository, clientFactory *network.ClientFactory, anubisSolver AnubisSolver) ReadabilityService {
	return &readabilityService{
		entries:       entries,
		clientFactory: clientFactory,
		anubis:        anubisSolver,
	}
}

func (s *readabilityService) FetchReadableContent(ctx context.Context, entryID int64) (string, error) {
	return s.fetchReadable(ctx, entryID, false)
}

// FetchReadableContentForce 强制重新抓取：跳过缓存，成功后覆盖旧正文。
func (s *readabilityService) FetchReadableContentForce(ctx context.Context, entryID int64) (string, error) {
	return s.fetchReadable(ctx, entryID, true)
}

func (s *readabilityService) fetchReadable(ctx context.Context, entryID int64, force bool) (string, error) {
	entry, err := s.entries.GetByID(ctx, entryID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return "", ErrNotFound
		}
		return "", err
	}

	// Return cached content if available（force=true 时忽略缓存，重新抓取）
	if !force && entry.ReadableContent != nil && *entry.ReadableContent != "" {
		logger.Debug("readability cache hit", "module", "service", "action", "fetch", "resource", "entry", "result", "ok", "entry_id", entryID, "cache", "hit")
		return *entry.ReadableContent, nil
	}

	// Validate URL
	if entry.URL == nil || *entry.URL == "" {
		return "", ErrInvalid
	}

	// Fetch with Chrome fingerprint and Anubis support
	// 正文抓取走这条条目所属订阅生效的代理（订阅 → 文件夹父级链 → 全局）
	body, err := s.fetchWithChrome(ctx, *entry.URL, "", 0, entry.FeedID)
	if err != nil {
		logger.Warn("readability fetch failed", "module", "service", "action", "fetch", "resource", "entry", "result", "failed", "entry_id", entryID, "host", network.ExtractHost(*entry.URL), "error", err)
		return "", err
	}

	// Parse URL for readability
	parsedURL, err := url.Parse(*entry.URL)
	if err != nil {
		return "", fmt.Errorf("parse URL failed: %w", err)
	}

	content, err := s.extractReadableHTML(ctx, parsedURL, body, entryID)
	if err != nil {
		return "", err
	}
	content = s.applyExtractPipeline(ctx, entry, content)
	return s.cacheReadable(ctx, entryID, content)
}

// applyExtractPipeline 跑 extract 阶段：插件清洗 / 改写正文 HTML。无编排器或插件未改写时原样返回。
func (s *readabilityService) applyExtractPipeline(ctx context.Context, entry model.Entry, content string) string {
	if s.pipeline == nil {
		return content
	}
	entry.Content = &content
	out := s.pipeline.RunExtract(ctx, model.Feed{ID: entry.FeedID}, entry)
	if out.Content != nil && strings.TrimSpace(*out.Content) != "" {
		return *out.Content
	}
	return content
}

// FetchReadableFromURL 按给定 URL 与 Cookie 抓页面并抽正文（不读写条目缓存）。
func (s *readabilityService) FetchReadableFromURL(ctx context.Context, rawURL, cookie string) (string, error) {
	rawURL = strings.TrimSpace(rawURL)
	parsedURL, err := url.Parse(rawURL)
	if err != nil || parsedURL.Host == "" || (parsedURL.Scheme != "http" && parsedURL.Scheme != "https") {
		return "", ErrInvalid
	}
	body, err := s.fetchWithChrome(ctx, rawURL, cookie, 0, 0)
	if err != nil {
		return "", err
	}
	return s.extractReadableHTML(ctx, parsedURL, body, 0)
}

// extractReadableHTML 插件优先（由插件接管的站点），未命中/为空/报错回退 go-readability。
func (s *readabilityService) extractReadableHTML(ctx context.Context, parsedURL *url.URL, body []byte, entryID int64) (string, error) {
	if content, ok := s.extractWithPlugins(ctx, parsedURL, body, entryID); ok {
		return content, nil
	}

	// Parse with readability
	// go-readability handles lazy images (unwrapNoscriptImages, fixLazyImages) and script removal internally
	parser := readability.NewParser()
	parser.KeepClasses = true // Preserve class attributes (e.g., language-python on code blocks)
	article, err := parser.Parse(bytes.NewReader(body), parsedURL)
	if err != nil {
		logger.Error("readability parse failed", "module", "service", "action", "fetch", "resource", "entry", "result", "failed", "entry_id", entryID, "host", network.ExtractHost(parsedURL.String()), "error", err)
		return "", fmt.Errorf("parse content failed: %w", err)
	}

	// Render HTML content
	var buf bytes.Buffer
	if err := article.RenderHTML(&buf); err != nil {
		return "", fmt.Errorf("render failed: %w", err)
	}

	// Post-process: fix lazy images and remove metadata elements
	rendered := buf.Bytes()

	// Fix lazy images with data-original that go-readability doesn't handle
	rendered = fixLazyImages(rendered)

	// Remove date elements (Safari Reader style)
	content := removeMetadataElements(rendered)
	if content == "" {
		return "", ErrInvalid
	}
	return content, nil
}

// extractWithPlugins 依次询问已启用的正文抽取插件。
// 铁律：插件报错只记日志、继续下一家 —— 阅读体验不能被一个插件搞坏。
func (s *readabilityService) extractWithPlugins(ctx context.Context, parsedURL *url.URL, body []byte, entryID int64) (string, bool) {
	if s.plugins == nil {
		return "", false
	}
	for _, named := range s.plugins.ReadabilityExtractors() {
		extractor := named.Extractor
		// Replaces 门禁：声明了 core.readability 但未获授权的插件不接管正文抽取链路。
		// 未接线门禁（旧测试 / 精简部署）= 旧行为放行；未声明该替换的插件也不被拦。
		if s.replaceGate != nil &&
			!s.replaceGate.ReplaceGranted(ctx, named.PluginID, plugin.CoreReadability) {
			logger.Debug("readability extractor skipped: replace not granted",
				"module", "service", "action", "extract", "resource", "entry", "result", "denied",
				"plugin", named.PluginID, "target", plugin.CoreReadability, "entry_id", entryID)
			continue
		}
		if !extractor.MatchReadability(ctx, parsedURL) {
			continue
		}
		procCtx, cancel := context.WithTimeout(ctx, readabilityPluginTimeout)
		content, err := extractor.ExtractReadable(procCtx, parsedURL, body)
		cancel()
		if err != nil {
			logger.Warn("readability extractor failed",
				"module", "service", "action", "extract", "resource", "entry", "result", "failed",
				"plugin", named.PluginID, "extractor", extractor.ID(), "entry_id", entryID,
				"host", parsedURL.Host, "error", err)
			continue
		}
		content = strings.TrimSpace(content)
		if content == "" {
			continue
		}
		logger.Info("readability extractor hit",
			"module", "service", "action", "extract", "resource", "entry", "result", "ok",
			"plugin", named.PluginID, "extractor", extractor.ID(), "entry_id", entryID,
			"host", parsedURL.Host, "bytes", len(content))
		return content, true
	}
	return "", false
}

// cacheReadable 把抽好的正文写入条目并返回；缓存失败不影响本次阅读。
func (s *readabilityService) cacheReadable(ctx context.Context, entryID int64, content string) (string, error) {
	if err := s.entries.UpdateReadableContent(ctx, entryID, content); err != nil {
		logger.Error("readability cache save failed", "module", "service", "action", "save", "resource", "entry", "result", "failed", "entry_id", entryID, "error", err)
		return "", err
	}

	logger.Info("readability cached", "module", "service", "action", "save", "resource", "entry", "result", "ok", "entry_id", entryID)
	// 语义检索（issue #23）：抓全文成功后正文变化，通知向量化重算（未装配时零回归）。
	notifyEntryContentChanged(ctx, entryID)
	return content, nil
}

// FetchOriginalSite 抓取原文页，交给声明接管该站点的插件渲染成可内嵌 HTML。
// 没有插件匹配时返回 ErrInvalid（前端退回直接 iframe）。
// 门禁口径与正文抽取链路一致：声明了 core.readability 但未获授权的 OriginalSiteRenderer
// 不被调用；未接线门禁（旧测试 / 精简部署）或未声明该目标的既有插件沿用旧行为放行。
func (s *readabilityService) FetchOriginalSite(ctx context.Context, entryID int64) (string, error) {
	entry, err := s.entries.GetByID(ctx, entryID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return "", ErrNotFound
		}
		return "", err
	}
	if entry.URL == nil || *entry.URL == "" {
		return "", ErrInvalid
	}
	parsedURL, err := url.Parse(*entry.URL)
	if err != nil {
		return "", ErrInvalid
	}
	if s.plugins == nil {
		return "", ErrInvalid
	}
	var renderer plugin.OriginalSiteRenderer
	var pluginID string
	for _, named := range s.plugins.OriginalSiteRenderers() {
		// Replaces 门禁：与正文抽取同一条 core.readability 目标；未授权的声明不接管查看原文链路。
		if s.replaceGate != nil &&
			!s.replaceGate.ReplaceGranted(ctx, named.PluginID, plugin.CoreReadability) {
			logger.Debug("original-site renderer skipped: replace not granted",
				"module", "service", "action", "render", "resource", "entry", "result", "denied",
				"plugin", named.PluginID, "target", plugin.CoreReadability, "entry_id", entryID)
			continue
		}
		if named.Renderer.MatchOriginalSite(ctx, parsedURL) {
			renderer = named.Renderer
			pluginID = named.PluginID
			break
		}
	}
	if renderer == nil {
		return "", ErrInvalid
	}
	body, err := s.fetchWithChrome(ctx, *entry.URL, "", 0, entry.FeedID)
	if err != nil {
		logger.Warn("original site fetch failed", "module", "service", "action", "fetch", "resource", "entry", "result", "failed", "entry_id", entryID, "host", parsedURL.Host, "error", err)
		return "", err
	}
	procCtx, cancel := context.WithTimeout(ctx, readabilityPluginTimeout)
	defer cancel()
	rendered, err := renderer.RenderOriginalSite(procCtx, parsedURL, body)
	if err != nil {
		logger.Warn("original site render failed", "module", "service", "action", "render", "resource", "entry", "result", "failed", "plugin", pluginID, "entry_id", entryID, "error", err)
		return "", err
	}
	// 插件产物不可信：同源 iframe 托管的 HTML 必须先经宿主白名单净化，去掉脚本 / 事件属性 /
	// 危险协议等内容（安全审查 P1-1：插件被抓即可在 Krss 源上执行脚本读 token）。
	html := textutil.SanitizeHTML(rendered)
	logger.Info("original site rendered", "module", "service", "action", "render", "resource", "entry", "result", "ok", "plugin", pluginID, "entry_id", entryID, "bytes", len(html))
	return html, nil
}

// Close releases resources held by the service
func (s *readabilityService) Close() {
	// No persistent resources to release
}

// fetchWithChrome fetches URL with Chrome TLS fingerprint and browser headers
func (s *readabilityService) fetchWithChrome(ctx context.Context, targetURL string, cookie string, retryCount int, feedID int64) ([]byte, error) {
	session := s.clientFactory.NewAzureSessionForURL(ctx, targetURL, feedID, readabilityTimeout)
	defer session.Close()
	return s.doFetch(ctx, session, targetURL, cookie, retryCount, feedID)
}

// fetchWithFreshSession creates a new azuretls session to avoid connection reuse after Anubis
func (s *readabilityService) fetchWithFreshSession(ctx context.Context, targetURL, cookie string, retryCount int, feedID int64) ([]byte, error) {
	session := s.clientFactory.NewAzureSessionForURL(ctx, targetURL, feedID, readabilityTimeout)
	defer session.Close()
	return s.doFetch(ctx, session, targetURL, cookie, retryCount, feedID)
}

// doFetch performs the actual HTTP request with the given session
func (s *readabilityService) doFetch(ctx context.Context, session *azuretls.Session, targetURL, cookie string, retryCount int, feedID int64) ([]byte, error) {
	parsedURL, err := url.Parse(targetURL)
	if err != nil {
		return nil, ErrFeedFetch
	}

	if parsedURL.Scheme != "http" && parsedURL.Scheme != "https" {
		return nil, ErrInvalid
	}
	// SSRF 守卫（安全审查 P1-2）：readability / original-site 的条目 URL 来自 feed XML 或插件，
	// 不能拿去访问回环 / 私网 / 链路本地地址；代理腿不走拨号守卫，这里先校验首跳目标主机。
	if guardErr := s.clientFactory.GuardURL(ctx, targetURL); guardErr != nil {
		logger.Warn("readability fetch blocked by ssrf guard", "module", "service", "action", "fetch", "resource", "entry", "result", "denied", "host", parsedURL.Host, "error", guardErr)
		return nil, fmt.Errorf("request blocked: %w", guardErr)
	}

	headers := azuretls.OrderedHeaders{
		{"accept", "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7"},
		{"accept-language", "zh-CN,zh;q=0.9"},
		{"cache-control", "max-age=0"},
		{"priority", "u=0, i"},
		{"sec-ch-ua", config.ChromeSecChUa},
		{"sec-ch-ua-arch", `"x86"`},
		{"sec-ch-ua-mobile", "?0"},
		{"sec-ch-ua-model", `""`},
		{"sec-ch-ua-platform", `"Windows"`},
		{"sec-ch-ua-platform-version", `"19.0.0"`},
		{"sec-fetch-dest", "document"},
		{"sec-fetch-mode", "navigate"},
		{"sec-fetch-site", "none"},
		{"sec-fetch-user", "?1"},
		{"upgrade-insecure-requests", "1"},
		{"user-agent", config.ChromeUserAgent},
	}

	requestHeaders := orderedHeadersToHTTPHeader(headers)
	if cookie != "" {
		headers = append(headers, []string{"cookie", cookie})
	} else {
		if cachedCookie := getCachedAnubisCookie(ctx, s.anubis, parsedURL.Host, requestHeaders); cachedCookie != "" {
			headers = append(headers, []string{"cookie", cachedCookie})
		}
	}

	resp, err := session.Do(&azuretls.Request{
		Method:         http.MethodGet,
		Url:            targetURL,
		OrderedHeaders: headers,
	})
	if err != nil {
		logger.Warn("readability request failed", "module", "service", "action", "fetch", "resource", "entry", "result", "failed", "host", parsedURL.Host, "error", err)
		return nil, fmt.Errorf("request failed: %w", err)
	}

	if resp.StatusCode != http.StatusOK {
		logger.Error("readability http error", "module", "service", "action", "fetch", "resource", "entry", "result", "failed", "host", parsedURL.Host, "status_code", resp.StatusCode)
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}

	body := resp.Body

	newCookie, anubisErr := trySolveAnubisChallenge(ctx, s.anubis, body, targetURL, cookiesFromMap(resp.Cookies), requestHeaders, retryCount)
	switch {
	case anubisErr == nil:
		logger.Debug("readability detected anubis challenge", "module", "service", "action", "fetch", "resource", "entry", "result", "ok", "host", parsedURL.Host)
		return s.fetchWithFreshSession(ctx, targetURL, newCookie, retryCount+1, feedID)
	case errors.Is(anubisErr, errAnubisNotPage):
		// Not an Anubis page; continue normal readability parsing.
	case errors.Is(anubisErr, errAnubisRejected):
		logger.Warn("readability upstream rejected", "module", "service", "action", "fetch", "resource", "entry", "result", "failed", "host", parsedURL.Host)
		return nil, fmt.Errorf("upstream rejected")
	case errors.Is(anubisErr, errAnubisRetryExceeded):
		logger.Warn("readability anubis persists", "module", "service", "action", "fetch", "resource", "entry", "result", "failed", "host", parsedURL.Host, "retry_count", retryCount)
		return nil, fmt.Errorf("anubis challenge persists after %d retries", retryCount)
	default:
		logger.Warn("readability anubis solve failed", "module", "service", "action", "fetch", "resource", "entry", "result", "failed", "host", parsedURL.Host, "error", anubisErr)
		return nil, fmt.Errorf("anubis solve failed: %w", anubisErr)
	}

	return body, nil
}

// walkTree traverses all descendant element nodes and calls fn for each.
func walkTree(n *html.Node, fn func(*html.Node)) {
	if n.Type == html.ElementNode {
		fn(n)
	}
	for c := n.FirstChild; c != nil; c = c.NextSibling {
		walkTree(c, fn)
	}
}

// removeMetadataElements removes date elements from HTML content.
// This implements Safari Reader's approach to filter metadata that Readability doesn't handle:
// - Elements with class containing "date" (Safari: /date/.test(className))
// - Elements with itemprop containing "datePublished"
func removeMetadataElements(htmlContent []byte) string {
	doc, err := html.Parse(bytes.NewReader(htmlContent))
	if err != nil {
		return string(htmlContent)
	}

	var nodesToRemove []*html.Node

	walkTree(doc, func(n *html.Node) {
		if shouldRemoveMetadataElement(n) {
			nodesToRemove = append(nodesToRemove, n)
		}
	})

	for _, n := range nodesToRemove {
		if n.Parent != nil {
			n.Parent.RemoveChild(n)
		}
	}

	var buf bytes.Buffer
	if err := html.Render(&buf, doc); err != nil {
		return string(htmlContent)
	}
	return buf.String()
}

// shouldRemoveMetadataElement checks if an element should be removed as metadata.
func shouldRemoveMetadataElement(n *html.Node) bool {
	if n.Type != html.ElementNode {
		return false
	}

	for _, attr := range n.Attr {
		switch attr.Key {
		case "class":
			// Safari Reader: /date/.test(className)
			if containsDateClass(attr.Val) {
				return true
			}
		case "itemprop":
			// Safari Reader: /\bdatePublished\b/.test(itemprop)
			if strings.Contains(attr.Val, "datePublished") {
				return true
			}
		}
	}
	return false
}

// containsDateClass checks if class string contains a date-related class.
func containsDateClass(classStr string) bool {
	for _, class := range strings.Fields(classStr) {
		if strings.Contains(strings.ToLower(class), "date") {
			return true
		}
	}
	return false
}

// fixLazyImages fixes lazy-loaded images that go-readability doesn't handle.
// go-readability's fixLazyImages only processes images with empty src or "lazy" class.
// This function handles images with placeholder src and data-original attribute.
func fixLazyImages(htmlContent []byte) []byte {
	doc, err := html.Parse(bytes.NewReader(htmlContent))
	if err != nil {
		return htmlContent
	}

	walkTree(doc, func(n *html.Node) {
		if n.Data != "img" {
			return
		}

		var srcIdx = -1
		var dataOriginal string

		for i, attr := range n.Attr {
			switch attr.Key {
			case "src":
				srcIdx = i
			case "data-original":
				dataOriginal = attr.Val
			}
		}

		// Replace src with data-original if data-original exists and is a real image URL
		if dataOriginal != "" && !strings.HasPrefix(dataOriginal, "data:") {
			if srcIdx >= 0 {
				n.Attr[srcIdx].Val = dataOriginal
			} else {
				n.Attr = append(n.Attr, html.Attribute{Key: "src", Val: dataOriginal})
			}
		}
	})

	var buf bytes.Buffer
	if err := html.Render(&buf, doc); err != nil {
		return htmlContent
	}
	return buf.Bytes()
}
