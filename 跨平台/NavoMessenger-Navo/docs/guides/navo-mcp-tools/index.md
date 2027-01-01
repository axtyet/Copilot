---
layout: "product"
nav_exclude: true
lang: "en"
permalink: "/guides/navo-mcp-tools/"
view: "mcp"
kind: "guide"
title: "Connect an MCP service to one assistant and review each tool call"
short: "MCP permissions"
description: "Connecting a service, selecting it for an assistant and approving an action are separate decisions."
steps:
  - "Add a trusted MCP service under Tools & skills. Check the address, authorization scope and tools it exposes."
  - "Choose the service in the intended assistant. Where conversation overrides are allowed, review the current permissions too."
  - "Test a harmless lookup. Decline a request and verify the result. Disconnect and revoke access when finished."
question: "Where are the mobile permissions?"
tip: "Open a conversation first, then check Data and privacy. Review the external account’s grants separately."
example: "Ask a file tool to list the names of two sample PDFs. If the approval dialog asks to rename a file, decline. Check the tool name and arguments before trying again."
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "Add MCP"
  - "MCP Servers"
exercise: true
---
