---
layout: "product"
nav_exclude: true
lang: "ja"
permalink: "/ja/guides/navo-ai-api-key/"
view: "aikey"
kind: "guide"
title: "API キーを登録しても Navo にモデルが表示されないとき"
short: "API キー"
description: "キーごとに使えるモデルが異なります。接続先と通信方式から確認します。"
steps:
  - "アカウントとモデルの設定で、接続先のベース URL を提供元の案内と照合します。"
  - "通信方式を確認し、一覧を更新します。手動登録では利用可能なモデル ID を正確に入力します。"
  - "保存して短い文で試します。エラーを記録するときはキーを含めないでください。"
question: "入力したキーが消えたのはなぜですか？"
tip: "サービスや接続先を変えると欄が空になります。再入力の前に宛先を確認し、不要なキーは提供元で失効させます。"
example: "ログイン画面の URL をベース URL に入れると、キーが正しくても一覧を取得できないことがあります。提供元の API のアドレスと比べ、末尾のバージョン部分が重複していないか確認します。"
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "Providers"
  - "Fetch models"
verify: true
---
