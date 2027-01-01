---
layout: "product"
nav_exclude: true
lang: "en"
permalink: "/guides/navo-ai-api-key/"
view: "aikey"
kind: "guide"
title: "Why is my model missing after I add an API key to Navo?"
short: "API keys"
description: "Check the provider, base URL and model ID separately. A saved key alone does not show which models your account can use."
steps:
  - "In AI settings, open the provider list under Accounts & models. Choose a preset or a custom provider. Put the key in the credential field."
  - "Check the protocol and base URL against your provider’s instructions. Enter the model ID or request a list from the service."
  - "Select the model in a fresh conversation and send a short test. A listed model can still require separate access."
question: "Why did the key field clear?"
tip: "Changing the service or address clears the credential you entered. Verify the destination before entering it again. Revoke retired keys with the provider."
example: "If you copied the provider’s sign-in page into Base URL, the model list can fail even when the key works. Use the API base address from your account and check whether the provider expects a version path."
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "Providers"
  - "Fetch models"
verify: true
---
