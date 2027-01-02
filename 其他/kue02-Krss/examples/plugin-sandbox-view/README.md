# plugin-sandbox-view · 最小沙箱自绘视图示例

Krss 插件的「逃生舱」形态：宿主没有现成的界面形状（自绘列表 / 看板 / 工具条 /
自定义布局），插件把整页 UI 画在一个沙箱 iframe 里，通过 bridge 与宿主通信。

## 目录结构

```
plugin-sandbox-view/
├── plugin.json            # 清单：身份 / 权限 / 视图声明（views[].kind = custom）
├── main.go                # Go 侧：Meta + UIAssets（embed ui/），无动作 / 设置段
├── plugin-sandbox-view_test.go  # 契约自检（conformance）
├── go.mod
└── ui/
    ├── index.html         # 沙箱页面入口（相对 /api/plugins/<id>/ui/）
    ├── app.js             # bridge 调用与渲染
    └── style.css          # 自有样式（宿主主题变量）
```

## 最小接入步骤

1. **清单声明自绘视图**（`plugin.json`）：

   ```json
   {
     "id": "plugin-sandbox-view",
     "transport": "http",
     "entrypoint": "./plugin-sandbox-view",
     "sdkVersion": "0.2.0",
     "permissions": ["ui:custom", "entries:read", "entries:write"],
     "views": [
       {
         "id": "sandbox-demo",
         "label": "自绘页示例",
         "icon": "sparkles",
         "kind": "custom",
         "entry": "index.html"
       }
     ]
   }
   ```

   - `ui:custom` 是自绘入口的承诺：没声明它，注册表会把 custom 视图直接丢掉；
   - `entry` 指向插件包内 `ui/` 下的 HTML；`views[].kind` 取 `declarative` / `custom`。

2. **Go 侧只做两件事**：`Meta()` 与清单对齐；`UIAssets()` 返回 embed 出来的页面资源
   （见 `main.go`）。本示例不需要实现任何自动化动作 / 设置段 / 阅读期加工。

3. **页面接 bridge**：`./bridge.js` 与 `./plugin-ui.css` 由宿主在 `/api/plugins/<id>/ui/`
   下提供，插件包内不用带。页面里能调的原语见下一节。

4. **跑契约自检**：`go test ./...`。

## 页面里用到的 bridge 调用

| 用途 | 调用 | 权限门 |
| --- | --- | --- |
| 拿宿主上下文（locale / 已授权权限 / 当前条目·订阅） | `krss.onInit(init => …)` | — |
| 主题变化订阅 | `krss.onTheme(theme => …)` | — |
| 拉一批条目（只回身份与展示字段，含 `read` / `starred`，不下发正文） | `krss.entries.query({ limit: 30 })` | `entries:read` |
| 标记已读 / 未读 | `krss.entries.setRead(entryId, read)` | `entries:write` |
| 星标 / 取消星标 | `krss.entries.setStarred(entryId, starred)` | `entries:write` |
| 打开条目（宿主阅读器） | `krss.navigate({ entryId })` | — |
| 打开宿主设置（插件标签页） | `krss.navigate({ settings: true })` | — |
| 复制文本到系统剪贴板 | `krss.copyText(text)` | — |
| 系统浏览器打开外部链接 | `krss.openExternal(url)`（仅 http/https） | — |
| 宿主提示条 | `krss.toast(message)` | — |

## 选型：什么时候用声明式，什么时候自绘

- **优先 areas / 声明式**：界面形状宿主已经有（条目卡片、右键菜单项、设置段、订阅源
  编辑面板、详情侧边栏……），插件只提供数据、文案、动作。风险最低：不碰 DOM、不出网、
  样式跟随宿主主题。
- **自绘（沙箱 iframe）**：宿主没有这个形状——例如自绘看板、自定义工具条、非标准列表
  布局、需要内部交互状态的复合面板。沙箱隔离在 iframe 内，坏样式 / 坏脚本不会拖垮宿主；
  数据只能走 bridge，权限按 manifest 声明、授权才放行。
- 自绘页不是「万能入口」：需要读正文、写订阅源 / 规则、调宿主原生弹层等能力时，先查
  bridge 有没有对应原语；没有再评估回宿主补通用能力，不要在插件里绕。

## 构建 / 打包 / 安装

```bash
go build -o plugin-sandbox-view .
zip -r plugin-sandbox-view.zip plugin.json plugin-sandbox-view
# Krss → 设置 → 插件 →「添加插件」，选中 zip；新装默认停用，打开开关后视图切换器里出现本视图
```

## 已知限制

- `entries.query` 回执带 `read` / `starred` 已读 / 星标状态；页面以此为初始态，会话内的
  翻转只做乐观覆盖，刷新后以宿主回执为准。
- `navigate({ settings: true })` 打开宿主设置弹窗的插件标签页；暂不支持直接展开某一个
  插件的设置卡片。
- 正文不在列表回执里：需要正文时另走 `krss.entries.get(id)`，且需要 `entries:full` 权限。
