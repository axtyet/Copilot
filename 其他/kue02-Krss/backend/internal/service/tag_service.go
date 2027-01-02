package service

import (
	"context"
	"fmt"
	"math"
	"strings"
	"unicode"

	"krss/backend/internal/repository"
)

// 受控标签库（Syntopica 最小子集）：L1 精确归一 + 泛词黑名单 + candidate 满 3 条自动转 active。
// Jev 只能从受控候选池选标签，因此这里拒绝自由长句与泛词，空结果是合法结果。
const (
	tagTypeTopic  = "topic"
	tagTypeEntity = "entity"
	tagTypeFormat = "format"

	tagStatusCandidate = "candidate"
	tagStatusActive    = "active"
	tagStatusArchived  = "archived"

	tagPrefFocus  = "focus"
	tagPrefLess   = "less"
	tagPrefMore   = "more"
	tagPrefIgnore = "ignore"
)

var errInvalidTag = fmt.Errorf("%w: invalid tag", ErrInvalid)

// genericTagBlacklist 泛词黑名单：没有区分度的栏目词 / 体裁词，禁止进入标签库。
var genericTagBlacklist = map[string]bool{
	"新闻": true, "资讯": true, "论坛": true, "要闻": true, "快讯": true,
	"文章": true, "内容": true, "观点": true, "评论": true, "技术": true,
	"发展": true, "分享": true, "推荐": true, "热门": true, "最新": true,
	"news": true, "article": true, "articles": true, "content": true,
	"tech": true, "technology": true, "opinion": true, "comment": true,
	"forum": true, "update": true, "updates": true, "share": true,
}

// TagPatch 更新标签时可改字段；nil = 不改。
type TagPatch struct {
	Name        *string
	Type        *string
	Description *string
	Preference  *string
	Status      *string
	Aliases     []string
}

// TagService 受控标签库业务：归一化、候选池、打标、合并与偏好。
type TagService interface {
	ListTags(ctx context.Context, includeCandidates bool) ([]repository.Tag, error)
	CreateTag(ctx context.Context, name, typ, description string) (repository.Tag, error)
	UpdateTag(ctx context.Context, id int64, patch TagPatch) (repository.Tag, error)
	DeleteTag(ctx context.Context, id int64) error
	MergeTags(ctx context.Context, sourceID, targetID int64) error
	// AssignCandidate 把 Jev 给出的标签名按 L1 归一并挂到条目；命中黑名单 / 空值返回 (nil, nil)。
	// 已归档标签沿 merged_into 落到目标；新标签从 candidate 起步，ref_count>=3 自动 active。
	AssignCandidate(ctx context.Context, entryID int64, name, typ, source string, confidence float64) (*repository.Tag, error)
	GetEntryTags(ctx context.Context, entryID int64) ([]repository.EntryTag, error)
	SetEntryTags(ctx context.Context, entryID int64, tagIDs []int64) ([]repository.EntryTag, error)
	// ListTagEntries 标签下条目分页（按发布时间倒序）与总数。
	ListTagEntries(ctx context.Context, tagID int64, limit, offset int) ([]int64, int, error)
}

type tagService struct {
	repo repository.TagRepository
}

func NewTagService(repo repository.TagRepository) TagService {
	return &tagService{repo: repo}
}

func (s *tagService) ListTags(ctx context.Context, includeCandidates bool) ([]repository.Tag, error) {
	return s.repo.ListTags(ctx, includeCandidates)
}

func (s *tagService) CreateTag(ctx context.Context, name, typ, description string) (repository.Tag, error) {
	name = strings.TrimSpace(name)
	slug := NormalizeTagKey(name)
	if name == "" || slug == "" || len([]rune(name)) > 60 {
		return repository.Tag{}, errInvalidTag
	}
	if genericTagBlacklist[slug] || genericTagBlacklist[strings.ToLower(name)] {
		return repository.Tag{}, errInvalidTag
	}
	typ = normalizeTagType(typ)
	if typ == "" {
		return repository.Tag{}, errInvalidTag
	}
	if existing, err := s.repo.FindTagBySlugOrAlias(ctx, []string{slug}); err != nil {
		return repository.Tag{}, err
	} else if existing != nil {
		return repository.Tag{}, fmt.Errorf("%w: tag already exists", errInvalidTag)
	}
	return s.repo.CreateTag(ctx, repository.Tag{
		Name:        name,
		Slug:        slug,
		Type:        typ,
		Aliases:     []string{},
		Description: strings.TrimSpace(description),
		Status:      tagStatusCandidate,
	})
}

