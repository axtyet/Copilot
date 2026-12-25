# 代理作用域（不依赖订阅的出网规则）设计稿

> 状态：**A+B 已实现**（2026-12-01，分支 proxy-scope）；C（插件 manifest 声明）待定。
> 实现与初稿的差异见文末「11. 实现注记」。

## 1. 要解决什么

现在代理只按「订阅 → 文件夹父级链 → 全局」解析。没有订阅上下文的调用（主题仓库、插件市场、VS Code、视频分片/图片）只能吃全局档，无法单独指定直连/代理。

## 2. 解析优先级（统一一套）

1. 调用方显式指定（插件 manifest 声明 / 单次请求参数）
2. 域名规则（新增 `proxy_rules`）
3. 订阅 → 文件夹父级链
4. 全局

显式 `direct` / `proxy` 直接决定，不再进入智能档；`smart` 才使用「先直连、不通代理 + 域记忆」。

## 3. 数据模型

```sql
CREATE TABLE proxy_rules (
  id INTEGER PRIMARY KEY,       -- snowflake（与全库一致，不用 AUTOINCREMENT）
  pattern TEXT NOT NULL COLLATE NOCASE UNIQUE, -- 精确主机或 *.后缀，例如 api.example.com / *.example.com
  mode TEXT NOT NULL,           -- 'direct' | 'proxy' | 'smart'
  proxy_config TEXT,            -- 可选，指定节点；空 = 用全局节点
  enabled INTEGER NOT NULL DEFAULT 1,
  sort_order INTEGER NOT NULL DEFAULT 0, -- 同域多条时先匹配者优先
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX idx_proxy_rules_enabled ON proxy_rules(enabled, sort_order);
```

匹配规则（已用测试钉死）：`api.example.com` 只匹配自身；`*.example.com` 匹配 `example.com` 本身和所有子域；大小写不敏感、忽略端口和尾点；精确规则永远优先于通配，通配之间按后缀长度降序。`*.com` 这类公网 TLD 级通配直接拒绝（会误伤整个后缀）；但家庭/内网常见的单标签私网后缀 `*.lan`、`*.local`、`*.internal`、`*.home` 等放行（NAS 部署要按整个私网后缀设规则），名单见 `model.IsAllowedWildcardBase`。

## 4. 网络层

- 新增 `pkg/network` 的「按请求路由」RoundTripper：`RouteTransport`，每次 `RoundTrip` 用 `req.URL.Hostname()` 调 `RouteResolver.Resolve(ctx, host, feedID)`，再按结果取/复用对应 transport（direct / proxy / smart）。
- 实际实现没有新增 `NewHTTPClientForRoute` 等并行入口，而是让 `NewHTTPClient` / `NewHTTPClientForFeed` / `NewHTTPClientGlobal` / `NewMediaHTTPClient` 在解析器实现 `RouteProvider` 时**自动套 `RouteTransport`** —— 这样媒体、插件代抓、playurl、主题仓库、webhook/bark、更新检查等所有 HTTP 出网路径一次性生效，不会漏接。`TestProxy` 主动绕过域名规则（测的是「配置的那条代理通不通」）。
- `ProxyService.FetchMedia*` 的媒体档仍是长连接 + 首字节超时 + Range 透传；`PluginNetService.clientFor`、`BilibiliPlayService` 无需改调用点。
- **azuretls 已接入**：`NewAzureSessionForURL(ctx, rawURL, feedID, timeout)` 在建会话前按目标域名解析（域名规则 → 订阅/文件夹 → 全局）；智能档按域记忆或 1.5s 直连探测选腿。正文全文抓取（带 feedID，走 域名规则 → 订阅/文件夹 → 全局）与 Anubis 验证（当前无 feedID，走 域名规则 → 全局）已改用这条；`NewAzureSession*` 无目标域的旧入口仍按订阅/全局。

## 5. 插件声明

插件 manifest 增加可选：

```json
{ "network": { "proxy": "inherit" } }   // inherit | direct | proxy | smart
```

`inherit`（默认）→ 域名规则 → 全局。服务端忽略未知值并按 `inherit` 处理；插件不能指定节点地址，只能选模式。

## 6. 接口

- 实际路由：`GET/POST /api/proxy/rules`、`PUT/DELETE /api/proxy/rules/:id`（JWT 登录态，与 `/proxy/sources` 同权限）；响应 id 为字符串（snowflake 超出 JS Number 安全范围）。重复 pattern 返回 409，更新/删除不存在的 id 返回 404。
- 规则变更后无需重启：解析器每请求现读（与现有代理解析一致）。媒体 transport 缓存 key 含最终代理 URL，换规则自然换 key；普通档是 one-shot transport，不复用旧连接。

## 7. 前端

网络设置页新增「代理规则」区块：列表（域名 / 模式 / 是否启用 / 排序）、新增编辑弹窗、删除、启用开关；i18n 中英同步。

## 8. 分阶段

- A：后端表 + 解析器 + RouteTransport + 媒体/插件接入（先 API/curl 实测）
- B：设置页 UI + 导入导出
- C：插件 manifest 声明 + 文档

## 9. 风险

- 改动所有出网链路，回归面大：需要覆盖 feed 抓取、playurl、插件代抓、媒体 Range/206、重定向、SSRF 白名单。
- 域名匹配边界（是否含子域、端口、IPv6）必须先用测试钉死。
- transport 缓存 key 需包含 mode + 代理地址，避免换规则后复用旧连接。

## 10. 已拍板（实现按此落地）

- 域名规则与订阅设置冲突：**域名规则优先**。
- 允许规则指定独立代理节点（复用 `ProxyOverrideConfig`，密码掩码出接口）。
- 匹配为后缀/精确匹配；规则数量目前不限（建议 ≤200 条；每请求 ListEnabled 一次，表小可接受，后续可加版本号缓存 + 写时失效）。

## 11. 实现注记

- 代码位置：`backend/internal/model/proxy_rule.go`、`backend/internal/repository/proxy_rule_repository.go`、`backend/internal/service/proxy_rule_service.go`、`backend/internal/handler/proxy_rule_handler.go`、`backend/pkg/network/route_transport.go`；迁移 45。
- 前端：`frontend/src/components/settings/ProxyRulesSection.tsx`（设置 → 网络）。
- 行为变更：`NewHTTPClient` 以前只取裸全局 URL（智能档会退化成强制代理），现在统一经 `ProxyURLForHost` → `GlobalProxyURL`，会保留 `smart:` 语义；即所有 HTTP 出网链路都受域名规则与全局智能档影响，属有意统一。
- 已做：插件 manifest 的 `network.proxy` 声明（C 期，inherit/direct/proxy/smart，压过域名规则，不能指定节点）。
- 未做：规则导入导出；IPv6 字面量规则（匹配层已忽略端口，但规则语法暂不接受 `:`）；IDN 域名（规则只接受 ASCII/punycode，Unicode 输入会被拒绝，避免存进永不匹配的规则）。
