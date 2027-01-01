---
layout: "product"
nav_exclude: true
lang: "ja"
permalink: "/ja/guides/navo-ai-privacy/"
view: "privacy"
kind: "guide"
title: "Navo が AI に送る内容とリクエストを一時停止する方法"
short: "AI とプライバシー"
description: "Telegram で返信を送らなくても、案を作った時点で提供元にリクエストが届く場合があります。"
steps:
  - "AI アシスタントの設定で Telegram を開き、処理ごとのモデルを確認します。要約ではメッセージの一部が送られることがあります。「AI draft」は下書きが表示される前に原文が送信される場合があります。"
  - "一つのチャットだけで止める場合は手動に切り替えます。AI リクエストを一時停止すると、モデルを使わない定型文の自動返信も止まります。別の翻訳サービスは個別に確認します。"
  - "端末の記録、メモリ、有効にした診断ログ、提供元の保存条件を確認します。"
question: "記録を消すと送信済みの依頼も取り消せますか？"
tip: "取り消せません。提供元の削除方法を確認します。以前の設定に NVIDIA や Ollama がある場合は宛先も見直してください。"
example: "自動削除の対象を含む要約は、Navo の AI 記録にも結果キャッシュにも保存されません。再生成すると利用枠を再び消費する場合があります。提供元での保存は別の扱いです。"
message_scope: true
published_on: "2026-12-21"
last_modified_at: "2026-12-31"
buttons:
  - "Pause AI requests"
  - "Reply device"
---
