---
layout: "product"
nav_exclude: true
lang: "zh-CN"
permalink: "/zh-CN/guides/navo-ai-memory/"
view: "memory"
kind: "guide"
title: "如何让 AI 助手忘记旧偏好，同时保留指定的背景资料？"
short: "记忆与背景"
description: "助手记忆、用户画像、历史检索和世界书各有用途。删除一条记忆后，历史消息里仍可能出现原信息。"
steps:
  - "打开「AI 设置 → 记忆」，定位并删除过时的条目。"
  - "进入该助手的记忆设置，核对用户画像、自动整理和跨会话检索。自动整理可能另调模型。"
  - "检查世界书中是否有相同的触发词和背景，再新建普通对话验证。"
question: "为何临时对话仍知道我以前的偏好？"
tip: "临时会话禁止写入新记忆，但可能读取既有记忆。在助手设置里检查读取范围。"
example: "先问「5 公里有多远」，再加上「徒步路线」重复提问。如果只在第二次换算成英里，就去世界书查「徒步路线」触发的条目。"
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "记忆"
  - "世界书"
exercise: true
---
