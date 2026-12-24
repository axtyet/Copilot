# 仓库维护

## AI 助手协作

遵守[仓库协作规则](../AGENTS.md)。只有用户明确要求本次构建时才能构建。开始工作前先告知计划，过程中主动同步进展。

## 本机官方模型配置

官方构建的维护者可在 `Config/OfficialSpeech.local.xcconfig` 设置 `MTSK_OFFICIAL_SPEECH_CONFIG_URL`。使用 Xcode 的可选 include，文件已加入 Git 忽略规则。XCConfig 会把连续的两个斜杠解析为注释，配置示例如下。

```xcconfig
MTSK_URL_SLASH = /
MTSK_OFFICIAL_SPEECH_CONFIG_URL = https:$(MTSK_URL_SLASH)$(MTSK_URL_SLASH)speech.example/config
```

请将真实配置保存在本机并限制文件访问。公开源码构建可以省略这个文件。构建会将配置值写入应用包的 Info.plist，需要公开分发的构建应按要公开的服务地址配置。

## main 合并

所有改动都须通过 Pull Request 合并到 `main`。`cloudmantou` 和 `entyr233` 都可以合并。合并前须解决所有 PR 讨论。合并无需本地审计或 `local-audit/owner` 通过状态。代码审查和测试可按改动范围安排。

两位维护者的合并权限仅适用于 PR。`main` 继续禁止强制推送和删除。

GitHub 上的[合并权限规则](https://github.com/cloudmantou/mtsk-open-source/rules/29342151)和[分支保护规则](https://github.com/cloudmantou/mtsk-open-source/rules/29342146)共同生效。仓库中保留[合并权限配置](../.github/rulesets/main-owner.json)和[分支保护配置](../.github/rulesets/main-audit.json)供查阅。
