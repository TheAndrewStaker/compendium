Raw, immutable sources (transcripts, PDFs, clipped articles), committed so every citation still
resolves after a clone. Only `hooks/stage-source.py` writes here: it copies the file in (the original
stays where it was), dates it under `YYYY/MM/`, and records its SHA-256 in
`.compendium/ingest-ledger.jsonl`. Never drop unprocessed files here; auto-commit would commit them.
Skills READ from here and never edit. Synthesis pages point back here via `synthesized_from:`.

Files over `large_file_mb` (default 25 MB; recordings, big archives) never enter git: `stage-source.py
--media` moves them into `../sources-media/`, which git ignores, and their text is staged here.
