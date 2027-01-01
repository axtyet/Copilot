---
layout: "product"
nav_exclude: true
lang: "en"
permalink: "/guides/ton-testnet-mint-or-upgrade/"
view: "mint"
kind: "guide"
title: "TON testnet · Does upgrading change my badge number?"
short: "Minting and price locks"
description: "TON testnet · An upgrade keeps your number. A direct mint reserves one first. Check ownership once the network confirms it."
steps:
  - "Open the upgrade on your claimed item or pick a design for direct minting. Verify the look, price and wallet."
  - "An order locks the price for 10 minutes. The wallet credential lasts up to five minutes and never beyond the lock. Reopening does not reset it."
  - "Return to the original order and refresh ownership. Avoid submitting again while confirmation is pending."
  - "After a credential is issued, a slot can stay reserved past the price lock. Release requires the lock to end, at least two minutes since credential expiry and an on-chain check that the number is unused."
question: "Does returning from the wallet mean success?"
tip: "Check the order, collection, number and holder. A timeout can leave confirmation pending."
example: "An order placed at 10:00 and reopened at 10:08 still reaches its deadline at 10:10."
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "Upgrade this serial to NFT"
  - "Review locked price"
web_labels: true
verify: true
---
