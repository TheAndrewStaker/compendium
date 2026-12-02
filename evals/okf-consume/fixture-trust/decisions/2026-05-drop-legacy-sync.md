---
type: decision
title: Drop the legacy calendar sync
tags: [architecture]
generated: {by: "process:compendium", at: "2026-05-20"}
---
# Drop the legacy calendar sync

The old polling sync is removed in favour of push notifications from calendar providers. The
removal happens in two steps so customers on old clients get a warning first.
