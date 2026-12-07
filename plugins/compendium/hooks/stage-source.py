#!/usr/bin/env python3
"""Immutably stage a local source and append its provenance to the ingest ledger.

A source is COPIED into sources/ (committed): the original may live in a project folder or a
shared drive, where moving it would break that other place. A file over the wiki's
large_file_mb is refused there, because git keeps a big file in history for good. Stage it with
--media instead: it is MOVED into sources-media/ (gitignored, machine-local), so a large
recording is not kept twice; stage its text (a transcript, an extract) into sources/ as usual.

Exit: 0 staged or already staged, 2 usage or I/O error, 3 too large for sources/ (use --media),
4 the source or its --source-ref holds key material (the rule and place are named, never the text).
"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import secretscreen  # noqa: E402
import wikilib  # noqa: E402


def digest(path):
    sha = hashlib.sha256()
    size = 0
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(block)
            size += len(block)
    return sha.hexdigest(), size


def limit_mb(root):
    try:
        return float(wikilib.load_config(str(root)).get("large_file_mb") or 0)
    except (TypeError, ValueError):
        return 0.0


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", default=os.environ.get("WIKI_ROOT", "~/wiki"))
    parser.add_argument("--source", required=True, help="local file to copy (or move, --media)")
    parser.add_argument("--destination", required=True,
                        help="path under sources/ (or sources-media/ with --media) in the wiki")
    parser.add_argument("--source-ref", help="non-secret URL or label; defaults to input basename")
    parser.add_argument("--media", action="store_true",
                        help="a large file: move it into the gitignored sources-media/")
    args = parser.parse_args()
    root = Path(args.root).expanduser().resolve()
    source = Path(args.source).expanduser().resolve()
    destination = (root / args.destination).resolve()
    area = "sources-media" if args.media else "sources"
    base = (root / area).resolve()
    if not source.is_file():
        parser.error(f"source is not a file: {source}")
    if base != destination.parent and base not in destination.parents:
        parser.error(f"destination must be below {area}/")

    leaks = [(r, "--source-ref", n) for r, n in secretscreen.findings([args.source_ref or ""])]
    if not args.media:
        with source.open(encoding="utf-8", errors="replace") as stream:
            leaks += [(r, source.name, n) for r, n in secretscreen.findings(stream)]
    if leaks:
        for rule, where, n in leaks:
            print(f"stage-source: refused, {rule} at {where}:{n}", file=sys.stderr)
        print("stage-source: nothing was copied or recorded. Remove the key material from the "
              "source (or say so to the user) and rerun.", file=sys.stderr)
        return 4

    source_hash, source_size = digest(source)
    limit = limit_mb(root)
    mb = source_size / (1024 * 1024)
    if not args.media and limit > 0 and mb > limit:
        print(f"stage-source: refused, {source.name} is {mb:.0f} MB, over large_file_mb "
              f"({limit:g} MB), and git would keep it in history for good. Ask the user, then "
              f"rerun with --media and a destination under sources-media/ (it moves the file "
              f"there; git ignores that folder), and stage its text into sources/ instead.",
              file=sys.stderr)
        return 3

    if destination.exists():
        existing_hash, existing_size = digest(destination)
        if (existing_hash, existing_size) != (source_hash, source_size):
            parser.error(f"immutable destination already exists with different bytes: {destination}")
        disposition = "already-staged"
    else:
        destination.parent.mkdir(parents=True, exist_ok=True)
        temporary = destination.with_name(f".{destination.name}.{os.getpid()}.tmp")
        disposition = "staged"
        try:
            shutil.copyfile(source, temporary)
            if digest(temporary) != (source_hash, source_size):
                raise OSError("copy verification failed")
            try:
                os.link(temporary, destination)
            except FileExistsError:
                if digest(destination) != (source_hash, source_size):
                    parser.error(
                        f"immutable destination appeared concurrently with different bytes: {destination}"
                    )
                disposition = "already-staged"
        finally:
            try:
                temporary.unlink()
            except FileNotFoundError:
                pass
    # --media moves: the original goes only once the verified copy is in place.
    if args.media and source != destination and digest(destination) == (source_hash, source_size):
        source.unlink()
        disposition += "+moved"

    ledger = root / ".compendium" / "ingest-ledger.jsonl"
    ledger.parent.mkdir(parents=True, exist_ok=True)
    relative = destination.relative_to(root).as_posix()
    record = {
        "bytes": source_size,
        "destination": relative,
        "sha256": source_hash,
        "source_ref": args.source_ref or source.name,
        "staged_at": datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat(),
    }
    if args.media:
        record["local_only"] = True        # gitignored: this machine holds the only wiki copy
    previous = set()
    if ledger.exists():
        for line in ledger.read_text(encoding="utf-8").splitlines():
            try:
                item = json.loads(line)
                previous.add((item.get("destination"), item.get("sha256")))
            except json.JSONDecodeError:
                print(f"stage-source: malformed ledger line in {ledger}", file=sys.stderr)
                return 2
    if (relative, source_hash) not in previous:
        with ledger.open("a", encoding="utf-8", newline="\n") as stream:
            stream.write(json.dumps(record, sort_keys=True, separators=(",", ":")) + "\n")
            stream.flush()
            os.fsync(stream.fileno())
    print(json.dumps({**record, "disposition": disposition}, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
