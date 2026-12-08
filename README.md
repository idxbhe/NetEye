# NetEye

**A lightweight Windows tray app that tracks when your internet is online or offline, measures your connection speed, and runs on-demand speed tests.**

NetEye sits quietly in your system tray and keeps a running record of your connection: every online/offline session, how much data you've used, and a full speed test you can run whenever you like. All of it is stored locally on your PC — no account, no cloud, no telemetry.

---

## Highlights

- **Automatic online/offline tracking** — detects connection changes in seconds using a tiny TCP handshake (practically **0 bytes** of data), with a short confirmation window so brief hiccups don't cause false flips.
- **Always-on usage meter** — every online and offline session is counted and saved to a local SQLite database, even across restarts.
- **Live speed in your taskbar** — a small, always-visible download ▼ / upload ▲ readout (in B/s, KB/s, or MB/s) sits next to the system clock, blended into the taskbar so it doesn't get in the way.
- **One-click speed test** — press **RUN TEST** for a full measurement (ping & jitter, download, upload) with a live progress bar and your three most recent results. Runs only when **you** start it.
- **Clean, modern dashboard** — rounded cards, a colored status indicator, your adapter and Wi-Fi network name, plus **Today / Week / Month** uptime and data-usage tables.
- **Minimize to tray** — closing to the tray keeps monitoring running while the icon appears only when it matters; double-click to bring the dashboard back.
- **Very light on resources** — under 1–2% CPU (it sleeps between checks), a few MB of RAM, and a database that stays tiny (auto-trimmed after 180 days by default).

## What you get

| Metric | What it shows |
| --- | --- |
| **Status** | ONLINE / OFFLINE, your network adapter, and the Wi-Fi network (SSID) you're connected to |
| **Traffic** | Live download / upload speed with a latency badge (green / yellow / red) |
| **Uptime** | How long the internet has been up or down — today, this week, this month, and all-time, with an availability percentage |
| **Internet usage** | Total data actually transferred (not speed), split by download and upload, for Today / Week / Month, in B, KB, MB, GB, or TB |
| **Speed test** | Ping, jitter, download, and upload — on demand, with full results and history |

## Getting started

### Install

1. Download the latest release from the [Releases](../../releases) page:
   - **`NetEye-Setup-X.Y.Z.exe`** — the installer (recommended). Installs just for your user account; **no admin rights needed**.
   - **`NetEye-Portable-X.Y.Z.zip`** — no installation. Unzip anywhere and run `NetEye.exe`.
2. Run it. NetEye starts minimized in your system tray.

Both versions bundle everything they need (including the SSL runtime used by the speed test). Your data lives under `%LOCALAPPDATA%\NetEye` and stays there whether you use the installer or the portable build.

### Everyday use

- **Open the dashboard** — click the tray icon (or the taskbar speed readout).
- **Hide it** — press the **–** button to minimize to the tray. Monitoring keeps running.
- **Run a speed test** — click **RUN TEST** on the dashboard, or open the speed-test screen. Press **CANCEL TEST** or **BACK** to stop early.
- **Change settings** — open **Settings** (gear icon) to adjust units, the network adapter to monitor, and whether the speed indicator and speed-test feature are shown.
- **Quit** — right-click the tray icon and choose **Exit**.

## Frequently asked questions

**Does the speed test run on its own?**
No. It only runs when you start it. There is no automatic or scheduled testing.

**How accurate is the online/offline detection?**
It checks connectivity to several public hosts using a TCP handshake — enough to confirm a connection without transferring meaningful data. A captive-portal network (one that needs a browser login) may still appear "online" because the handshake succeeds.

**Why is my data usage different from my ISP's?**
NetEye measures bytes that pass through the network adapter you've selected, for all traffic on that adapter (including local traffic to your router). An ISP counts only internet-bound traffic on your account.

**Where is my data stored?**
Everything is local, in `%LOCALAPPDATA%\NetEye` — the database (`NetEye.db`) plus your settings. Nothing is uploaded. Deleting that folder resets NetEye completely.

**Does it need to run all the time?**
Statistics only accumulate while NetEye is running. It's designed to run at startup, but you can start and stop it whenever you like.

**Can I run two copies at once?**
No. NetEye is single-instance: launching it again simply brings the existing window back to the front.

## System requirements

- Windows 10 or 11 (64-bit)
- No admin rights required

## License

NetEye is released under the [MIT License](LICENSE).

---

## Building from source (optional)

You only need this if you want to compile NetEye yourself. Daily use doesn't require it.

- **Requirements:** [Nim](https://nim-lang.org) 2.4.x and a 64-bit MinGW toolchain (`gcc` + `windres`).
- **Build:** run `build.bat` — it produces `NetEye.exe`.
- **Companion DLLs** (bundled with the releases, built from official upstream sources — see `build_sqlite_dll.bat` and the release workflow):
  - `sqlite3_64.dll` — SQLite (compiled from the official amalgamation).
  - `libssl-3-x64.dll` / `libcrypto-3-x64.dll` — OpenSSL 3 (compiled from the official source; 1.1.1 is end-of-life).

## Releasing

Releases are published automatically by GitHub Actions. Push a version tag to trigger a build that compiles NetEye, builds the installer with the version baked in from the tag, packages a portable zip, and attaches both to a GitHub Release:

```bat
git tag v1.2.3
git push origin v1.2.3
```

| Asset | Contents |
| --- | --- |
| `NetEye-Setup-X.Y.Z.exe` | Per-user installer, bundles the companion DLLs |
| `NetEye-Portable-X.Y.Z.zip` | Portable zip: extract and run `NetEye.exe` |

A separate workflow runs a build check on every push and pull request to `master` (compile + smoke test, no release). Toolchain versions for CI are pinned in `.github/actions/neteye-build/action.yml`.

## Project layout

| Path | Purpose |
| --- | --- |
| `nettime.nim` | Program entry point |
| `nettime/gui_win32.nim` | Native Win32 dashboard, tray, taskbar overlay, and settings UI |
| `nettime/engine.nim` | Monitor loop, online/offline sessions, statistics |
| `nettime/traffic.nim` | Adapter traffic sampling |
| `nettime/speedtest.nim` | On-demand speed test (Cloudflare) |
| `nettime/storage.nim` | SQLite persistence |
| `nettime/config.nim` | Settings (`NetEye_config.json`) |
| `nettime/netadapter.c` | Windows network-adapter API wrapper (`GetIfTable2`) |
| `nettime/resources.nim` | Embedded fonts, icons, and assets |
