---
type: notes
title: "Incident retro: calendar outage"
tags: [incident]
generated: {by: "process:compendium", at: "2026-06-10"}
---
# Incident retro: calendar outage

Blameless post-mortem for the 47-minute outage on 2026-06-08.

## What happened

A schema migration locked the events table during peak traffic. The API returned errors until the
migration was cancelled.

## What we change

- Migrations run in the low-traffic window.
- Long locks fail fast instead of waiting.
