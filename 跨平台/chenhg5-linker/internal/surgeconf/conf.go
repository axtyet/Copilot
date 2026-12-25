// Package surgeconf tokenizes Surge configuration without interpreting secrets.
package surgeconf

import (
	"fmt"
	"strings"
	"unicode"
)

type Entry struct {
	Section, Key, Value string
	Line                int
}

// Fields splits comma-separated fields while preserving quoted commas.
func Fields(s string) ([]string, error) {
	var fields []string
	start := 0
	var quote byte
	for i := 0; i < len(s); i++ {
		c := s[i]
		if quote != 0 {
			if c == '\\' && i+1 < len(s) && (s[i+1] == quote || s[i+1] == '\\') {
				i++
				continue
			}
			if c == quote {
				quote = 0
			}
			continue
		}
		if c == '"' || c == '\'' {
			quote = c
		}
		if c == ',' {
			fields = append(fields, strings.TrimSpace(s[start:i]))
			start = i + 1
		}
	}
	if quote != 0 {
		return nil, fmt.Errorf("unclosed quoted value")
	}
	return append(fields, strings.TrimSpace(s[start:])), nil
}
func Value(s string) string {
	s = strings.TrimSpace(s)
	if len(s) > 1 && (s[0] == '"' || s[0] == '\'') && s[len(s)-1] == s[0] {
		q := s[0]
		s = s[1 : len(s)-1]
		s = strings.ReplaceAll(s, "\\"+string(q), string(q))
		s = strings.ReplaceAll(s, "\\\\", "\\")
	}
	return s
}
func uncomment(s string) string {
	var q byte
	for i := 0; i < len(s); i++ {
		c := s[i]
		if q != 0 {
			if c == '\\' && i+1 < len(s) {
				i++
				continue
			}
			if c == q {
				q = 0
			}
			continue
		}
		if c == '"' || c == '\'' {
			q = c
			continue
		}
		if (i == 0 || unicode.IsSpace(rune(s[i-1]))) && (c == '#' || c == ';' || (c == '/' && i+1 < len(s) && s[i+1] == '/')) {
			return strings.TrimSpace(s[:i])
		}
	}
	return strings.TrimSpace(s)
}

// Parse keeps rule lines intact: their commas and parentheses have meaning.
func Parse(text string) ([]Entry, error) {
	var out []Entry
	section := "proxy"
	for i, line := range strings.Split(strings.TrimPrefix(text, "\ufeff"), "\n") {
		line = uncomment(strings.TrimSpace(line))
		if line == "" {
			continue
		}
		if strings.HasPrefix(line, "[") {
			if !strings.HasSuffix(line, "]") {
				return nil, fmt.Errorf("line %d: invalid section", i+1)
			}
			section = strings.ToLower(strings.TrimSpace(line[1 : len(line)-1]))
			continue
		}
		key, value, ok := strings.Cut(line, "=")
		if section == "rule" {
			key = ""
			value = line
		} else if !ok && (section == "proxy" || section == "proxy group" || section == "general" || section == "host") {
			return nil, fmt.Errorf("line %d: expected name = value", i+1)
		}
		out = append(out, Entry{section, Value(key), strings.TrimSpace(value), i + 1})
	}
	return out, nil
}

// LooksLike identifies section headers or a Surge policy list, not URI lists.
func LooksLike(text string) bool {
	for _, line := range strings.Split(strings.TrimPrefix(text, "\ufeff"), "\n") {
		line = uncomment(strings.TrimSpace(line))
		if line == "" {
			continue
		}
		lower := strings.ToLower(line)
		if lower == "[proxy]" || lower == "[proxy group]" || lower == "[general]" || lower == "[rule]" || lower == "[host]" {
			return true
		}
		_, value, ok := strings.Cut(line, "=")
		if ok {
			typ, _, comma := strings.Cut(strings.TrimSpace(value), ",")
			switch strings.ToLower(typ) {
			case "ss", "vmess", "trojan", "http", "https", "socks5", "socks5-tls", "hysteria2", "tuic", "tuic-v5", "snell":
				if comma {
					return true
				}
			}
		}
	}
	return false
}
