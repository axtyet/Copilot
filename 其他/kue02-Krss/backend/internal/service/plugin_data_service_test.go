package service_test

import (
	"context"
	"strconv"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

// fakePluginDataRepo 内存版插件数据仓储（service 用例只验校验与错误翻译，不验 SQL）。
type fakePluginDataRepo struct {
	rows map[string]string
	// lastLimit 记下 List 收到的 limit（service 要在仓储之前收敛边界）。
	lastLimit int
}

func newFakePluginDataRepo() *fakePluginDataRepo {
	return &fakePluginDataRepo{rows: make(map[string]string)}
}

func fakePluginDataKey(pluginID, collection, key string, entryID int64) string {
	return pluginID + "\x00" + collection + "\x00" + strconv.FormatInt(entryID, 10) + "\x00" + key
}

func (r *fakePluginDataRepo) Get(_ context.Context, pluginID, collection, key string, entryID int64) (string, error) {
	value, ok := r.rows[fakePluginDataKey(pluginID, collection, key, entryID)]
	if !ok {
		return "", repository.ErrNotFound
	}
	return value, nil
}

func (r *fakePluginDataRepo) Put(_ context.Context, pluginID, collection, key, value string, entryID int64) error {
	r.rows[fakePluginDataKey(pluginID, collection, key, entryID)] = value
	return nil
}

func (r *fakePluginDataRepo) Delete(_ context.Context, pluginID, collection, key string, entryID int64) error {
	k := fakePluginDataKey(pluginID, collection, key, entryID)
	if _, ok := r.rows[k]; !ok {
		return repository.ErrNotFound
	}
	delete(r.rows, k)
	return nil
}

func (r *fakePluginDataRepo) List(_ context.Context, pluginID, collection, prefix string, limit int, entryID int64) (map[string]string, error) {
	r.lastLimit = limit
	out := make(map[string]string)
	head := fakePluginDataKey(pluginID, collection, "", entryID)
	for k, v := range r.rows {
		if !strings.HasPrefix(k, head) {
			continue
		}
		key := strings.TrimPrefix(k, head)
		if strings.HasPrefix(key, prefix) {
			out[key] = v
		}
	}
	return out, nil
}

func (r *fakePluginDataRepo) DeleteCollection(_ context.Context, pluginID, collection string, entryID int64) error {
	head := fakePluginDataKey(pluginID, collection, "", entryID)
	for k := range r.rows {
		if strings.HasPrefix(k, head) {
			delete(r.rows, k)
		}
	}
	return nil
}

func (r *fakePluginDataRepo) Count(_ context.Context, pluginID string) (int, error) {
	n := 0
	for k := range r.rows {
		if strings.HasPrefix(k, pluginID+"\x00") {
			n++
		}
	}
	return n, nil
}

func (r *fakePluginDataRepo) DeleteAll(_ context.Context, pluginID string) (int64, error) {
	var n int64
	for k := range r.rows {
		if strings.HasPrefix(k, pluginID+"\x00") {
			delete(r.rows, k)
			n++
		}
	}
	return n, nil
}

// DeleteOrphanEntries 假件不持有 entries 表，stub 返回 0,nil。
func (r *fakePluginDataRepo) DeleteOrphanEntries(_ context.Context) (int64, error) {
	return 0, nil
}

// newPluginDataService 起一个带「data」插件的真注册表 + 真 service（数据仓储用内存假件）。
func newPluginDataService(t *testing.T) (service.PluginService, *plugin.Registry, *fakePluginDataRepo) {
	t.Helper()
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(fakePluginWithAction{
		meta:   plugin.Meta{ID: "demo", Name: "Demo", Builtin: true},
		action: fakeAction{id: "log"},
	}))
	repo := newFakePluginDataRepo()
	svc := service.NewPluginService(registry, newFakePluginRepo(), nil, service.WithPluginDataRepo(repo))
	return svc, registry, repo
}

