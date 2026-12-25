package service

import (
	"testing"

	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
)

// 阈值边界：值得读 = want≥0.5 且 skipProb<0.5；折叠 = skipProb≥0.7 或 want<0.25。
func TestDecisionThresholds(t *testing.T) {
	require.True(t, IsWorthReading(0.5, 0.49))
	require.True(t, IsWorthReading(0.9, 0.1))
	require.False(t, IsWorthReading(0.49, 0.4), "want 不足 0.5 不算值得读")
	require.False(t, IsWorthReading(0.5, 0.5), "skipProb 不低于 0.5 不算值得读")

	require.True(t, IsFolded(0.3, 0.7), "skipProb≥0.7 折叠")
	require.True(t, IsFolded(0.24, 0.3), "want<0.25 折叠")
	require.True(t, IsFolded(0.1, 0.8), "双条件命中折叠")
	require.False(t, IsFolded(0.3, 0.5), "普通区间不折叠")
	require.False(t, IsFolded(0.25, 0.5), "want=0.25 边界不折叠")
}

// 概率加权：4 档 probabilities，want = Σ p_i·i/(n-1)。
func TestDecisionWantFromAnswer_Probabilities(t *testing.T) {
	ans := ai.SystemOneAnswer{
		Probabilities: map[string]float64{"0": 0.1, "1": 0.2, "2": 0.3, "3": 0.4},
	}
	// (0.2·1 + 0.3·2 + 0.4·3)/3 = 2.0/3
	require.InDelta(t, 2.0/3, wantFromAnswer(ans), 1e-9)
}

// 有 score + legend 时按档位归一：score/(n-1)，n 取 legend 档位数。
func TestDecisionWantFromAnswer_ScoreLegend(t *testing.T) {
	score := 3.0
	ans := ai.SystemOneAnswer{
		Score:  &score,
		Legend: map[string]any{"0": "a", "1": "b", "2": "c", "3": "d"},
	}
	require.InDelta(t, 1.0, wantFromAnswer(ans), 1e-9)
}

// 兜底：取不到 probabilities / legend 时按 score/(n-1)，n 缺省 4。
func TestDecisionWantFromAnswer_ScoreFallback(t *testing.T) {
	score := 2.0
	ans := ai.SystemOneAnswer{Score: &score}
	require.InDelta(t, 2.0/3, wantFromAnswer(ans), 1e-9)

	// 空答案 want=0。
	require.Zero(t, wantFromAnswer(ai.SystemOneAnswer{}))
}

// composeReadingDecision 归一：want / skipProb / confidence（取有值的那个）/ model。
func TestComposeReadingDecision(t *testing.T) {
	conf := 0.85
	answers := map[string]ai.SystemOneAnswer{
		"want": {Probabilities: map[string]float64{"3": 1.0}, Confidence: &conf},
		"skip": {Noul: float64Ptr(0.2)},
	}
	score := composeReadingDecision(answers, "jev-latest", nil)
	require.InDelta(t, 1.0, score.Want, 1e-9)
	require.InDelta(t, 0.2, score.SkipProb, 1e-9)
	require.InDelta(t, 0.85, score.Confidence, 1e-9)
	require.Equal(t, "jev-latest", score.Model)

	// confidence 优先 want，其次 skip；都缺省 0。
	skipConf := 0.6
	answers2 := map[string]ai.SystemOneAnswer{
		"want": {Score: float64Ptr(1)},
		"skip": {Noul: float64Ptr(0.4), Confidence: &skipConf},
	}
	score2 := composeReadingDecision(answers2, "m", nil)
	require.InDelta(t, 0.6, score2.Confidence, 1e-9)
}

// 画像 hash：自动画像 learned 文本 trim 后的 SHA-256 前 16 位；同画像稳定，改内容即变。
func TestHashReadingProfile(t *testing.T) {
	a := &ReadingProfile{Learned: "  想看：\n- 编程  "}
	b := &ReadingProfile{Learned: "想看：\n- 编程"}
	require.Equal(t, HashReadingProfile(a), HashReadingProfile(b), "trim 后同一画像 hash 一致")

	c := &ReadingProfile{Learned: "想看：\n- 交易"}
	require.NotEqual(t, HashReadingProfile(a), HashReadingProfile(c), "画像不同 hash 不同")

	hash := HashReadingProfile(a)
	require.Len(t, hash, 16, "hash 取前 16 位 hex")
}

func float64Ptr(v float64) *float64 { return &v }
