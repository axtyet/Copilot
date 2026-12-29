package update

import (
	"context"
	"net/http"
	"strings"
	"testing"
)

const testAPI = "https://api/repos/x/releases/latest"

// feed answers the addresses it has; the others are HTTP 404.
func feed(pages map[string]string) Getter {
	return func(_ context.Context, url string) ([]byte, error) {
		if b, ok := pages[strings.TrimPrefix(url, "https://api/repos/x")]; ok {
			return []byte(b), nil
		}
		return nil, &AttemptsError{Attempts: []Attempt{{Way: "direct", Err: &HTTPError{Status: "404 Not Found", StatusCode: http.StatusNotFound}}}}
	}
}

func TestLatestAndroid(t *testing.T) {
	const refs = "/git/matching-refs/tags/android-v"
	rel := func(tag, more string) string {
		return `{"tag_name":"` + tag + `","html_url":"https://elsewhere/"` + more + `}`
	}
	for name, c := range map[string]struct {
		pages map[string]string
		want  string
	}{
		"none yet": {map[string]string{refs: `[]`}, ""},
		"the newest by number": {map[string]string{
			refs:                             `[{"ref":"refs/tags/android-v1.9.0"},{"ref":"refs/tags/android-v1.10.0"},{"ref":"refs/tags/android-v1.2.0"}]`,
			"/releases/tags/android-v1.10.0": rel("android-v1.10.0", ""),
			"/releases/tags/android-v1.9.0":  rel("android-v1.9.0", ""),
		}, "v1.10.0"},
		"a tag whose files are being built, a draft": {map[string]string{
			refs:                            `[{"ref":"refs/tags/android-v1.0.0"},{"ref":"refs/tags/android-v1.1.0"},{"ref":"refs/tags/android-v1.2.0"}]`,
			"/releases/tags/android-v1.1.0": rel("android-v1.1.0", `,"draft":true`),
			"/releases/tags/android-v1.0.0": rel("android-v1.0.0", ""),
		}, "v1.0.0"},
		"test builds and other names": {map[string]string{
			refs:                                 `[{"ref":"refs/tags/android-v1.0.0-beta.1"},{"ref":"refs/tags/android-version"}]`,
			"/releases/tags/android-v1.0.0-beta": rel("android-v1.0.0-beta.1", ""),
		}, ""},
		"only a prerelease": {map[string]string{
			refs:                            `[{"ref":"refs/tags/android-v1.0.0"}]`,
			"/releases/tags/android-v1.0.0": rel("android-v1.0.0", `,"prerelease":true`),
		}, ""},
	} {
		r, err := LatestAndroid(context.Background(), feed(c.pages), testAPI)
		if err != nil {
			t.Errorf("%s: %v", name, err)
			continue
		}
		got := ""
		if r != nil {
			got = r.Tag
			if r.URL != releaseBase+"/tag/android-"+r.Tag {
				t.Errorf("%s: page %s", name, r.URL)
			}
		}
		if got != c.want {
			t.Errorf("%s: got %q, want %q", name, got, c.want)
		}
	}
	if _, err := LatestAndroid(context.Background(), feed(nil), testAPI); err == nil {
		t.Error("no error when GitHub does not answer")
	}
}

// An Android release that is the repository's latest is never offered to a
// computer: the newest of Linker's own is.
func TestDesktopSkipsAndroidReleases(t *testing.T) {
	const android = `{"tag_name":"android-v1.0.0","assets":[]}`
	list := `[` + android + `,{"tag_name":"v0.9.0","draft":true},{"tag_name":"v0.8.1-test.1","prerelease":true},{"tag_name":"v0.7.30"},{"tag_name":"v0.8.0","html_url":"https://example/8"}]`
	r, err := Latest(context.Background(), feed(map[string]string{"/releases/latest": android, "/releases?per_page=100": list}), testAPI)
	if err != nil || r.Tag != "v0.8.0" || r.URL != "https://example/8" {
		t.Fatalf("%+v %v", r, err)
	}
	// The list does not answer, and the latest checksums are Android's.
	sum := strings.Repeat("a", 64) + "  "
	get := func(sums string) Getter {
		pages := feed(map[string]string{"/releases/latest": android})
		return func(ctx context.Context, url string) ([]byte, error) {
			if url == DefaultSums {
				return []byte(sums), nil
			}
			return pages(ctx, url)
		}
	}
	for _, sums := range []string{
		sum + "Linker_android-v1.0.0_arm64-v8a.apk\n",
		sum + "Linker_v1.0.0_android_arm64-v8a.apk\n" + sum + "Linker_v1.0.0_android_universal.apk\n",
	} {
		if r, err := Latest(context.Background(), get(sums), testAPI); err == nil {
			t.Errorf("took %s from %q", r.Tag, sums)
		}
	}
	// A desktop release that has APKs too, as up to v0.8.0.
	r, err = Latest(context.Background(), get(sum+"Linker_v0.8.0_android_universal.apk\n"+sum+"Linker_v0.8.0_macos.dmg\n"), testAPI)
	if err != nil || r.Tag != "v0.8.0" {
		t.Fatalf("%+v %v", r, err)
	}
}
