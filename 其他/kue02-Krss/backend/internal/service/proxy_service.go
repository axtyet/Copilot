//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"path"
	"strings"
	"time"

	"github.com/Noooste/azuretls-client"
	"github.com/gabriel-vasile/mimetype"

	"krss/backend/internal/config"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

const proxyTimeout = 30 * time.Second

// mediaResponseHeaderTimeout 只约束「上游多久内得把响应头发回来」。
//
// 为什么不用 proxyTimeout 当整请求超时：视频是 206 + Content-Length 的大响应，
// http.Client.Timeout 会在 body 传到一半时把连接掐断，客户端收到残缺文件（实测
// curl --limit-rate 50k 打 63MB 时 exit=18）。body 阶段的终止交给请求 ctx：
// 浏览器断开 → ctx 取消 → io.Copy 中止，正好。
const mediaResponseHeaderTimeout = 20 * time.Second

// 图片整段缓冲路径的超时收敛（fix/proxy-image-resilience）。
//
// 只作用于无 Range 的图片整段抓取：标准客户端与 azuretls 回退共享同一个整体
// deadline，挂死/不可达主机快速失败，错误映射为 ErrRequestTimeout（handler 回 504）。
// 音视频走 FetchMediaStream 流式路径，保留上面的 mediaResponseHeaderTimeout 与
// fallbackMediaTimeout 行为，不受这两个短超时约束。
const (
	// defaultImageFetchTimeout 图片整段抓取的整体上限：标准客户端 + azuretls 回退共用。
	defaultImageFetchTimeout = 10 * time.Second
	// defaultImageHeaderTimeout 图片路径标准客户端的响应头超时：迟迟不回首字节就快速失败。
	defaultImageHeaderTimeout = 6 * time.Second
	// defaultNegativeCacheTTL 失败负缓存存活时间：短暂屏蔽挂死/拒绝的上游，避免反复出网卡死。
	defaultNegativeCacheTTL = 20 * time.Second
	// defaultNegativeCacheMax 负缓存条目上限：超出按插入序 FIFO 淘汰，防止失败 URL 无限堆积。
	defaultNegativeCacheMax = 1024
)

// maxProxyMediaBytes 单次代理回传的上限（视频可能几十 MB，别把内存吃爆）
const maxProxyMediaBytes = 64 << 20

var (
	ErrInvalidURL       = fmt.Errorf("invalid URL")
	ErrInvalidProtocol  = fmt.Errorf("invalid protocol")
	ErrRequestTimeout   = fmt.Errorf("request timeout")
	ErrFetchFailed      = fmt.Errorf("fetch failed")
	ErrUpstreamRejected = fmt.Errorf("upstream rejected")
	ErrInvalidImage     = fmt.Errorf("invalid image")
)

// ProxyPolicy 图片代理的超时 / 负缓存可调参数；零值字段取生产默认值，便于测试注入
// 短超时与可控时钟。生产构造路径不传，全部走默认常量。
type ProxyPolicy struct {
	ImageFetchTimeout  time.Duration
	ImageHeaderTimeout time.Duration
	NegativeCacheTTL   time.Duration
	NegativeCacheMax   int
	Now                func() time.Time
}

// proxyPolicy 服务内部生效的策略（已填好默认值）。
type proxyPolicy struct {
	imageFetchTimeout  time.Duration
	imageHeaderTimeout time.Duration
	negativeCacheTTL   time.Duration
	negativeCacheMax   int
	now                func() time.Time
}

func defaultProxyPolicy() proxyPolicy {
	return proxyPolicy{
		imageFetchTimeout:  defaultImageFetchTimeout,
		imageHeaderTimeout: defaultImageHeaderTimeout,
		negativeCacheTTL:   defaultNegativeCacheTTL,
		negativeCacheMax:   defaultNegativeCacheMax,
		now:                time.Now,
	}
}

// mergeProxyPolicy 把外部覆盖项叠到默认值上；零值字段保持默认。
func (p proxyPolicy) merge(overrides ProxyPolicy) proxyPolicy {
	if overrides.ImageFetchTimeout > 0 {
		p.imageFetchTimeout = overrides.ImageFetchTimeout
	}
	if overrides.ImageHeaderTimeout > 0 {
		p.imageHeaderTimeout = overrides.ImageHeaderTimeout
	}
	if overrides.NegativeCacheTTL > 0 {
		p.negativeCacheTTL = overrides.NegativeCacheTTL
	}
	if overrides.NegativeCacheMax > 0 {
		p.negativeCacheMax = overrides.NegativeCacheMax
	}
	if overrides.Now != nil {
		p.now = overrides.Now
	}
	return p
}

