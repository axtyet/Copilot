# cli-sync-demo（cli-json · 同步源契约）

`transport: "cli-json"` 的第二个示例：宿主不起常驻进程，每次同步调用短生命周期拉起 `./sync.sh`，请求 JSON 走 stdin、SyncResponse 从 stdout 取回，映射到既有 SDK 同步源契约（`sync.source` 能力派发）。

## 报文形状

- **stdin**（信封）：
  ```json
  { "request": { "op": "feeds", "iconHashes": {} }, "settings": {} }
  ```
- **stdout**（`SyncResponse`，op=feeds 的完整订阅清单快照）：
  ```json
  { "op": "feeds", "feeds": { "feeds": [] } }
  ```
  真实插件在 `feeds.feeds` 里逐条返回远端订阅（`key` 为稳定主键，`url` / `title` / `siteUrl` 等可选）。
- **失败**：
  - 契约结构化错误：`{ "error": { "code": "rate_limited", "message": "可读原因" } }`
  - 扁平错误：`{ "errorCode": "upstream_error", "error": "可读原因" }`

## 边界

- 命令不经 shell、argv 逐元素传入、工作目录 = 插件目录、环境变量最小白名单。
- 脚本自己发起的出网连接宿主拦不住：需要出网时必须在 manifest 声明 `network` 权限与 `network.hosts`，授权门禁与 http 轨一致；本示例不联网，故不声明。
- 本示例只演示 `feeds` 轻量快照；`pull`（条目增量）等其它 op 的回执形状见 SDK `SyncResponse` / `SyncPullResult`。
