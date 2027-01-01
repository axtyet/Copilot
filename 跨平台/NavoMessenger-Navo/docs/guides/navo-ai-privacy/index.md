---
layout: "product"
nav_exclude: true
lang: "en"
permalink: "/guides/navo-ai-privacy/"
view: "privacy"
kind: "guide"
title: "What does Navo send to an AI provider and how can I pause it?"
short: "AI privacy"
description: "The recipient depends on your task and model. Generating a suggestion can send a request even if you never send the Telegram reply."
steps:
  - "Check the model for each task in AI Assistant → Settings → Telegram. A summary can send excerpts. AI draft can send the original message as soon as you tap it, before you see a reply."
  - "To stop replies in just one chat, switch it to Manual. Pause AI requests also stops fixed replies, even though they use no model. Check separate translation services in their own settings."
  - "Review local records, assistant memory and any diagnostic logs you enabled. Check the provider’s retention controls separately."
question: "Does deleting a record retract an earlier request?"
tip: "No. Check the provider’s deletion options. Older configurations may reference NVIDIA or Ollama. Confirm the current destination before sending."
example: "If a summary or briefing includes messages on an auto-delete timer, Navo skips both the local AI record and the result cache. Generating it again can use more of your quota. Provider retention is separate."
message_scope: true
published_on: "2026-12-21"
last_modified_at: "2026-12-31"
buttons:
  - "Pause AI requests"
  - "Reply device"
---
