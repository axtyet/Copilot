package service

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"sort"
	"strings"

	"krss/backend/internal/selfupdate"
)

// feedDocument 静态更新 feed（CI 推到 update-feed 分支的 stable.json / dev.json）。
// 零 GitHub API 配额：版本列表、说明、manifest 与资产下载地址都在这份静态 JSON 里。
type feedDocument struct {
	Channel     string        `json:"channel"`
	GeneratedAt string        `json:"generatedAt,omitempty"`
	Repo        string        `json:"repo,omitempty"`
	Latest      *feedRelease  `json:"latest"`
	Releases    []feedRelease `json:"releases"`
}

// feedRelease feed 里的一个 Release 快照。
type feedRelease struct {
	Tag           string               `json:"tag"`
	Version       string               `json:"version"`
	Name          string               `json:"name"`
	HTMLURL       string               `json:"htmlUrl"`
	PublishedAt   string               `json:"publishedAt"`
	NotesMarkdown string               `json:"notesMarkdown"`
	NotesHTML     string               `json:"notesHtml"`
	// Prerelease 预发布标记：stable 通道只允许 false（后端二次校验兜底）。
	Prerelease bool `json:"prerelease"`
	// Draft 草稿标记：feed 不应包含草稿，stable 通道二次过滤兜底。
	Draft   bool                  `json:"draft"`
	Manifest *selfupdate.Manifest `json:"manifest"`
	Assets   []feedAsset           `json:"assets"`
}

// feedAsset feed 里的一个资产快照。
type feedAsset struct {
	Name   string `json:"name"`
	URL    string `json:"url"`
	Size   int64  `json:"size"`
	Arch   string `json:"arch"`
	SHA256 string `json:"sha256"`
}

// feedCandidateHosts 静态 feed 候选的固定域名（下载白名单放行）。
var feedCandidateHosts = []string{
	"cdn.jsdelivr.net",
	"raw.githubusercontent.com",
}

// feedCandidates 按通道给出 feed JSON 候选地址（按顺序尝试，第一个 200 即采用）。
// 优先 KRSS_UPDATE_FEED_URL 覆盖；否则按 AppRepo 派生 jsDelivr → raw.githubusercontent.com。
func (s *updateService) feedCandidates(channel string) []string {
	if s.feedURL != "" {
		tmpl := strings.ReplaceAll(s.feedURL, "{channel}", channel)
		if strings.Contains(tmpl, "{channel}") {
			// 模板里没有被替换（占位符拼写不一致），不要把字面量发出去。
			return nil
		}
		if strings.HasSuffix(tmpl, ".json") {
			return []string{tmpl}
		}
		return []string{fmt.Sprintf("%s/%s.json", strings.TrimRight(tmpl, "/"), channel)}
	}
	repo := strings.TrimSpace(s.repo)
	if repo == "" {
		return nil
	}
	return []string{
		fmt.Sprintf("https://cdn.jsdelivr.net/gh/%s@update-feed/%s.json", repo, channel),
		fmt.Sprintf("https://raw.githubusercontent.com/%s/update-feed/%s.json", repo, channel),
	}
}

// loadFeed 依次尝试候选地址，解析并校验通道匹配的 feed 文档。
func (s *updateService) loadFeed(ctx context.Context, channel string) (*feedDocument, error) {
	var lastErr error
	for _, rawURL := range s.feedCandidates(channel) {
		// SSRF 兜底：出网前先按下载白名单/HTTPS 策略校验 feed 端点，非法地址直接跳过。
		if err := selfupdate.ValidateDownloadURL(rawURL, s.allowedHosts, s.allowHTTP); err != nil {
			lastErr = fmt.Errorf("%w: feed url: %v", ErrUpdateCheckFailed, err)
			continue
		}
		raw, err := s.getURLBytes(ctx, rawURL, "application/json", updateMaxResponseBytes, channel, false)
		if err != nil {
			lastErr = err
			continue
		}
		var doc feedDocument
		if err := json.Unmarshal(raw, &doc); err != nil {
			lastErr = fmt.Errorf("%w: decode feed: %v", ErrUpdateCheckFailed, err)
			continue
		}
		if doc.Channel != "" && doc.Channel != channel {
			lastErr = fmt.Errorf("%w: feed channel %q != requested %q", ErrUpdateCheckFailed, doc.Channel, channel)
			continue
		}
		if doc.Latest == nil && len(doc.Releases) == 0 {
			lastErr = fmt.Errorf("%w: feed has no releases", ErrUpdateCheckFailed)
			continue
		}
		return &doc, nil
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("%w: no feed candidates", ErrUpdateCheckFailed)
	}
	return nil, lastErr
}

