# Go 插件 API

插件的 Go 契约在 SDK module `github.com/kue02/krss/sdk`（`plugin` 包是契约，根 `sdk` 包是运行时；源码位于仓库 `sdk/` 目录）。外部插件用 `sdk.Serve` 把插件托管到 Unix socket；官方插件全部走这条轨。编译进二进制的插件用同一套接口，只是由宿主进程内直接注册。

## 最小接口

```go
type Plugin interface {
    Meta() Meta
    Actions() []Action
    SettingsSections() []SettingsSection
    EntryProcessors() []EntryProcessor
    FetchClassifiers() []FetchClassifier
}
```

这些扩展点都可以返回 `nil`。

```go
type Meta struct {
    ID             string   `json:"id"`
    Name           string   `json:"name"`
    Description    string   `json:"description"`
    Version        string   `json:"version"`
    SDKVersion     string   `json:"sdkVersion,omitempty"`     // 构建所用 SDK 版本，缺省 = 旧插件不校验
    MinHostVersion string   `json:"minHostVersion,omitempty"` // 要求的最低宿主版本，缺省 = 不限制
    Builtin        bool     `json:"builtin"`
    Transport      string   `json:"transport,omitempty"`      // builtin | http | cli-json
    DefaultEnabled *bool    `json:"defaultEnabled,omitempty"` // nil = 默认启用
    Permissions    []string `json:"permissions,omitempty"`
    Replaces       []string `json:"replaces,omitempty"`       // 申请接管的核心设施，见下
    Provides       []string `json:"provides,omitempty"`       // 对外派发的能力 key（内置词或本插件命名空间自定义 key）
    CLI            *CliJSONSpec `json:"cli,omitempty"`        // 仅 transport=cli-json，见下「cli-json 运行时」
    PublicRoutes   []PublicRoute `json:"publicRoutes,omitempty"` // 匿名公开只读前缀，需 public:http
    APIRoutes      []APIRoute    `json:"apiRoutes,omitempty"`    // 需鉴权 API 前缀，需 api:http
    Network        *NetworkConfig `json:"network,omitempty"`   // 出网策略，见下
}

type NetworkConfig struct {
    Proxy string `json:"proxy,omitempty"` // inherit（默认）| direct | proxy | smart
}
```

编译进二进制的插件在包 `init()` 里 `plugin.MustRegister(New())`，再在宿主的 `main` 包里 blank import 它的包完成登记。Krss 主仓现在没有这样的插件（`backend/cmd/server/main.go` 不含任何插件包的 import），要自己加这一行。官方插件仓的插件也不这么做，它们各自 `sdk.Serve` 成独立进程。外部插件的 `Meta.Builtin` 会被宿主强制视为 `false`，`ID` 以 manifest 为准。

## 动作 Action

```go
type Action interface {
    ID() string
    Label() string
    Fields() []Field
    Execute(ctx context.Context, req ActionRequest) error
}

type ActionRequest struct {
    Filter model.Filter
    Feed   model.Feed
    Entry  model.Entry
    Config map[string]string
}
```

规则命中后宿主按 `(pluginID, actionID)` dispatch。要支持「发送测试」再实现：

```go
type ActionTester interface {
    Test(ctx context.Context) error
}
```

要支持界面直调（右键菜单/工具栏/正文浮动条）再实现：

```go
type Invoker interface {
    Invoke(ctx context.Context, req InvokeRequest) (InvokeResult, error)
}
```

`InvokeResult` 可带 `Message/Level/Refresh`，以及 `Files []ExportFile`（导出文件，需要 `export` 权限）；可选 `ErrorCode`（`errorCode,omitempty`）取标准码 `not_configured` / `auth_expired` / `rate_limited` / `upstream_error`（SDK `plugin.ErrorCode*` / `ErrorCodes` / `ValidErrorCode`），语义与前端恢复引导见 [protocol.md](protocol.md)。

另带可选 `Navigate *NavigateTarget`（`navigate,omitempty`）请求宿主跳转：

```go
type NavigateTarget struct {
    ViewID   string `json:"viewId,omitempty"`
    EntryID  string `json:"entryId,omitempty"`
    Settings bool   `json:"settings,omitempty"`
}
```

