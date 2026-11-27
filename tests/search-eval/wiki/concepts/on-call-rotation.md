---
type: concept
title: On-call Rotation
tags: [reliability, process]
timestamp: 2026-09-01
---
# On-call Rotation

One engineer carries the pager each week, Tuesday to Tuesday, so the handoff happens on release
day. A secondary covers if the primary does not acknowledge within ten minutes.

## Escalation

Page the secondary, then the engineering manager. For a database problem follow the
[failover runbook](../reference/runbook-database-failover.md).

## Schedule

The schedule lives in the paging tool; swaps are fine if both people agree and update it.
