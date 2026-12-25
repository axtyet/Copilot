package node

import (
	"regexp"
	"strings"
)

// GuessCountry guesses the ISO country code of a node from its name:
// providers write flags, ISO codes, airport codes, or English and Chinese
// place names. "" when the name says nothing recognisable. The same table
// as the app's web/src/region.ts.
func GuessCountry(name string) string {
	for _, r := range nameRegions {
		if r.keys.MatchString(name) {
			return r.code
		}
	}
	return ""
}

var nameRegions = []struct {
	code string
	keys *regexp.Regexp
}{
	{"HK", regexp.MustCompile(`(?i)🇭🇰|\bhk\b|\bhkg\b|hong ?kong|香港|港`)},
	{"TW", regexp.MustCompile(`(?i)🇹🇼|\btw\b|\btpe\b|taiwan|hinet|台湾|台灣|台北`)},
	{"JP", regexp.MustCompile(`(?i)🇯🇵|\bjp\b|\bnrt\b|\bhnd\b|\bkix\b|japan|tokyo|osaka|日本|东京|東京|大阪`)},
	{"SG", regexp.MustCompile(`(?i)🇸🇬|\bsg\b|singapore|新加坡|狮城`)},
	{"KR", regexp.MustCompile(`(?i)🇰🇷|\bkr\b|korea|seoul|韩国|首尔`)},
	{"US", regexp.MustCompile(`(?i)🇺🇸|\bus\b|\busa\b|united states|america|los angeles|\bla\b|\blax\b|\bsjc\b|\bsea\b|\bnyc\b|san jose|seattle|new york|dallas|chicago|美国|洛杉矶|硅谷|西雅图|圣何塞`)},
	{"GB", regexp.MustCompile(`(?i)🇬🇧|\buk\b|united kingdom|britain|london|英国|伦敦`)},
	{"DE", regexp.MustCompile(`(?i)🇩🇪|\bde\b|germany|frankfurt|berlin|德国|法兰克福`)},
	{"FR", regexp.MustCompile(`(?i)🇫🇷|\bfr\b|france|paris|法国|巴黎`)},
	{"NL", regexp.MustCompile(`(?i)🇳🇱|\bnl\b|netherlands|amsterdam|荷兰`)},
	{"CA", regexp.MustCompile(`(?i)🇨🇦|\bca\b|canada|toronto|vancouver|加拿大`)},
	{"AU", regexp.MustCompile(`(?i)🇦🇺|\bau\b|australia|sydney|澳大利亚|澳洲|悉尼`)},
	{"IN", regexp.MustCompile(`(?i)🇮🇳|\bin\b|india|mumbai|印度`)},
	{"TR", regexp.MustCompile(`(?i)🇹🇷|\btr\b|turkey|istanbul|土耳其`)},
	{"RU", regexp.MustCompile(`(?i)🇷🇺|\bru\b|russia|moscow|俄罗斯`)},
}

// Flag is the emoji flag of an ISO country code ("" if not two letters).
func Flag(code string) string {
	code = strings.ToUpper(code)
	if len(code) != 2 || code[0] < 'A' || code[0] > 'Z' || code[1] < 'A' || code[1] > 'Z' {
		return ""
	}
	return string([]rune{0x1F1E6 + rune(code[0]-'A'), 0x1F1E6 + rune(code[1]-'A')})
}

var flagRe = regexp.MustCompile("[\U0001F1E6-\U0001F1FF]{2}")

// HasFlag reports whether name already contains an emoji flag.
func HasFlag(name string) bool { return flagRe.MatchString(name) }
