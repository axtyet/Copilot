# 站点凭证 e2e 烟测说明

统一站点凭证层（`site.<site>.credentials`，JSON 字段表 `{field: value}`，cookie / token / apiKey 等任意字段通用）的端到端只读冒烟方案与本轮实测记录。

## 文件清单

| 文件 | 作用 |
| --- | --- |
| `backend/internal/service/site_credential_smoke_test.go` | Go 冒烟用例，`//go:build smoke` 标签，默认不进 `go test ./...`；环境变量门控开启 |
| `scripts/smoke-site-credentials.sh` | 一键编排脚本：跑 Go 冒烟；可选 `--http` 起临时后端走真实 API 链路 |

## 覆盖范围

1. **服务层读写往返**（假 Cookie，仅验链路）：保存收藏账号 → 统一凭证层共享 → 视图读回 → 退出清理；含通用字段（`apiKey`）读写与删除。
2. **公开只读接口可达性**：不携带 Cookie 访问各站点自身信息接口，验证未登录被正确拒绝。
3. **真实登录态解析**（可选）：仅当环境变量提供真实 Cookie 时调用上游只读「自身信息」接口；解析失败按失败处理，不误报成功。
4. **真实后端 API 链路**（`--http`）：临时数据目录 + 随机空闲端口起后端，注册临时账号 → 未登录 401 → PUT/GET 凭证往返 → 清空校验。

## 运行方式

```bash
# 默认：服务层 + 公开只读冒烟（不起后端）
./scripts/smoke-site-credentials.sh

# 追加真实后端 API 链路（临时库 / 随机端口，结束自动清理）
./scripts/smoke-site-credentials.sh --http

# 直接跑 Go 用例
cd backend && KRSS_SMOKE=1 go test -tags smoke ./internal/service/ \
  -run 'TestSiteCredentialSmoke' -v -count=1
```

### 真实登录态冒烟（可选）

提供对应环境变量后，脚本会把变量透传给 Go 用例；未提供的站点跳过并记录「未执行」：

| 环境变量 | 站点 | 上游只读接口 |
| --- | --- | --- |
| `KRSS_SMOKE_BILIBILI_COOKIE` | B站 | `GET https://api.bilibili.com/x/web-interface/nav` |
| `KRSS_SMOKE_ZHIHU_COOKIE` | 知乎 | `GET https://www.zhihu.com/api/v4/me` |
| `KRSS_SMOKE_X_COOKIE` | X | `GET https://x.com/i/api/1.1/account/settings.json` |

```bash
export KRSS_SMOKE_BILIBILI_COOKIE='<浏览器 Cookie 原文>'
./scripts/smoke-site-credentials.sh --http
```

## 约束与口径

- **只读**：上游只发 GET 自身信息 / 公开主页接口；不收藏、不点赞、不写评论、不改上游设置。
- **脱敏**：Cookie 只输出长度与 `sha1` 前 8 位指纹，日志与断言信息中不回显原文；临时账号密码仅存于本次临时库。
- **隔离**：临时数据目录走 `mktemp -d`，端口随机选取并显式避开 18328 预览服务；退出时杀进程、删目录，不读写既有数据目录，不碰 `/tmp/krss-plugin-completion-data`。
- **失败不误报**：真实 Cookie 解析失败（过期 / 风控 / 格式错误 / 昵称为空）直接判失败；未提供 Cookie 只跳过，不算通过。
- **退出码**：`0` 全部通过；`1` 断言或上游失败；`2` 环境 / 用法错误。

## 本轮实测记录（2026-12-27，基线 `659e2397`，macOS arm64）

### 已执行并通过

- 服务层读写往返：`TestSiteCredentialSmoke_ServiceRoundTrip` PASS（SQLite 内存库，假 Cookie）。
- 公开只读可达性：
  - B站 nav：HTTP 200，`code=-101`、`isLogin=false`（未登录被正确拒绝）；
  - 知乎 `/api/v4/me`：HTTP 401（可达，未登录拒绝）；
  - X `account/settings.json`：连接超时 8s，不可达（见下方边界）。
- 真实后端 API 链路（`--http`）：临时后端启动 → 未登录访问凭证接口 HTTP 401 → PUT 假 Cookie 后 `configured=true`、Cookie 往返一致 → 清空后 `configured=false`，全部通过。

### 未执行：真实登录态冒烟

**本机未发现可用的真实站点凭证**：环境变量未设置，本机与既有预览库的 settings 中均无 `site.<site>.credentials` / 收藏账号 Cookie 键（只读核对，未打印任何值）。因此本轮**未执行 B站 / 知乎 / X 的登录态解析冒烟**，上述跳过项不构成任何「已登录」结论。

补做方式：按上表导出对应 `KRSS_SMOKE_*_COOKIE` 后重跑脚本；若 Cookie 过期或触发风控，用例会直接失败并在日志给出上游错误。

## 已知边界与限制

- **退出不清非 cookie 字段**：收藏模块退出（`LogoutSiteCookieAccounts`）只清统一凭证层的 `cookie` 字段，`token` / `apiKey` 等其它字段保持不动（现有产品语义，用例已按此断言）。
- **X 网络不可达**：本机网络环境下 `x.com` 连接超时（8s），公开探测与登录态解析均无法执行；需在可访问 X 的网络环境补做。
- **知乎风控**：`/api/v4/me` 对异常 UA / 高频请求可能返回 403 / 风控页；冒烟用例只校验「未登录不返回资料」，不绕过风控。
- **超时**：单个上游请求 8–10s 上下文超时；网络抖动可能把可达性用例判失败，重跑即可区分偶发抖动。
- **脚本口径**：shell 字符串里变量紧邻全角括号时必须用 `${VAR}` 花括号包裹（否则当前 bash 环境会把后续 UTF-8 字节误并入变量名报 unbound）；脚本内已全部规避。
