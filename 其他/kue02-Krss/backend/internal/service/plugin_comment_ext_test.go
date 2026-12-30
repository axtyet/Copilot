package service_test

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// commentTestPlugin 假评论插件：按用例返回分页 / 错误 / 延迟 / panic，并记录收到的请求。
type commentTestPlugin struct {
	id       string
	builtin  bool
	perm     []string
	hosts    []string
	sorts    []string
	provider string
	label    string

	page  plugin.CommentPage
	err   error
	delay time.Duration
	panic bool

	gotList    *plugin.CommentListRequest
	gotReplies *plugin.CommentRepliesRequest
}

func (p *commentTestPlugin) Meta() plugin.Meta {
	return plugin.Meta{ID: p.id, Name: p.id, Builtin: p.builtin, Permissions: p.perm}
}
func (p *commentTestPlugin) Actions() []plugin.Action                   { return nil }
func (p *commentTestPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *commentTestPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *commentTestPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

func (p *commentTestPlugin) CommentProviders() []plugin.CommentProviderInfo {
	return []plugin.CommentProviderInfo{{ID: p.provider, Label: p.label, Hosts: p.hosts, Sorts: p.sorts}}
}

func (p *commentTestPlugin) ListComments(_ context.Context, req plugin.CommentListRequest) (plugin.CommentPage, error) {
	if p.gotList != nil {
		*p.gotList = req
	}
	return p.commentCall()
}

func (p *commentTestPlugin) ListCommentReplies(_ context.Context, req plugin.CommentRepliesRequest) (plugin.CommentPage, error) {
	if p.gotReplies != nil {
		*p.gotReplies = req
	}
	return p.commentCall()
}

func (p *commentTestPlugin) commentCall() (plugin.CommentPage, error) {
	if p.panic {
		panic("boom")
	}
	if p.delay > 0 {
		time.Sleep(p.delay)
	}
	return p.page, p.err
}

type fakeEntryReader struct {
	entry model.Entry
	err   error
}

func (f *fakeEntryReader) GetByID(_ context.Context, _ int64) (model.Entry, error) {
	if f.err != nil {
		return model.Entry{}, f.err
	}
	return f.entry, nil
}

func newCommentService(t *testing.T, reader service.InvokeEntryReader, plugins ...plugin.Plugin) service.PluginService {
	t.Helper()
	reg := plugin.NewRegistry()
	for _, p := range plugins {
		require.NoError(t, reg.Register(p))
	}
	return service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(), service.WithInvokeRepos(reader, nil, nil))
}

func testEntry() model.Entry {
	title := "一条测试条目"
	url := "https://www.bilibili.com/video/BV1x"
	return model.Entry{ID: 1, FeedID: 2, Title: &title, URL: &url}
}

func TestEntryComments_未命中可用来源(t *testing.T) {
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()})
	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.NoError(t, err)
	require.False(t, res.Available)
	require.Empty(t, res.Items)
	require.Nil(t, res.Error)
	require.Nil(t, res.Provider)
	require.Empty(t, res.Sorts)
}

func TestEntryComments_主机不匹配不可用(t *testing.T) {
	p := &commentTestPlugin{id: "p", builtin: true, hosts: []string{"zhihu.com"}}
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)
	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.NoError(t, err)
	require.False(t, res.Available)
}

func TestEntryComments_成功往返(t *testing.T) {
	p := &commentTestPlugin{
		id: "p", builtin: true, provider: "bilibili", label: "B 站评论",
		hosts: []string{"bilibili.com"}, sorts: []string{"hot", "new"},
		page: plugin.CommentPage{
			Items: []plugin.CommentItem{{ID: "c1", Author: plugin.CommentAuthor{Name: "u"}, Content: "hi"}},
			Total: 12, NextCursor: "cur", HasMore: true, Sort: "hot",
		},
	}
	var got plugin.CommentListRequest
	p.gotList = &got
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)

	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{Sort: "new", Cursor: "cur"})
	require.NoError(t, err)
	require.True(t, res.Available)
	require.NotNil(t, res.Provider)
	require.Equal(t, "p", res.Provider.PluginID)
	require.Equal(t, "bilibili", res.Provider.ID)
	require.Equal(t, "B 站评论", res.Provider.Label)
	require.Equal(t, []string{"hot", "new"}, res.Sorts)
	require.Len(t, res.Items, 1)
	require.Equal(t, 12, res.Total)
	require.Equal(t, "cur", res.NextCursor)
	require.True(t, res.HasMore)
	require.Equal(t, "hot", res.Sort)
	require.Nil(t, res.Error)
	// 目标上下文透传。
	require.Equal(t, "https://www.bilibili.com/video/BV1x", got.Target.URL)
	require.Equal(t, "1", got.Target.EntryID)
	require.Equal(t, "2", got.Target.FeedID)
}