// TestPluginData_RoundTrip 往返：写进去能读出来；同一个键再写是覆盖；删掉后 404；
// 删整 collection 只清那一个插件的那个 collection。
func TestPluginData_RoundTrip(t *testing.T) {
	svc, _, repo := newPluginDataService(t)
	ctx := context.Background()

	require.NoError(t, svc.PutData(ctx, "demo", "kv", "probe", `{"ok":true}`, 0))
	value, err := svc.GetData(ctx, "demo", "kv", "probe", 0)
	require.NoError(t, err)
	require.Equal(t, `{"ok":true}`, value)

	// 覆盖写：一行、新值。
	require.NoError(t, svc.PutData(ctx, "demo", "kv", "probe", `{"ok":false}`, 0))
	value, err = svc.GetData(ctx, "demo", "kv", "probe", 0)
	require.NoError(t, err)
	require.Equal(t, `{"ok":false}`, value)
	require.Len(t, repo.rows, 1, "覆盖写不许插新行")

	// 列举：前缀过滤 + limit 收敛。
	require.NoError(t, svc.PutData(ctx, "demo", "kv", "other", `"x"`, 0))
	values, err := svc.ListData(ctx, "demo", "kv", "", 0, 0)
	require.NoError(t, err)
	require.Len(t, values, 2)
	require.Equal(t, repository.PluginDataDefaultLimit, repo.lastLimit, "limit 缺省 = 200（仓储也收敛，service 先给准值）")

	values, err = svc.ListData(ctx, "demo", "kv", "pro", 5, 0)
	require.NoError(t, err)
	require.Equal(t, map[string]string{"probe": `{"ok":false}`}, values)

	// 单个删除；再删同一个键 = 404（要删的东西不在了）。
	require.NoError(t, svc.DeleteData(ctx, "demo", "kv", "probe", 0))
	_, err = svc.GetData(ctx, "demo", "kv", "probe", 0)
	require.ErrorIs(t, err, service.ErrNotFound)
	require.ErrorIs(t, svc.DeleteData(ctx, "demo", "kv", "probe", 0), service.ErrNotFound)

	// 删整 collection（幂等）。
	require.NoError(t, svc.DeleteDataCollection(ctx, "demo", "kv", 0))
	count, err := repo.Count(ctx, "demo")
	require.NoError(t, err)
	require.Zero(t, count)
	require.NoError(t, svc.DeleteDataCollection(ctx, "demo", "kv", 0))
}

// TestPluginData_Validation 越界一律 ErrInvalid（HTTP 400）：collection 名、键长、单值大小、limit 上限。
func TestPluginData_Validation(t *testing.T) {
	svc, _, _ := newPluginDataService(t)
	ctx := context.Background()

	// collection：^[a-z0-9_-]{1,32}$
	for _, bad := range []string{"", "Upper", "bad name", "中文", "a/b", strings.Repeat("a", 33)} {
		require.ErrorIs(t, svc.PutData(ctx, "demo", bad, "k", `"v"`, 0), service.ErrInvalid, "collection=%q", bad)
		_, err := svc.GetData(ctx, "demo", bad, "k", 0)
		require.ErrorIs(t, err, service.ErrInvalid)
		_, err = svc.ListData(ctx, "demo", bad, "", 0, 0)
		require.ErrorIs(t, err, service.ErrInvalid)
		require.ErrorIs(t, svc.DeleteDataCollection(ctx, "demo", bad, 0), service.ErrInvalid)
	}
	// 合法边界：32 位、含 _ 与 -
	require.NoError(t, svc.PutData(ctx, "demo", strings.Repeat("a", 32), "k", `"v"`, 0))
	require.NoError(t, svc.PutData(ctx, "demo", "ok_coll-1", "k", `"v"`, 0))

	// key：1..200 字节
	require.ErrorIs(t, svc.PutData(ctx, "demo", "kv", "", `"v"`, 0), service.ErrInvalid)
	require.ErrorIs(t, svc.PutData(ctx, "demo", "kv", strings.Repeat("k", repository.PluginDataMaxKeyBytes+1), `"v"`, 0), service.ErrInvalid)
	require.NoError(t, svc.PutData(ctx, "demo", "kv", strings.Repeat("k", repository.PluginDataMaxKeyBytes), `"v"`, 0))

	// 单值 ≤ 256KB
	require.ErrorIs(t, svc.PutData(ctx, "demo", "kv", "big", strings.Repeat("a", repository.PluginDataMaxValueBytes+1), 0), service.ErrInvalid)
	require.NoError(t, svc.PutData(ctx, "demo", "kv", "edge", strings.Repeat("a", repository.PluginDataMaxValueBytes), 0))
}

