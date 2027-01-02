package service

import (
	"strings"
	"testing"

	"krss/backend/internal/service/ai"
)

func TestBuildDecisionQuestionsWithTagCatalog(t *testing.T) {
	tags := []DecisionTagOption{
		{Name: "AI 编程", Description: "AI 辅助软件开发"},
		{Name: "开源"},
	}
	questions := buildDecisionTypeSafeQuestionsWithCatalog("想看：AI 编程\n不想看：明星八卦", []string{"AI 编程", "开源"}, tags)
	tagQ, ok := questions["tag"]
	if !ok {
		t.Fatal("有标签池时应追加 tag choice")
	}
	if tagQ.Type != "choice" {
		t.Fatalf("tag question type = %s", tagQ.Type)
	}
	criteria, ok := tagQ.Criteria.(map[string]string)
	if !ok {
		t.Fatalf("tag choice criteria 类型 = %T", tagQ.Criteria)
	}
	if got := criteria["g0"]; got != "AI 编程：AI 辅助软件开发" {
		t.Fatalf("g0 criteria = %q", got)
	}
	if _, exists := criteria["none"]; !exists {
		t.Fatal("tag choice 应包含 none")
	}
	if !strings.Contains(tagQ.Instructions, "不要创造新标签") {
		t.Fatalf("instructions 缺少禁止造词约束: %s", tagQ.Instructions)
	}

	without := buildDecisionTypeSafeQuestionsWithCatalog("想看：AI", nil, nil)
	if _, exists := without["tag"]; exists {
		t.Fatal("无标签池时不应追加 tag choice")
	}
}

func TestParseTagChoice(t *testing.T) {
	tags := []DecisionTagOption{{Name: "AI 编程"}, {Name: "开源"}}
	cases := []struct {
		choice string
		want   string
	}{
		{"g0", "AI 编程"},
		{"g1", "开源"},
		{"none", ""},
		{"", ""},
		{"g2", ""},
		{"x1", ""},
		{"g-1", ""},
	}
	for _, tc := range cases {
		if got := parseTagChoice(tags, tc.choice); got != tc.want {
			t.Errorf("parseTagChoice(%q) = %q, want %q", tc.choice, got, tc.want)
		}
	}
}

func TestComposeReadingDecisionWithCatalog(t *testing.T) {
	tags := []DecisionTagOption{{Name: "AI 编程"}, {Name: "开源"}}
	high, low := 3.0, 0.0
	answers := map[string]ai.SystemOneAnswer{
		"want":  {Score: &high},
		"skip":  {Score: &low},
		"topic": {Choice: "t0"},
		"tag":   {Choice: "g1"},
	}
	got := composeReadingDecisionWithCatalog(answers, "m", []string{"AI 编程", "开源"}, tags)
	if got.Tag != "开源" {
		t.Fatalf("Tag = %q, want 开源", got.Tag)
	}
	if got.Topic != "AI 编程" {
		t.Fatalf("Topic = %q, want AI 编程", got.Topic)
	}
	// 模型返回池外 key 时不能造标签。
	answers["tag"] = ai.SystemOneAnswer{Choice: "自己编的标签"}
	if out := composeReadingDecisionWithCatalog(answers, "m", []string{"AI 编程", "开源"}, tags); out.Tag != "" {
		t.Fatalf("越界 tag choice 不应产出标签，got %q", out.Tag)
	}
}
