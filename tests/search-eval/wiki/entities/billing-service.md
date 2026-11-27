---
type: entity
title: Billing Service
tags: [system, payments]
timestamp: 2026-04-18
---
# Billing Service

Creates invoices at the start of each month, charges stored cards, and retries a failed charge
three times over a week before marking the invoice overdue and emailing the account owner.

## Dunning

Overdue invoices older than 30 days suspend the account's paid features.