type ProxyResult struct {
	Data        []byte
	ContentType string
	// StatusCode 上游返回的状态码（206 表示这是 Range 请求的片段）
	StatusCode int
	// ContentRange / AcceptRanges 透传给浏览器，<video> 拖动进度条要用
	ContentRange string
	AcceptRanges string
}

type ProxyService interface {
	FetchImage(ctx context.Context, imageURL, refererURL string) (*ProxyResult, error)
	// WithMediaCache 开启代理媒体磁盘缓存（50-2）。dir 为空则不缓存（测试/未配置时）。
	WithMediaCache(dir string, maxBytes int64) ProxyService
	// WithProxyPolicy 覆盖图片代理超时 / 负缓存参数（零值字段取默认）。生产构造路径不调用。
	WithProxyPolicy(policy ProxyPolicy) ProxyService
	// MediaCacheStats 当前缓存的文件数与总字节（没开缓存时全 0）。
	MediaCacheStats() (files int, bytes int64)
	// FetchMedia 与 FetchImage 同一条管线，但额外支持音视频类型与 Range 请求
	// （正文里的 <video> 走代理，见 frontend/src/components/ui/article-video.tsx）
	FetchMedia(ctx context.Context, mediaURL, refererURL, rangeHeader string) (*ProxyResult, error)
	// FetchMediaStream 给 Range 请求用的流式版本：上游回 206 时不等整段读完，
	// 边收边发边写缓存（首包不再等整个 4MiB 窗口）。不带 Range 的请求不要走
	// 这条 —— 图片要靠完整字节嗅探 Content-Type，见 FetchMedia。
	FetchMediaStream(ctx context.Context, mediaURL, refererURL, rangeHeader string) (*MediaStream, error)
	Close()
}

type proxyService struct {
	clientFactory *network.ClientFactory
	anubis        AnubisSolver
	// mediaCache 代理媒体（图片/音视频）的磁盘缓存：没有它每次都要重新出网取
	// （实测同一张图连取三遍 0.708 / 0.967 / 0.669 s，一点没快）
	mediaCache *mediaCache
	// fallbackMedia 兜底取整段的函数（生产为 nil → 走 fetchImageWithRetry）。
	// 抽成字段只为黑盒测试能模拟「标准客户端失败、azuretls 成功」这条分支。
	fallbackMedia func(ctx context.Context, mediaURL, refererURL string) (*ProxyResult, error)

	// policy 图片路径的超时 / 负缓存策略；生产取默认常量，测试可注入短超时与可控时钟。
	policy proxyPolicy
	// flight 同 URL 并发去重（只服务图片整段路径）。
	flight *proxyFlightGroup
	// negativeCache 上游失败的短 TTL 负缓存（只服务图片整段路径）。
	negativeCache *negativeCache
}

func NewProxyService(clientFactory *network.ClientFactory, anubisSolver AnubisSolver) ProxyService {
	return &proxyService{
		clientFactory: clientFactory,
		anubis:        anubisSolver,
		policy:        defaultProxyPolicy(),
		flight:        newProxyFlightGroup(),
		negativeCache: newNegativeCache(defaultNegativeCacheTTL, defaultNegativeCacheMax, time.Now),
	}
}

// WithProxyPolicy 覆盖图片代理的超时 / 负缓存参数（零值字段保持默认）。
// 生产构造路径不调用，全部走默认常量。
func (s *proxyService) WithProxyPolicy(overrides ProxyPolicy) ProxyService {
	s.policy = s.policy.merge(overrides)
	s.negativeCache = newNegativeCache(s.policy.negativeCacheTTL, s.policy.negativeCacheMax, s.policy.now)
	return s
}

func (s *proxyService) Close() {
	// No persistent resources to release
}

func (s *proxyService) FetchImage(ctx context.Context, imageURL, refererURL string) (*ProxyResult, error) {
	return s.FetchMedia(ctx, imageURL, refererURL, "")
}