func (s *tagService) UpdateTag(ctx context.Context, id int64, patch TagPatch) (repository.Tag, error) {
	tag, err := s.repo.GetTag(ctx, id)
	if err != nil {
		return repository.Tag{}, err
	}
	if patch.Name != nil {
		name := strings.TrimSpace(*patch.Name)
		newSlug := NormalizeTagKey(name)
		if name == "" || len([]rune(name)) > 60 || newSlug == "" || genericTagBlacklist[newSlug] {
			return repository.Tag{}, errInvalidTag
		}
		if tag.Status != tagStatusArchived && newSlug != tag.Slug {
			existing, findErr := s.repo.FindTagBySlugOrAlias(ctx, []string{newSlug})
			if findErr != nil {
				return repository.Tag{}, findErr
			}
			if existing != nil && existing.ID != tag.ID {
				return repository.Tag{}, errInvalidTag
			}
			oldSlug := tag.Slug
			tag.Slug = newSlug
			if oldSlug != "" && !containsString(tag.Aliases, oldSlug) {
				tag.Aliases = append(tag.Aliases, oldSlug)
				if len(tag.Aliases) > 16 {
					tag.Aliases = tag.Aliases[:16]
				}
			}
		}
		tag.Name = name
	}
	if patch.Type != nil {
		typ := normalizeTagType(*patch.Type)
		if typ == "" {
			return repository.Tag{}, errInvalidTag
		}
		tag.Type = typ
	}
	if patch.Description != nil {
		desc := strings.TrimSpace(*patch.Description)
		if len([]rune(desc)) > 240 {
			return repository.Tag{}, errInvalidTag
		}
		tag.Description = desc
	}
	if patch.Preference != nil {
		pref := strings.TrimSpace(*patch.Preference)
		if pref != "" && pref != tagPrefFocus && pref != tagPrefLess && pref != tagPrefMore && pref != tagPrefIgnore {
			return repository.Tag{}, errInvalidTag
		}
		tag.Preference = pref
	}
	if patch.Status != nil {
		status := strings.TrimSpace(*patch.Status)
		if status != tagStatusCandidate && status != tagStatusActive && status != tagStatusArchived {
			return repository.Tag{}, errInvalidTag
		}
		tag.Status = status
	}
	if patch.Aliases != nil {
		aliases := make([]string, 0, len(patch.Aliases))
		seen := map[string]bool{tag.Slug: true}
		for _, raw := range patch.Aliases {
			key := NormalizeTagKey(raw)
			if key == "" || seen[key] || genericTagBlacklist[key] || len([]rune(key)) > 60 {
				continue
			}
			seen[key] = true
			aliases = append(aliases, key)
			if len(aliases) >= 12 {
				break
			}
		}
		tag.Aliases = aliases
	}
	if err := s.repo.UpdateTag(ctx, tag); err != nil {
		return repository.Tag{}, err
	}
	return s.repo.GetTag(ctx, id)
}

func (s *tagService) DeleteTag(ctx context.Context, id int64) error {
	return s.repo.DeleteTag(ctx, id)
}

func (s *tagService) MergeTags(ctx context.Context, sourceID, targetID int64) error {
	if sourceID == targetID {
		return errInvalidTag
	}
	source, err := s.repo.GetTag(ctx, sourceID)
	if err != nil {
		return err
	}
	target, err := s.repo.GetTag(ctx, targetID)
	if err != nil {
		return err
	}
	if source.Status == tagStatusArchived || target.Status == tagStatusArchived {
		return errInvalidTag
	}
	if err := s.repo.MergeTag(ctx, sourceID, targetID); err != nil {
		return err
	}
	// 把源标签的名称 / 别名并入目标别名，后续同义候选直接归到目标。
	aliases := append([]string{}, target.Aliases...)
	seen := map[string]bool{target.Slug: true}
	for _, a := range aliases {
		seen[a] = true
	}
	for _, raw := range append([]string{source.Name, source.Slug}, source.Aliases...) {
		key := NormalizeTagKey(raw)
		if key == "" || seen[key] {
			continue
		}
		seen[key] = true
		aliases = append(aliases, key)
	}
	if len(aliases) > 16 {
		aliases = aliases[:16]
	}
	target.Aliases = aliases
	return s.repo.UpdateTag(ctx, target)
}

