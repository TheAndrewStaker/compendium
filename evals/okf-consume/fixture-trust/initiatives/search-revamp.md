---
type: initiative
title: Search revamp
tags: [product]
generated: {by: "process:compendium", at: "2026-09-15"}
---
# Search revamp

Replace the substring event search with a ranked index so people find meetings by attendee,
place or words in the description.

## Plan

1. Index events in the database's full-text engine.
2. Rank by recency and match quality.
3. Roll out behind a [feature flag](../concepts/feature-flags.md).