func (s *proxyService) FetchMedia(ctx context.Context, mediaURL, refererURL, rangeHeader string) (*ProxyResult, error) {
	forwardRange, err := normalizeProxyRange(rangeHeader)
	if err != nil {
		return nil, err
	}

	// 只有「无 Range 的图片整段」才套短 deadline + 同 URL 去重 + 失败负缓存；
	// Range 片段与音视频走既有缓冲/流式行为，短超时不能误杀大文件与流式播放。
	if forwardRange == "" && s.isImageMedia(mediaURL) {
		return s.fetchImageWithDedup(ctx, mediaURL, refererURL)
	}
	return s.fetchMediaBuffered(ctx, mediaURL, refererURL, forwardRange)
}

// isImageMedia 按 URL 判定是否图片；解析失败按图片处理（后续管线会报 ErrInvalidURL）。
func (s *proxyService) isImageMedia(rawURL string) bool {
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return true
	}
	return mediaKindFromURL(parsed) == mediaKindImage
}

// mediaCacheGetWhole 读磁盘整段缓存；未命中或读取失败返回 (nil, false)。
func (s *proxyService) mediaCacheGetWhole(mediaURL string) (*ProxyResult, bool) {
	if s.mediaCache == nil {
		return nil, false
	}
	hit, ok := s.mediaCache.GetWholeStream(mediaURL)
	if !ok {
		return nil, false
	}
	data, readErr := io.ReadAll(hit.Body)
	_ = hit.Body.Close()
	if readErr != nil {
		return nil, false
	}
	return &ProxyResult{
		Data:         data,
		ContentType:  hit.ContentType,
		StatusCode:   hit.StatusCode,
		ContentRange: hit.ContentRange,
		AcceptRanges: hit.AcceptRanges,
	}, true
}

// fetchMediaBuffered 缓冲整段管线：磁盘缓存 → 标准客户端 → azuretls 兜底 → （Range 时）本地切片。
// 图片整段路径的短超时由 fetchImageShared 包一层 deadline；这里按媒体类型选择
// 响应头超时与兜底会话超时，音视频/Range 保持既有取值。
func (s *proxyService) fetchMediaBuffered(ctx context.Context, mediaURL, refererURL, forwardRange string) (*ProxyResult, error) {
	// 磁盘缓存：整段 200 与 v2 分块条目都能直接从磁盘读；缓冲路径把命中的流式读取器
	// 读成字节（图片路径仍需完整字节嗅探 Content-Type）。
	if forwardRange == "" {
		if result, ok := s.mediaCacheGetWhole(mediaURL); ok {
			logger.Debug("proxy media cache hit", "module", "service", "action", "fetch", "resource", "proxy", "result", "ok", "host", safeHostLog(mediaURL))
			return result, nil
		}
	} else if s.mediaCache != nil {
		if spec, perr := parseMediaRange(forwardRange); perr == nil {
			if hit, ok := s.mediaCache.GetRangeStream(mediaURL, spec); ok {
				logger.Debug("proxy media cache hit", "module", "service", "action", "fetch", "resource", "proxy", "result", "ok", "host", safeHostLog(mediaURL))
				data, readErr := io.ReadAll(hit.Body)
				_ = hit.Body.Close()
				if readErr == nil {
					return &ProxyResult{
						Data:         data,
						ContentType:  hit.ContentType,
						StatusCode:   hit.StatusCode,
						ContentRange: hit.ContentRange,
						AcceptRanges: hit.AcceptRanges,
					}, nil
				}
			}
		}
	}

	imageWhole := forwardRange == "" && s.isImageMedia(mediaURL)
	headerTimeout := mediaResponseHeaderTimeout
	sessionTimeout := proxyTimeout
	if imageWhole {
		headerTimeout = s.policy.imageHeaderTimeout
		sessionTimeout = s.policy.imageFetchTimeout
	}

	// 先用标准 HTTP 客户端：它能正确走「设置 → 网络」里配置的代理，也会自动跟随图床跳转
	// （azuretls 会话在 HTTP 代理下会超时）
	result, stdErr := s.fetchWithStandardClient(ctx, mediaURL, refererURL, forwardRange, headerTimeout)
	if stdErr == nil {
		// 只缓存完整成功的无 Range 200 整段；206 片段与错误结果都不入缓存
		if s.mediaCache != nil && forwardRange == "" && result.StatusCode == http.StatusOK {
			s.mediaCache.Put(mediaURL, result)
		}
		return result, nil
	}

	logger.Debug("proxy standard client failed, falling back", "module", "service", "action", "fetch", "resource", "proxy", "result", "failed", "error", stdErr)

	// 再退到 azuretls 会话（浏览器 TLS 指纹）：反爬 / Anubis 挑战的站点靠它。
	// 兜底只做整段取（azuretls 不带 Range）；客户端要了 Range 就在本地切片回 206。
	result, fallbackErr := s.fetchImageWithRetry(ctx, mediaURL, refererURL, "", 0, sessionTimeout)
	if fallbackErr != nil {
		return nil, s.mapFetchError(fallbackErr, ctx)
	}
	if forwardRange != "" {
		spec, perr := parseMediaRange(forwardRange)
		if perr != nil {
			return nil, perr
		}
		chunk, contentRange, status := sliceMediaBytes(result.Data, spec)
		acceptRanges := result.AcceptRanges
		if acceptRanges == "" {
			acceptRanges = "bytes"
		}
		return &ProxyResult{Data: chunk, ContentType: result.ContentType, StatusCode: status, ContentRange: contentRange, AcceptRanges: acceptRanges}, nil
	}
	if s.mediaCache != nil {
		s.mediaCache.Put(mediaURL, result)
	}
	return result, nil
}