func TestEntryComments_排序回落(t *testing.T) {
	cases := []struct {
		name     string
		reqSort  string
		allowed  []string
		wantSort string
	}{
		{"空排序回落首个", "", []string{"new", "hot"}, "new"},
		{"非法排序回落首个", "random", []string{"new", "hot"}, "new"},
		{"合法排序透传", "hot", []string{"new", "hot"}, "hot"},
		{"未声明排序回落 hot", "new", nil, "hot"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			p := &commentTestPlugin{
				id: "p", builtin: true, hosts: []string{"bilibili.com"}, sorts: tc.allowed,
				page: plugin.CommentPage{Items: []plugin.CommentItem{{ID: "c1"}}},
			}
			svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)
			res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{Sort: tc.reqSort})
			require.NoError(t, err)
			require.Equal(t, tc.wantSort, res.Sort)
		})
	}
}

func TestEntryComments_分页透传与负总数归零(t *testing.T) {
	p := &commentTestPlugin{
		id: "p", builtin: true, hosts: []string{"bilibili.com"},
		page: plugin.CommentPage{Items: []plugin.CommentItem{{ID: "c1"}}, Total: -3, NextCursor: "", HasMore: false},
	}
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)
	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.NoError(t, err)
	require.Equal(t, 0, res.Total)
	require.False(t, res.HasMore)
	require.Empty(t, res.NextCursor)
}

func TestEntryComments_插件错误归类(t *testing.T) {
	// 插件回 *CommentError：kind / retryable 保留，available:true，Go error 为 nil。
	p := &commentTestPlugin{
		id: "p", builtin: true, provider: "bilibili", hosts: []string{"bilibili.com"},
		err: plugin.NewCommentError(plugin.CommentErrorAuth, "未登录", false),
	}
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)
	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.NoError(t, err)
	require.True(t, res.Available)
	require.NotNil(t, res.Error)
	require.Equal(t, plugin.CommentErrorAuth, res.Error.Kind)
	require.Equal(t, "未登录", res.Error.Message)
	require.False(t, res.Error.Retryable)
	require.Empty(t, res.Items)
	// 错误结果同样带 provider 与 sorts。
	require.NotNil(t, res.Provider)
	require.Equal(t, "p", res.Provider.PluginID)
	require.Equal(t, "bilibili", res.Provider.ID)
	require.Equal(t, []string{"hot", "new"}, res.Sorts)
}

func TestEntryComments_普通错误归unknown(t *testing.T) {
	p := &commentTestPlugin{
		id: "p", builtin: true, hosts: []string{"bilibili.com"},
		err: errors.New("boom"),
	}
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)
	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.NoError(t, err)
	require.NotNil(t, res.Error)
	require.Equal(t, plugin.CommentErrorUnknown, res.Error.Kind)
}

func TestEntryComments_panic隔离(t *testing.T) {
	p := &commentTestPlugin{id: "p", builtin: true, hosts: []string{"bilibili.com"}, panic: true}
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)
	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.NoError(t, err)
	require.True(t, res.Available)
	require.NotNil(t, res.Error)
	require.Equal(t, plugin.CommentErrorUnknown, res.Error.Kind)
	require.Contains(t, res.Error.Message, "boom")
	// 来源未声明 sorts 时宿主回落 ["hot","new"]。
	require.Equal(t, []string{"hot", "new"}, res.Sorts)
}

