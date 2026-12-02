# Google's OKF reference validator (pinned, test-only)

`validate.py` is copied unmodified from
[open-knowledge-format/open-knowledge-format](https://github.com/open-knowledge-format/open-knowledge-format)
at commit `527e81aff55992be21507e97004286789126f88c` (`skills/okf-generate/scripts/validate.py`,
OKF v0.3), under the Apache License 2.0 in `LICENSE.md`.

It is used only by `tests/sections/40-okf-conformance.sh`, as the conformance oracle for
`wiki-okf`: every export must pass it with zero errors, and `wiki-okf validate` must agree
with it on the bad bundles there. It is never vendored into a wiki or run by the plugin. It
needs PyYAML; without it the section is skipped.

To move to a new OKF version: copy the new `validate.py` over this one, update the commit
above, run the suite, and fix whatever disagreement it shows in `bin/wiki-okf` (including its
`OKF_VERSION`).
