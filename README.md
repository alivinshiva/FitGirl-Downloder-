# downloader

A simple bulk file downloader for **PowerShell 7+**. Paste your links into a text file, run one command (or double-click on Windows), and it downloads everything with live progress, resume support, automatic retries, and a Markdown status file that keeps updating itself.

Works on Windows, Linux and macOS anywhere PowerShell 7 and `curl` are installed.

---

## Features

- **Paste links, run** – one URL per line in `links.txt`
- **Parallel downloads** (4 at a time by default; configurable)
- **Live progress** in the terminal: progress bar, speed, ETA, active count
- **Live status file** – `download-status.md`, rewritten every few seconds with overall progress and a per-file table (great for long downloads)
- **Plain-text log** – `download.log` with starts, completions, retries and failures
- **Resume** – interrupted or failed files continue from where they stopped using `.part` files (HTTP Range); rerun the same command
- **Automatic retries** with exponential backoff for transient network/server errors
- **Skips existing files** on rerun; use `-Overwrite` to download them again
- **Smart filenames** – from `Content-Disposition` response headers or the URL; optional custom name per link (`URL | filename.ext`)
- **Duplicate-safe** – colliding filenames get ` (2)`, ` (3)`, … and never overwrite each other
- **Free-space check** before starting (based on known file sizes)
- **Reusable module** – `Start-BulkDownload` can be imported into your own scripts

---

## Requirements

| Requirement | Notes |
|---|---|
| **PowerShell 7+** (`pwsh`) | Windows: `winget install Microsoft.PowerShell` or <https://aka.ms/powershell>. Linux/macOS: install `powershell` from your package manager or Microsoft. |
| **curl** | Windows 10 (1803+) / 11, macOS and most Linux distros already include it. |
| **Direct HTTP(S) links** | Each link must point straight at the file (opening it in a browser starts the download). |

---

## Quick start

### Windows (easiest)

1. Open this folder.
2. Double-click **`Start-Download.cmd`** (or run `pwsh -File .\Start-Download.ps1` in a terminal).
3. The first run creates **`links.txt`** and asks you to paste your links.
4. Open **`links.txt`** with Notepad, paste your links (one per line), and save.
5. Double-click **`Start-Download.cmd`** again.
6. Files are saved in the **`downloads`** folder next to this file. Watch the terminal or open `downloads\download-status.md`.

### Any platform (terminal)

```powershell
pwsh ./Start-Download.ps1
```

First run creates `links.txt`. Paste your links there, then run the same command again.

With options:

```powershell
pwsh ./Start-Download.ps1 -Destination D:\Downloads -Parallel 6 -Retries 4
```

---

## The links file (`links.txt`)

- One link per line, starting with `http://` or `https://`.
- Blank lines and lines starting with `#` are ignored.
- Inline comments after whitespace + `#` are ignored too.
- Optional **custom filename** after a pipe (`|`):

```text
# My downloads
https://example.com/files/ubuntu-24.04.iso
https://example.com/files/movie.mkv | holiday-video.mkv
https://cdn.example.com/get?id=1234&token=abc | report-2026.zip
```

Rules for custom names: use a plain filename (no folders). Invalid characters (`< > : " / \ | ? *`) are replaced with `_`. Custom names take priority over names from the server or URL.

> **Important:** Links must be **direct file links**. A normal web page, a login page, or a Cloudflare "verify you are human" page will fail (usually with HTTP 403, or an HTML file instead of your file). If a site gives you a share page, resolve it to the direct download URL first, then put that URL in `links.txt`.

Copy `links.example.txt` as a template whenever you need one.

---

## What you get after running

```
downloader/
├─ Start-Download.cmd        ← double-click launcher (Windows)
├─ Start-Download.ps1        ← PowerShell entry script
├─ links.txt                 ← your links (created on first run, git-ignored)
├─ links.example.txt         ← template / format help
├─ Downloader/               ← reusable PowerShell module
│  ├─ Downloader.psd1
│  └─ Downloader.psm1
└─ downloads/                ← default destination
   ├─ <downloaded files>
   ├─ <file>.part            ← incomplete part (kept for resume)
   ├─ download-status.md     ← live status, rewritten automatically
   └─ download.log           ← timestamped event log
```

