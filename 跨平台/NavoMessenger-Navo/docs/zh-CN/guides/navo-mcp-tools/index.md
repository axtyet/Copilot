---
layout: "product"
nav_exclude: true
lang: "zh-CN"
permalink: "/zh-CN/guides/navo-mcp-tools/"
view: "mcp"
kind: "guide"
title: "如何给一个助手连接 MCP 服务并逐次审批工具？"
short: "MCP 工具"
description: "全局连接、单助手启用和会话审批是三层设置。连接成功后仍可拒绝某一次操作。"
steps:
  - "在「工具与技能 → MCP」添加可信服务，检查地址、授权范围和发现的工具。"
  - "编辑目标助手，选择需要的服务。允许会话自定义时，再核对当前会话权限。"
  - "用无副作用的查询测试审批，先取消一次，再查看执行状态。用完断开连接并按需撤权。"
question: "手机上找不到会话权限怎么办？"
tip: "先打开具体对话，再到「数据与隐私」检查。外部账号授权也要到服务商处核对。"
example: "让文件工具「列出测试目录里两个 PDF 的文件名」。如果审批框申请重命名文件，先拒绝，再核对工具名称和参数。"
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "添加 MCP"
  - "MCP服务器"
exercise: true
---