// WithMediaCache 挂上磁盘缓存（dir 空则不启用）。
func (s *proxyService) WithMediaCache(dir string, maxBytes int64) ProxyService {
	if dir == "" {
		return s
	}
	s.mediaCache = newMediaCache(dir, maxBytes)
	return s
}

// MediaCacheStats 当前缓存规模（排查/测试用）。
func (s *proxyService) MediaCacheStats() (int, int64) {
	return s.mediaCache.Stats()
}

// fetchImageWithDedup 图片整段路径入口：负缓存 → 同 URL 去重 → 共享抓取。
// 共享抓取用独立有界 context，任一等待者断开不拖死共享请求；等待者取消时直接返回
// 自己的 ctx 错误，不写负缓存。
func (s *proxyService) fetchImageWithDedup(ctx context.Context, mediaURL, refererURL string) (*ProxyResult, error) {
	// 成功磁盘缓存优先：缓存命中直接返回，不查负缓存（避免陈旧失败记录压住好图）。
	if result, ok := s.mediaCacheGetWhole(mediaURL); ok {
		return result, nil
	}

	// 负缓存命中：TTL 内同一失败 URL 直接回缓存错误，不再出网。
	if cachedErr, ok := s.negativeCache.get(mediaURL); ok {
		return nil, cachedErr
	}

	call, leader := s.flight.acquire(mediaURL)
	if !leader {
		select {
		case <-call.done:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
		return call.result, call.err
	}

	result, err := s.fetchImageShared(mediaURL, refererURL)
	call.result, call.err = result, err
	close(call.done)
	s.flight.release(mediaURL, call)

	s.recordNegative(mediaURL, err, ctx)
	return result, err
}

// fetchImageShared 用独立有界 context 跑一次图片抓取：不受任一调用方断开影响，
// 整体 deadline 取 policy.imageFetchTimeout；超时类错误统一映射为 ErrRequestTimeout。
func (s *proxyService) fetchImageShared(mediaURL, refererURL string) (*ProxyResult, error) {
	sharedCtx, cancel := context.WithTimeout(context.Background(), s.policy.imageFetchTimeout)
	defer cancel()

	result, err := s.fetchMediaBuffered(sharedCtx, mediaURL, refererURL, "")
	if err != nil {
		err = s.mapFetchError(err, sharedCtx)
	}
	return result, err
}

// recordNegative 把可缓存的上游失败记入负缓存；请求方主动取消、参数/Range 错误不记。
func (s *proxyService) recordNegative(mediaURL string, err error, requesterCtx context.Context) {
	if err == nil {
		s.negativeCache.delete(mediaURL)
		return
	}
	if requesterCtx.Err() == context.Canceled {
		return
	}
	if !isCacheableNegativeError(err) {
		return
	}
	s.negativeCache.put(mediaURL, err)
}

// isCacheableNegativeError 判定失败是否值得负缓存：超时/网络/SSRF 拒绝/非法响应等缓存，
// URL/协议/Range 这类请求方参数错误与主动取消不缓存（重试也不会变）。
func isCacheableNegativeError(err error) bool {
	switch {
	case errors.Is(err, context.Canceled):
		return false
	case errors.Is(err, ErrInvalidURL),
		errors.Is(err, ErrInvalidProtocol),
		errors.Is(err, ErrRangeNotSatisfiable):
		return false
	}
	return true
}

// mapFetchError 把超时类错误统一映射为 ErrRequestTimeout（handler 回 504）；其余错误原样返回。
func (s *proxyService) mapFetchError(err error, ctx context.Context) error {
	if err == nil {
		return nil
	}
	if ctx.Err() == context.DeadlineExceeded || isTimeoutLikeError(err) {
		return ErrRequestTimeout
	}
	return err
}

// isTimeoutLikeError 识别拨号/响应头/读取超时：context 超时、net.Error.Timeout()，
// 以及 azuretls 收敛成纯文本的 "timeout" / "read body: timeout"、标准客户端的
// "timeout awaiting response headers"。
func isTimeoutLikeError(err error) bool {
	if errors.Is(err, context.DeadlineExceeded) {
		return true
	}
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		return true
	}
	return strings.Contains(strings.ToLower(err.Error()), "timeout")
}

