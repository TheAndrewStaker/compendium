#!/usr/bin/env bash
# Staleness is OKF's rule and only that (5.5, 11.2): stale_after decides. An evergreen page
# carries its own review deadline; the tools write it (wiki-fm stamp for the first, a recorded
# re-check for the next, wiki lint --fix for pages that predate the rule). An edit never moves
# it. A dated record, a deprecated page and the raw layer carry none.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

ZW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$ZW" --owner Tester >/dev/null
git -C "$ZW" init -q; git -C "$ZW" config user.name t; git -C "$ZW" config user.email t@t
page() { # rel type generated-date [extra frontmatter line]
  mkdir -p "$ZW/$(dirname "$1")"
  printf -- '---\ntype: %s\ntitle: %s\ndescription: A test page.\ngenerated: {by: "process:t", at: "%s"}\n%s---\nBody of %s.\n' \
    "$2" "$1" "$3" "${4:+$4$'\n'}" "$1" > "$ZW/$1"
}
page concepts/old.md concept 2020-01-01
page concepts/new.md concept "$(date -u +%Y-%m-%d)"
page analyses/record.md analysis 2020-01-01
page concepts/gone.md concept 2020-01-01 'status: deprecated'
page concepts/dated.md concept 2020-01-01 'stale_after: "2020-06-01"'
git -C "$ZW" add -A; git -C "$ZW" commit -qm seed --no-verify
core() { python3 "$H/lint-core.py" "$ZW" 2>&1; }
fm() { python3 "$CORE/bin/wiki-fm" --root "$ZW" "$@" 2>&1; }

echo "--- only stale_after decides ---"
out=$(core)
assert "an old evergreen page with no stale_after is not STALE" "0" "$(grep -c 'STALE concepts/old.md' <<<"$out")"
assert_contains "a passed stale_after is" "STALE concepts/dated.md (stale_after 2020-06-01 passed)" "$out"
assert_contains "the old page is reported as missing its review date" "NO-REVIEW-DATE concepts/old.md" "$out"
assert_contains "so is a new one" "NO-REVIEW-DATE concepts/new.md" "$out"
assert "a dated record owes none" "0" "$(grep -c 'NO-REVIEW-DATE analyses/record.md' <<<"$out")"
assert "a deprecated page owes none" "0" "$(grep -c 'NO-REVIEW-DATE concepts/gone.md' <<<"$out")"
assert "a page that has one is not reported" "0" "$(grep -c 'NO-REVIEW-DATE concepts/dated.md' <<<"$out")"
assert_contains "lint's summary counts them" "no-review-date:" "$(bash "$H/lint.sh" "$ZW" 2>&1 | grep 'summary')"

echo "--- wiki lint --fix backfills from the last-checked day; a past deadline stays past ---"
gen_before=$(grep '^generated:' "$ZW/concepts/old.md")
fix=$(python3 "$H/lint-fix.py" --only=review-date "$ZW" 2>&1)
assert_contains "the fixer names the page" "FIXED review-date concepts/old.md" "$fix"
assert "2020-01-01 plus 120 days" 'stale_after: "2020-04-30"' "$(grep '^stale_after:' "$ZW/concepts/old.md")"
assert "generated did not move" "$gen_before" "$(grep '^generated:' "$ZW/concepts/old.md")"
assert "the record got none" "0" "$(grep -c '^stale_after:' "$ZW/analyses/record.md")"
assert "the hand-set date was kept" 'stale_after: "2020-06-01"' "$(grep '^stale_after:' "$ZW/concepts/dated.md")"
out=$(core)
assert_contains "the backfilled old page is now STALE by its own date" "STALE concepts/old.md (stale_after 2020-04-30 passed)" "$out"
assert "the page written today is not" "0" "$(grep -c 'STALE concepts/new.md' <<<"$out")"
assert "nothing is missing a review date" "0" "$(grep -c 'NO-REVIEW-DATE' <<<"$out")"
assert "a second run changes nothing" "0" "$(python3 "$H/lint-fix.py" --only=review-date "$ZW" 2>&1 | grep -c FIXED)"
assert "an unknown fixer name is refused" "2" "$(python3 "$H/lint-fix.py" --only=nope "$ZW" >/dev/null 2>&1; echo $?)"
git -C "$ZW" add -A; git -C "$ZW" commit -qm backfill --no-verify

