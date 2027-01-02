package handler_test

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/handler"
	"krss/backend/internal/service"
)

// entryCardHandlerPlugin test-only 假插件：注册 entry.card.decorate 能力并返回预置 blur 集合。
type entryCardHandlerPlugin struct {
	resp plugin.EntryCardDecorateResponse
	err  error
}

func (entryCardHandlerPlugin) Meta() plugin.Meta { return plugin.Meta{ID: "card-deco", Name: "Card Deco", Builtin: true} }
func (entryCardHandlerPlugin) Actions() []plugin.Action { return nil }
func (entryCardHandlerPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (entryCardHandlerPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (entryCardHandlerPlugin) FetchClassifiers() []plugin.FetchClassifier  { return nil }

func (p entryCardHandlerPlugin) RegisterCapabilities(_ context.Context, r *plugin.CapabilityRegistrar) error {
	return r.Register(plugin.PermissionEntryCardDecorate, func(_ context.Context, req plugin.CapabilityRequest) (plugin.CapabilityResult, error) {
		if p.err != nil {
			return plugin.CapabilityResult{}, p.err
		}
		raw, err := json.Marshal(p.resp)
		if err != nil {
			return plugin.CapabilityResult{}, err
		}
		return plugin.CapabilityResult{Payload: raw}, nil
	})
}

// entryCardHandlerEntryRepo 只实现 GetByID 的条目读端（没有这条 = 取不到）。
type entryCardHandlerEntryRepo struct {
	entries map[int64]model.Entry
}

func (r entryCardHandlerEntryRepo) GetByID(_ context.Context, id int64) (model.Entry, error) {
	entry, ok := r.entries[id]
	if !ok {
		return model.Entry{}, errors.New("entry not found")
	}
	return entry, nil
}

func newEntryCardServer(t *testing.T, entries map[int64]model.Entry, plugins ...entryCardHandlerPlugin) *echo.Echo {
	t.Helper()
	registry := plugin.NewRegistry()
	for _, p := range plugins {
		require.NoError(t, registry.Register(p))
	}
	svc := service.NewPluginService(registry, nil, nil, service.WithInvokeRepos(entryCardHandlerEntryRepo{entries: entries}, nil, nil))
	e := echo.New()
	handler.NewPluginHandler(svc).RegisterRoutes(e.Group("/api"))
	return e
}

// TestEntryCardDecorations_HTTP 正常出参形状：键是条目 id 十进制字符串，空集合不是 null。
func TestEntryCardDecorations_HTTP(t *testing.T) {
	e := newEntryCardServer(t,
		map[int64]model.Entry{10: {ID: 10, FeedID: 1}, 11: {ID: 11, FeedID: 1}},
		entryCardHandlerPlugin{resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{
			"10": {Kind: plugin.EntryCardDecorationBlur},
			"11": {Kind: plugin.EntryCardDecorationBlur},
		}}},
	)

	rec := doJSON(e, http.MethodGet, "/api/entries/card-decorations?ids=10,11", "")
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.JSONEq(t, `{"decorations":{"10":{"kind":"blur"},"11":{"kind":"blur"}}}`, rec.Body.String())
}

// TestEntryCardDecorations_HTTP_Empty 空 ids → 200 空集合。
func TestEntryCardDecorations_HTTP_Empty(t *testing.T) {
	e := newEntryCardServer(t, map[int64]model.Entry{})

	rec := doJSON(e, http.MethodGet, "/api/entries/card-decorations?ids=", "")
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.JSONEq(t, `{"decorations":{}}`, rec.Body.String())
}

// TestEntryCardDecorations_HTTP_BadID 非法 id → 400。
func TestEntryCardDecorations_HTTP_BadID(t *testing.T) {
	e := newEntryCardServer(t, map[int64]model.Entry{})

	rec := doJSON(e, http.MethodGet, "/api/entries/card-decorations?ids=10,abc", "")
	require.Equal(t, http.StatusBadRequest, rec.Code, rec.Body.String())
}

// TestEntryCardDecorations_HTTP_UnknownEntry 条目不存在 → 200 空集合（装饰是可选的，不阻塞列表）。
func TestEntryCardDecorations_HTTP_UnknownEntry(t *testing.T) {
	e := newEntryCardServer(t, map[int64]model.Entry{10: {ID: 10, FeedID: 1}})

	rec := doJSON(e, http.MethodGet, "/api/entries/card-decorations?ids=999", "")
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.JSONEq(t, `{"decorations":{}}`, rec.Body.String())
}

// TestEntryCardDecorations_HTTP_Truncated 超过 200 个 id 由宿主截断，不报错。
func TestEntryCardDecorations_HTTP_Truncated(t *testing.T) {
	entries := map[int64]model.Entry{}
	ids := make([]string, 0, 201)
	for i := int64(1); i <= 201; i++ {
		ids = append(ids, strconv.FormatInt(i, 10))
		entries[i] = model.Entry{ID: i, FeedID: 1}
	}
	e := newEntryCardServer(t, entries, entryCardHandlerPlugin{
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{}},
	})

	rec := doJSON(e, http.MethodGet, "/api/entries/card-decorations?ids="+joinStrings(ids), "")
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.JSONEq(t, `{"decorations":{}}`, rec.Body.String())
}

func joinStrings(parts []string) string {
	out := ""
	for i, p := range parts {
		if i > 0 {
			out += ","
		}
		out += p
	}
	return out
}
