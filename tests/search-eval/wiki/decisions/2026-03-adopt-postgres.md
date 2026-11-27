---
type: decision
title: Adopt Postgres for the scheduler store
tags: [architecture]
timestamp: 2026-03-02
---
# Adopt Postgres for the scheduler store

We chose Postgres over a document store for scheduler state because recurring events need
transactions across several rows and we already operate it for billing.
