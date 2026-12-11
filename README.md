# Stash

A personal place to save links, notes and files, and find them again.

## Running it

```bash
mix setup          # first time: dependencies, database, assets
mix phx.server     # then open http://localhost:4000
```

Saved files are copied into `vault/` (set `STASH_VAULT_DIR` to keep them
elsewhere), along with the access key (`vault/.access-key`). Everything else
lives in `stash_dev.db`.

## Using it on your phone

Click the QR-code icon at the top of Stash and scan the code with your phone's
camera. It only works when the phone and this computer are on the same network
(for example the same Wi-Fi).

Stash is private to this computer. Other devices need the **access key**, which
the QR code carries: scanning it signs the phone in (it stays signed in for a
year). Anyone else on the network just gets a "This Stash is private" page.
Under the QR code, **Make a new key** signs every phone out and disconnects the
extension and Windows scripts until they get the new key.

Stash listens on all network interfaces so phones can connect. Run it with
`STASH_LOCAL_ONLY=1` to accept only this computer. Traffic on the network is
plain HTTP, so use it on networks you trust.

### When Stash runs in WSL

By default WSL 2 keeps its network private to Windows, so a phone can't reach
it, and the dialog says so instead of showing a code. Turn on mirrored
networking:

1. Put this in `C:\Users\<you>\.wslconfig` (create the file if needed):

   ```ini
   [wsl2]
   networkingMode=mirrored
   ```

2. Allow the port through the Hyper-V firewall, in PowerShell **as administrator**:

   ```powershell
   New-NetFirewallHyperVRule -Name StashPhone -DisplayName "Stash (phone access)" -Direction Inbound -VMCreatorId '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -Protocol TCP -LocalPorts 4000
   ```

3. Run `wsl --shutdown`, open WSL again and start Stash.

## Saving from anywhere

The browser extension and the Windows shortcuts send things to Stash with the
access key. Find it in Stash: QR-code icon, then **Access key for the browser
extension and Windows scripts**.

### Chrome / Edge extension

1. Open `chrome://extensions` (or `edge://extensions`), turn on **Developer mode**.
2. **Load unpacked** and pick the `extension/` folder. From WSL, that's
   `\\wsl.localhost\Ubuntu\home\<you>\projects\stash\extension`.
3. The options page opens: paste the access key and press **Save and test**.

Then click the Stash button (or press <kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>S</kbd>) to save
the page you're on. Right-click a link to save it, or selected text to save it as a
note. A ✓ on the button means it's saved.

### Windows: clipboard shortcut and "Send to"

In PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File \\wsl.localhost\Ubuntu\home\<you>\projects\stash\windows\install.ps1
```

It asks for the Stash address and the access key, then sets up:

- **Ctrl+Alt+S** saves what's on the clipboard: copied files, a screenshot,
  a link, or text as a note. Pick another shortcut with `-Hotkey "CTRL+SHIFT+V"`.
- **Right-click files › Send to › Stash** saves those files (on Windows 11, Send
  to is under **Show more options**).

A notification says what was saved. Run it again to change settings, or with
`-Uninstall` to remove everything.

### API

Both use a small JSON API you can call yourself:

```bash
KEY=...   # the access key
curl -H "Authorization: Bearer $KEY" http://localhost:4000/api/ping
curl -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" \
  -d '{"url": "https://example.com", "title": "Example", "tags": ["read"]}' \
  http://localhost:4000/api/items
curl -H "Authorization: Bearer $KEY" -d text="Call the dentist #health" http://localhost:4000/api/items
curl -H "Authorization: Bearer $KEY" -F file=@report.pdf -F tags=work http://localhost:4000/api/items
```

`POST /api/items` answers `201` with the new item, or `200` with
`"duplicate": true` and the item already saved. The API needs the key even
from this computer, so web pages open in your browser can't post to Stash.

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