// TestPluginData_LimitClamped limit 边界在 service 就收敛好再交给仓储。
func TestPluginData_LimitClamped(t *testing.T) {
	svc, _, repo := newPluginDataService(t)
	ctx := context.Background()

	_, err := svc.ListData(ctx, "demo", "kv", "", 99999, 0)
	require.NoError(t, err)
	require.Equal(t, repository.PluginDataMaxLimit, repo.lastLimit)

	_, err = svc.ListData(ctx, "demo", "kv", "", -3, 0)
	require.NoError(t, err)
	require.Equal(t, repository.PluginDataDefaultLimit, repo.lastLimit)
}

// TestPluginData_PluginNotFoundOrDisabled 插件不存在 = ErrPluginNotFound（404）；
// 停用 = ErrPluginDisabled（409）—— 停用的插件不该还能读写自己的数据。
func TestPluginData_PluginNotFoundOrDisabled(t *testing.T) {
	svc, registry, _ := newPluginDataService(t)
	ctx := context.Background()

	require.ErrorIs(t, svc.PutData(ctx, "ghost", "kv", "k", `"v"`, 0), service.ErrPluginNotFound)
	_, err := svc.GetData(ctx, "ghost", "kv", "k", 0)
	require.ErrorIs(t, err, service.ErrPluginNotFound)
	_, err = svc.ListData(ctx, "ghost", "kv", "", 0, 0)
	require.ErrorIs(t, err, service.ErrPluginNotFound)
	require.ErrorIs(t, svc.DeleteData(ctx, "ghost", "kv", "k", 0), service.ErrPluginNotFound)
	require.ErrorIs(t, svc.DeleteDataCollection(ctx, "ghost", "kv", 0), service.ErrPluginNotFound)

	require.True(t, registry.SetEnabled("demo", false))
	require.ErrorIs(t, svc.PutData(ctx, "demo", "kv", "k", `"v"`, 0), service.ErrPluginDisabled)
	_, err = svc.GetData(ctx, "demo", "kv", "k", 0)
	require.ErrorIs(t, err, service.ErrPluginDisabled)
}

// TestPluginData_PreservedAcrossDisableEnable 通用插件数据生命周期：停用期间禁止读写自己的数据，
// 但已存数据不删除，重新启用后原值可读。
func TestPluginData_PreservedAcrossDisableEnable(t *testing.T) {
	svc, registry, repo := newPluginDataService(t)
	ctx := context.Background()

	require.NoError(t, svc.PutData(ctx, "demo", "ui-prefs", "draft", `{"open":true}`, 0))
	require.True(t, registry.SetEnabled("demo", false))
	_, err := svc.GetData(ctx, "demo", "ui-prefs", "draft", 0)
	require.ErrorIs(t, err, service.ErrPluginDisabled, "停用期间不可读写插件数据")
	count, err := repo.Count(ctx, "demo")
	require.NoError(t, err)
	require.Equal(t, 1, count, "停用不删除插件数据")

	require.True(t, registry.SetEnabled("demo", true))
	value, err := svc.GetData(ctx, "demo", "ui-prefs", "draft", 0)
	require.NoError(t, err)
	require.Equal(t, `{"open":true}`, value, "重新启用后数据原样恢复")
}

