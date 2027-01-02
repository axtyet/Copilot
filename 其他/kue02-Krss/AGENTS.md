# AGENTS.md —— Krss 项目规则

## 子树并行修改与集成（必须遵守）

- 流程与强制规则见 `docs/subtree-parallel-workflow.md`
- 除非用户明确要求「直接在主树做」，否则一律按该文档执行。

## 一、必须遵守（违反即验收不合格）

1. **界面、动画、动效、样式优先用 HeroUI v3（https://heroui.com/），HeroUI 没有的照 Nextflux 的既有实现补**，不手搓复刻、不自创风格；
   取值要量 computed style，不许凭肉眼估。动手前先查 HeroUI 有无现成组件：`https://heroui.com/react/llms.txt`（索引）、
   `https://heroui.com/react/llms-full.txt`（完整）、`https://heroui.com/react/llms-components.txt`（仅组件）、
   `https://heroui.com/react/llms-patterns.txt`（模式片段），或 MCP `heroui-react`、`.agents/skills/heroui-react/`。
   HeroUI 没有的（右键菜单、图片灯箱、跑马灯等）照 Nextflux 实现补，不算违规。参考：`docs/references/nextflux/`（源码）、
   http://192.0.2.1:3100（线上实例，需登录）、`docs/references/folo/`（信息流形态）、`docs/dev/移植笔记.md`（已对齐的实测值）。
   HeroUI 版本升级先在草图验 API 变化（3.0→3.2 的 Modal API 变更即教训），再进真项目。**这条不满足 = 直接不合格。**
2. **任务先记进 `docs/dev/todo.md`，做一项勾一项**，提交与汇报能对应到条目；**一批做完就把该批整段归档到 `docs/dev/archive/`**，`todo.md` 只留「未完成 + 待观察 + 待拍板」。
3. **全部实测**：后端真打接口、前端用 ego-browser 在浏览器里真点；没有实测证据不许勾，实测数字写回 `docs/dev/todo.md` 或 `docs/dev/变更记录.md`。
4. 用户说"去看 xxx"就必须去看，看完给结论。
5. 收尾自查：不许留"没测 / 没做完 / 有 bug"的勾选；拿不准的标进 `docs/dev/todo.md` 的「待观察」。

## 二、文档分工

`docs/dev/todo.md` 唯一任务清单（只留未完成/待观察/待拍板，完成批次进 `docs/dev/archive/`） · `docs/dev/IDEA.md` 想法/需求/决策/边界（不记进度） ·
`docs/dev/变更记录.md` 批次流水 + 实测证据 · `docs/dev/移植笔记.md` 技术细节与坑 · `docs/dev/自动化-过滤规则.md` 过滤模块 ·
`docs/dev/发版规则.md` 发版总规则（Krss 本体 / SDK / 官方插件，**每次发版前必读**） · `docs/dev/发版.md` Krss 本体发版细则 · `AGENTS.md` 代码规范。

发版规则（总规则见 `docs/dev/发版规则.md`，Krss 本体细则见 `docs/dev/发版.md`）：版本号严格 Semantic Versioning 2.0.0（只 `MAJOR.MINOR.PATCH` 三段，禁四段），只改 `frontend/package.json` 与 `backend/internal/config/config.go` 两处；发布说明照 Keep a Changelog 1.1.0（`CHANGELOG.md` 为准，`docs/releases/v<版本>.md` 复制其版本节），**只写更新了什么，不出现批次号/内部编号**。顺序：功能先提交 → bump 版本 + 发布说明 → `git tag v<版本>` → 推 `main` 与 tag。
Docker 镜像同流程：tag 一推 `release.yml` 同时构建推 `ghcr.io/kue02/krss`（amd64+arm64）；发完必须核对 `:<版本>` 与 `:latest` 同 digest、且与上一版不同，不许只看 CI 绿就报「发版完成」。
SDK 与插件规则同样见 `docs/dev/发版规则.md`：SDK 在最新已发布 `sdk/v*` tag 上递增（不跟 Krss 应用版本）；官方插件按单插件独立发版，版本 `0.0.1 → 0.0.2 → … → 0.0.9` 依次进位，tag 形如 `<plugin-id>/v<版本>`；三条版本线禁止串号。
发版/改插件前自动检查（`krss-plugins/scripts/check-compat.py`，CI 与插件发布工作流必跑）：不得全仓抬高旧插件的 `sdkVersion` / `minHostVersion`；已发布版本声明不可变，要改必须递增插件版本；宿主 `SDKMinCompatibleVersion` 必须保持 0.1.3（与已发布插件历史最低 SDK 一致，测试 `TestSDKMinCompatibleVersionBaseline` 卡住）；`publish` 插件必须有 README / 当前版本 CHANGELOG 节 / icon。`--fix` 可自动恢复误改声明。Krss 开发版版本线固定以 `1.` 开头，`docker-build.yml` 会拦截 0.x 等异常计算。

## 三、代码与提交

- 后端 Go：`modernc.org/sqlite`（无 CGO）、黑盒测试（`package xxx_test` + testify `require`）、mock 用 `make gen` 重生成、
  接口改动跑 `swag init`；只动必要的一处、不改既有行为语义。新开的口子（新接口 / 新迁移 / 新字段）要写清理由。
- **两条入库路径都要检查**：`refresh_service.saveEntries()` 与 `feed_service.Add()`（任何「入库后要做事」的功能都躲不过这条）。
- 前端 React/TS：禁止 `any`；i18n 中英必须同步；HTML 渲染走 `unified` + `rehype` 管道。
- 提交规范：Conventional Commits + 简体中文标题；**只 `git add <具体路径>`**，不要 `-A` / `git add .`；`main` 历史只前进。
- **提交信息禁止出现 `Co-Authored-By: Hermes Agent`**：该署名邮箱绑定了无关的 GitHub 账号，会把合著算到别人头上、污染仓库 Contributors 图（2026-11-22 已因此重写历史清除一次）。协作署名只写真实贡献者，或干脆不写。
- 迁移编号：**不要写死数字，取 `backend/internal/db/migrations.go` 里最后一个 `Migration` 号 +1**（历史上 21 过滤 / 25 视图图标 / 26 代理 / 27 MCP）。给**已经跑过迁移的开发库**补字段要**新建号**，不要改已应用的迁移（`addColumnIfMissing` 在已迁移副本上不会再生效，表现是「改了没反应」）。**每新增一条迁移必须同步把 `backend/internal/db/migrations.go` 的 `SchemaVersion` +1**（写入 SQLite `PRAGMA user_version`；更新器/回滚与 `db.Open` 的 schema 守卫都依赖它，漏加会让新库被旧二进制当成兼容版本打开）。
- **前端 dev server 连后端必须带 `KRSS_DEV_BACKEND`**（`vite.config.ts` 默认目标是 `localhost:8090`）：`KRSS_DEV_BACKEND=http://127.0.0.1:<后端端口> bunx vite --port <端口>`，不设则页面所有 `/api` 请求「Not Found」。Vite 的模块图缓存偶尔会继续跑旧组件实例（磁盘文件与 `curl` 取到的模块都已是新代码、页面却不变），改完组件没反应先重启 dev server 再排查。
- 质量门（提交前）：后端 `cd backend && make test && make lint`（`PATH="$HOME/go/bin:$PATH"`；接口改过记得 `make gen` 重生成 mock、`swag init` 重生成文档）；前端 `cd frontend && bun run test`（退出码必须 0）+ `bunx tsc -b`。

