package service

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/pkg/network"
)

// BilibiliPlayService 用「B 站评论插件里保存的 Cookie」换一条可播放的 MP4 直链。
//
// 为什么需要它：B 站官方外链播放器跑在 bilibili.com 源里，我们存的 Cookie 注入不进去；
// 想用登录态换清晰度只能由后端代取 playurl（带 Cookie），再把直链交给 <video>（经媒体代理带 Referer）。
// 目前取的是 fnval=1 的渐进式 MP4：匿名最多 720P，登录/VIP 能拿到更高档（以接口返回为准）。
type BilibiliPlayService struct {
	settings repository.SettingsRepository
	creds    SiteCredentialService
	client   *network.ClientFactory
	// 仅测试用：默认 https://api.bilibili.com
	apiBase string
}

func NewBilibiliPlayService(settings repository.SettingsRepository, client *network.ClientFactory) *BilibiliPlayService {
	return &BilibiliPlayService{settings: settings, client: client, apiBase: "https://api.bilibili.com"}
}

// SetSiteCredential 让播放器直链与收藏同步/评论插件共用系统级 B 站凭证。
// 系统级凭证独立于评论插件：插件清空自己的 Cookie 不会影响这里。
func (s *BilibiliPlayService) SetSiteCredential(creds SiteCredentialService) *BilibiliPlayService {
	s.creds = creds
	return s
}

// WithAPIBase 只给单测用：把 api.bilibili.com 换成本地 httptest 服务。
func (s *BilibiliPlayService) WithAPIBase(base string) *BilibiliPlayService {
	s.apiBase = strings.TrimRight(base, "/")
	return s
}

var (
	ErrBilibiliBadURL     = errors.New("invalid bilibili url")
	ErrBilibiliPlayFailed = errors.New("bilibili playurl failed")
)

type BilibiliQualityOption struct {
	QN    int    `json:"qn"`
	Label string `json:"label"`
}

type BilibiliPlayResult struct {
	URL          string                  `json:"url"`
	Quality      int                     `json:"quality"`
	QualityLabel string                  `json:"qualityLabel"`
	Options      []BilibiliQualityOption `json:"options"`
	CID          int64                   `json:"cid"`
	CookieUsed   bool                    `json:"cookieUsed"`
}

var bvIDPattern = regexp.MustCompile(`BV[0-9A-Za-z]{10}`)

// ExtractBVID 从常见 B 站链接里取 bvid（watch 页 / 短链跳转后的地址 / player.html?bvid=）。
func ExtractBVID(raw string) string {
	return bvIDPattern.FindString(raw)
}

func (s *BilibiliPlayService) clientFor(ctx context.Context, feedID int64) *http.Client {
	if s.client != nil {
		return s.client.NewHTTPClientForFeed(ctx, feedID, 20*time.Second)
	}
	return &http.Client{Timeout: 20 * time.Second}
}

// savedCookie 优先读系统级 B 站凭证；兼容老的评论插件键兜底。
func (s *BilibiliPlayService) savedCookie(ctx context.Context) string {
	if s.creds != nil {
		if cookie := s.creds.GetCookie(ctx, "bilibili"); cookie != "" {
			return cookie
		}
	}
	if s.settings == nil {
		return ""
	}
	items, err := s.settings.GetByPrefix(ctx, "plugin.bilicomments.")
	if err != nil {
		return ""
	}
	for _, item := range items {
		if item.Key == "plugin.bilicomments.bili_cookie" {
			return normalizeCookie(item.Value)
		}
	}
	return ""
}

func normalizeCookie(raw string) string {
	value := strings.TrimSpace(raw)
	value = strings.TrimPrefix(value, "Cookie:")
	value = strings.TrimPrefix(value, "cookie:")
	return strings.TrimSpace(value)
}

func (s *BilibiliPlayService) getJSON(ctx context.Context, client *http.Client, endpoint, cookie string, out interface{}) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36")
	req.Header.Set("Referer", "https://www.bilibili.com/")
	req.Header.Set("Accept", "application/json, text/plain, */*")
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("bilibili http status %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 2<<20))
	if err != nil {
		return err
	}
	return json.Unmarshal(body, out)
}

