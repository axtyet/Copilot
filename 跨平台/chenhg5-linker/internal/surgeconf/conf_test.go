package surgeconf

import "testing"

func TestQuotedValuesAndComments(t *testing.T) {
	text := "\ufeff[Proxy]\r\nDemo = http, example.invalid, 8080, password=\"fake,#; // value\" # comment\r\n[Proxy Group]\r\nRemote = select, policy-path=https://example.invalid/list#fragment // comment\r\n[URL Rewrite]\r\n^https://example.invalid/ - reject\r\n"
	entries, err := Parse(text)
	if err != nil || len(entries) != 3 || !LooksLike(text) {
		t.Fatal("sections, BOM or CRLF were not recognized")
	}
	fields, err := Fields(entries[0].Value)
	if err != nil || len(fields) != 4 || Value(fields[3][len("password="):]) != "fake,#; // value" {
		t.Fatal("quoted delimiters were treated as comments or fields")
	}
	if entries[1].Value != "select, policy-path=https://example.invalid/list#fragment" {
		t.Fatal("URL fragment was treated as a comment")
	}
	if _, err := Fields(`http, host, 80, password="unfinished`); err == nil {
		t.Fatal("unterminated quote accepted")
	}
}