- `ViewID` 切到本插件自己注册的视图；宿主做归属校验，越权 / 未知视图丢弃该项；`EntryID` 打开指定条目（不做归属校验，按存在性回落）；`Settings` 为 `true` 时打开宿主设置弹窗的插件标签页。
- `NormalizeNavigateTarget(t)` 归一化：去空白、截长 200 字符、丢弃空目标；三类都空 ⇒ nil。
- 声明式动作 / 面板结果不带沙箱 iframe，导航直接走本回执；bridge 沙箱页导航仍是既有 `krss.navigate` 通道（见 [ui.md](ui.md#界面与导航ui--navigate)）。

## 设置段 SettingsSection

```go
type SettingsSection struct {
    ID     string  `json:"id"`
    Title  string  `json:"title"`
    Fields []Field `json:"fields"`
}

type Field struct {
    Key         string   `json:"key"`
    Label       string   `json:"label"`
    Type        string   `json:"type"` // text | secret | select | bool
    Required    bool     `json:"required"`
    Placeholder string   `json:"placeholder,omitempty"`
    Help        string   `json:"help,omitempty"`
    Options     []Option `json:"options,omitempty"`
}
```

宿主把字段存在 `plugin.<插件 id>.<字段 key>`；`type: "secret"` 的键会自动进入设置导出的排除名单。插件侧读写可用：

```go
settings := plugin.Settings{PluginID: "my-plugin", Store: settingsRepo}
value := settings.Get(ctx, "token")
_ = settings.Set(ctx, "token", value)
```

## settings.schema 凭证字段

`settings.schema.groups[].fields[]` 里 `type:"credential"` 的字段不落插件自己的设置，而是按站点存进宿主的统一站点凭证层（跨插件共享）。字段声明用 `SchemaField.Site` + `SchemaField.Field`：

```go
plugin.SchemaField{
    Type:  "credential",
    Key:   "cookie",
    Label: "B 站 Cookie",
    Site:  "bilibili",
    Field: "cookie",
}
```

- 站点必须在 manifest `credentialSites` 里声明；插件只能读写自己声明过的站点，未声明站点宿主侧 403。
- 字段名通用：`Field` 不限定 `cookie`，`token` / `apiKey` 等任意字段都通用存、读回；同一站点下多个凭证字段并存，多个插件声明同一站点时共享同一份值。
- 凭证层只存 `site → 字段值`，不存账号列表、主账号标记、昵称头像、来源标签、同步状态等账号元数据。
- bridge JS 侧读写口径见 [ui.md](ui.md) 的 `krss.credentials.get/set`。

## 插件自有数据 Data

SDK 根包 `sdk` 的 `Data` 提供插件自己的键值存储（落宿主 `plugin_data` 表，详见 [protocol.md](protocol.md) 的「插件自有数据」）：

```go
data := sdk.NewData()

// 条目级作用域视图：后续读写都落在 entryID 这一条条目下；entryID <= 0 回落插件级。
// 返回新对象，不影响原视图；不同条目之间的数据互相隔离（条目 A 读不到条目 B 写的键）。
entryData := data.Entry(entryID)

value, ok, err := entryData.Get(ctx, "kv", "hello")   // 不存在返回 ("", false, nil)
err = entryData.Put(ctx, "kv", "hello", `"world"`)    // value 是不透明字符串，插件自己序列化
kv, err := entryData.List(ctx, "kv", "")               // 可传 key 前缀过滤
err = entryData.Delete(ctx, "kv", "hello")             // 不存在算成功
```

- 作用域：默认插件级（`entryID=0`，旧行为零变化）；`Entry` 派生条目级视图。列 collection、删 collection、删键都只作用于当前作用域，跨条目不串。
- 权限：复用 `data` 权限；停用插件不可读写（宿主 409）。
- 约束：单值 ≤ 256KB、键 ≤ 200 字节、每插件键数有配额；覆盖写不占用新配额。
- 零值不可用：`NewData()` 缺宿主注入的 `KRSS_PLUGIN_API/TOKEN/ID` 时，每次调用返回错误而不是 panic。

## 宿主只读数据 / 凭证 / 写操作（sdk.Host）

SDK 根包 `sdk.Host` 凭宿主注入的 `KRSS_PLUGIN_API/TOKEN/ID` 回调宿主；未注入时 `Usable()` 为 false，方法返回错误而不是 panic。读数据与写操作共用同一套插件令牌通道，路径落在 `/api/plugins/<自己>/host/...`，每类能力各有权限门（见 [protocol.md](protocol.md) 的宿主数据 / 凭证 / 写操作段）。

只读：

```go
host := sdk.NewHost()
unread := true

feeds, _  := host.HostFeeds(ctx)                                  // feeds:read
folders, _:= host.HostFolders(ctx)                                // feeds:read
filters, _:= host.HostFilters(ctx)                                // filters:read
page, _ := host.HostEntriesPage(ctx, plugin.HostEntriesQuery{
    FeedIDs:     []string{"1"},                                   // 目标六选一：View / FolderID / FilterID / FeedIDs / All / EntryIDs
    UnreadOnly:  &unread,                                         // nil 不限 / true 未读 / false 已读
    StarredOnly: true,                                            // 仅星标
    Keyword:     "关键词",                                        // 仅全局视图或单订阅范围
    Before:      "2026-12-29T00:00:00Z",
    After:       "2026-12-01T00:00:00Z",
    BeforeID:    "900",                                           // 可选：条目 ID 范围 / 排序
    AfterID:     "100",
    Sort:        "id_asc",                                        // id_asc | id_desc（缺省按发布时间倒序）
    FullContent: true,                                            // 需 entries:full，返回不截断正文
    Offset:      0,
    Limit:       50,                                              // 默认 50，上限 100
})
// page.Entries []HostEntry；page.Total 为与筛选同口径的命中总数

stats, _ := host.HostStats(ctx)                                   // TotalUnread / FeedUnread / FolderUnread / Starred
readAndStarred, _ := host.HostEntryIDs(ctx, plugin.HostEntryIDsQuery{ // 按条目 ID 升序
    UnreadOnly:  ptr(true),                                       // nil 不限
    StarredOnly: true,
})
```

语义检索（issue #23；均需 `entries:read`，只读，不暴露重建 / 回填等写操作）：

```go
// 语义搜索：未配置 / 未就绪 / 调用失败自动回退关键词；回退时 Mode="keyword"、Fallback="keyword"、
// FallbackReason 为原因码（not_configured / empty / stale / invalid_config / error / unavailable）。
found, _ := host.HostSemanticSearch(ctx, plugin.HostSemanticSearchQuery{
    Query: "猫咪零食", Limit: 20, Offset: 0,
    FeedID: "", UnreadOnly: true, StarredOnly: false,
})
// found.Mode: "semantic" | "keyword"；found.Hits[].Similarity 为 0–1 相似度（关键词回退时为 0）

// 找相似：语义检索未配置 / 不可用时返回错误（错误信息含「语义检索不可用」）；目标条目未嵌入时宿主按需现算。
similar, _ := host.HostSimilarEntries(ctx, plugin.HostSimilarQuery{EntryID: "42", Limit: 10})

// 索引状态（只读）：调用前可先判断是否就绪，避免无谓触发关键词回退。
st, _ := host.HostEmbeddingStatus(ctx)
// st.Configured / st.Ready / st.Source("ai"|"plugin") / st.Model / st.Dim / st.Embedded / st.Pending / st.Reason...
```

站点凭证（`credentials` 权限；站点须在 manifest `credentialSites` 内）：

```go
values, _ := host.Credentials(ctx, "bilibili")                   // 未配置返回空 map
_ = host.SaveCredentials(ctx, "bilibili", map[string]string{"cookie": "..."})
```

写操作（类型见 `sdk/plugin/hostwrite.go`，与宿主 API JSON 键一一对应）：

```go
// entries:write
_ = host.MarkEntryRead(ctx, "7", true)
_ = host.MarkEntryStarred(ctx, "7", true)
res, _ := host.UpdateEntriesState(ctx, plugin.HostEntryStateUpdate{
    IDs: []string{"7", "8"}, Read: ptr(true), Starred: ptr(false), // 批量去重 1..500；read / starred 至少给一个
})
_ = host.MarkAllRead(ctx, plugin.HostMarkAllReadRequest{FeedID: "1"}) // 或 FolderID / 均为空=全部；Before RFC3339 可选

// feeds:write
feed, _ := host.CreateFeed(ctx, plugin.HostFeedInput{URL: "https://...", FolderID: "3"})
title := "新标题"
_ = host.UpdateFeed(ctx, "101", plugin.HostFeedUpdate{Title: &title})
_ = host.MoveFeed(ctx, "101", "3")                               // 空串 = 根目录
_ = host.DeleteFeed(ctx, "101")

// folders:write
folder, _ := host.CreateFolder(ctx, plugin.HostFolderInput{Name: "技术", ParentID: ""})
folderName := "技术杂项"
_ = host.UpdateFolder(ctx, "3", plugin.HostFolderUpdate{Name: &folderName})
_ = host.MoveFolder(ctx, "3", "1")                               // 空串 = 根目录
_ = host.DeleteFolder(ctx, "3")

// filters:write
filter, _ := host.CreateFilter(ctx, plugin.HostFilterInput{Name: "未读", Kind: "rule"})
_ = host.UpdateFilter(ctx, "9", plugin.HostFilterInput{Name: "未读收藏"})
_ = host.ToggleFilter(ctx, "9", true)
_ = host.DeleteFilter(ctx, "9", false)                           // revert=true 撤销已施加动作
```

入参类型：`HostFeedInput` / `HostFeedUpdate` / `HostFolderInput` / `HostFolderUpdate` / `HostFilterInput` / `HostEntryStateUpdate` / `HostMarkAllReadRequest`；`*Update` 中 nil 指针字段表示不修改。错误映射：未声明 / 未授权 403、实体不存在 404、参数非法 400，包装为 `*HostError`（带 `Status` / `Reason`）；宿主写服务暂不可用 503。

插件间互调（`plugin.invoke` 权限）：

```go
result, err := host.InvokePluginCapability(ctx, "bark", "bark.notify", json.RawMessage(`{"text":"hi"}`))
```

- 调用另一个已启用插件对外派发的能力；`targetPluginID` 为目标插件 id，`key` 为目标内置能力词或自定义命名空间 key，`payload` 为不透明 JSON。链状态从 ctx 读取并随请求体 `chain`（`depth` / `seen`）跨跳传递，SDK `plugin.InteropChain`。
- 门禁与链路限制：调用方需声明 / 授权 `plugin.invoke`；目标存在且启用、key 在目标 `provides` 内；宿主校验链状态（depth 0–5、seen 合法且去重 ≤6 条，伪造 / 非法链 400）；互调链 ≤ 5 跳、成环（含自调用）409，单跳 15s 超时，目标不可达 502，错误链原样回传。协议见 [protocol.md](protocol.md#插件间互调hostinvoke)。

## 需鉴权 API 路由 APIHTTPProvider

在 manifest `apiRoutes` 声明前缀并授予 `api:http` 后，插件实现可选接口即可对外提供读取/写入 API（例如 Google Reader API / Fever API 服务端）。SDK 自动托管 `POST /api` 并在 `/meta` 自报 `api-http`；请求 `Path` 为命中前缀剥离后的相对路径，鉴权、业务限流与协议语义由插件自行实现。

```go
type APIHTTPProvider interface {
    ServeAPI(ctx context.Context, req plugin.APIHTTPRequest) (plugin.APIHTTPResponse, error)
}

type APIHTTPRequest struct {
    Prefix  string            `json:"prefix"`  // 命中的规范化声明前缀
    Method  string            `json:"method"`  // GET/HEAD/POST/PUT/PATCH/DELETE/OPTIONS
    Path    string            `json:"path"`    // 去掉声明前缀后的相对路径（恒以 / 开头）
    Query   string            `json:"query"`   // 原始查询串（不含 ?）
    Headers map[string]string `json:"headers"` // 已合并同名多值（Cookie 用 "; "，其余 ", "）
    Body    []byte            `json:"body"`    // 最多 2MiB
    BaseURL string            `json:"baseUrl"` // 对外 origin
}

type APIHTTPResponse struct {
    Status      int               `json:"status"`
    ContentType string            `json:"contentType,omitempty"`
    Headers     map[string]string `json:"headers,omitempty"` // 仅白名单头会被宿主透传
    Body        []byte            `json:"body"`              // 最多 16MiB
}
```

协议细节、响应头白名单、限流与错误状态见 [protocol.md](protocol.md) 的「需鉴权的 API 路由」。

## 替换核心设施 Replaces

`plugin.Meta.Replaces` 声明要接管的宿主核心设施（清单与授权口径见 [manifest.md](manifest.md) 的 [replaces](#replaces)）。SDK `plugin` 包提供词表与归一辅助：

```go
import "github.com/kue02/krss/sdk/plugin"

plugin.CoreReadability            // = "core.readability"，正文抽取链路
plugin.ReplaceTargets()           // 全部已知可替换设施词表
plugin.IsValidReplaceTarget(s)   // 是否已知词（裁空白后判；空串 / 未知词 false）
plugin.NormalizeReplaces(raw)    // 裁空白、丢空串、按声明顺序去重（不剔未知词）
plugin.SplitReplaces(raw)         // 拆成 (known, unknown) 两组，顺序保持声明顺序
```

声明 ≠ 授权：`Replaces` 只是申请，用户在授权面板显式同意后才生效；未声明 `Replaces` 的既有插件不经过替换门禁，行为不变。

## 阅读期处理 EntryProcessor

```go
type EntryProcessor interface {
    ID() string
    Matches(feed model.Feed, entry model.Entry) bool
    Process(ctx context.Context, entry model.Entry) (model.Entry, error)
}
```

- 宿主对**每个启用插件**串行调用；`Matches` 返回 false 就跳过。
- 每个插件有独立 2 秒超时，并继承请求的父 ctx。插件必须尊重 `ctx.Done()`，阻塞等待或网络请求要能取消。
- 返回错误时宿主记 warning 并保留原条目，不影响其他插件。

## 抓取失败归类 FetchClassifier

```go
type FetchClassifier interface {
    ID() string
    Classify(ctx context.Context, feed model.Feed, statusCode int, bodyHead []byte, fetchErr error) string
}
```

返回空串表示「不认这次失败」，交给下一家；返回非空字符串会作为用户可读原因展示。

## 正文装饰 RenderDecorator

```go
type RenderDecorator interface {
    Decorate(ctx context.Context, req DecorateRequest) ([]Decoration, error)
}

type DecorateRequest struct {
    Entry model.Entry `json:"entry"`
    Text  string      `json:"text"` // 宿主按纯文本口径给的正文
}

type Decoration struct {
    ID    string            `json:"id"`
    Start int               `json:"start"` // 纯文本 rune 下标
    End   int               `json:"end"`
    Style string            `json:"style"` // highlight | underline | note
    Color string            `json:"color,omitempty"`
    Data  map[string]string `json:"data,omitempty"`
}
```

宿主会校验 `start >= 0`、`end > start`、`end <= 正文 rune 长度`，并回填 `data["text"] = 原文片段` 作为重锚依据（插件自己填了则不覆盖）。不要操作 DOM。

## 界面贡献 / 视图

```go
type ContributionsProvider interface { Contributions() []Contribution }
type ViewProvider interface         { Views() []View }
type UIAssets interface             { UIAssets() fs.FS }
```

结构、挂点和沙箱说明见 [ui.md](ui.md)。

## 订阅源图标 FeedIconProvider

```go
type FeedIconProvider interface {
    ID() string
    FeedIcon(ctx context.Context, feed model.Feed) (string, error)
}
```

返回 http(s) 图标 URL，宿主统一下载、落盘、缓存；空串表示不认这条订阅。插件只给地址，不处理文件。参考实现见官方仓 `githubavatar`（<https://github.com/kue02/krss-plugins>）。

## 阅读模式正文 ReadabilityExtractor

```go
type ReadabilityExtractor interface {
    ID() string
    MatchReadability(ctx context.Context, u *url.URL) bool
    ExtractReadable(ctx context.Context, u *url.URL, body []byte) (string, error)
}
```

宿主按注册顺序逐个询问已启用插件；`MatchReadability` 命中后调用 `ExtractReadable` 返回正文 HTML，空串或报错则继续/回退通用 go-readability。参考实现是官方仓的 `wechatread`（<https://github.com/kue02/krss-plugins>）：只认 `mp.weixin.qq.com` / `weixin.qq.com`，从 `#js_content` 取正文、去掉 `visibility:hidden`/`opacity:0`、补全 `data-src` 懒加载图片。

## 查看原文网站 OriginalSiteRenderer

```go
type OriginalSiteRenderer interface {
    ID() string
    MatchOriginalSite(ctx context.Context, u *url.URL) bool
    RenderOriginalSite(ctx context.Context, u *url.URL, body []byte) (string, error)
}
```

用于「查看原文网站」内嵌 iframe：很多站点（如微信公众号）用 `X-Frame-Options` / CSP 拒绝被嵌。宿主抓到原页 HTML 后交给命中插件，插件返回完整可内嵌文档；官方仓的 `wechatread` 会抽出正文、把图片改写成 `/api/proxy/image/...` 走站内媒体代理（带正确 Referer，避免防盗链水印）。未命中插件时维持原有直接 iframe 行为。

## 其他可选接口

```go
type ActionTester interface { Test(ctx context.Context) error }
type Invoker      interface { Invoke(ctx context.Context, req InvokeRequest) (InvokeResult, error) }
```

## 同步源 SyncSource

插件通过 `CapabilityProvider.RegisterCapabilities` 注册能力 key `sync.source`（与权限词同名，常量 `plugin.CapabilityKeySyncSource`），在 manifest `permissions` 声明 `"sync.source"` 并由用户授权后，宿主才会派发调用。宿主按 `SyncRequest.Op` 区分两种调用：

- `op=pull`：分页拉取。宿主携带 `Cursor`，插件返回 `SyncResponse{Pull: &SyncPullResult{NextCursor, Done, ReplaceFeeds, Feeds, Entries}}`。`ReplaceFeeds=true` 表示本轮携带完整订阅清单（全量对账，空 `Feeds` 即「远端没有订阅」）；宿主只在 `Done=true` 时持久化 `NextCursor`，未完成而游标未推进视为契约违规。单次调用宿主预算 5 分钟（后端单次 ctx 超时 4 分钟），建议一页只发有限次上游请求。
- `op=push`：回写用户显式状态操作（`read` / `unread` / `star` / `unstar`），载荷 `SyncRequest.Changes`，插件返回 `SyncResponse{Push: &SyncPushResult{Accepted, Failed}}`，逐条回报接受与失败，不得把失败吞成成功。失败行由宿主保留重试。
- `op=feed.create`：在远端创建订阅，载荷 `SyncRequest.FeedCreate`（`SyncFeedCreateRequest`），成功返回 `SyncResponse.FeedCreate.Feed`（`SyncFeed`）。
- `op=feed.update`：按 `FeedUpdate.FeedKey` 更新订阅，载荷 `SyncFeedUpdateRequest`（nil 指针维度不改；`Folder` 空串 = 移到根目录），成功返回 `SyncResponse.FeedUpdate.Feed`。
- `op=feed.delete`：按 `FeedDelete.FeedKey` 删除订阅，返回 `SyncResponse.FeedDelete`（`Deleted` / `AlreadyGone`）；远端 404 用 `AlreadyGone=true`。

订阅变更失败不通过 RPC 错误抛出，统一放在 `SyncResponse.Error`（`SyncError{Code, Message, UpstreamStatus, Retryable}`）；宿主按 `Code` 映射 HTTP 状态、原样透出 `Message`。支持的写操作、额外字段、文件夹约束与新增路由由 manifest `sync` 段声明（见 [manifest.md](manifest.md)）。

完整载荷类型（`SyncRequest` / `SyncResponse` / `SyncPullResult` / `SyncFeed` / `SyncEntry` / `SyncChange` / `SyncPushResult` / `SyncPushFailure` / `SyncFeedCreateRequest` / `SyncFeedUpdateRequest` / `SyncFeedDeleteRequest` / `SyncError`）见 SDK `sdk/plugin/sync.go`；语义、宿主行为与 HTTP 接口见 [sync-source.md](sync-source.md)。

## cli-json 运行时

`transport: "cli-json"` 插件由宿主侧适配器包装外部命令，插件 SDK 侧只提供清单类型与归一化函数（`sdk/plugin/cli_json.go`），不常驻进程：

- `CliJSONSpec`：manifest `cli` 段（`Contract` / `Command` / `Interpreter` / `Args` / `TimeoutMs` / `MaxOutputBytes` / `Provider`）。
- `Contract` 合法取值 `translate` / `favorite` / `sync`，与必须声明的权限词一一对应：`translate` → `translate.text`；`favorite` → `favorites.sync` + `favorites.write`；`sync` → `sync.source`（SDK `plugin.CliJSONContractPermissions` 同源核对）。`Interpreter` 白名单仅限 `python3` / `node` / `nodejs`（不含 shell）；缺省 `Command` 为可执行文件本体，声明解释器后 `Command` 为插件目录内脚本（普通文件、非 symlink）。
- `CliJSONPlaceholders`：参数占位符名单（`targetLang` / `sourceLang` / `providerId` / `text` / `texts` / `request`）；`CliJSONPlaceholderValues` 为一次调用的取值表；`ResolveCliJSONArgs` 逐个替换占位符（解析后仍是单独 argv 元素）。
- `CliJSONEnvelope`：stdin 报文 `{Request, Settings}`，不含宿主凭证 / token。
- `NormalizeCliJSONSpec(spec)`：校验并归一化 `cli` 段（填缺省值、裁空白、拒绝非法形状）；conformance / 上传校验复用。
- 错误处理：stdout `errorCode` 经 `plugin.ValidErrorCode` 校验后包装为宿主侧结构化错误 `cliJSONError{Code, Message}`（可 `errors.As` 识别；非法 / 空 code 不落 Code，退化为纯文本）；错误文本经兜底脱敏（首行、去控制字符、常见凭证形态替换 `<redacted>`、512 rune 截断）。四码同时挂到 `CapabilityResult.ErrorCode`，但不替代契约自身错误对象；cli-json **不经过 `InvokeResult.errorCode`**，前端四码引导对该通道不适用。收藏契约的 `FavoriteError.Code` 走五码白名单（`plugin.FavoriteErrorCodes` / `ValidFavoriteErrorCode`），外部轨自报未知 / 非法码归一 `other`，不冒充动作四码。
- 契约回执：`translate` → `TranslateResponse`；`favorite` 仅实现基础 `pull` / `remove`（范围分页 / 正文解析 / 公开账号等可选 op 未实现），失败 `FavoriteError`；`sync` → `SyncResponse`（含 `SyncError`）。进程边界与出网残留警示见 [security.md](security.md#272-cli-json-子进程边界transport-cli-json)。示例插件：`examples/cli-translate-demo/`（翻译）、`examples/cli-sync-demo/`（同步源 `feeds` 快照）。

## 流水线阶段 PipelineStage

插件实现可选接口 `PipelineStage`（`StageName() string` / `Process(ctx, PipelineContext) (PipelineContext, error)`），在 `PipelineStages() []PipelineStage` 里挂出。宿主按阶段顺序调度，单阶段超时（默认 2s，可配）、panic 恢复、错误隔离记日志；失败跳过，不写库、不影响主流程。

| 阶段常量 | 落点 | 插件回填字段 |
| --- | --- | --- |
| `StageFetchRequest` | 发抓取 HTTP 请求前 | `Context.FetchRequest`（改写 URL / 请求头 / `Skip` 跳过本次抓取） |
| `StageFetchResponse` | 拿到响应后（状态码 + 响应体摘要） | `Context.FetchResponse`（`Accept` 接受/拒绝、`RejectReason`） |
| `StageExtract` | 阅读模式抽出正文后 | `Entry.Content`（清洗 / 改写正文 HTML） |
| `StageRank` | 条目列表排序前 | `Context.RankWeight`（权重数值越大越靠前；未表态保持原顺序） |

`PipelineContext` 跨阶段透传：`Feed`、`Entry`、`Payload`（不透明载荷）；`ResponseStatusCode` / `ResponseBodyHead` 为 fetch.response 阶段的宿主输入。内置既有 `entry.enrich` / `entry.classify` 阶段行为不变。

## 扩展 Provider 类别

除 `translate.text` 外，Provider 注册表（`ProviderProvider.Providers()`，`ProviderDescriptor.Kind`）支持以下类别；宿主在业务点解析「选中 Provider」，经通用能力派发入口调用，未选中 / 插件失败 / 超时回落内置逻辑，零回归。

| Kind 常量 | 权限词 | 请求 / 响应类型 | 宿主消费点 |
| --- | --- | --- | --- |
| `ProviderKindSummary` | `summary.generate` | `SummaryRequest` / `SummaryResponse` | 条目一句话摘要（`SummarizeLocal` 优先走选中插件，失败回落本地规则摘要） |
| `ProviderKindQuality` | `quality.judge` | `QualityRequest` / `QualityResponse` | 质量打分 judge（`JudgeQuality` 优先走选中插件，失败回落内置模型） |
| `ProviderKindClassify` | `classify.tag` | `ClassifyRequest` / `ClassifyResponse` | 入库前 `entry.classify` 阶段后调用；标签 / 保留建议写入流水线载荷（`plugin.classify.tags` / `plugin.classify.keep`）供下游阶段读取，不落新库字段 |
| `ProviderKindASR` | `asr.transcribe` | `ASRRequest` / `ASRResponse` | 播客字幕生成：下载音频前先问选中插件，返回文本即落库；未选 / 失败回落既有云端 / 本机识别 |
| `ProviderKindTheme` | `theme.write`（既有） | `ThemeRequest` / `ThemeResponse` | Provider 通道形态的主题供给；既有插件动作 `hostEffects` 主题落库路径不变 |
| `ProviderKindNotify` | `notify.send` | `NotifyRequest` / `NotifyResponse` | 过滤规则命中条目后转发给选中通知通道；未选 / 失败只记日志，既有 webhook 与插件动作路径不变 |
| `ProviderKindEmbedding` | `embedding.generate` | `EmbeddingRequest` / `EmbeddingResponse` | 语义检索（issue #23）：AI 设置未单独指定 embedding 模型时，回退使用选中 embedding Provider 生成条目 / 查询向量 |

请求载荷经 `CapabilityRequest.Payload`（JSON）派发；响应 `CapabilityResult{Payload, ErrorCode?}` 反序列化对应类型。`CapabilityResult.ErrorCode` 是派发链上的附加引导码，只取四码名单（`plugin.ValidErrorCode`），不替代契约自身的错误对象（如 `TranslateResponse` 无错误码字段，`FavoriteError` / `SyncError` 自带 Code）。`QualityResponse.Score` 兼容 0–1 与 0–100 口径。读路径单调用超时 3s，通知 10s，转写 30s；插件 panic / 超时 / 报文坏由宿主隔离记日志，不中断主流程。

## 宿主事件订阅

插件实现可选接口 `EventHandler`（`HandleEvent(ctx, Event) error`），并在 manifest `events` 声明订阅的事件名（或内置轨实现 `EventProvider.SubscribedEvents()`）。宿主异步投递：单事件超时（默认 5s）、panic 恢复、有界队列满丢弃记日志；未启用 / 未订阅不投递。事件载荷只含公开安全字段，不含凭证 / 密钥。

| 事件常量 | 触发点 | 载荷类型 |
| --- | --- | --- |
| `EventEntryCreated` / `EventEntryUpdated` | 两条入库路径新条目入库后 / 刷新后内容真变化 | `EventEntryCreatedPayload` / `EventEntryUpdatedPayload`（同构：`{Feed, Entry}`） |
| `EventEntryRead` / `EventEntryUnread` / `EventEntryStarred` / `EventEntryUnstarred` | 条目读态、星标变化（单条 / 批量 / 按范围全部已读 `All=true`） | `EventEntriesStatePayload{EntryIDs, FeedID, FolderID, All}` |
| `EventFeedCreated` / `EventFeedUpdated` / `EventFeedDeleted` | 订阅新增 / 修改 / 删除（含文件夹级联、合并删除） | `EventFeedPayload{Feed}` |
| `EventFolderCreated` / `EventFolderUpdated` / `EventFolderDeleted` | 文件夹新增 / 修改 / 删除 | `EventFolderPayload{Folder}` |
| `EventFilterCreated` / `EventFilterUpdated` / `EventFilterDeleted` | 过滤规则新增 / 修改 / 删除 | `EventFilterPayload{Filter}` |
| `EventRefreshDone` | 一轮刷新结束（带新 / 更新 / 失败摘要） | `EventRefreshDonePayload{Total, New, Updated, Failed, OK}` |
| `EventFilterMatched` | 过滤规则命中一条条目并记账后 | `EventFilterMatchedPayload{Feed, Entry, FilterID, Actions}` |
| `entries.bulk_changed` | 批量入库汇总（OPML 导入 / 备份恢复 / 同步源拉取完成后发一次；同步源拉取不逐条发 `entry.created` / `entry.updated`） | 载荷 `{op, count, source?}`（`op`：`opml_import` / `backup_restore` / `sync_source_pull`；`count` 入库条目数，`sync_source_pull` 为本轮新增 + 更新条目数；`source?` 可选备注，`sync_source_pull` 为 `sync_source`） |

`Event` 结构：`Name`、`PluginID`、`Payload`（JSON）、`OccurredAt`。处理出错由宿主记 warning 跳过，不影响其他插件。新增事件名同时登记在 `plugin.AllEvents`（`ValidEvent` 校验）。

## 生命周期钩子 LifecycleHandler

插件实现可选接口 `plugin.LifecycleHandler`（`HandleLifecycle(ctx, LifecycleEvent) error`）即可在生命周期节点收到通知；不实现时宿主视为 no-op（外部插件 `/lifecycle` 回 `200 {}`）。

```go
type LifecycleEvent struct {
    Event       string // install | upgrade | enable | disable | uninstall
    PluginID    string
    FromVersion string // 仅 upgrade
    ToVersion   string // install / upgrade / enable / disable / uninstall 都带当前版本
}
```

- 触发口径：首次启用 = `install`；版本变化后启用（含市场更新后自动启用）= `upgrade{FromVersion, ToVersion}`；同版本再次启用 = `enable`；停用前 = `disable`；卸载且进程在跑 = `uninstall`（停用态卸载不拉起进程跑钩子）。
- 版本记录在宿主 settings 表内部键 `plugin-lifecycle.<id>`（不污染 `plugin.<id>.*` 设置；卸载时清）；`upgrade` 先更新记录再派发。
- 超时：install / upgrade / enable 10s，disable / uninstall 5s；与请求 ctx 解耦（`WithoutCancel`）。钩子出错只记 warning，不阻断启停 / 卸载。
- 口径补充：disable / uninstall 以「派发瞬间插件处于启用态」为准（不要求之前记录过版本）；市场更新（Archive 停旧进程）只在新进程就绪后派发一次 `upgrade{FromVersion,ToVersion}`，不会额外派发 `disable`，清理旧状态请放在 upgrade 钩子里做迁移。
- 旧版 SDK（无 `/lifecycle` 路由，回 404）由 SDK 适配层视为未实现钩子（no-op），不记 warning。
- 版本号口径：外部插件的 `Version` 统一以磁盘 `plugin.json`（`Decorate` 覆盖）为信任边界，不采信插件进程 `/meta` 自报；依赖校验、诊断与生命周期 upgrade 判定因此一致；启动按必选依赖拓扑序拉起启用插件，依赖未启用 / 成环时按 id 兜底启动，不阻断其他插件。

## 持久数据目录 DataDir

- 外部插件启动时宿主准备 `<dataDir>/plugin-data/<id>/`（`0700`）并把绝对路径注入环境变量 `KRSS_PLUGIN_DATA_DIR`；SDK 提供 `plugin.DataDir()`（环境变量缺失时返回空串，插件应回落到自己的目录）。
- 位于安装目录之外：市场更新会归档重装安装目录，数据目录原样保留；卸载时宿主删除该目录。
- 宿主 Go 实现可用 `PluginHost.DataDir(id)` 取同一路径；诊断接口 `GET /api/plugins/:id/diagnostics` 的 `storage.dataDirBytes` 为目录占用。
- 宿主数据目录布局：`<dataDir>/plugin-data/<id>/`；Darwin 沙箱 profile 拒绝数据目录/家目录后仅追加放行本插件自己的 `plugin-data/<id>`，其他插件目录仍被拒（单测见 `plugin_host_capabilities_test.go`）。

## 收藏来源 FavoriteSourceProvider

插件实现可选接口 `plugin.FavoriteSourceProvider`，把自己的收藏夹 / 书签源接入宿主收藏页。

```go
type FavoriteSourceProvider interface {
    FavoriteSources() []FavoriteSourceDescriptor
    PullFavorites(ctx context.Context, req FavoritePullRequest) (FavoriteList, error)
    RemoveFavorite(ctx context.Context, sourceID string, ref FavoriteRef) error
}
```

- `FavoriteSources()` 声明来源（`ID` / `Label` / `Description` / `IconURL` / `Order` / `CredentialSite` / `LoginSite` / `SupportsPublicAccounts` / `SupportsScopes` / `CookieHint` / `CredentialInputs`）；宿主用 `<pluginId>.<sourceId>` 作为仓储 `source` 值。
- `CredentialSite` 非空：宿主用站点凭证库的账号列表做来源账号、来源卡片复用 Cookie 输入 / 扫码登录（`LoginSite`），同步时逐账号调用插件并在请求里带 `AccountID`；插件用 `Host.CredentialAccounts` / `Host.CredentialsForAccount` 取该账号字段（需 `credentials` 权限）。
- `CredentialInputs []FavoriteCredentialInput` 声明通用凭证输入（`Field` 字段名 / `Label` 标签 / `Placeholder` / `Help` / `Secret` 掩码 / `Multiline` 多行 / `Required` 必填）。未声明（空）时宿主按旧行为渲染 Cookie 多行输入并写入 `cookie` 字段；声明后宿主逐项渲染输入框，保存按字段表写入凭证库对应字段，插件在 `Pull` / `CredentialsForAccount` 按 `Field` 读取。
- `PullFavorites(ctx, FavoritePullRequest{SourceID, AccountID, Cursor})` 分页拉取：`Cursor` 为空 = 第一页；返回 `FavoriteList{Items, NextCursor, Done, Truncated, Warnings}`。宿主只在本轮成功拉完后清理上次未返回的条目；`Truncated=true` 时保留未返回条目。
- `FavoriteItem` 字段：`ID / Title / URL / Author / AuthorURL / FeedTitle / PublishedAt / SavedAt / Kind / Summary / ImageURL / Content / Meta / Stats`；`Meta` 落 `favorites.source_meta` 原样回传给 `FavoriteRef.Meta`；`SavedAt`（RFC3339，可选）为收藏时间，插件不提供时宿主保留已有值、新条目按同步时间递减兜底；`Kind`（可选）为插件声明的条目内容形态，取值 `video / article / picture / podcast / notification / social / other`（空或 `auto` = 宿主自动分类，非法值忽略并回退自动分类；用户手动标注仍优先且不被同步覆盖，可用 `model.FavoriteKindArticle` 等常量）；`Stats *FavoriteStats` 为展示元数据（语言 / 星标 / 协议 / 更新时间 / 最新版本 / `Platforms []string` 支持平台标识，按确定性顺序如 `macos/windows/linux/ios/android/docker/web/cli`）。
- `RemoveFavorite` 取消收藏：`ref` 带 `SourceID / ItemID / URL / AccountID / Meta`；成功后宿主删除本地记录。
- 结构化错误：返回 `*plugin.FavoriteError{Code, Message, RetryAfterSeconds}`（`login_required` / `risk_control` / `rate_limited` / `not_found` / `other`，SDK `plugin.FavoriteErrorCodes` / `ValidFavoriteErrorCode`；空码或非法码由 `NewFavoriteError` 与 cli-json 外部轨统一归一 `other`），宿主据此写冷却 / 登录提示。收藏五码与动作派发四码（`not_configured` / `auth_expired` / `rate_limited` / `upstream_error`）是两套互不混用的名单。
- 能力派发由 SDK 生成：`NewCapabilityHost` 自动为 `FavoriteSourceProvider` 注册 `favorites.sync`（`pull` / `scopes` / `scope_page` / `content` / `refresh_public_account` / `fetch_public_account`）与 `favorites.write`（`remove` / `parse_public_account`），插件无需手写 `CapabilityProvider`；失败写 `payload.error`。
- 可选扩展点：
  - `FavoriteScopeProvider`（`SupportsScopes=true`）：`FavoriteScopes(ctx, FavoriteScopeRequest) (FavoriteScopeList, error)` / `PullFavoriteScope(ctx, FavoriteScopePullRequest) (FavoriteScopePage, error)`，收藏夹 / 列表维度分页（`ScopeKey` / `Kind` / `Folder` / `Title` / `Total` / `HasMore` / `NextCursor` / `Meta`）。
  - `FavoriteContentProvider`：`ResolveFavoriteContent(ctx, FavoriteContentRequest{SourceID, AccountID, ItemID, URL}) (FavoriteContent{Content, AudioURL, DurationSeconds, AudioReferer}, error)`，条目详情正文 / 音频解析。
  - `FavoritePublicAccountProvider`（`SupportsPublicAccounts=true`）：`ParseFavoritePublicAccount(ctx, sourceID, input, label)` / `RefreshFavoritePublicAccount(ctx, sourceID, account)` / `FetchFavoritePublicAccount(ctx, sourceID, account)`，公开主页账号解析 / 刷新 / 拉取；账号由宿主持久化在 `favorites.public_accounts`（`FavoritePublicAccountSpec`：ID / Source / Input / Label / Name / Avatar / UID / Routes）。
- 宿主 Host 新 API：`Host.CredentialAccounts(ctx, site)`（只读账号元信息）、`Host.CredentialsForAccount(ctx, site, accountID)`（accountID 空 = 当前默认账号）、`Host.RSSHubConfig(ctx)`（宿主 RSSHub `baseUrl` / `accessKey`）。
- 权限：读类（拉取 / 范围 / 正文 / 公开账号刷新与拉取）需 `favorites.sync`；写类（取消收藏 / 解析公开账号）需 `favorites.write`；凭证与 RSSHub 读需 `credentials`（RSSHub 也允许 `favorites.sync` + 已声明 `network`）。停用 / 卸载插件后其来源与条目从收藏页消失。
- 类型见 SDK `sdk/plugin/favorite_source.go`。

## MCP 工具 MCPToolProvider

插件实现可选接口 `plugin.MCPToolProvider`，往宿主 MCP 出站工具清单里追加自己的工具。

```go
type MCPToolProvider interface {
    MCPTools() []MCPToolDescriptor
    CallMCPTool(ctx context.Context, toolID string, args map[string]any) (MCPToolResult, error)
}
```

- `MCPTools()` 声明工具（`ID` / `Label` / `Description` / `InputSchema`）；宿主侧工具名统一加前缀 `<pluginId>.<toolId>` 防冲突，插件不要自己拼前缀。
- `CallMCPTool` 执行工具；返回 `MCPToolResult{Content, Error}`。单个工具异常 / 超时被隔离，不影响其它工具与内置工具。
- 权限：`mcp.tool`。停用 / 卸载插件后其工具从 `tools/list` 消失。
- 类型见 SDK `sdk/plugin/mcp_tool.go`。

## 搜索扩展 SearchProvider

插件实现可选接口 `plugin.SearchProvider`，在宿主本地条目搜索之外补充结果 / 建议。

```go
type SearchProvider interface {
    SearchProviders() []SearchProviderInfo
    Search(ctx context.Context, query string) ([]SearchHit, error)
}
```

- `SearchProviders()` 声明来源（`ID` / `Label`）；`Search` 按关键词返回命中，`SearchHit` 带 `ID` / `Title` / `URL` / `Summary` / `Author` / `SourceLabel`。
- 单个插件失败 / 超时只跳过并记日志，不影响本地搜索；命中在搜索响应 `providerHits` 字段返回。
- 权限：`search.provider`。类型见 SDK `sdk/plugin/search.go`。

## 评论区来源 CommentProvider

插件实现可选接口 `plugin.CommentProvider`，为宿主内置评论区提供评论数据；宿主负责渲染（排序 / 分页 / 楼中楼 / 作者链接），插件只返回数据。

```go
type CommentProvider interface {
    CommentProviders() []CommentProviderInfo
    ListComments(ctx context.Context, req CommentListRequest) (CommentPage, error)
    ListCommentReplies(ctx context.Context, req CommentRepliesRequest) (CommentPage, error)
}
```

- `CommentProviders()` 声明来源（`ID` / `Label` / `Hosts` / `Sorts`）；`Hosts` 为条目原文 URL 主机后缀，子域自动命中、大小写不敏感；`Sorts` 缺省 `["hot","new"]`。
- **匹配**：宿主枚举已启用且已授权 `comments.provider` 的插件，按条目原文 URL 主机后缀匹配，按 pluginID 顺序取第一个命中；未命中回 `available:false`。
- **分页**：`ListComments` 拉顶层评论，`ListCommentReplies` 拉楼中楼回复（`RootID` 不能为空）。`Cursor` 不透明，空 = 第一页；`NextCursor` 空 + `HasMore=false` 表示到末尾。
- **排序**：空 / 非法回落来源首个排序，来源未声明回落 `hot`。
- **错误归类**：实现方返回 `*CommentError{Kind, Message, Retryable}`；`Kind` 取值 `unknown` / `network` / `auth` / `risk` / `unavailable` / `unsupported`。普通 error 由宿主归一成 `unknown`。宿主调用 14s 超时 + panic 恢复；失败仍回 200，`error` 字段带归类，`available:true`。
- **宿主清洗**：最多保留 50 条；正文截 5000 rune；`AvatarURL` / `ProfileURL` 仅放行 http/https，其余清空；`Items` 恒 `[]`；负 `Total` 归零。
- 类型见 SDK `sdk/plugin/comments.go`。

### 宿主 HTTP API

| 方法 | 路径 | 请求体 | 说明 |
| --- | --- | --- | --- |
| POST | `/api/entries/:id/comments` | `{sort?, cursor?}` | 顶层评论 |
| POST | `/api/entries/:id/comments/replies` | `{rootId, sort?, cursor?}` | 楼中楼回复 |

- 长度校验：`cursor` ≤4096、`rootId` ≤256、`sort` ≤32；条目不存在 404，参数非法 400。
- 响应 `CommentsResult`：

```json
{
  "available": true,
  "provider": {"pluginId": "bilicomments", "id": "bilicomments", "label": "B 站评论"},
  "sorts": ["hot", "new"],
  "sort": "hot",
  "total": 242569,
  "items": [CommentItem...],
  "nextCursor": "...",
  "hasMore": true,
  "error": null
}
```

- `provider` 为 `{pluginId, id, label}`；`sorts` 为来源支持的排序（来源未声明回落 `["hot","new"]`）。成功与错误（`available:true` + `error`）都带 provider 与 sorts；`available:false` 时 `provider` / `sorts` 省略，`items` 为空数组。

## 宿主主题库 Host 方法

插件凭自身 token 经 SDK `Host` 访问宿主导入主题库（复用既有 `ui.theme_library` 设置，不另起存储）：

```go
func (h *Host) HostThemes(ctx) ([]plugin.HostTheme, error)              // 列出条目（theme:read）
func (h *Host) HostTheme(ctx, themeID string) (plugin.HostThemeDetail, error) // 读取详情（theme:read）
func (h *Host) HostDeleteTheme(ctx, themeID string) error              // 删除导入主题（theme.write）
```

- 只读（列 / 读）需 `theme:read`；删除需 `theme.write`。内置主题（light / stone / leaf / dark / nord-dark）不可删；删除不存在的条目返回 404。
- 类型见 SDK `sdk/plugin/theme_host.go`。

## 宿主推荐与 Jev 标签 Host 方法

插件凭自身 token 经 SDK `Host` 读取推荐设置与受控标签库，也能为自绘推荐界面补报曝光/停留信号：

```go
func (h *Host) HostTags(ctx, includeCandidates bool) ([]plugin.HostTag, error)                 // entries:read
func (h *Host) HostEntryTags(ctx, entryID string) ([]plugin.HostEntryTag, error)              // entries:read
func (h *Host) HostRecommendPreferences(ctx) (plugin.HostRecommendPreferences, error)         // entries:read（只读）
func (h *Host) HostRecordImpressions(ctx, entryIDs []string) (int, error)                     // entries:write，单次最多 200 条
func (h *Host) HostRecordDwell(ctx, entryID string, dwellMs int64) error                      // entries:write，上限 10 分钟
```

- HTTP 端点：`GET /api/plugins/:id/host/tags?includeCandidates=true`、`GET /api/plugins/:id/host/entries/:entryId/tags`、`GET /api/plugins/:id/host/recommend-preferences`、`POST /api/plugins/:id/host/entries/impressions`（`{entryIds}`）、`POST /api/plugins/:id/host/entries/:entryId/dwell`（`{dwellMs}`）。
- 读接口需要 `entries:read`：可读取全局受控标签库（含候选标签、偏好）与只读推荐偏好快照；写接口需要 `entries:write`。
- 曝光/停留写入与宿主前端埋点共用同一份推荐信号（`entry_signals`），超过 200 条的曝光会截断，dwellMs 非法或超上限返回 400。
- 类型见 SDK `sdk/plugin/hostdata.go`（`HostTag`、`HostEntryTag`、`HostRecommendPreferences`）。

## 错误约定

- 联系不上插件（进程没起 / socket 连不上 / 超时 / 报文坏）→ 宿主回 502。
- 插件正常收到请求但报错（参数不对、先选中文字等）→ 宿主回 4xx，`err.Error()` 原样给用户。
- 协议版本不兼容 → 宿主不重启插件，插件卡片显示错误，需要用新 SDK 重新编译。

## 作者工具链（`sdk/cmd/krss-plugin`）

SDK module 内自带最小作者 CLI，在 SDK 目录下运行：

```bash
go run ./cmd/krss-plugin <命令> [参数]
```

| 命令 | 说明 |
| --- | --- |
| `init <dir> --id <id> --name <名称> [--kind basic|sandbox-view] [--description 文本] [--version 0.0.1] [--force]` | 生成插件骨架；`basic` 为最小动作插件，`sandbox-view` 为沙箱自绘视图模板（衔接 [ui.md](ui.md) 逃生舱小节）；目标目录非空且未给 `--force` 时不写文件。SDK 定位顺序：环境变量 `KRSS_SDK_PATH` → 从当前工作目录向上找 module 为 `github.com/kue02/krss/sdk` 的 go.mod → 从可执行位置向上找；定位到后在生成的 `go.mod` 注入本地 `replace github.com/kue02/krss/sdk => <abs path>` 并复制 SDK go.sum，两模板开箱 `validate` + `test` 可离线跑通。**独立发版前**：删掉 `go.mod` 里的本地 `replace` 行及其注释，再 `go mod tidy`。 |
| `validate <dir>` | 静态校验 `plugin.json`：必填项、id 与目录名一致、SemVer、权限词 / 事件名 / replaces、图标写法与本地资产存在性、entrypoint、contributions / views / areas（复用 SDK `NormalizeAreaContributions` 与严格组件树校验）、refresh 名单、i18n 中英齐备、network hosts、dependencies、routes 前缀语法；`provides` 字段校验：内置词放行，自定义 `<pluginId>.<name>` 必须归属本插件命名空间（非法 / 跨命名空间报错，重复声明警告）。有错误退出码 1，仅警告或通过退出码 0。 |
| `test <dir>` | 在插件目录执行 `go test ./...`，输出透传，退出码与 `go test` 一致；跑前自动补齐 SDK 本地 `replace` / go.sum 并 `go mod tidy` 对齐间接依赖（tidy 失败不阻断，告警后继续；缺 `go.mod` 时给出 `go mod init` + 引入 SDK 引导）。 |

契约断言 helper 在 `sdk/plugin/conformance`，插件在自己的 `go test` 里调用：

- `AssertAction(t, action)`：动作身份契约（ID / Label 非空）。
- `AssertInvoker(t, action)`：断言实现 `plugin.Invoker`（界面可直调）。
- `AssertActionResult(t, result)`：校验一次 `InvokeResult` 的 kind / level / refresh / errorCode 合法。

CLI 用法细节见 `sdk/cmd/krss-plugin/README.md`。