echo "--- a recorded re-check sets the next date; an edit does not ---"
today=$(date -u +%Y-%m-%d)
next=$(python3 -c "import datetime;print((datetime.datetime.now(datetime.timezone.utc).date()+datetime.timedelta(days=120)).isoformat())")
fm set concepts/old.md verified=now >/dev/null
assert "verified=now moves stale_after to today plus 120" "stale_after: \"$next\"" "$(grep '^stale_after:' "$ZW/concepts/old.md")"
assert "and does not move generated" "$gen_before" "$(grep '^generated:' "$ZW/concepts/old.md")"
assert "the page is no longer STALE" "0" "$(core | grep -c 'STALE concepts/old.md')"
printf 'One more sentence.\n' >> "$ZW/concepts/dated.md"
fm stamp concepts/dated.md >/dev/null
assert "an edit and a stamp leave the deadline where it was" 'stale_after: "2020-06-01"' "$(grep '^stale_after:' "$ZW/concepts/dated.md")"
gen_dated=$(grep '^generated:' "$ZW/concepts/dated.md")
fm set concepts/dated.md stale_after=2031-01-01 >/dev/null
assert "a deadline set by hand is written" 'stale_after: "2031-01-01"' "$(grep '^stale_after:' "$ZW/concepts/dated.md")"
assert "and is not a content change: generated stays" "$gen_dated" "$(grep '^generated:' "$ZW/concepts/dated.md")"

echo "--- stamp gives a new evergreen page its first date ---"
page concepts/fresh.md concept "$today"
out=$(fm stamp concepts/fresh.md)
assert_contains "stamp says so" "stale_after $next (first review date)" "$out"
assert "and writes it" "stale_after: \"$next\"" "$(grep '^stale_after:' "$ZW/concepts/fresh.md")"
page analyses/fresh.md analysis "$today"
fm stamp analyses/fresh.md >/dev/null
assert "a dated record gets none from stamp" "0" "$(grep -c '^stale_after:' "$ZW/analyses/fresh.md")"

echo "--- a budget makes a missing review date a refusal ---"
page concepts/bare.md concept "$today"
printf -- '\n- [bare](bare.md): b\n- [fresh](fresh.md): f\n' >> "$ZW/concepts/index.md"
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['advisory_budgets']={'no_review_date':0}; json.dump(c, open(p,'w'), indent=2)" "$ZW/wiki.config.json"
git -C "$ZW" add -A
out=$(bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert_contains "the page is named" "NO-REVIEW-DATE concepts/bare.md" "$out"
assert "and the lint refuses" "1" "$rc"
rm -rf "$(dirname "$ZW")"


echo "--- review findings, 2026-12-07 ---"
RW="$(mktemp -d)/wiki"; python3 "$CORE/bin/wiki-scaffold" "$RW" >/dev/null; git -C "$RW" init -q
printf -- '---\ntype: concept\ntitle: Old Check\ngenerated: {by: "process:compendium", at: "2026-06-10"}\nstale_after: "2026-06-01"\n---\nbody\n' > "$RW/concepts/oldcheck.md"
python3 "$CORE/bin/wiki-fm" set "$RW/concepts/oldcheck.md" verified=2026-05-01 >/dev/null 2>&1
assert_contains "a verification dated before the page's last change does not move the deadline" 'stale_after: "2026-06-01"' "$(cat "$RW/concepts/oldcheck.md")"
python3 "$CORE/bin/wiki-fm" set "$RW/concepts/oldcheck.md" verified=2026-06-11 >/dev/null 2>&1
assert "one dated after it does" "0" "$(grep -c 'stale_after: "2026-06-01"' "$RW/concepts/oldcheck.md")"
printf -- '---\ntype: concept\ntitle: Bare\ngenerated: {by: "process:compendium", at: "2026-06-10"}\nstale_after:\n---\nbody\n' > "$RW/concepts/bare.md"
git -C "$RW" add -A
python3 "$H/lint-fix.py" --only=review-date "$RW" >/dev/null
assert "the fixer fills a bare stale_after instead of adding a second key" "1" "$(grep -c '^stale_after:' "$RW/concepts/bare.md")"
assert_contains "with the date" 'stale_after: "20' "$(grep '^stale_after:' "$RW/concepts/bare.md")"
rm -rf "$(dirname "$RW")"

finish
