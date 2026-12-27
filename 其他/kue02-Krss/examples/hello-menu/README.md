# hello-menu —— 最小外部插件模板

一个只依赖 SDK、不看宿主源码就能写完、编译、打包、上传的插件示例：条目右键菜单里多一项「打个招呼」。

## 文件

| 文件 | 作用 |
| --- | --- |
| `main.go` | 插件本体：`Meta()` 身份、`Actions()` 动作、`Contributions()` 界面挂点、`Invoke` 回调 |
| `plugin.json` | 磁盘清单：身份、入口、权限、兼容声明（宿主只信这份文件） |
| `hello-menu_test.go` | SDK 契约自检（`conformance`），`go test ./...` 跑通才算合规 |
| `go.mod` | 只 require SDK（版本随 SDK tag 走，见下） |

## 从零写一个插件

1. **拿 SDK**：SDK 随 Krss 仓 `sdk/` 以子目录 module 发布，tag 形如 `sdk/vX.Y.Z`。
   发版后直接：

   ```bash
   go get github.com/kue02/krss/sdk@v0.1.3
   ```

   本机联调（改 SDK 想即时生效）：在插件目录旁放一份 `go.work`，把 SDK 指到本机 Krss 仓的
   `sdk/` 目录（模板见官方插件仓 `go.work.example`）。`go.work` 不进版本库。

2. **写代码**：实现 `plugin.Plugin`（`Meta` / `Actions` / `SettingsSections` /
   `EntryProcessors` / `FetchClassifiers`），需要界面贡献再实现 `ContributionsProvider`。
   接口签名见 Krss 仓 `docs/plugins/go-api.md`。

3. **写清单**：`plugin.json` 与代码里的 `Meta` 对齐；`sdkVersion` 填构建所用 SDK 版本，
   `minHostVersion` 填要求的最低宿主版本（都可省略，省略则宿主不据此拦截）。规则见
   `docs/plugins/manifest.md`「兼容声明」。

4. **跑契约自检**：

   ```bash
   go test ./...
   ```

5. **编译打包**：

   ```bash
   go build -o hello-menu .
   zip -r hello-menu.zip plugin.json hello-menu
   ```

6. **安装**：Krss → 设置 → 插件 →「添加插件」，选中 zip。新装插件默认停用，打开开关后
   宿主启动进程并握手；右键菜单里就会出现「打个招呼」。

## 还能做什么

动作、设置段、正文加工、失败归类、阅读模式抽取、视图、装饰、订阅源图标等扩展点，
见 Krss 仓 `docs/plugins/README.md` 的「插件能扩展什么」一节。