// candidateFromFeedRelease 从 feed Release 快照解析自更新候选材料；
// 没有 manifest（老版本快照）返回 (nil, nil)，与 GitHub 旧 Release 兼容。
func (s *updateService) candidateFromFeedRelease(rel *feedRelease, channel string) (*updateCandidate, error) {
	if rel.Manifest == nil {
		return nil, nil
	}
	// 嵌入 feed 的 manifest 只经过 JSON 反序列化，这里重走 ParseManifest/Validate 做完整 schema 校验。
	rawManifest, err := json.Marshal(rel.Manifest)
	if err != nil {
		return nil, fmt.Errorf("%w: manifest encode: %v", ErrUpdateCheckFailed, err)
	}
	m, err := selfupdate.ParseManifest(rawManifest)
	if err != nil {
		return nil, fmt.Errorf("%w: manifest: %v", ErrUpdateCheckFailed, err)
	}
	if m.Channel != channel {
		return nil, fmt.Errorf("%w: manifest channel %q does not match %q", ErrUpdateCheckFailed, m.Channel, channel)
	}
	// stable 通道双保险：预发布/草稿快照不得作为稳定候选；版本形态带预发布后缀
	// （-dev / -alpha 等）也排除，即使快照 prerelease 标记缺失或为 false。
	if channel == updateChannelStable && (rel.Prerelease || rel.Draft || isPrereleaseReleaseVersion(rel)) {
		return nil, fmt.Errorf("%w: release %q is prerelease/draft in stable feed", ErrUpdateCheckFailed, rel.Tag)
	}
	urlByName := make(map[string]string, len(rel.Assets))
	for _, a := range rel.Assets {
		if err := validateFeedAssetURL(a.URL, s.allowedHosts, s.allowHTTP); err != nil {
			return nil, fmt.Errorf("%w: asset url: %v", ErrUpdateCheckFailed, err)
		}
		urlByName[a.Name] = a.URL
	}
	assetURLs := make(map[string]string, len(m.Assets))
	for _, a := range m.Assets {
		if u, ok := urlByName[a.Name]; ok {
			assetURLs[a.Arch] = u
		}
	}
	// feed 资产下载地址本身就是可直连的 browser_download_url，下载与展示用同一地址。
	return &updateCandidate{manifest: m, assetURLs: assetURLs, downloadURLs: assetURLs}, nil
}

// validateFeedAssetURL 校验 feed 资产地址：绝对 URL 按下载白名单/HTTPS 策略过滤；
// 相对路径不带出内网（由调用方相对 feed 端点解析），空地址放行（展示侧再兜底）。
func validateFeedAssetURL(raw string, allowedHosts []string, allowHTTP bool) error {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	u, err := url.Parse(raw)
	if err != nil {
		return fmt.Errorf("invalid asset url %q", raw)
	}
	if u.Host == "" {
		return nil
	}
	return selfupdate.ValidateDownloadURL(raw, allowedHosts, allowHTTP)
}

// feedNotesHTML 优先用 CI 渲染好的 HTML；缺失时把 Markdown 转成安全 HTML（与静态源/dev 一致）。
func feedNotesHTML(rel *feedRelease) string {
	if strings.TrimSpace(rel.NotesHTML) != "" {
		return rel.NotesHTML
	}
	return notesToHTML(rel.NotesMarkdown)
}