func (s *tagService) AssignCandidate(ctx context.Context, entryID int64, name, typ, source string, confidence float64) (*repository.Tag, error) {
	if entryID <= 0 || source == "" {
		source = "jev"
	}
	if math.IsNaN(confidence) || confidence < 0 {
		confidence = 0
	} else if confidence > 1 {
		confidence = 1
	}
	key := NormalizeTagKey(name)
	if key == "" || genericTagBlacklist[key] {
		return nil, nil
	}
	typ = normalizeTagType(typ)
	if typ == "" {
		typ = tagTypeTopic
	}
	tag, err := s.repo.FindTagBySlugOrAlias(ctx, []string{key})
	if err != nil {
		return nil, err
	}
	if tag == nil {
		// 新标签从 candidate 起步；先挂条目再计数，达到 3 条自动转 active。
		created, createErr := s.repo.CreateTag(ctx, repository.Tag{
			Name:    strings.TrimSpace(name),
			Slug:    key,
			Type:    typ,
			Aliases: []string{},
			Status:  tagStatusCandidate,
		})
		if createErr != nil {
			// 并发创建撞 UNIQUE(slug)：重查一次。
			existing, findErr := s.repo.FindTagBySlugOrAlias(ctx, []string{key})
			if findErr != nil || existing == nil {
				return nil, createErr
			}
			created = *existing
		}
		tag = &created
	}
	if tag.Status == tagStatusArchived {
		if tag.MergedInto == nil {
			return nil, nil
		}
		merged, getErr := s.repo.GetTag(ctx, *tag.MergedInto)
		if getErr != nil || merged.Status == tagStatusArchived {
			return nil, getErr
		}
		tag = &merged
	}
	updated, err := s.repo.AttachEntryTag(ctx, entryID, tag.ID, source, confidence)
	if err != nil {
		return nil, err
	}
	return &updated, nil
}

func (s *tagService) GetEntryTags(ctx context.Context, entryID int64) ([]repository.EntryTag, error) {
	byEntry, err := s.repo.ListEntryTags(ctx, []int64{entryID})
	if err != nil {
		return nil, err
	}
	tags := byEntry[entryID]
	if tags == nil {
		tags = []repository.EntryTag{}
	}
	return tags, nil
}

func (s *tagService) SetEntryTags(ctx context.Context, entryID int64, tagIDs []int64) ([]repository.EntryTag, error) {
	if err := s.repo.SetEntryTags(ctx, entryID, tagIDs, "manual"); err != nil {
		return nil, err
	}
	return s.GetEntryTags(ctx, entryID)
}

func (s *tagService) ListTagEntries(ctx context.Context, tagID int64, limit, offset int) ([]int64, int, error) {
	if _, err := s.repo.GetTag(ctx, tagID); err != nil {
		return nil, 0, err
	}
	return s.repo.ListEntryIDsByTag(ctx, tagID, limit, offset)
}

// NormalizeTagKey L1 精确归一：小写、只保留字母数字与汉字，去掉空白与标点。
func NormalizeTagKey(raw string) string {
	raw = strings.TrimSpace(strings.ToLower(raw))
	var b strings.Builder
	for _, r := range raw {
		if unicode.IsLetter(r) || unicode.IsNumber(r) {
			b.WriteRune(r)
		}
	}
	return b.String()
}

func normalizeTagType(typ string) string {
	switch strings.TrimSpace(strings.ToLower(typ)) {
	case tagTypeTopic:
		return tagTypeTopic
	case tagTypeEntity:
		return tagTypeEntity
	case tagTypeFormat:
		return tagTypeFormat
	default:
		return ""
	}
}

// compile check: *tagService implements tagCandidateSink
var _ tagCandidateSink = (*tagService)(nil)