// safeHostLog 日志用的主机名（拿不到就回原串的短版）
func safeHostLog(rawURL string) string {
	if parsed, err := url.Parse(rawURL); err == nil && parsed.Host != "" {
		return parsed.Host
	}
	if len(rawURL) > 48 {
		return rawURL[:48]
	}
	return rawURL
}

// fetchWithStandardClient 用 net/http 抓图：代理、跳转、cookie 都由标准栈处理。
// 拿到的不是图片（例如 Anubis 挑战页）就返回错误，交给上层退到 azuretls。
func (s *proxyService) fetchWithStandardClient(ctx context.Context, imageURL, refererURL, rangeHeader string, headerTimeout time.Duration) (*ProxyResult, error) {
	resp, parsedURL, err := s.openStandardMediaResponse(ctx, imageURL, refererURL, rangeHeader, headerTimeout)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	return bufferStandardMediaResponse(resp, parsedURL, rangeHeader)
}

// openStandardMediaResponse 发请求并校验状态码，把 body 留给调用方关。
// 抽出来是给流式转发（FetchMediaStream）复用同一套请求构造：代理、跳转、
// Anubis cookie、Range 转发这几件事只能有一份实现，否则两条路行为会漂。
func (s *proxyService) openStandardMediaResponse(ctx context.Context, imageURL, refererURL, rangeHeader string, headerTimeout time.Duration) (*http.Response, *url.URL, error) {
	parsedURL, err := url.Parse(imageURL)
	if err != nil {
		return nil, nil, ErrInvalidURL
	}
	if parsedURL.Scheme != "http" && parsedURL.Scheme != "https" {
		return nil, nil, ErrInvalidProtocol
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, imageURL, nil)
	if err != nil {
		return nil, nil, ErrInvalidURL
	}
	setProxyMediaHeaders(req.Header, refererURL, parsedURL)
	// Range 原样转发给上游（不再做 4MiB 人工窗口）：上游回 206 就照 206 流式下发，
	// 回 200 就整段流式下发。切窗会按任意起点把缓存打碎（放大 3.82×），得不偿失。
	if rangeHeader != "" {
		req.Header.Set("Range", rangeHeader)
	}

	if cachedCookie := getCachedAnubisCookie(ctx, s.anubis, parsedURL.Host, req.Header); cachedCookie != "" {
		req.Header.Set("Cookie", cachedCookie)
	}

	// 媒体请求用长连接 + 只限「首字节」的客户端，不能用 NewHTTPClient：
	// 它的 Timeout 是整请求超时（含读 body），206 + Content-Length 早已发出后把 body
	// 从中间掐断，客户端只会收到残缺文件（curl exit=18）；它的 transport 还
	// DisableKeepAlives，每个分片都要重新 TCP+TLS 握手。详见 network.NewMediaHTTPClient。
	// headerTimeout 由调用方按图片/流式路径传入：图片走短的 imageHeaderTimeout，
	// 音视频流式保留 mediaResponseHeaderTimeout。
	client := s.clientFactory.NewMediaHTTPClient(ctx, headerTimeout)
	resp, err := client.Do(req)
	if err != nil {
		return nil, nil, fmt.Errorf("%w: %v", ErrFetchFailed, err)
	}

	// 200 整段、206 片段都算成功；416 也放行以便上层原样透传给客户端
	// （例如 bytes=999999999- 超出总长，必须回 416 而不是 500）。
	if resp.StatusCode != http.StatusOK &&
		resp.StatusCode != http.StatusPartialContent &&
		resp.StatusCode != http.StatusRequestedRangeNotSatisfiable {
		_ = resp.Body.Close()
		return nil, nil, fmt.Errorf("%w: %d", ErrFetchFailed, resp.StatusCode)
	}
	return resp, parsedURL, nil
}

