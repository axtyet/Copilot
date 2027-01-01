---
layout: "product"
nav_exclude: true
lang: "ja"
permalink: "/ja/guides/telegram-auto-reply/"
view: "autoreply"
kind: "guide"
title: "Navo で Telegram の自動返信を止める、端末を切り替える"
short: "自動返信"
description: "返信案は確認待ちになります。定型文はモデル不要で、AI の自動送信は有効にした直後から動作します。"
steps:
  - "「その他」またはチャット情報から自動返信を開き、停止するには手動を選びます。"
  - "同じチャットやトピックで定型文を送れるのは10分に1回までです。モデルによる自動送信は45秒に1回までで、個人の利用枠を消費します。どちらも有効にした直後から送信されることがあります。"
  - "自動送信と定型返信にはアカウントの確認と担当端末の指定が必要です。Telegram → Reply device で引き継ぐと旧端末は停止します。新しい端末で必要なチャットだけ有効にします。"
  - "自動で下書きだけを作る場合は Suggest を選びます。提案が出ないときは同じ画面で直近のエラーを確認します。"
question: "オフライン中の分も後で送られますか？"
tip: "指定端末が動作できる必要があります。期限切れのメッセージは送信待ちになりません。"
example: "個人宛てのメッセージが1分間に2件届くと、2件目には定型文が送られないことがあります。グループでは自分宛てのメンションか、同じトピック内で自分の発言への返信が対象です。"
message_scope: true
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "Manual"
  - "Suggest"
  - "Fixed reply"
  - "Auto-send"
verify: true
---
