# 书源内核 V2 第二阶段

本阶段只调整 Legado 的 JS 对象取值和脚本边界。沿用第一阶段的检测、回放、调试与阅读流程。已有书源无需转换格式。书源导入、登录、网络调度、缓存、JS 运行环境和 XBS 引擎均保持原有实现。

## 兼容性依据

对照两个活跃的 GPL-3.0 项目的固定提交。两个项目都使用 Rhino 1.8.1 和 jsoup 1.16.2，依赖清单均注明升级 jsoup 可能改变选择器语义。iOS 继续使用 JavaScriptCore、已有的 JSONPath 和 HTML 解析器，只对照可观察行为，不引入 Android 依赖或拷贝实现。

| 参照 | JS 对象取值 | 已知差异 |
| --- | --- | --- |
| [Legado-E](https://github.com/Luoyacheng/legado-E/blob/e5df4aa2afe7edb6e90bb7ac6920c0bf0c06ec01/app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeRule.kt#L213) · [依赖](https://github.com/Luoyacheng/legado-E/blob/e5df4aa2afe7edb6e90bb7ac6920c0bf0c06ec01/gradle/libs.versions.toml) | 优先直取属性 | JSONPath 2.10.0。显式路径也可能被解释为字面键名 |
| [Legado with MD3](https://github.com/HapeLee/legado-with-MD3/blob/a23a34594ce44057cf35ec3507a9904735d8a94a/app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeRule.kt#L210) · [依赖](https://github.com/HapeLee/legado-with-MD3/blob/a23a34594ce44057cf35ec3507a9904735d8a94a/gradle/libs.versions.toml) | 根据规则模式执行 JS 或 JSONPath | JSONPath 3.0.0。[上游回归用例](https://github.com/HapeLee/legado-with-MD3/blob/a23a34594ce44057cf35ec3507a9904735d8a94a/app/src/test/java/io/legado/app/model/analyzeRule/AnalyzeRuleFastPathReproTest.kt)覆盖列表项书名、作者列表和 JS 表达式 |

## 规则约定

- [规则解析器](../mtsk/Core/SourceEngine/LegadoRuleGrammar.swift)保留显式 JSONPath 标记。对 JS 返回的对象，`meta.name` 依旧按完整键名查找，`$.meta.name` 和 `@json:$.meta.name` 读取嵌套路径，`@js:result.meta.name` 执行脚本。普通 JSON 文档、HTML 节点、数组和 JS 原生对象各自的来源标记不变。
- [取值逻辑](../mtsk/Core/SourceEngine/LegadoRuleEngine.swift)由字段规则、`java.getString` 和 `java.getStringList` 共用。传入临时对象只影响这次取值，`java.setContent` 会更新后续取值的内容。保留原生对象只处理第一条子规则的语义。
- [脚本边界扫描](../mtsk/Core/SourceEngine/LegadoScriptScanner.swift)只识别范围。字段与[请求 URL](../mtsk/Core/SourceEngine/LegadoAnalyzeURLRuntime.swift)共享 `<js>`、`@js:` 和 `{{…}}` 的定位，分别沿用字段替换顺序与 URL 占位符编码。JS 字符串、注释、正则和模板字符串里的标记不应切断外层脚本。JS 之外的 `##` 仍按原有分段规则替换。扫描器不执行脚本，也不承担完整 ECMAScript 语法校验。
- 未闭合块不作为完整脚本分段。在字段中保留 XPath 的 `//`，在 URL 模板中按 JS 行注释处理。允许脚本结尾注释后继续接脚本或字段。模板内部的引号、`@put` 和 `</js>` 不能改变外层规则。新增规则应先提供离线失败输入，避免按站点名称判断。

## 回归和回退

[专项测试](../mtskTests/LegadoKernelV2CompatibilityTests.swift)覆盖脚本和规则组合。[工作流测试](../mtskTests/SourceReadingWorkflowTests.swift)通过离线请求和临时数据库验证导入、检测、回放、调试与打开正文。JS 目录用例只提供嵌套字段，正文还依赖目录写入的章节变量。普通 JSON、XBS 和单文件 JS 样例继续独立运行。

合入前按 [E01](测试与回归验证规范.md) 验证。离线样例不代表所有线上书源。若发现兼容性回归，可单独回退第二阶段提交并重跑同一组样例，无需迁移书源或修改用户数据。