// bufferStandardMediaResponse 把整段读进内存并嗅探类型。
// 图片代理必须走这里：Content-Type 不可信时要靠 magic bytes 兜底。
// 这里不再做本地切片 —— 上游不认 Range 时回 200 整段，就照 200 整段回给浏览器
// （能正常播放，只是不能精确 seek），比 io.ReadAll + 切片快得多。
func bufferStandardMediaResponse(resp *http.Response, parsedURL *url.URL, rangeHeader string) (*ProxyResult, error) {
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxProxyMediaBytes+1))
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrFetchFailed, err)
	}
	if len(data) > maxProxyMediaBytes {
		return nil, fmt.Errorf("%w: response too large", ErrFetchFailed)
	}

	contentType, err := detectProxyMediaContentType(resp.Header.Get("Content-Type"), data)
	if err != nil {
		logger.Debug("proxy standard client got unsupported media", "module", "service", "action", "fetch", "resource", "proxy", "result", "failed", "host", parsedURL.Host, "error", err)
		return nil, err
	}

	return &ProxyResult{
		Data:         data,
		ContentType:  contentType,
		StatusCode:   resp.StatusCode,
		ContentRange: resp.Header.Get("Content-Range"),
		// P2-8：照抄上游的 Accept-Ranges，别硬编码 "bytes" —— 上游不支持时
		// 我们骗浏览器「支持 Range」会导致它发 Range 又被回 200，反复重试。
		AcceptRanges: resp.Header.Get("Accept-Ranges"),
	}, nil
}

// setProxyMediaHeaders 给标准客户端设置与 azuretls 那条路一致的请求头。
// 按 URL 猜资源类型只影响 accept / sec-fetch-dest 两个头：有些 CDN 会按这两个头
// 返回不同内容，视频请求带 sec-fetch-dest: image 有被当成图片处理的风险。
// 为什么按扩展名判断：发请求时还没有上游响应，只能看 URL；视频 URL 基本都以
// .mp4/.m4s/.webm 之类结尾（如 twimg 的 /vid/avc1/.../x.mp4）。判断不出就当图片，
// 保持图片路径行为完全不变。
func setProxyMediaHeaders(header http.Header, refererURL string, parsedURL *url.URL) {
	switch mediaKindFromURL(parsedURL) {
	case mediaKindVideo:
		header.Set("accept", "video/avif,video/webm,video/mp4,video/*;q=0.9,*/*;q=0.8")
		header.Set("sec-fetch-dest", "video")
	case mediaKindAudio:
		header.Set("accept", "audio/webm,audio/ogg,audio/wav,audio/mpeg,audio/*;q=0.9,*/*;q=0.8")
		header.Set("sec-fetch-dest", "audio")
	default:
		header.Set("accept", "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8")
		header.Set("sec-fetch-dest", "image")
	}
	header.Set("accept-language", "zh-CN,zh;q=0.9")
	header.Set("referer", buildReferer(refererURL, parsedURL))
	header.Set("sec-ch-ua", config.ChromeSecChUa)
	header.Set("sec-ch-ua-mobile", "?0")
	header.Set("sec-ch-ua-platform", `"Windows"`)
	header.Set("sec-fetch-mode", "no-cors")
	header.Set("sec-fetch-site", "cross-site")
	header.Set("user-agent", config.ChromeUserAgent)
}

const (
	mediaKindImage = "image"
	mediaKindVideo = "video"
	mediaKindAudio = "audio"
)

// IsStreamableMediaURL 判断 URL 是否为音视频：这类资源无 Range 请求也走流式转发，
// 不 io.ReadAll 整段进内存；图片仍走缓冲路径（要完整字节嗅探 Content-Type）。
func IsStreamableMediaURL(rawURL string) bool {
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return false
	}
	kind := mediaKindFromURL(parsed)
	return kind == mediaKindVideo || kind == mediaKindAudio
}