// TestPluginData_EntryIsolation 条目级作用域在 service 层隔离：跨条目读不到、列举不到，
// 删某条目 collection 不牵连别的条目（P4-1）。
func TestPluginData_EntryIsolation(t *testing.T) {
	svc, _, repo := newPluginDataService(t)
	ctx := context.Background()

	require.NoError(t, svc.PutData(ctx, "demo", "kv", "state", `"plugin"`, 0))
	require.NoError(t, svc.PutData(ctx, "demo", "kv", "state", `"e100"`, 100))
	require.NoError(t, svc.PutData(ctx, "demo", "kv", "state", `"e200"`, 200))

	v, err := svc.GetData(ctx, "demo", "kv", "state", 100)
	require.NoError(t, err)
	require.Equal(t, `"e100"`, v)
	v, err = svc.GetData(ctx, "demo", "kv", "state", 200)
	require.NoError(t, err)
	require.Equal(t, `"e200"`, v)

	list100, err := svc.ListData(ctx, "demo", "kv", "", 0, 100)
	require.NoError(t, err)
	require.Equal(t, map[string]string{"state": `"e100"`}, list100)

	// 删条目 100 的 collection：条目 200 与插件级留着。
	require.NoError(t, svc.DeleteDataCollection(ctx, "demo", "kv", 100))
	_, err = svc.GetData(ctx, "demo", "kv", "state", 100)
	require.ErrorIs(t, err, service.ErrNotFound)
	v, _ = svc.GetData(ctx, "demo", "kv", "state", 200)
	require.Equal(t, `"e200"`, v)
	v, _ = svc.GetData(ctx, "demo", "kv", "state", 0)
	require.Equal(t, `"plugin"`, v)

	// 仓储假件里条目 100 的行已清，其余两行在。
	require.Len(t, repo.rows, 2)
}

// TestPluginData_StorageNotConfigured 没挂数据仓储（老测试 / 精简部署）时给一个明确的 500，
// 不许 panic，也不许假装写成功了。
func TestPluginData_StorageNotConfigured(t *testing.T) {
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(fakePluginWithAction{
		meta:   plugin.Meta{ID: "demo", Name: "Demo", Builtin: true},
		action: fakeAction{id: "log"},
	}))
	svc := service.NewPluginService(registry, newFakePluginRepo(), nil)
	ctx := context.Background()

	err := svc.PutData(ctx, "demo", "kv", "k", `"v"`, 0)
	require.ErrorIs(t, err, service.ErrPluginDataUnavailable)
}

// fullPluginDataRepo 键数直接报满（不想真塞 10 万行）。
type fullPluginDataRepo struct {
	*fakePluginDataRepo
	count int
}

func (r fullPluginDataRepo) Count(context.Context, string) (int, error) { return r.count, nil }

// TestPutData_Quota 每插件 10 万键的上限（56-18）：到顶后**新增**被拒，**覆盖**仍可写。
func TestPutData_Quota(t *testing.T) {
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(fakePluginWithAction{
		meta:   plugin.Meta{ID: "annotate", Name: "标注", Builtin: true},
		action: fakeAction{id: "highlight"},
	}))
	repo := newFakePluginDataRepo()
	svc := service.NewPluginService(registry, newFakePluginRepo(), nil,
		service.WithPluginDataRepo(fullPluginDataRepo{fakePluginDataRepo: repo, count: repository.PluginDataMaxKeysPerPlugin}))

	// 新增：到顶 → 配额错误（不是 ErrInvalid，前端/插件要能区分「先清理」与「写错了」）
	err := svc.PutData(context.Background(), "annotate", "annotations", "new-key", "v", 0)
	require.ErrorIs(t, err, service.ErrPluginDataQuota)

	// 覆盖已有键：行数不变，不该因为到顶就写不进去
	repo.rows[fakePluginDataKey("annotate", "annotations", "old-key", 0)] = "old"
	require.NoError(t, svc.PutData(context.Background(), "annotate", "annotations", "old-key", "new", 0))
	require.Equal(t, "new", repo.rows[fakePluginDataKey("annotate", "annotations", "old-key", 0)])
}

// TestPluginData_OrphanCleanup 条目删除级联（P4-1）：孤儿清扫透传到仓储，不做插件鉴权；
// 仓储未接（nil）时返回 0,nil，不拖垮主流程。
func TestPluginData_OrphanCleanup(t *testing.T) {
	svc, _, _ := newPluginDataService(t)
	ctx := context.Background()

	// 孤儿清扫：仓储假件返回 0,nil；service 不报错。
	n, err := svc.DeleteOrphanPluginData(ctx)
	require.NoError(t, err)
	require.Zero(t, n)

	// 仓储未接（nil）：内部清理方法返回 0,nil，不拖垮主流程。
	bare := service.NewPluginService(plugin.NewRegistry(), newFakePluginRepo(), nil)
	n, err = bare.DeleteOrphanPluginData(ctx)
	require.NoError(t, err)
	require.Zero(t, n)
}