### `download-status.md`

Updated every 5 seconds while downloading (configurable). Example:

```text
[###############---------------]  50.2%   12.31 GB / 24.52 GB

| Metric | Value |
|---|---|
| **Downloaded:** 12.31 GB of 24.52 GB (50.2%) |
| **Speed (now / avg):** 10.2 MB/s / 9.8 MB/s |
| **ETA:** 20:17 |
| **Elapsed:** 0:21:24 |
| **Files:** completed 1, failed 0, skipped 0, active 3, pending 2, retrying 0 (total 6) |
| **Free space on destination:** 100.0 GB |
```

It also contains a per-file table with `#`, `File`, `Size`, `Downloaded` and `Status` (`Pending`, `Downloading (45.2%)`, `Retrying (next attempt 2/4)`, `Completed`, `Skipped (already exists)`, `FAILED: ...`).

The **State** line shows `DOWNLOADING`, `COMPLETED`, `FINISHED WITH ERRORS`, or `INTERRUPTED - rerun the same command to resume`.

---

## Resume, retries and re-running

- **Interrupted / closed terminal / crash:** run the same command again. Finished files are skipped (`Skipped (already exists)`), and `.part` files resume from their current size. If the server does not support resuming (HTTP Range), that file automatically restarts from zero.
- **Network glitches / 5xx / 429 / timeout:** retried automatically. Default is 3 retries (4 attempts total) with backoff waits of 5 s, 10 s, 20 s (base delay is configurable in the module).
- **Permanent HTTP errors (403, 404, 410, …):** not retried – the file is marked `FAILED` immediately with the error shown.
- **Existing files:** skipped by default. Use `-Overwrite` to delete existing final and `.part` files for the listed links and download them fresh.
- **Adding more links later:** append them to `links.txt` and rerun. Only the new/missing files are downloaded.
- **Ctrl+C:** stops all active downloads, keeps `.part` files, and marks the status file `INTERRUPTED`. Rerun to continue.

> Partial files are only reused when the filename resolves to the same name. Keep the same links file and destination when resuming.

---

## Options

### `Start-Download.ps1` (wrapper)

| Parameter | Default | Description |
|---|---|---|
| `-LinksFile <path>` | `links.txt` next to the script | Text file with one link per line |
| `-Destination <folder>` | `downloads` next to the script | Where files are saved (created if missing) |
| `-Parallel <1-64>` | `4` | Number of files downloaded at the same time |
| `-Retries <0-50>` | `3` | Retries after a failed attempt |
| `-Overwrite` | off | Re-download files even if they exist |
| `-NoStatusFile` | off | Do not write `download-status.md` |
| `-NoLog` | off | Do not write `download.log` |

Examples:

```powershell
pwsh ./Start-Download.ps1 -Destination E:\Downloads -Parallel 6
pwsh ./Start-Download.ps1 -LinksFile .\my-links.txt -Overwrite
```

Exit code is `0` when everything completed/was skipped, and `1` if any file failed.

### Using the module directly

```powershell
Import-Module ./Downloader/Downloader.psd1 -Force

# Basic
Start-BulkDownload -LinksFile ./links.txt -Destination ./downloads

# More connections, more retries
Start-BulkDownload -LinksFile ./links.txt -Destination D:\Files -Parallel 6 -Retries 4

# Capture a result object for scripting
$result = Start-BulkDownload -LinksFile ./links.txt -Destination ./downloads -PassThru
$result.Completed
$result.Failed
$result.Items | Where-Object Status -eq 'Failed' | Format-Table FileName, Error
```

`Start-BulkDownload` parameters:

| Parameter | Default | Description |
|---|---|---|
| `-LinksFile <path>` | `./links.txt` | Links file |
| `-Destination <folder>` | `./downloads` | Output folder |
| `-Parallel <1-64>` | `4` | Max simultaneous downloads |
| `-Retries <0-50>` | `3` | Retries after a failed attempt |
| `-RetryDelaySeconds <1-600>` | `5` | Base retry delay; doubles each retry, capped at 300 s |
| `-StatusIntervalSeconds <1-300>` | `5` | How often `download-status.md` is rewritten |
| `-Overwrite` | off | Redownload files that already exist |
| `-NoStatusFile` | off | Disable `download-status.md` |
| `-NoLog` | off | Disable `download.log` |
| `-UserAgent <string>` | Chrome UA | User-Agent header sent with requests |
| `-PassThru` | off | Return a summary object instead of nothing |

