# cli-translate-demo（cli-json 示例）

一个 `transport: "cli-json"` 的最小翻译插件：不起常驻进程，宿主在每次翻译调用时
短生命周期拉起 `./translate.sh`，请求 JSON 走 stdin、响应 JSON 走 stdout。

## manifest 字段（`plugin.json`）

| 字段 | 说明 |
| --- | --- |
| `transport` | 固定 `"cli-json"` |
| `permissions` | 契约所需权限词；翻译通道为 `translate.text` |
| `cli.contract` | 契约名，首批仅 `"translate"` |
| `cli.command` | 插件目录内的相对可执行脚本路径（拒绝绝对路径 / `..` 穿越 / 符号链接） |
| `cli.args` | 静态参数数组，元素可含占位符；每个占位符解析后仍是**单独一个 argv 元素** |
| `cli.timeoutMs` | 单次超时，100–30000，缺省 8000 |
| `cli.maxOutputBytes` | stdout 读取上限，1KiB–10MiB，缺省 256KiB |
| `cli.provider` | 对外暴露的 Provider `id` / `label` |

### 支持的参数占位符

`{{targetLang}}`、`{{sourceLang}}`、`{{providerId}}`、`{{text}}`（首条文本）、
`{{texts}}`（全部文本的 JSON 数组）、`{{request}}`（完整请求 JSON）。

## stdin / stdout 报文

**stdin（宿主 → 命令）**

```json
{
  "request": { "texts": ["hello"], "targetLang": "zh", "sourceLang": "en" },
  "settings": { "key": "插件自己的 settings.json" }
}
```

**stdout（命令 → 宿主，成功）**

```json
{ "texts": ["你好"] }
```

**stdout（失败，可选结构化错误）**

```json
{ "errorCode": "upstream_error", "error": "上游翻译服务不可用" }
```

非零退出码：stderr 截取前 4KiB 拼成可读错误；超时按 `timeoutMs` 强杀进程组。

## 安全边界（与宿主实现同口径）

- 命令**不经 shell**，argv 逐个元素传入；参数里的空格 / 引号 / `;` / `|` 都是普通字符。
- 命令必须落在插件目录内：相对路径、非符号链接、普通文件、带可执行位。
- 环境变量最小白名单（`PATH` / `LANG` / `TZ` / 代理 / 证书等），`HOME` / `TMPDIR`
  指到插件目录内；不透传宿主 token / 凭证。
- **残留边界**：CLI 自己发起的出网连接宿主拦不住。需要出网的命令必须在
  `permissions` 声明 `network` 并在 `network.hosts` 列域名，走既有授权门禁。
- 插件设置值只随 stdin 交给命令自身，不进宿主日志 / 诊断。
