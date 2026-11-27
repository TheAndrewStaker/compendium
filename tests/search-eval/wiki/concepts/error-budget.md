---
type: concept
title: Error Budget
tags: [reliability]
timestamp: 2026-07-02
---
# Error Budget

The error budget is the share of requests allowed to fail inside an SLO window: at 99.9 percent
over 28 days, roughly 40 minutes of full outage.

## Burn policy

When more than half the budget is spent in a week, the team freezes risky launches until the
burn rate falls. See [Service Level Objectives](service-level-objectives.md).
