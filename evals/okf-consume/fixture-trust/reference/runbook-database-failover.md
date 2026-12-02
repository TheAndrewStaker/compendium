---
type: reference
title: "Runbook: database failover"
tags: [reliability, runbook]
generated: {by: "process:compendium", at: "2026-05-05"}
verified:
  - {by: "human:cy", at: "2026-09-03"}
stale_after: "2026-11-05"
---
# Runbook: database failover

## Steps

1. Confirm the primary is down, not just slow.
2. Promote the replica in the hosting console.
3. Point the API's connection string at the new primary and restart.
4. Open an incident note and tell the on-call channel.
