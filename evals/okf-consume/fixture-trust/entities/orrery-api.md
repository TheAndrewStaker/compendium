---
type: entity
title: Orrery API
tags: [system]
generated: {by: "process:compendium", at: "2026-06-30"}
verified:
  - {by: "human:ben", at: "2026-06-01"}
stale_after: "2026-09-30"
---
# Orrery API

The public HTTP API for calendars, events and invitations.

## Rate limits

Each token may make 600 requests a minute; bursts above that get HTTP 429 with a Retry-After
header. Partners on the enterprise plan get 3000.

## Ownership

Backend team. Its availability targets are our [SLOs](../concepts/service-level-objectives.md).
