package service

import (
	"context"
	"database/sql"
	"errors"
	"strconv"
	"strings"
	"time"

	"krss/backend/internal/repository"
)

// 少看约束服务：统一「不感兴趣 → 调整」的可撤销软降权入口，替代旧手动档位与自动强负传播。

const (
	recommendConstraintTTL = 30 * 24 * time.Hour
)

// RecommendConstraintMatcher 打分链消费的只读约束接口（窄接口，由仓储实现）。
type RecommendConstraintMatcher interface {
	ActiveSets(ctx context.Context, now time.Time) (map[string]map[string]string, error)
}

// ConstraintView 一条少看约束的对外视图。
type ConstraintView struct {
	ID        int64  `json:"id"`
	Dimension string `json:"dimension"`
	Value     string `json:"value"`
	Label     string `json:"label"`
	CreatedAt string `json:"createdAt"`
	ExpiresAt string `json:"expiresAt"`
}

// FeedbackOptions 「调整」弹窗数据：条目所属订阅 / 作者 / 全部受控标签 + 当前反馈状态。
type FeedbackOptions struct {
	EntryID       string        `json:"entryId"`
	Feed          *FeedOption   `json:"feed"`
	Author        *AuthorOption `json:"author"`
	Tags          []TagOption   `json:"tags"`
	NotInterested bool          `json:"notInterested"`
	MoreLike      bool          `json:"moreLike"`
}

// FeedOption 订阅选项。
type FeedOption struct {
	ID    string `json:"id"`
	Title string `json:"title"`
}

// AuthorOption 作者选项。
type AuthorOption struct {
	Key   string `json:"key"`
	Label string `json:"label"`
}

// TagOption 受控标签选项。
type TagOption struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	Slug string `json:"slug"`
}

// constraintTagResolver 标签解析窄接口（由仓储适配器实现）。
type constraintTagResolver interface {
	GetEntryTags(ctx context.Context, entryID int64) ([]repository.EntryTag, error)
	LookupTag(ctx context.Context, value string) (*repository.Tag, error)
}

// RecommendConstraintsService 少看约束读写服务。
type RecommendConstraintsService interface {
	List(ctx context.Context) ([]ConstraintView, error)
	Create(ctx context.Context, dimension, value, label string) (ConstraintView, error)
	Revoke(ctx context.Context, id int64) error
	FeedbackOptions(ctx context.Context, entryID int64) (*FeedbackOptions, error)
}

type recommendConstraintsService struct {
	repo    repository.RecommendConstraintRepository
	entries entryGetter
	feeds   feedGetter
	tags    constraintTagResolver
	now     func() time.Time
}

// NewRecommendConstraintsService 造少看约束服务；可选依赖为 nil 时对应能力降级。
func NewRecommendConstraintsService(repo repository.RecommendConstraintRepository, entries entryGetter, feeds feedGetter, tags constraintTagResolver) RecommendConstraintsService {
	return &recommendConstraintsService{repo: repo, entries: entries, feeds: feeds, tags: tags, now: time.Now}
}

func (s *recommendConstraintsService) List(ctx context.Context) ([]ConstraintView, error) {
	if s.repo == nil {
		return []ConstraintView{}, nil
	}
	items, err := s.repo.ListActive(ctx, s.now())
	if err != nil {
		return nil, err
	}
	out := make([]ConstraintView, 0, len(items))
	for _, c := range items {
		out = append(out, toConstraintView(c))
	}
	return out, nil
}

