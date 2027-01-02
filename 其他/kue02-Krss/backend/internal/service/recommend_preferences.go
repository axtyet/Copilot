package service

import (
	"context"
	"encoding/json"
	"fmt"
	"strconv"
	"strings"

	"krss/backend/internal/repository"
)

const (
	recommendPrefsKey           = "recommend.preferences"
	recommendDefaultDailySource = 5
	recommendMinDailySource     = 1
	recommendMaxDailySource     = 50
	recommendSessionStableMinutes = 30

	// 探索程度预设（只控制探索配比槽，不改打分公式）。
	ExplorationLevelLess     = "less"
	ExplorationLevelStandard = "standard"
	ExplorationLevelMore     = "more"
)

var errInvalidRecommendPreferences = fmt.Errorf("%w: recommend preferences", ErrInvalid)

// RecommendPreferences 推荐视图设置。
//
// 说明：topicLevels / feedLevels / authorLevels / dailySourceCap / explorationEnabled /
// newSourceEnabled / revisitEnabled / sessionStableMinutes 仅为老库 JSON 兼容读写保留，
// 打分链不再消费手动档位（契约 §3）。新的可配置项只有 explorationLevel（探索程度预设）。
type RecommendPreferences struct {
	TopicLevels         map[string]string `json:"topicLevels"`
	FeedLevels          map[string]string `json:"feedLevels"`
	AuthorLevels        map[string]string `json:"authorLevels"`
	DailySourceCap      int               `json:"dailySourceCap"`
	ExplorationEnabled  bool              `json:"explorationEnabled"`
	NewSourceEnabled    bool              `json:"newSourceEnabled"`
	RevisitEnabled      bool              `json:"revisitEnabled"`
	SessionStableMinute int               `json:"sessionStableMinutes"`
	// ExplorationLevel 探索程度预设：less / standard / more，只调整兴趣配比槽。
	ExplorationLevel string `json:"explorationLevel"`
}

func defaultRecommendPreferences() *RecommendPreferences {
	return &RecommendPreferences{
		TopicLevels:         map[string]string{},
		FeedLevels:          map[string]string{},
		AuthorLevels:        map[string]string{},
		DailySourceCap:      recommendDefaultDailySource,
		ExplorationEnabled:  true,
		NewSourceEnabled:    true,
		RevisitEnabled:      true,
		SessionStableMinute: recommendSessionStableMinutes,
		ExplorationLevel:    ExplorationLevelStandard,
	}
}

func normalizeExplorationLevel(in string) string {
	switch strings.ToLower(strings.TrimSpace(in)) {
	case ExplorationLevelLess, ExplorationLevelMore:
		return strings.ToLower(strings.TrimSpace(in))
	default:
		return ExplorationLevelStandard
	}
}

func (s *settingsService) GetRecommendPreferences(ctx context.Context) (*RecommendPreferences, error) {
	defaults := defaultRecommendPreferences()
	item, err := s.repo.Get(ctx, recommendPrefsKey)
	if err != nil {
		return nil, err
	}
	if item == nil || strings.TrimSpace(item.Value) == "" {
		return defaults, nil
	}
	stored := *defaults
	if err := json.Unmarshal([]byte(item.Value), &stored); err != nil {
		return defaults, nil
	}
	out, err := sanitizeRecommendPreferences(&stored)
	if err != nil {
		return defaults, nil
	}
	return out, nil
}

func (s *settingsService) SetRecommendPreferences(ctx context.Context, prefs *RecommendPreferences) error {
	if prefs == nil {
		return errInvalidRecommendPreferences
	}
	clean, err := sanitizeRecommendPreferences(prefs)
	if err != nil {
		return err
	}
	raw, err := json.Marshal(clean)
	if err != nil {
		return err
	}
	return s.repo.Set(ctx, recommendPrefsKey, string(raw))
}

func sanitizeRecommendPreferences(in *RecommendPreferences) (*RecommendPreferences, error) {
	out := defaultRecommendPreferences()
	if in == nil {
		return out, nil
	}
	// 手动档位字段仅做兼容读写，打分链不再消费；这里仍裁掉非法值以保持存储干净。
	topics := make(map[string]string)
	for rawTopic, rawLevel := range in.TopicLevels {
		topic := strings.TrimSpace(rawTopic)
		if topic == "" || len([]rune(topic)) > 80 {
			continue
		}
		topics[topic] = strings.ToLower(strings.TrimSpace(rawLevel))
	}
	out.TopicLevels = topics

	feeds := make(map[string]string)
	for rawFeed, rawLevel := range in.FeedLevels {
		id, err := strconv.ParseInt(strings.TrimSpace(rawFeed), 10, 64)
		if err != nil || id <= 0 {
			continue
		}
		feeds[strconv.FormatInt(id, 10)] = strings.ToLower(strings.TrimSpace(rawLevel))
	}
	out.FeedLevels = feeds

	authors := make(map[string]string)
	for rawAuthor, rawLevel := range in.AuthorLevels {
		author := repository.NormalizeAuthorKey(rawAuthor)
		if author == "" || len([]rune(author)) > 80 {
			continue
		}
		authors[author] = strings.ToLower(strings.TrimSpace(rawLevel))
	}
	out.AuthorLevels = authors

	if in.DailySourceCap == 0 {
		out.DailySourceCap = recommendDefaultDailySource
	} else if in.DailySourceCap < recommendMinDailySource || in.DailySourceCap > recommendMaxDailySource {
		return nil, errInvalidRecommendPreferences
	} else {
		out.DailySourceCap = in.DailySourceCap
	}
	out.ExplorationEnabled = in.ExplorationEnabled
	out.NewSourceEnabled = in.NewSourceEnabled
	out.RevisitEnabled = in.RevisitEnabled
	if in.SessionStableMinute == 0 {
		out.SessionStableMinute = recommendSessionStableMinutes
	} else if in.SessionStableMinute < 1 || in.SessionStableMinute > 240 {
		return nil, errInvalidRecommendPreferences
	} else {
		out.SessionStableMinute = in.SessionStableMinute
	}
	out.ExplorationLevel = normalizeExplorationLevel(in.ExplorationLevel)
	return out, nil
}
