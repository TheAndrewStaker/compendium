---
type: entity
title: Billing Service
tags: [system, payments]
generated: {by: "process:compendium", at: "2026-04-18"}
verified:
  - {by: "team:payments", at: "2026-05-01"}
stale_after: "2026-11-01"
---
# Billing Service

Creates invoices at the start of each month, charges stored cards, and retries a failed charge
three times over a week before marking the invoice overdue and emailing the account owner.

## Dunning

Overdue invoices older than 30 days suspend the account's paid features.
