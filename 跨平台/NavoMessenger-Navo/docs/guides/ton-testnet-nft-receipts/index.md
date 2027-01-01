---
layout: "product"
nav_exclude: true
lang: "en"
permalink: "/guides/ton-testnet-nft-receipts/"
view: "earnings"
kind: "guide"
title: "TON testnet · Check creator earnings, resale proceeds and returned advances"
short: "Receipts"
description: "TON testnet · First mints and resales have different distributions. Identify your role in this transaction before comparing balances."
steps:
  - "Find the number in earnings or orders. Check whether the event was a mint, upgrade or resale."
  - "Match the price and recipients on the receipt to the wallet entries."
  - "Separate the advance, return and network fee. Keep distinct entries even when two roles use the same address."
question: "Why is my balance change different from the sale price?"
tip: "Advances, returns and network fees also affect the balance. Use the actual receipt for this order."
example: "For a testnet resale at 40 test TON, the contract allocates 38 to the seller, 1 to the creator and 1 to the platform. Check actual receipts separately. A refund of the buyer’s advance is outside that split."
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "Seller received"
  - "Royalty received"
  - "Execution refund received"
web_labels: true
verify: true
---
