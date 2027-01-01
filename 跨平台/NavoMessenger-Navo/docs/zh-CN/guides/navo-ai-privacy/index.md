---
layout: "product"
nav_exclude: true
lang: "zh-CN"
permalink: "/zh-CN/guides/navo-ai-privacy/"
view: "privacy"
kind: "guide"
title: "Navo 会把哪些消息发给 AI？如何暂停请求？"
short: "AI 与聊天隐私"
description: "实际接收方取决于任务及所选模型。生成建议也会发起请求，即使最后没有发送 Telegram 消息。"
steps:
  - "在「AI 助手 → 设置 → Telegram」逐项查看所用模型。总结可能会发送消息片段。点「AI 起草」时就可能传出原文，预览草稿前请求就已发起。"
  - "只想停一个聊天的代发，就把它切回「手动」。在 Telegram 设置里打开「暂停 AI 请求」还会暂停无需模型的固定回复。独立的翻译服务请另查设置。"
  - "分别检查本机记录、助手记忆、已启用的诊断日志和外部服务的保留设置。"
question: "删掉本机记录会撤回请求吗？"
tip: "不会。检查服务商的删除选项。旧配置可能指向 NVIDIA 或 Ollama，先核对当前接收方。"
example: "假设群里开启了 7 天自动删除。总结或简报包含定时删除消息时，Navo 不写入 AI 记录和结果缓存。重新生成会再次消耗额度，服务商的留存另按其规则处理。"
message_scope: true
published_on: "2026-12-21"
last_modified_at: "2026-12-31"
buttons:
  - "暂停 AI 请求"
  - "自动回复执行设备"
---