// feedAssetsToUpdateAssets 把 feed 资产快照转成前端展示结构（manifest 有 arch/sha256 时补齐）。
func feedAssetsToUpdateAssets(rel *feedRelease, m *selfupdate.Manifest, assetURLs map[string]string) []UpdateAsset {
	shaByName := map[string]string{}
	sizeByName := map[string]int64{}
	archByName := map[string]string{}
	if m != nil {
		for _, a := range m.Assets {
			shaByName[a.Name] = a.SHA256
			sizeByName[a.Name] = a.Size
			archByName[a.Name] = a.Arch
		}
	}
	assets := make([]UpdateAsset, 0, len(rel.Assets))
	for _, a := range rel.Assets {
		arch := a.Arch
		if arch == "" {
			arch = archByName[a.Name]
		}
		sha := a.SHA256
		if sha == "" {
			sha = shaByName[a.Name]
		}
		size := a.Size
		if size == 0 {
			size = sizeByName[a.Name]
		}
		url := a.URL
		if url == "" {
			url = assetURLs[arch]
		}
		assets = append(assets, UpdateAsset{
			Name:   a.Name,
			URL:    url,
			Size:   size,
			Arch:   arch,
			SHA256: sha,
		})
	}
	return assets
}

// fetchFeedStable 稳定通道：feed 里的 releases 列表按版本排序，保留当前版本之后的全部更新，
// 最新一版的 manifest 驱动自更新能力判断（与 GitHub 列表路径同语义）。
func (s *updateService) fetchFeedStable(ctx context.Context) (*UpdateInfo, *updateCandidate, error) {
	doc, err := s.loadFeed(ctx, updateChannelStable)
	if err != nil {
		return nil, nil, err
	}
	releases := doc.Releases
	if len(releases) == 0 && doc.Latest != nil {
		releases = []feedRelease{*doc.Latest}
	}
	// 草稿与预发布不算正式版本：与 GitHub 列表路径同口径二次过滤兜底；
	// 版本形态带预发布后缀的快照同样排除（prerelease 标记缺失也不放过）。
	published := make([]feedRelease, 0, len(releases))
	for i := range releases {
		rel := &releases[i]
		if rel.Prerelease || rel.Draft || isPrereleaseReleaseVersion(rel) {
			continue
		}
		published = append(published, *rel)
	}
	releases = published
	if len(releases) == 0 {
		return nil, nil, fmt.Errorf("%w: %s", ErrUpdateReleaseNotFound, s.repo)
	}
	sort.SliceStable(releases, func(i, j int) bool {
		return compareVersions(releases[i].Version, releases[j].Version) > 0
	})

	newer := make([]UpdateRelease, 0, len(releases))
	var currentRelease *UpdateRelease
	for i := range releases {
		rel := &releases[i]
		tag := strings.TrimSpace(rel.Tag)
		version := strings.TrimSpace(rel.Version)
		if version == "" {
			version = tag
		}
		cmp := compareVersions(version, s.currentVersion)
		if cmp < 0 {
			continue
		}
		built := UpdateRelease{
			Version:     version,
			Name:        strings.TrimSpace(rel.Name),
			URL:         rel.HTMLURL,
			PublishedAt: rel.PublishedAt,
			NotesHTML:   feedNotesHTML(rel),
			Assets:      feedAssetsToUpdateAssets(rel, nil, nil),
		}
		if built.Name == "" {
			built.Name = version
		}
		if cmp == 0 {
			cr := built
			currentRelease = &cr
			continue
		}
		newer = append(newer, built)
	}

	latest := &releases[0]
	latestVersion := strings.TrimSpace(latest.Version)
	if latestVersion == "" {
		latestVersion = strings.TrimSpace(latest.Tag)
	}
	latestName := strings.TrimSpace(latest.Name)
	if latestName == "" {
		latestName = latestVersion
	}
	cand, err := s.candidateFromFeedRelease(latest, updateChannelStable)
	if err != nil {
		return nil, nil, err
	}
	var latestAssets []UpdateAsset
	if cand != nil && cand.manifest != nil {
		latestAssets = feedAssetsToUpdateAssets(latest, cand.manifest, cand.assetURLs)
	} else {
		latestAssets = feedAssetsToUpdateAssets(latest, nil, nil)
	}

	info := &UpdateInfo{
		CurrentVersion:   s.currentVersion,
		LatestVersion:    latestVersion,
		HasUpdate:        len(newer) > 0,
		ReleaseName:      latestName,
		ReleaseURL:       latest.HTMLURL,
		PublishedAt:      latest.PublishedAt,
		ReleaseNotesHTML:  feedNotesHTML(latest),
		Assets:           latestAssets,
		Releases:         newer,
		CurrentRelease:   currentRelease,
	}
	s.decorateInfo(ctx, info, updateChannelStable, cand, latestVersion)
	return info, cand, nil
}