With `-PassThru` you get an object containing:

`Destination`, `Completed`, `Skipped`, `Failed`, `Total`, `BytesDownloaded`, `Elapsed`, `State`, `StatusFile`, `LogFile`, `Items`.

Each item in `Items` has: `Index`, `Url`, `FileName`, `Size`, `Bytes`, `Status` (`Completed`, `Skipped`, `Failed`), `Error`, `Attempts`, `Path`.

Aliases accepted by `Start-BulkDownload`: `-LinksFile` also works as `-Path` or `-File`; `-Destination` also works as `-OutDir` or `-OutputDirectory`.

---

## How it works

1. **Parse links** – reads `links.txt`, validates URLs, drops comments/duplicates.
2. **Probe metadata** – sends a lightweight `GET` with `Range: bytes=0-0` to each link (parallel) to discover the final size and filename from the server's response headers, without downloading the body.
3. **Plan** – picks the output name (custom name → `Content-Disposition` → URL path → `download-NN.bin`), resolves name collisions, skips existing files, detects complete `.part` files, resumes partial `.part` files, and checks free space.
4. **Download** – runs `curl` per file (up to `-Parallel` at a time) writing to `<file>.part`; polls the live file size for progress; on success renames `.part` to the final file.
5. **Failures** – retries with exponential backoff; permanent HTTP errors fail fast; partial data is kept for the next run.
6. **Status** – rewrites `download-status.md` and appends events to `download.log`; prints a final summary.

---

## Troubleshooting

| Problem | Fix |
|---|---|
| `pwsh` is not recognized | Install PowerShell 7: <https://aka.ms/powershell> (or `winget install Microsoft.PowerShell`) |
| `Start-Download.ps1 cannot be loaded because running scripts is disabled` | Use `Start-Download.cmd`, or run `pwsh -ExecutionPolicy Bypass -File .\Start-Download.ps1`, or run `Set-ExecutionPolicy -Scope Process Bypass` first |
| `curl was not found on PATH` | Install curl and reopen the terminal (`curl --version` should work) |
| `Metadata unavailable ...` note, then `FAILED ... error: 403` / `404` / `410` | Link is expired, private, removed, or not a direct file link. Get a fresh direct link |
| Server returns an HTML page or Cloudflare challenge | The link is not a direct download. Resolve it to the direct file URL first; this tool does not bypass JavaScript challenges or logins |
| `Not enough free space` | Free space on the destination drive or pass another `-Destination` |
| `No links found in ...` | Open `links.txt` and paste at least one URL starting with `http://` or `https://` |
| Slow speed | Many hosts cap speed per connection; try `-Parallel 6` (or 8). Overall speed is also limited by your internet plan and the host |
| File has a strange name | Add a custom name: `https://... | my-file.ext` |
| A link stays in `Retrying` | Server is slow/rate-limiting or the link is dead. Check `download.log`; the status file shows the last error |
| Need to re-download a file | Add `-Overwrite` (redownloads everything listed) or delete the file from `downloads` and rerun |

---

## Limitations

- Direct HTTP(S) file links only. Not supported: login/cookie-protected links, HTML landing pages, JavaScript/Cloudflare challenge pages, torrent/magnet links, HLS/DASH playlists (`.m3u8` / `.mpd`).
- One link = one file. This does not split a single file into multiple segmented connections.
- Resume depends on the server supporting HTTP Range requests; otherwise the file restarts from zero on retry.
- Progress/ETA for a file needs the server to report its size (`Content-Length` or `Content-Range`). Files with unknown size still download and show raw bytes, but the overall ETA shows `n/a`.
- The free-space check only accounts for files whose size was reported; unknown-size files cannot be checked up front.
- No checksum verification built in. For large/important files, verify hashes separately against the source.
- Be considerate: very high `-Parallel` values may trigger rate limits or bans from the host.

---

## License

MIT – see [LICENSE](LICENSE).