// Resolve 返回可播放直链。rawURL 可以是 bilibili.com/video/BV...、player.bilibili.com?bvid=... 或 b23.tv 短链。
func (s *BilibiliPlayService) Resolve(ctx context.Context, feedID int64, rawURL string, qn int) (*BilibiliPlayResult, error) {
	bvid := ExtractBVID(rawURL)
	if bvid == "" {
		return nil, ErrBilibiliBadURL
	}
	client := s.clientFor(ctx, feedID)
	cookie := s.savedCookie(ctx)

	var view struct {
		Code int `json:"code"`
		Data struct {
			CID int64 `json:"cid"`
		} `json:"data"`
	}
	if err := s.getJSON(ctx, client, s.apiBase+"/x/web-interface/view?bvid="+url.QueryEscape(bvid), cookie, &view); err != nil {
		return nil, err
	}
	if view.Code != 0 || view.Data.CID == 0 {
		return nil, ErrBilibiliPlayFailed
	}
	if qn <= 0 {
		qn = 112
	}
	playEndpoint := fmt.Sprintf("%s/x/player/playurl?bvid=%s&cid=%d&fnval=1&fnver=0&fourk=1&qn=%d&platform=html5&high_quality=1",
		s.apiBase, url.QueryEscape(bvid), view.Data.CID, qn)
	var play struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			Quality           int      `json:"quality"`
			AcceptQuality     []int    `json:"accept_quality"`
			AcceptDescription []string `json:"accept_description"`
			Durl              []struct {
				URL string `json:"url"`
			} `json:"durl"`
		} `json:"data"`
	}
	if err := s.getJSON(ctx, client, playEndpoint, cookie, &play); err != nil {
		return nil, err
	}
	if play.Code != 0 || len(play.Data.Durl) == 0 || play.Data.Durl[0].URL == "" {
		return nil, ErrBilibiliPlayFailed
	}
	options := make([]BilibiliQualityOption, 0, len(play.Data.AcceptQuality))
	for i, q := range play.Data.AcceptQuality {
		label := ""
		if i < len(play.Data.AcceptDescription) {
			label = play.Data.AcceptDescription[i]
		}
		options = append(options, BilibiliQualityOption{QN: q, Label: label})
	}
	qualityLabel := ""
	for _, opt := range options {
		if opt.QN == play.Data.Quality {
			qualityLabel = opt.Label
			break
		}
	}
	return &BilibiliPlayResult{
		URL:          play.Data.Durl[0].URL,
		Quality:      play.Data.Quality,
		QualityLabel: qualityLabel,
		Options:      options,
		CID:          view.Data.CID,
		CookieUsed:   cookie != "",
	}, nil
}

// BilibiliDashResult 是 DASH 播放所需的单档 MPD 与元信息。
// MPD 里的 BaseURL 用的是站内相对路径（/api/proxy/image/...），前端渲染前补上 origin 再交给 DashVideo。
type BilibiliDashResult struct {
	MPD          string                  `json:"mpd"`
	Quality      int                     `json:"quality"`
	QualityLabel string                  `json:"qualityLabel"`
	Options      []BilibiliQualityOption `json:"options"`
	CID          int64                   `json:"cid"`
	CookieUsed   bool                    `json:"cookieUsed"`
	Duration     float64                 `json:"duration"`
}

type dashSegBase struct {
	Initialization string `json:"Initialization"`
	IndexRange     string `json:"indexRange"`
}

type dashVideoRep struct {
	ID          int         `json:"id"`
	BaseURL     string      `json:"baseUrl"`
	Codecs      string      `json:"codecs"`
	Width       int         `json:"width"`
	Height      int         `json:"height"`
	Bandwidth   int         `json:"bandwidth"`
	MimeType    string      `json:"mimeType"`
	SegmentBase dashSegBase `json:"SegmentBase"`
	SegmentAlt  dashSegBase `json:"segment_base"`
}

type dashAudioRep struct {
	ID          int         `json:"id"`
	BaseURL     string      `json:"baseUrl"`
	Codecs      string      `json:"codecs"`
	Bandwidth   int         `json:"bandwidth"`
	MimeType    string      `json:"mimeType"`
	SegmentBase dashSegBase `json:"SegmentBase"`
	SegmentAlt  dashSegBase `json:"segment_base"`
}

