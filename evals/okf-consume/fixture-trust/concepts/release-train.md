---
type: concept
title: Release Train
tags: [process, shipping]
generated: {by: "process:compendium", at: "2026-08-20"}
verified:
  - {by: "human:ada", at: "2026-09-01"}
stale_after: "2027-03-01"
---
# Release Train

Every Tuesday the train leaves: whatever is merged to main by Monday noon ships that week.

## How a deploy happens

1. The release captain cuts a tag from main.
2. The build farm produces images and the staging deploy runs automatically.
3. After a one-hour soak on staging, the captain promotes the build to production.

A deploy that fails its health checks rolls back on its own. Hotfixes may leave on any day,
but they still go through staging first.

## Who drives it

The release captain rotates weekly alongside the [on-call rotation](on-call-rotation.md).
Risky changes ship dark behind [feature flags](feature-flags.md).
