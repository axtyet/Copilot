---
layout: "product"
nav_exclude: true
lang: "zh-CN"
permalink: "/zh-CN/guides/ton-testnet-nft-receipts/"
view: "earnings"
kind: "guide"
title: "TON 测试网 · 如何核对首次铸造、转售收益和预付返还？"
short: "收益与回执"
description: "TON 测试网 · 首次铸造和二级市场交易采用不同的分配规则。核对收益时要区分创建者、卖家和买家的身份。"
steps:
  - "从收益或订单页面找到对应编号，确认是首次铸造、升级还是转售。"
  - "查看该笔回执列出的价格与收款方，按钱包和交易记录核对到账。"
  - "把执行预付、已返还金额和网络费用分列。即使两种角色共用一个地址，也保留两笔明细。"
question: "为什么钱包余额变化不等于售价？"
tip: "余额还受预付、退款和网络费影响。以这笔订单的实际回执为准，不套用另一种交易的比例。"
example: "以测试网转售 40 测试 TON 为例，合约分给卖家 38、创建者 1、平台 1。实收逐笔看回执。买家的执行预付返还另计，不属于这笔分成。"
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "卖家到账"
  - "版税到账"
  - "执行预付已返还"
web_labels: true
verify: true
---