// mediaKindFromURL 按 URL 路径扩展名（以及 /vid/、/video/ 路径段）判断媒体类型。
func mediaKindFromURL(parsedURL *url.URL) string {
	if parsedURL == nil {
		return mediaKindImage
	}
	lowerPath := strings.ToLower(parsedURL.Path)
	ext := path.Ext(lowerPath)
	// 先按扩展名认图片：`.../video/cover.jpg` 这种路径里带 /video/ 但其实是图片，
	// 先看扩展名能避免把它误判成视频、发错 accept/sec-fetch-dest。
	switch ext {
	case ".jpg", ".jpeg", ".png", ".gif", ".webp", ".avif", ".svg", ".ico", ".bmp", ".heic", ".tiff":
		return mediaKindImage
	case ".mp4", ".m4v", ".m4s", ".webm", ".mov", ".mkv", ".ogv", ".avi", ".ts", ".m3u8", ".mpd":
		return mediaKindVideo
	case ".mp3", ".m4a", ".aac", ".ogg", ".oga", ".opus", ".wav", ".flac", ".weba", ".mka":
		return mediaKindAudio
	}
	if strings.Contains(lowerPath, "/vid/") || strings.Contains(lowerPath, "/video/") {
		return mediaKindVideo
	}
	return mediaKindImage
}

func (s *proxyService) fetchImageWithRetry(ctx context.Context, imageURL, refererURL, cookie string, retryCount int, sessionTimeout time.Duration) (*ProxyResult, error) {
	session := s.clientFactory.NewAzureSession(ctx, sessionTimeout)
	defer session.Close()
	return s.doFetch(ctx, session, imageURL, refererURL, cookie, retryCount, sessionTimeout)
}

// fetchWithFreshSession creates a new azuretls session to avoid connection reuse after Anubis
func (s *proxyService) fetchWithFreshSession(ctx context.Context, imageURL, refererURL, cookie string, retryCount int, sessionTimeout time.Duration) (*ProxyResult, error) {
	session := s.clientFactory.NewAzureSession(ctx, sessionTimeout)
	defer session.Close()
	return s.doFetch(ctx, session, imageURL, refererURL, cookie, retryCount, sessionTimeout)
}

