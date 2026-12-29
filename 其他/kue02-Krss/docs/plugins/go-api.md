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
    Transport      string   `json:"transport,omitempty"`      // builtin | http
    DefaultEnabled *bool    `json:"defaultEnabled,omitempty"` // nil = 默认启用
    Permissions    []string `json:"permissions,omitempty"`
    Replaces       []string `json:"replaces,omitempty"`       // 申请接管的核心设施，见下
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

`InvokeResult` 可带 `Message/Level/Refresh`，以及 `Files []ExportFile`（导出文件，需要 `export` 权限）。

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

## 错误约定

- 联系不上插件（进程没起 / socket 连不上 / 超时 / 报文坏）→ 宿主回 502。
- 插件正常收到请求但报错（参数不对、先选中文字等）→ 宿主回 4xx，`err.Error()` 原样给用户。
- 协议版本不兼容 → 宿主不重启插件，插件卡片显示错误，需要用新 SDK 重新编译。
