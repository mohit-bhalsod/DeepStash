# Stash

A personal place to save links, notes and files, and find them again.

## Running it

```bash
mix setup          # first time: dependencies, database, assets
mix phx.server     # then open http://localhost:4000
```

Saved files are copied into `vault/` (set `STASH_VAULT_DIR` to keep them
elsewhere). Everything else lives in `stash_dev.db`.

## Optional tools

Stash works without these; each one makes more of what you save searchable or
usable. Items that need a missing tool show why, with a retry button.

| Tool | What it adds | Install (Ubuntu) |
|---|---|---|
| `yt-dlp` | Detects video/audio links and downloads them | `pipx install yt-dlp` |
| `ffmpeg` | Merges video and audio when downloading | `sudo apt install ffmpeg` |
| `pdftotext` | Text of PDFs | `sudo apt install poppler-utils` |
| `tesseract` | Text in images (OCR) | `sudo apt install tesseract-ocr` |
| Apache Tika | Text of Word, Excel, PowerPoint, OpenDocument, EPUB, e-mail | `docker compose up -d tika`, then run with `TIKA_URL=http://localhost:9998` |

OCR reads English by default. For other languages install e.g.
`tesseract-ocr-deu` and set `config :stash, Stash.Extract, ocr_languages: "eng+deu"`.

## How background work runs

Fetching links, extracting text and downloading media run as
[Oban](https://hexdocs.pm/oban) jobs stored in the same SQLite database, so
they survive restarts. On startup, Stash queues work for any item that still
needs it (for example files saved before text extraction existed).

## Tests

```bash
mix test        # uses stand-in scripts in test/support/bin, no network needed
mix precommit   # strict compile, format, tests
```
