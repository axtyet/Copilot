---
layout: "product"
nav_exclude: true
lang: "en"
permalink: "/guides/navo-ai-workspace/"
view: "workspace"
kind: "guide"
title: "Give Navo AI read-only access to one folder"
short: "Workspace access"
description: "The conversation’s workspace, folder access and permission to run tools are separate controls."
steps:
  - "Create a test folder with a single document. Under Tools & skills, open workspaces and grant read-only access to that folder."
  - "Check which workspace is attached to this conversation in the mobile tools panel or desktop workspace window."
  - "Ask the assistant to read the sample. Use a copy for edits, grant write access only when necessary and revoke it afterwards."
question: "Why can the assistant read but not save?"
tip: "Check whether the folder is read-only or a tool request was declined. Terminal support also varies across devices."
example: "Place agenda.txt with the line “Room 14” in the linked folder. Ask for the line, then try to save a change to this test file. With read-only access, the original should still say “Room 14”."
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "Workspaces"
  - "Link folder"
exercise: true
---