// fetchFeedDev 开发通道：feed.latest 的 manifest 驱动更新判定（与 GitHub dev 路径同语义）。
func (s *updateService) fetchFeedDev(ctx context.Context) (*UpdateInfo, *updateCandidate, error) {
	doc, err := s.loadFeed(ctx, updateChannelDev)
	if err != nil {
		return nil, nil, err
	}
	rel := doc.Latest
	if rel == nil && len(doc.Releases) > 0 {
		rel = &doc.Releases[0]
	}
	if rel == nil {
		return nil, nil, fmt.Errorf("%w: dev feed has no release", ErrUpdateCheckFailed)
	}
	cand, err := s.candidateFromFeedRelease(rel, updateChannelDev)
	if err != nil {
		return nil, nil, err
	}
	if cand == nil || cand.manifest == nil {
		return nil, nil, fmt.Errorf("%w: dev release has no manifest.json", ErrUpdateCheckFailed)
	}
	m := cand.manifest
	assets := manifestAssetsToUpdateAssets(m, cand.assetURLs)
	notesHTML := feedNotesHTML(rel)
	name := strings.TrimSpace(rel.Name)
	if name == "" {
		name = strings.TrimSpace(rel.Version)
	}
	if name == "" {
		name = "develop"
	}
	info := &UpdateInfo{
		CurrentVersion:   s.currentVersion,
		LatestVersion:    m.Version,
		ReleaseName:      name,
		ReleaseURL:       rel.HTMLURL,
		PublishedAt:      m.BuiltAt,
		ReleaseNotesHTML: notesHTML,
		Assets:           assets,
		Releases:         []UpdateRelease{},
	}
	info.HasUpdate = s.devHasUpdate(m)
	if info.HasUpdate {
		info.Releases = []UpdateRelease{{
			Version:     m.Version,
			Name:        name,
			URL:         rel.HTMLURL,
			PublishedAt: m.BuiltAt,
			NotesHTML:   notesHTML,
			Assets:      assets,
		}}
	}
	s.decorateInfo(ctx, info, updateChannelDev, cand, m.Version)
	return info, cand, nil
}

// isPrereleaseReleaseVersion 判断 feed 快照的版本形态是否带预发布后缀（-dev.46 / -alpha.1 等）；
// version 为空时回退 tag。稳定通道据此兜底排除标记缺失的预发布快照。
func isPrereleaseReleaseVersion(rel *feedRelease) bool {
	v := strings.TrimSpace(rel.Version)
	if v == "" {
		v = strings.TrimSpace(rel.Tag)
	}
	return selfupdate.IsPrerelease(v)
}

// feedHostFromURL 解析 URL 主机名（喂给下载白名单；解析失败返回空串）。
func feedHostFromURL(rawURL string) string {
	u, err := url.Parse(rawURL)
	if err != nil {
		return ""
	}
	return u.Hostname()
}