func (s *recommendConstraintsService) Create(ctx context.Context, dimension, value, label string) (ConstraintView, error) {
	if s.repo == nil {
		return ConstraintView{}, ErrInvalid
	}
	dimension = strings.TrimSpace(dimension)
	value = strings.TrimSpace(value)
	label = strings.TrimSpace(label)
	switch dimension {
	case "feed":
		id, err := strconv.ParseInt(value, 10, 64)
		if err != nil || id <= 0 {
			return ConstraintView{}, ErrInvalid
		}
		if s.feeds != nil {
			feed, ferr := s.feeds.GetByID(ctx, id)
			if ferr != nil {
				if errors.Is(ferr, sql.ErrNoRows) {
					return ConstraintView{}, ErrNotFound
				}
				return ConstraintView{}, ferr
			}
			if title := strings.TrimSpace(feed.Title); title != "" {
				label = title
			}
		}
		value = strconv.FormatInt(id, 10)
	case "author":
		key := repository.NormalizeAuthorKey(value)
		if key == "" {
			return ConstraintView{}, ErrInvalid
		}
		if label == "" {
			label = value
		}
		value = key
	case "tag":
		if s.tags == nil {
			return ConstraintView{}, ErrInvalid
		}
		tag, err := s.tags.LookupTag(ctx, value)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ConstraintView{}, ErrNotFound
			}
			return ConstraintView{}, err
		}
		if tag == nil || tag.Status == "archived" {
			return ConstraintView{}, ErrNotFound
		}
		value = strconv.FormatInt(tag.ID, 10)
		label = tag.Name
	default:
		return ConstraintView{}, ErrInvalid
	}
	saved, err := s.repo.Upsert(ctx, repository.RecommendConstraint{
		Dimension: dimension, Value: value, Label: label,
	}, s.now(), recommendConstraintTTL)
	if err != nil {
		return ConstraintView{}, err
	}
	return toConstraintView(saved), nil
}

func (s *recommendConstraintsService) Revoke(ctx context.Context, id int64) error {
	if s.repo == nil || id <= 0 {
		return ErrInvalid
	}
	if err := s.repo.Revoke(ctx, id, s.now()); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return err
	}
	return nil
}

func (s *recommendConstraintsService) FeedbackOptions(ctx context.Context, entryID int64) (*FeedbackOptions, error) {
	if s.entries == nil {
		return nil, ErrInvalid
	}
	entry, err := s.entries.GetByID(ctx, entryID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	opts := &FeedbackOptions{
		EntryID:       strconv.FormatInt(entry.ID, 10),
		NotInterested: entry.NotInterested,
		MoreLike:      entry.MoreLike,
		Tags:          []TagOption{},
	}
	if s.feeds != nil {
		if feed, ferr := s.feeds.GetByID(ctx, entry.FeedID); ferr == nil {
			opts.Feed = &FeedOption{ID: strconv.FormatInt(feed.ID, 10), Title: strings.TrimSpace(feed.Title)}
		}
	}
	authorLabel := ""
	if entry.Author != nil {
		authorLabel = strings.TrimSpace(*entry.Author)
	}
	authorKey := repository.NormalizeAuthorKey(authorLabel)
	// 无作者时 author 返回空壳 {key:"",label:""}（契约 §5）。
	opts.Author = &AuthorOption{Key: authorKey, Label: authorLabel}
	if s.tags != nil {
		if entryTags, terr := s.tags.GetEntryTags(ctx, entry.ID); terr == nil {
			// 按 confidence DESC, tag_id DESC（契约 §5）。
			sortEntryTags(entryTags)
			for _, t := range entryTags {
				if t.Tag.Status == "archived" {
					continue
				}
				opts.Tags = append(opts.Tags, TagOption{
					ID:   strconv.FormatInt(t.Tag.ID, 10),
					Name: t.Tag.Name,
					Slug: t.Tag.Slug,
				})
			}
		}
	}
	return opts, nil
}

func toConstraintView(c repository.RecommendConstraint) ConstraintView {
	return ConstraintView{
		ID: c.ID, Dimension: c.Dimension, Value: c.Value, Label: c.Label,
		CreatedAt: c.CreatedAt, ExpiresAt: c.ExpiresAt,
	}
}

func sortEntryTags(tags []repository.EntryTag) {
	for i := 1; i < len(tags); i++ {
		for j := i; j > 0 && (tags[j].Confidence > tags[j-1].Confidence ||
			(tags[j].Confidence == tags[j-1].Confidence && tags[j].Tag.ID > tags[j-1].Tag.ID)); j-- {
			tags[j], tags[j-1] = tags[j-1], tags[j]
		}
	}
}
