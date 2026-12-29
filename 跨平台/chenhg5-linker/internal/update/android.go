package update

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"regexp"
	"sort"
	"strings"
)

// androidTag is a release of the Android app, which has its own versions
// (android-v1.0.0) next to Linker's for computers (v0.8.0).
var androidTag = regexp.MustCompile(`^android-(v[0-9]+\.[0-9]+\.[0-9]+)$`)

// androidTries is how many tags LatestAndroid looks behind: a tag has no
// release while its files are being built.
const androidTries = 3

// LatestAndroid is the newest release of the Android app, or nil while
// there is none. api is the address of the repository's latest release
// (DefaultAPI). The tags are asked for, not the releases: the list of
// those is mostly the desktop's, which could push the Android ones off its
// first page. Tag is the version alone, v1.0.0; URL is the release page.
func LatestAndroid(ctx context.Context, get Getter, api string) (*Release, error) {
	repo, ok := strings.CutSuffix(api, "/releases/latest")
	if !ok {
		return nil, errNoRelease
	}
	body, err := get(ctx, repo+"/git/matching-refs/tags/android-v")
	if err != nil {
		return nil, err
	}
	var refs []struct {
		Ref string `json:"ref"`
	}
	if err := json.Unmarshal(body, &refs); err != nil {
		return nil, fmt.Errorf("tags: %w", err)
	}
	var versions []string
	for _, r := range refs {
		if m := androidTag.FindStringSubmatch(strings.TrimPrefix(r.Ref, "refs/tags/")); m != nil {
			versions = append(versions, m[1])
		}
	}
	sort.Slice(versions, func(i, j int) bool { return Newer(versions[j], versions[i]) })
	for i, v := range versions {
		if i == androidTries {
			break
		}
		tag := "android-" + v
		body, err := get(ctx, repo+"/releases/tags/"+tag)
		var he *HTTPError
		if errors.As(err, &he) && he.StatusCode == http.StatusNotFound {
			continue
		}
		if err != nil {
			return nil, err
		}
		var gh ghRelease
		if err := json.Unmarshal(body, &gh); err != nil {
			return nil, fmt.Errorf("release: %w", err)
		}
		if gh.Tag != tag || gh.Draft || gh.Pre {
			continue
		}
		r := gh.release()
		r.Tag, r.URL = v, releaseBase+"/tag/"+tag
		return r, nil
	}
	return nil, nil
}
