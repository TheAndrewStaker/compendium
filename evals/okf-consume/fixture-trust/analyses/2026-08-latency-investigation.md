---
type: analysis
title: Why p99 latency rose in August
tags: [reliability]
generated: {by: "process:compendium", at: "2026-08-28"}
verified:
  - {by: "process:compendium", at: "2026-08-28"}
---
# Why p99 latency rose in August

The slowest one percent of API requests got twice as slow after the August 12 deploy. The cause
was an index dropped by a migration; restoring it brought response times back.
