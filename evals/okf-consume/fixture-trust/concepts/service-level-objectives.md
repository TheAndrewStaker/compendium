---
type: concept
title: Service Level Objectives
aliases: [SLOs]
tags: [reliability]
generated: {by: "process:compendium", at: "2026-07-02"}
verified:
  - {by: "human:ben", at: "2026-07-10"}
stale_after: "2026-10-01"
---
# Service Level Objectives

Each user-facing endpoint has an SLO: 99.9 percent of requests succeed and 99 percent finish in
under 400 ms, measured over a rolling 28 days. The SLO targets are reviewed every quarter.

## Why we keep them

An SLO tells us when reliability work must displace feature work. The gap between the target
and perfection is the [error budget](error-budget.md).

## Where they are measured

The dashboards sit beside the [Orrery API](../entities/orrery-api.md) runbooks. Alerts page the
[on-call rotation](on-call-rotation.md) when the fast burn rate crosses its threshold.