func TestEntryComments_清洗截断与URL白名单(t *testing.T) {
	long := strings.Repeat("字", 5100)
	items := make([]plugin.CommentItem, 51)
	for i := range items {
		items[i] = plugin.CommentItem{
			ID:      "c" + string(rune(i)),
			Content: long,
			Author: plugin.CommentAuthor{
				Name:       "u",
				AvatarURL:  "javascript:alert(1)",
				ProfileURL: "https://example.com/u",
			},
		}
	}
	p := &commentTestPlugin{id: "p", builtin: true, hosts: []string{"bilibili.com"}, page: plugin.CommentPage{Items: items}}
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)

	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.NoError(t, err)
	require.Len(t, res.Items, 50)
	for _, it := range res.Items {
		require.LessOrEqual(t, len([]rune(it.Content)), 5001)
		require.Empty(t, it.Author.AvatarURL, "javascript: 协议必须清空")
		require.Equal(t, "https://example.com/u", it.Author.ProfileURL)
	}
}

func TestEntryComments_条目不存在回404(t *testing.T) {
	p := &commentTestPlugin{id: "p", builtin: true, hosts: []string{"bilibili.com"}}
	svc := newCommentService(t, &fakeEntryReader{err: service.ErrNotFound}, p)
	_, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.ErrorIs(t, err, service.ErrNotFound)
}

func TestEntryComments_未授权不可用(t *testing.T) {
	// 非内置 + 未挂授权仓储：effective = 声明；声明里没有 comments.provider ⇒ 不放行。
	p := &commentTestPlugin{id: "p", builtin: false, perm: []string{}, hosts: []string{"bilibili.com"}}
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)
	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.NoError(t, err)
	require.False(t, res.Available)
}

func TestEntryComments_禁用插件不可用(t *testing.T) {
	p := &commentTestPlugin{id: "p", builtin: true, hosts: []string{"bilibili.com"}}
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(p))
	require.True(t, reg.SetEnabled("p", false))
	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(), service.WithInvokeRepos(&fakeEntryReader{entry: testEntry()}, nil, nil))
	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.NoError(t, err)
	require.False(t, res.Available)
}

func TestEntryComments_多provider按pluginID首个命中(t *testing.T) {
	a := &commentTestPlugin{id: "a", builtin: true, provider: "src-a", hosts: []string{"bilibili.com"}}
	b := &commentTestPlugin{id: "b", builtin: true, provider: "src-b", hosts: []string{"bilibili.com"}}
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, a, b)

	res, err := svc.EntryComments(context.Background(), 1, service.CommentQuery{})
	require.NoError(t, err)
	require.True(t, res.Available)
	require.NotNil(t, res.Provider)
	require.Equal(t, "a", res.Provider.PluginID)
	require.Equal(t, "src-a", res.Provider.ID)
}

func TestEntryCommentReplies_成功往返(t *testing.T) {
	p := &commentTestPlugin{
		id: "p", builtin: true, provider: "bilibili", hosts: []string{"bilibili.com"},
		page: plugin.CommentPage{Items: []plugin.CommentItem{{ID: "r1", RootID: "c1", Author: plugin.CommentAuthor{Name: "u"}, Content: "rep"}}, HasMore: false},
	}
	var got plugin.CommentRepliesRequest
	p.gotReplies = &got
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)

	res, err := svc.EntryCommentReplies(context.Background(), 1, service.CommentReplyQuery{RootID: "c1", Cursor: "rc"})
	require.NoError(t, err)
	require.True(t, res.Available)
	require.Len(t, res.Items, 1)
	require.Equal(t, "c1", got.RootID)
	require.Equal(t, "rc", got.Cursor)
}

func TestEntryCommentReplies_rootID空回参数错误(t *testing.T) {
	p := &commentTestPlugin{id: "p", builtin: true, hosts: []string{"bilibili.com"}}
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()}, p)
	_, err := svc.EntryCommentReplies(context.Background(), 1, service.CommentReplyQuery{})
	require.ErrorIs(t, err, service.ErrInvalid)
}

func TestEntryCommentReplies_未命中可用(t *testing.T) {
	svc := newCommentService(t, &fakeEntryReader{entry: testEntry()})
	res, err := svc.EntryCommentReplies(context.Background(), 1, service.CommentReplyQuery{RootID: "c1"})
	require.NoError(t, err)
	require.False(t, res.Available)
}

type fakeFavoriteCommentReader struct {
	fav model.Favorite
	err error
}

func (f *fakeFavoriteCommentReader) GetByID(_ context.Context, _ int64) (model.Favorite, error) {
	if f.err != nil {
		return model.Favorite{}, f.err
	}
	return f.fav, nil
}

