---
type: entity
title: Orrery API
tags: [system]
timestamp: 2026-06-30
---
# Orrery API

The public HTTP API for calendars, events and invitations.

## Rate limits

Each token may make 600 requests a minute; bursts above that get HTTP 429 with a Retry-After
header. Partners on the enterprise plan get 3000.

## Ownership

Backend team. Its availability targets are our [SLOs](../concepts/service-level-objectives.md).
