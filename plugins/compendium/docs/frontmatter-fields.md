# Frontmatter fields: what each one is for

Pages are [OKF v0.3](https://github.com/open-knowledge-format/open-knowledge-format) natively:
Markdown with YAML frontmatter, and `type:` is the only required key. Nearly every key a page
carries is OKF's own; this guide lists each one, who writes it, what reads it, and what the
shareable export (`wiki-okf export`) does with it. `tests/sections/46-field-guide.sh` keeps it in
step with the code. The presentation's "Frontmatter" tab shows the same table.

**Writers:** *agent* = a skill, following `KNOWLEDGE.md`; *tool* = a script (`wiki-fm`,
`lint --fix`, `wiki pointer`); *you* = only on your say-so.

## OKF fields on every page

| Field | What it is for | Written by | Read by | Export |
|---|---|---|---|---|
| `type` | What kind of page: concept, entity, notes, analysis, decision-log... The only required key. | agent | lint (a page written without it is refused in a new wiki), staleness (dated types are exempt), reflect scope, `wiki-query --type` | kept |
| `title` | Display name. | agent | search (3x weight), collision check, missed-link check, neighbour list, wanted pages | kept |
| `description` | One sentence: what the page answers. | agent | search (2x weight), length advisory, required on `entity` (advisory), export index rows | kept |
| `tags` | Topic labels. | agent | search, `wiki-query --tag`; lint wants a YAML list | kept |
| `resource` | The canonical URI of the asset the page describes: a dataset, a repo, a product page, a team-owned document. Pages about ideas have none. | agent (entities); tool: `wiki pointer` (external-pointer pages) | required on `external-pointer` (advisory); OKF tools show it as the concept's binding (Google's viewer: the node's Resource link). A URL is not a graph edge (SPEC 6.4). | kept |
| `sources` | What the page was written from: one `- resource:` per source (a wiki path, a URL, or a description). | agent (ingest, meeting notes) | `stale-source` (flags the page when a cited source changes), audit (checks claims against them), neighbour list; required on `notes` and `analysis` (advisory) | URLs kept, wiki paths made bundle-relative, local paths dropped; `id`, `title`, `author`, `last_modified` kept |

## OKF trust and lifecycle

| Field | What it is for | Written by | Read by | Export |
|---|---|---|---|---|
| `generated: {by, at}` | The last meaningful change. | tool: `wiki-fm stamp` after a body edit, `wiki-fm set` | staleness clock, trust tier, rubber-stamp (flags a move with no body change), `wiki-query --since` | a date becomes a date-time |
| `verified: {by, at}` | A re-check that changed nothing: the page still holds. One event per actor. | tool: `wiki-fm set <page> verified=now` after a real re-read (wrap, reflect); `--by human:<you>` for your own sign-off | staleness clock, trust tier, clears a source re-check | kept |
| `status` | `draft`, `stable` or `deprecated`. | agent; `lint --fix` adds `deprecated` beside `superseded_by` | a deprecated page is never stale; other values are flagged (`PORT-STATUS`) | other values move to `x-compendium-status` |
| `superseded_by` | The page that replaced this one. Supersede, never delete. | agent (merge-split, wrap) | lint flags live links to it, search ranks it lower, never stale | bundle path, or dropped when the successor is not exported |
| `stale_after` | The date this claim expires. Set only when you know one; never invented. | you, or the agent on your say-so | when present, it alone decides staleness | kept |

## Our additions

| Field | What it is for | Written by | Read by | Export |
|---|---|---|---|---|
| `aliases` | Other names the page answers to. The one addition on ordinary pages. | agent; merge-split adds the merged page's title | search (2x weight), collision check, wanted pages | kept as written (Obsidian reads it) |
| `remote_path`, `audience` | On `external-pointer` pages, beside OKF's `resource` (the document's URL): its path inside the team's repo, and who it is for. | tool: `wiki pointer` | required on that type (advisory) | `x-compendium-*` |
| `source_media` | On meeting notes: where the recording is, when it is not in git. | agent (meeting notes) | you (provenance) | `x-compendium-*` |
| `as_of` | On notes for a primary document: the date of the event it records. | agent (ingest) | you (no script reads it) | `x-compendium-*` |
| `kind`, `stage`, `relevance`, `next_expected`, `next_expected_what`, `recheck`, `last_event` | On signal pages, only with the opt-in signals extension: a tracked storyline's lifecycle. | agent (ingest) | the signals board and its checks | `x-compendium-*` |

## Old keys, read and converted

`wiki lint --fix` rewrites these in place; until then they are read as their successor.

| Old key | Origin | Becomes |
|---|---|---|
| `timestamp` | OKF v0.1 | `generated` |
| `reviewed` | compendium, before OKF v0.3 | `verified` |
| `synthesized_from` | compendium, before OKF v0.3 | `sources` |
| `remote_url` | compendium's external-pointer target, before it used OKF's field | `resource` |

## OKF fields left unused, and why

| Field | OKF meaning | Why not (yet) |
|---|---|---|
| `sources[].id` with `[^id]` footnotes | Per-claim citation. | Not written yet; export keeps any you add, and the reference validator checks the footnotes. |
| `sources[].last_modified` | When a source last changed. | Wiki sources are dated from git; URL sources are not checked. |
| `usage_count`, `usage_window` | How much a source is used, over a period. | Catalog analytics, not knowledge upkeep. |
| `runtime`, `parameters`, `computation`, `executor`, `attester` | Attested Computation: a sanctioned query and who vouches for its results. | A wiki of findings runs no sanctioned queries. |
| `log.md` | A date-grouped change log. | Git is the log; a shared file would conflict between parallel sessions. |
| Root `index.md` (`okf_version`, `title`, `description`, `license`) | Bundle metadata. | Written by the export (from `okf` in `wiki.config.json`); the working wiki's entry map is `KNOWLEDGE.md`. |