type favoriteCommenter interface {
	FavoriteComments(ctx context.Context, favoriteID int64, q service.CommentQuery) (*service.CommentsResult, error)
	FavoriteCommentReplies(ctx context.Context, favoriteID int64, q service.CommentReplyQuery) (*service.CommentsResult, error)
}

func newFavoriteCommentService(t *testing.T, reader service.FavoriteCommentReader, plugins ...plugin.Plugin) favoriteCommenter {
	t.Helper()
	reg := plugin.NewRegistry()
	for _, p := range plugins {
		require.NoError(t, reg.Register(p))
	}
	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(),
		service.WithFavoriteCommentReader(reader))
	fc, ok := svc.(favoriteCommenter)
	require.True(t, ok)
	return fc
}

func TestFavoriteComments_成功往返(t *testing.T) {
	p := &commentTestPlugin{
		id: "p", builtin: true, provider: "bilibili", label: "B 站评论",
		hosts: []string{"bilibili.com"}, sorts: []string{"hot", "new"},
		page: plugin.CommentPage{
			Items: []plugin.CommentItem{{ID: "c1", Author: plugin.CommentAuthor{Name: "u"}, Content: "hi"}},
			Total: 1, HasMore: false, Sort: "hot",
		},
	}
	var got plugin.CommentListRequest
	p.gotList = &got
	reader := &fakeFavoriteCommentReader{fav: model.Favorite{
		ID: 7, URL: "https://www.bilibili.com/video/BV1fav", Title: "收藏视频", Kind: "video",
	}}
	svc := newFavoriteCommentService(t, reader, p)

	res, err := svc.FavoriteComments(context.Background(), 7, service.CommentQuery{Sort: "new"})
	require.NoError(t, err)
	require.True(t, res.Available)
	require.Len(t, res.Items, 1)
	require.Equal(t, "favorite:7", got.Target.EntryID)
	require.Equal(t, "https://www.bilibili.com/video/BV1fav", got.Target.URL)
	require.Equal(t, "收藏视频", got.Target.Title)
	require.Equal(t, "video", got.Target.ContentType)
	require.Empty(t, got.Target.FeedID)
}

func TestFavoriteCommentReplies_成功往返(t *testing.T) {
	p := &commentTestPlugin{
		id: "p", builtin: true, provider: "bilibili", hosts: []string{"bilibili.com"},
		page: plugin.CommentPage{Items: []plugin.CommentItem{{ID: "r1", RootID: "c1", Author: plugin.CommentAuthor{Name: "u"}, Content: "rep"}}},
	}
	var got plugin.CommentRepliesRequest
	p.gotReplies = &got
	reader := &fakeFavoriteCommentReader{fav: model.Favorite{ID: 7, URL: "https://www.bilibili.com/video/BV1fav", Title: "收藏视频"}}
	svc := newFavoriteCommentService(t, reader, p)

	res, err := svc.FavoriteCommentReplies(context.Background(), 7, service.CommentReplyQuery{RootID: "c1", Cursor: "rc"})
	require.NoError(t, err)
	require.True(t, res.Available)
	require.Equal(t, "favorite:7", got.Target.EntryID)
	require.Equal(t, "c1", got.RootID)
	require.Equal(t, "rc", got.Cursor)
}

func TestFavoriteComments_收藏不存在回404(t *testing.T) {
	p := &commentTestPlugin{id: "p", builtin: true, hosts: []string{"bilibili.com"}}
	svc := newFavoriteCommentService(t, &fakeFavoriteCommentReader{err: service.ErrFavoriteNotFound}, p)
	_, err := svc.FavoriteComments(context.Background(), 7, service.CommentQuery{})
	require.ErrorIs(t, err, service.ErrNotFound)
}

func TestFavoriteComments_未挂收藏读取回404(t *testing.T) {
	p := &commentTestPlugin{id: "p", builtin: true, hosts: []string{"bilibili.com"}}
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(p))
	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub())
	fc, ok := svc.(favoriteCommenter)
	require.True(t, ok)
	_, err := fc.FavoriteComments(context.Background(), 7, service.CommentQuery{})
	require.ErrorIs(t, err, service.ErrNotFound)
}