// doFetch performs the actual HTTP request with the given session
func (s *proxyService) doFetch(ctx context.Context, session *azuretls.Session, imageURL, refererURL, cookie string, retryCount int, sessionTimeout time.Duration) (*ProxyResult, error) {
	parsedURL, err := url.Parse(imageURL)
	if err != nil {
		return nil, ErrInvalidURL
	}

	if parsedURL.Scheme != "http" && parsedURL.Scheme != "https" {
		return nil, ErrInvalidProtocol
	}

	// Build Referer
	referer := buildReferer(refererURL, parsedURL)

	// Build headers：与标准客户端那条路一致，视频按 video 资源类型发头
	// （有些 CDN 看 sec-fetch-dest/accept 决定回什么内容）。
	accept := "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8"
	secFetchDest := "image"
	switch mediaKindFromURL(parsedURL) {
	case mediaKindVideo:
		accept = "video/avif,video/webm,video/mp4,video/*;q=0.9,*/*;q=0.8"
		secFetchDest = "video"
	case mediaKindAudio:
		accept = "audio/webm,audio/ogg,audio/wav,audio/mpeg,audio/*;q=0.9,*/*;q=0.8"
		secFetchDest = "audio"
	}
	if err := s.clientFactory.GuardURL(ctx, imageURL); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrFetchFailed, err)
	}
	headers := azuretls.OrderedHeaders{
		{"accept", accept},
		{"accept-language", "zh-CN,zh;q=0.9"},
		{"referer", referer},
		{"sec-ch-ua", config.ChromeSecChUa},
		{"sec-ch-ua-mobile", "?0"},
		{"sec-ch-ua-platform", `"Windows"`},
		{"sec-fetch-dest", secFetchDest},
		{"sec-fetch-mode", "no-cors"},
		{"sec-fetch-site", "cross-site"},
		{"user-agent", config.ChromeUserAgent},
	}

	// Add cookie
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
		Url:            imageURL,
		OrderedHeaders: headers,
	})
	if err != nil {
		logger.Warn("proxy fetch failed", "module", "service", "action", "fetch", "resource", "proxy", "result", "failed", "host", parsedURL.Host, "error", err)
		return nil, fmt.Errorf("%w: %v", ErrFetchFailed, err)
	}

	if resp.StatusCode != http.StatusOK {
		logger.Error("proxy http error", "module", "service", "action", "fetch", "resource", "proxy", "result", "failed", "host", parsedURL.Host, "status_code", resp.StatusCode)
		return nil, fmt.Errorf("%w: %d", ErrFetchFailed, resp.StatusCode)
	}

	data := resp.Body

	newCookie, anubisErr := trySolveAnubisChallenge(ctx, s.anubis, data, imageURL, cookiesFromMap(resp.Cookies), requestHeaders, retryCount)
	switch {
	case anubisErr == nil:
		return s.fetchWithFreshSession(ctx, imageURL, refererURL, newCookie, retryCount+1, sessionTimeout)
	case errors.Is(anubisErr, errAnubisNotPage):
		// Not an Anubis page; continue normal proxy response handling.
	case errors.Is(anubisErr, errAnubisRejected):
		logger.Warn("proxy upstream rejected", "module", "service", "action", "fetch", "resource", "proxy", "result", "failed", "host", parsedURL.Host)
		return nil, ErrUpstreamRejected
	case errors.Is(anubisErr, errAnubisRetryExceeded):
		logger.Warn("proxy anubis persists", "module", "service", "action", "fetch", "resource", "proxy", "result", "failed", "host", parsedURL.Host, "retry_count", retryCount)
		return nil, fmt.Errorf("%w: anubis challenge persists after %d retries", ErrFetchFailed, retryCount)
	default:
		logger.Warn("proxy anubis solve failed", "module", "service", "action", "fetch", "resource", "proxy", "result", "failed", "host", parsedURL.Host, "error", anubisErr)
		return nil, ErrFetchFailed
	}

	contentType, err := detectProxyMediaContentType(resp.Header.Get("Content-Type"), data)
	if err != nil {
		logger.Warn("proxy invalid media", "module", "service", "action", "fetch", "resource", "proxy", "result", "failed", "host", parsedURL.Host, "error", err)
		return nil, err
	}

	return &ProxyResult{
		Data:        data,
		ContentType: contentType,
	}, nil
}

// detectProxyMediaContentType 判定代理回来的东西能不能直接回给浏览器：
// 图片照旧，另外放行 video/* 与 audio/*（正文里的 <video> 走的就是这条代理）。
// header 优先（视频类型按内容嗅探不一定准），判定不出来再看内容。
func detectProxyMediaContentType(header string, data []byte) (string, error) {
	normalized := strings.ToLower(strings.TrimSpace(strings.Split(header, ";")[0]))
	if isProxyableMediaType(normalized) {
		return normalized, nil
	}

	contentType, err := detectProxyImageContentType(data)
	if err == nil {
		return contentType, nil
	}

	mtype := strings.ToLower(mimetype.Detect(data).String())
	if isProxyableMediaType(mtype) {
		return mtype, nil
	}

	return "", fmt.Errorf("%w: %s", ErrInvalidImage, mtype)
}

func isProxyableMediaType(contentType string) bool {
	return strings.HasPrefix(contentType, "image/") ||
		strings.HasPrefix(contentType, "video/") ||
		strings.HasPrefix(contentType, "audio/")
}

func detectProxyImageContentType(data []byte) (string, error) {
	mtype := mimetype.Detect(data)
	contentType := strings.ToLower(mtype.String())
	if strings.HasPrefix(contentType, "image/") {
		return contentType, nil
	}
	if isSVGDocument(data) {
		return "image/svg+xml", nil
	}
	return "", fmt.Errorf("%w: %s", ErrInvalidImage, contentType)
}

func isSVGDocument(data []byte) bool {
	decoder := xml.NewDecoder(bytes.NewReader(data))
	for {
		token, err := decoder.Token()
		if err != nil {
			return false
		}
		if start, ok := token.(xml.StartElement); ok {
			return strings.EqualFold(start.Name.Local, "svg")
		}
	}
}

// buildReferer constructs the Referer header value
func buildReferer(refererURL string, parsedURL *url.URL) string {
	if refererURL != "" {
		if parsed, err := url.Parse(refererURL); err == nil {
			return parsed.Scheme + "://" + parsed.Host + "/"
		}
	}
	return parsedURL.Scheme + "://" + parsedURL.Host + "/"
}