func (r dashVideoRep) segBase() dashSegBase {
	if r.SegmentBase.Initialization != "" || r.SegmentBase.IndexRange != "" {
		return r.SegmentBase
	}
	return r.SegmentAlt
}

func (r dashAudioRep) segBase() dashSegBase {
	if r.SegmentBase.Initialization != "" || r.SegmentBase.IndexRange != "" {
		return r.SegmentBase
	}
	return r.SegmentAlt
}

var mpdXMLReplacer = strings.NewReplacer(
	"&", "&amp;",
	"<", "&lt;",
	">", "&gt;",
	"\"", "&quot;",
)

func mpdEsc(value string) string { return mpdXMLReplacer.Replace(value) }

// proxyBaseURL 把 B 站直链改写成站内媒体代理地址（带 Referer 的 Base64），与 ProxyImage 解码口径一致。
func proxyBaseURL(raw, referer string) string {
	enc := base64.URLEncoding.EncodeToString([]byte(raw))
	if referer == "" {
		return "/api/proxy/image/" + enc
	}
	ref := base64.URLEncoding.EncodeToString([]byte(referer))
	return "/api/proxy/image/" + enc + "?ref=" + ref
}

// ResolveDash 用 DASH（fnval=16&platform=pc）取分离音视频流，合成一条单档 on-demand MPD，
// 从而支持真 1080P（渐进式 fnval=1 被 B 站封顶 720P）。qn>可用档时回退到不高于 qn 的最高档。
func (s *BilibiliPlayService) ResolveDash(ctx context.Context, feedID int64, rawURL string, qn int) (*BilibiliDashResult, error) {
	bvid := ExtractBVID(rawURL)
	if bvid == "" {
		return nil, ErrBilibiliBadURL
	}
	client := s.clientFor(ctx, feedID)
	cookie := s.savedCookie(ctx)

	var view struct {
		Code int `json:"code"`
		Data struct {
			CID int64 `json:"cid"`
		} `json:"data"`
	}
	if err := s.getJSON(ctx, client, s.apiBase+"/x/web-interface/view?bvid="+url.QueryEscape(bvid), cookie, &view); err != nil {
		return nil, err
	}
	if view.Code != 0 || view.Data.CID == 0 {
		return nil, ErrBilibiliPlayFailed
	}
	if qn <= 0 {
		qn = 112
	}
	playEndpoint := fmt.Sprintf("%s/x/player/playurl?bvid=%s&cid=%d&fnval=16&fnver=0&fourk=1&qn=%d&platform=pc&high_quality=1",
		s.apiBase, url.QueryEscape(bvid), view.Data.CID, qn)
	var play struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			Quality           int      `json:"quality"`
			AcceptQuality     []int    `json:"accept_quality"`
			AcceptDescription []string `json:"accept_description"`
			Timelength        int64    `json:"timelength"`
			Dash              struct {
				Video []dashVideoRep `json:"video"`
				Audio []dashAudioRep `json:"audio"`
			} `json:"dash"`
		} `json:"data"`
	}
	if err := s.getJSON(ctx, client, playEndpoint, cookie, &play); err != nil {
		return nil, err
	}
	if play.Code != 0 || len(play.Data.Dash.Video) == 0 || len(play.Data.Dash.Audio) == 0 {
		return nil, ErrBilibiliPlayFailed
	}

	// 每个清晰度档可能有多条 codec（avc1/hvc1），优先 avc1（兼容性更好）。
	videoByQN := map[int]dashVideoRep{}
	for _, rep := range play.Data.Dash.Video {
		if rep.BaseURL == "" {
			continue
		}
		existing, ok := videoByQN[rep.ID]
		if !ok {
			videoByQN[rep.ID] = rep
			continue
		}
		if strings.HasPrefix(rep.Codecs, "avc1") && !strings.HasPrefix(existing.Codecs, "avc1") {
			videoByQN[rep.ID] = rep
		}
	}
	if len(videoByQN) == 0 {
		return nil, ErrBilibiliPlayFailed
	}

	// 选档：精确命中 > 不高于 qn 的最高档 > 全部最高档。
	chosenQN := 0
	if _, ok := videoByQN[qn]; ok {
		chosenQN = qn
	} else {
		for id := range videoByQN {
			if id <= qn && id > chosenQN {
				chosenQN = id
			}
		}
		if chosenQN == 0 {
			for id := range videoByQN {
				if id > chosenQN {
					chosenQN = id
				}
			}
		}
	}
	video := videoByQN[chosenQN]
	// 若选中的档没有 avc1（4K/高码率档 B 站常只给 hev1/av1，Chrome 无 HEVC 硬解时放不出），
	// 回退到「不高于该档的最高 avc1 档」；没有更低档时取全库最高 avc1 档。宁可低一档也要能播。
	if !strings.HasPrefix(video.Codecs, "avc1") {
		fallbackQN := 0
		for id, rep := range videoByQN {
			if strings.HasPrefix(rep.Codecs, "avc1") && id <= chosenQN && id > fallbackQN {
				fallbackQN = id
			}
		}
		if fallbackQN == 0 {
			for id, rep := range videoByQN {
				if strings.HasPrefix(rep.Codecs, "avc1") && id > fallbackQN {
					fallbackQN = id
				}
			}
		}
		if fallbackQN != 0 {
			chosenQN = fallbackQN
			video = videoByQN[fallbackQN]
		}
	}

	// 音频选码率最高的一档（同码率优先 30280，B 站常用高码率 AAC）。
	audio := dashAudioRep{}
	for _, rep := range play.Data.Dash.Audio {
		if rep.BaseURL == "" {
			continue
		}
		if audio.BaseURL == "" || rep.Bandwidth > audio.Bandwidth ||
			(rep.Bandwidth == audio.Bandwidth && rep.ID == 30280 && audio.ID != 30280) {
			audio = rep
		}
	}
	if audio.BaseURL == "" {
		return nil, ErrBilibiliPlayFailed
	}

	// 清晰度选项：accept_quality 与 dash 实际档位取交集，按 qn 降序，label 用 accept_description 同下标。
	labelByQN := map[int]string{}
	for i, q := range play.Data.AcceptQuality {
		if i < len(play.Data.AcceptDescription) {
			labelByQN[q] = play.Data.AcceptDescription[i]
		}
	}
	optionQNs := make([]int, 0, len(videoByQN))
	for id := range videoByQN {
		if len(play.Data.AcceptQuality) > 0 {
			if _, ok := labelByQN[id]; !ok {
				continue
			}
		}
		optionQNs = append(optionQNs, id)
	}
	if len(optionQNs) == 0 {
		for id := range videoByQN {
			optionQNs = append(optionQNs, id)
		}
	}
	sort.Sort(sort.Reverse(sort.IntSlice(optionQNs)))
	options := make([]BilibiliQualityOption, 0, len(optionQNs))
	for _, id := range optionQNs {
		options = append(options, BilibiliQualityOption{QN: id, Label: labelByQN[id]})
	}
	qualityLabel := labelByQN[chosenQN]

	durationSec := float64(play.Data.Timelength) / 1000.0
	referer := "https://www.bilibili.com/"
	vSeg := video.segBase()
	aSeg := audio.segBase()
	videoCodecs := video.Codecs
	if videoCodecs == "" {
		videoCodecs = "avc1.64001f"
	}
	audioCodecs := audio.Codecs
	if audioCodecs == "" {
		audioCodecs = "mp4a.40.2"
	}

	var b strings.Builder
	b.WriteString(`<?xml version="1.0" encoding="UTF-8"?>`)
	b.WriteString(`<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" type="static"`)
	fmt.Fprintf(&b, ` mediaPresentationDuration="PT%.3fS" minBufferTime="PT1.5S">`, durationSec)
	b.WriteString(`<Period>`)
	b.WriteString(`<AdaptationSet contentType="video" mimeType="video/mp4" segmentAlignment="true" startWithSAP="1">`)
	fmt.Fprintf(&b, `<Representation id="%d" codecs="%s" width="%d" height="%d" bandwidth="%d">`,
		video.ID, mpdEsc(videoCodecs), video.Width, video.Height, video.Bandwidth)
	fmt.Fprintf(&b, `<BaseURL>%s</BaseURL>`, mpdEsc(proxyBaseURL(video.BaseURL, referer)))
	fmt.Fprintf(&b, `<SegmentBase indexRange="%s" indexRangeExact="true"><Initialization range="%s"/></SegmentBase>`,
		mpdEsc(vSeg.IndexRange), mpdEsc(vSeg.Initialization))
	b.WriteString(`</Representation></AdaptationSet>`)
	b.WriteString(`<AdaptationSet contentType="audio" mimeType="audio/mp4" segmentAlignment="true">`)
	fmt.Fprintf(&b, `<Representation id="%d" codecs="%s" bandwidth="%d">`,
		audio.ID, mpdEsc(audioCodecs), audio.Bandwidth)
	fmt.Fprintf(&b, `<BaseURL>%s</BaseURL>`, mpdEsc(proxyBaseURL(audio.BaseURL, referer)))
	fmt.Fprintf(&b, `<SegmentBase indexRange="%s" indexRangeExact="true"><Initialization range="%s"/></SegmentBase>`,
		mpdEsc(aSeg.IndexRange), mpdEsc(aSeg.Initialization))
	b.WriteString(`</Representation></AdaptationSet>`)
	b.WriteString(`</Period></MPD>`)

	return &BilibiliDashResult{
		MPD:          b.String(),
		Quality:      chosenQN,
		QualityLabel: qualityLabel,
		Options:      options,
		CID:          view.Data.CID,
		CookieUsed:   cookie != "",
		Duration:     durationSec,
	}, nil
}

