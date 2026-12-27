//go:build with_xhttp

package singbox

import (
	"encoding/json"
	"testing"

	"google.golang.org/protobuf/proto"
)

// Ranges in an xhttp extra read as Xray reads them; an empty value is the
// zero range, as if the key were missing (a panel's blank setting).
func TestXrayRange(t *testing.T) {
	for _, c := range []struct {
		in       string
		from, to int32
		bad      bool
	}{
		{in: `""`},
		{in: `" "`},
		{in: `"\t "`},
		{in: `null`},
		{in: `5`, from: 5, to: 5},
		{in: `"5"`, from: 5, to: 5},
		{in: `" 5 "`, from: 5, to: 5},
		{in: `"1-10"`, from: 1, to: 10},
		{in: `"10-1"`, from: 1, to: 10},
		{in: `"-1"`, from: -1, to: -1}, // as before
		{in: `"x"`, bad: true},
		{in: `"1-"`, bad: true},
		{in: `true`, bad: true},
		{in: `[]`, bad: true},
	} {
		r := xrayRange{From: 7, To: 7} // a value decoding must replace
		err := json.Unmarshal([]byte(c.in), &r)
		if c.bad {
			if err == nil {
				t.Errorf("%s: read as %+v", c.in, r)
			}
			continue
		}
		if err != nil || r.From != c.from || r.To != c.to {
			t.Errorf("%s: %+v %v, want %d-%d", c.in, r, err, c.from, c.to)
		}
	}
}

// An extra with blank ranges, as a panel writes it, decodes as one without
// them: the defaults apply.
func TestXHTTPExtraBlankRanges(t *testing.T) {
	var blank, missing xhttpExtra
	if err := json.Unmarshal([]byte(`{"xPaddingBytes": "", "scMaxEachPostBytes": " ", "scMinPostsIntervalMs": null, "xmux": {"maxConcurrency": "", "hMaxReusableSecs": ""}}`), &blank); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal([]byte(`{"xmux": {}}`), &missing); err != nil {
		t.Fatal(err)
	}
	b, _ := json.Marshal(blank)
	m, _ := json.Marshal(missing)
	if string(b) != string(m) {
		t.Fatalf("blank ranges:\n%s\nmissing:\n%s", b, m)
	}
	// And the transport built from it is the one without them (v0.7.26
	// refused it: "xhttp extra: bad range \"\"").
	got, err := xhttpTransport(xhttpTransportOptions{Type: "xhttp", Host: "x.example.com", Path: "/x", Extra: map[string]any{
		"xPaddingBytes": "", "scMaxEachPostBytes": " ", "uplinkChunkSize": nil,
		"xmux": map[string]any{"maxConcurrency": "", "cMaxReuseTimes": "", "hMaxRequestTimes": ""},
	}})
	if err != nil {
		t.Fatal(err)
	}
	want, err := xhttpTransport(xhttpTransportOptions{Type: "xhttp", Host: "x.example.com", Path: "/x"})
	if err != nil {
		t.Fatal(err)
	}
	if !proto.Equal(got, want) {
		t.Fatalf("blank ranges:\n%v\nnone:\n%v", got, want)
	}
}
