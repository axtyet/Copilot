---
layout: "product"
nav_exclude: true
lang: "zh-CN"
permalink: "/zh-CN/guides/navo-ai-workspace/"
view: "workspace"
kind: "guide"
title: "怎样让 Navo AI 只读取一个文件夹？"
short: "工作区权限"
description: "工作区绑定决定助手使用哪个目录。外部文件夹权限和当前会话的工具审批还要分别检查。"
steps:
  - "准备只含测试文件的文件夹。在「工具与技能」进入工作区设置，选择目录和只读权限。"
  - "确认当前对话绑定到这个工作区。手机从工具面板查看，桌面端可打开工作区窗口。"
  - "先读取一个样本。需要改动时另存副本，只在必要时授权写入，结束后撤销目录权限。"
question: "为什么可以阅读却无法保存？"
tip: "检查文件夹是否只读，以及工具调用是否被拒绝。手机和桌面的终端能力不同。"
example: "在授权目录放一份写有「14 号会议室」的测试文件。先读出这一行，再试着修改测试文件。只读权限下重新打开原件，仍应是「14 号会议室」。"
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "工作区"
  - "链接文件夹"
exercise: true
---
