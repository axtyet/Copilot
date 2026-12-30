package service

import "testing"

func TestCanonicalCredentialSite(t *testing.T) {
	cases := map[string]string{
		"":                                "",
		"  Bilibili.COM  ":                "bilibili",
		"api.bilibili.com":                "bilibili",
		"https://space.bilibili.com/x":    "bilibili",
		"b23.tv":                          "bilibili",
		"zhihu.com":                       "zhihu",
		"api.zhihu.com":                   "zhihu",
		"x.com":                           "x",
		"api.twitter.com":                 "x",
		"https://api.deepl.com/v2":        "api.deepl.com",
		"https://reader.example.org/":     "reader.example.org",
		"https://example.org:443/path":    "example.org",
		"http://127.0.0.1:8080/":          "127.0.0.1:8080",
		"https://reader.example.org:8443": "reader.example.org:8443",
		"deepl.com":                       "deepl.com",
		"reader.example.org":              "reader.example.org",
	}
	for raw, want := range cases {
		if got := canonicalCredentialSite(raw); got != want {
			t.Errorf("canonicalCredentialSite(%q) = %q, want %q", raw, got, want)
		}
		if got := canonicalCredentialSite(canonicalCredentialSite(raw)); got != canonicalCredentialSite(raw) {
			t.Errorf("canonicalCredentialSite not idempotent for %q: %q", raw, got)
		}
	}
}

func TestCredentialSiteFromHostPattern(t *testing.T) {
	cases := map[string]string{
		"":                     "",
		"*":                    "",
		"*.b23.tv":             "bilibili",
		"api-free.deepl.com":   "deepl.com",
		"api.deepl.com":        "deepl.com",
		"www.zhihu.com":        "zhihu",
		"127.0.0.1:8080":       "127.0.0.1:8080",
		"localhost:3000":       "localhost:3000",
		"*.example.org":        "example.org",
		"*.reader.example.org": "example.org",
	}
	for raw, want := range cases {
		if got := credentialSiteFromHostPattern(raw); got != want {
			t.Errorf("credentialSiteFromHostPattern(%q) = %q, want %q", raw, got, want)
		}
	}
}

func TestCredentialSiteFromURLPreservesInstance(t *testing.T) {
	cases := map[string]string{
		"https://reader.example.org/feed":  "reader.example.org",
		"https://reader.example.org:8443/": "reader.example.org:8443",
		"http://reader.example.org:80/":    "reader.example.org",
		"http://127.0.0.1:8080":            "127.0.0.1:8080",
		"reader.example.org":               "reader.example.org",
		"":                                 "",
		"://bad":                           "",
	}
	for raw, want := range cases {
		if got := credentialSiteFromURL(raw); got != want {
			t.Errorf("credentialSiteFromURL(%q) = %q, want %q", raw, got, want)
		}
	}
}

func TestPluginCredentialSiteAllowedMatrix(t *testing.T) {
	sites := []string{"deepl.com", "reader.example.org:8443", "127.0.0.1:8080", "cloudflare.com"}
	cases := []struct {
		requested string
		want      string
		ok        bool
	}{
		{"deepl.com", "deepl.com", true},
		{"api.deepl.com", "deepl.com", true},
		{"https://api.deepl.com/v2/translate", "deepl.com", true},
		{"https://api.deepl.com:443/v2", "deepl.com", true},
		{"https://reader.example.org:8443/feed", "reader.example.org:8443", true},
		{"http://127.0.0.1:8080/", "127.0.0.1:8080", true},
		{"reader.example.org", "", false},
		{"other.example.org", "", false},
		{"example.org", "", false},
		{"cloudflare.com", "cloudflare.com", true},
		{"api.trycloudflare.com", "", false},
		{"https://cloudflare.com/", "cloudflare.com", true},
		{"", "", false},
	}
	for _, tc := range cases {
		got, ok := pluginCredentialSiteAllowed(sites, tc.requested)
		if got != tc.want || ok != tc.ok {
			t.Errorf("pluginCredentialSiteAllowed(%q) = (%q,%v), want (%q,%v)", tc.requested, got, ok, tc.want, tc.ok)
		}
	}
}