// 编译期确认 repository.SettingsRepository 的形状没跑偏（GetByPrefix 返回 []model.Setting）。
var _ = func(items []model.Setting) []model.Setting { return items }

type BilibiliAudioResult struct {
	URL             string  `json:"url"`
	DurationSeconds float64 `json:"durationSeconds"`
	CookieUsed      bool    `json:"cookieUsed"`
}

// ResolveAudio 取 B 站视频的最高码率 DASH 音频直链（给收藏里标成「音乐」的内容走播客播放器）。
func (s *BilibiliPlayService) ResolveAudio(ctx context.Context, feedID int64, rawURL string) (*BilibiliAudioResult, error) {
	bvid := ExtractBVID(rawURL)
	if bvid == "" {
		return nil, ErrBilibiliBadURL
	}
	client := s.clientFor(ctx, feedID)
	cookie := s.savedCookie(ctx)

	var view struct {
		Code int `json:"code"`
		Data struct {
			CID int64 `json:"cid"`
		} `json:"data"`
	}
	if err := s.getJSON(ctx, client, s.apiBase+"/x/web-interface/view?bvid="+url.QueryEscape(bvid), cookie, &view); err != nil {
		return nil, err
	}
	if view.Code != 0 || view.Data.CID == 0 {
		return nil, ErrBilibiliPlayFailed
	}
	playEndpoint := fmt.Sprintf("%s/x/player/playurl?bvid=%s&cid=%d&fnval=16&fnver=0&fourk=1&qn=112&platform=pc&high_quality=1",
		s.apiBase, url.QueryEscape(bvid), view.Data.CID)
	var play struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			Timelength int64 `json:"timelength"`
			Dash       struct {
				Audio []dashAudioRep `json:"audio"`
			} `json:"dash"`
		} `json:"data"`
	}
	if err := s.getJSON(ctx, client, playEndpoint, cookie, &play); err != nil {
		return nil, err
	}
	if play.Code != 0 || len(play.Data.Dash.Audio) == 0 {
		return nil, ErrBilibiliPlayFailed
	}
	audio := dashAudioRep{}
	for _, rep := range play.Data.Dash.Audio {
		if rep.BaseURL == "" {
			continue
		}
		if audio.BaseURL == "" || rep.Bandwidth > audio.Bandwidth ||
			(rep.Bandwidth == audio.Bandwidth && rep.ID == 30280 && audio.ID != 30280) {
			audio = rep
		}
	}
	if audio.BaseURL == "" {
		return nil, ErrBilibiliPlayFailed
	}
	return &BilibiliAudioResult{
		URL:             audio.BaseURL,
		DurationSeconds: float64(play.Data.Timelength) / 1000.0,
		CookieUsed:      cookie != "",
	}, nil
}
