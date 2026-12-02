---
type: concept
title: Feature Flags
tags: [process]
generated: {by: "process:compendium", at: "2026-05-11"}
---
# Feature Flags

New behaviour ships behind a toggle so it can be turned on for a percentage of accounts and
turned off without a deploy.

## Rollout

Start at 1 percent, watch errors for a day, then 10, 50 and 100. Remove the toggle within two
weeks of reaching 100 percent; stale toggles are a known source of bugs.
