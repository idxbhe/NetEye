# NetEye â€” Critical findings (re-audit)

Date: 2026-12-07
Method: full manual re-read of the real project after the test suite and
PLAN.md were deleted. Files covered: `nettime.nim`, `nettime/*.nim`
(`engine`, `gui_win32`, `speedtest`, `storage`, `config`, `traffic`, `fmt`,
`daytime`, `connmon`, `csqlite`, `resources`), `netadapter.c`,
`build.bat`, `NetEye.iss`, `NetEye.rc`, and the shipped DLLs' version info.
No test suite was run (one no longer exists); findings marked "unverified at
runtime" rest on code review and the one observed crash
(`process ended with 0xC0000005` / exit `-1073741819`) from the last build
that still had the harness.

Only critical bugs / vulnerabilities are listed. A later section (re-audit
2026-12-08) adds the functional defects found after the crash/OpenSSL work was
done; they do not crash anything but do break features or lose data.
Everything else that was
looked at and found sound is summarized at the end so the scope is visible.

---

## CRITICAL

### C-1. Speed test path is a likely process-killing crash, shipped unfinished

`nettime/speedtest.nim` (`runSpeedTest`, lines 123â€“302) drives the
"START TEST" button in the real application:

`GUI (START) -> requestSpeedTest -> engine speedTestWorker thread ->
engine.nim speedTestWorker (line 345) -> runSpeedTest`.

There is **no working speed test in the shipped code**: a run was observed to
print `[trace] calling client.request` and then die with
`STATUS_ACCESS_VIOLATION` (0xC0000005) inside `client.request(realDownUrl)`
(`speedtest.nim:220`). Root cause is not established; the module is clearly
mid-rework:

* `[trace]` debug `echo`s are still present throughout (lines 127, 168, 174,
  181, 193, 195, 207, 209, 210, 219, 221, 233, 301, â€¦);
* an unused `import std/syncio` (line 14) is still present;
* the download/upload path cancels by **raising `SpeedTestAbort` from inside
  `HttpClient.onProgressChanged`** (a `{.closure, gcsafe.}` callback that
  captures engine state) and unwinding through Nim's `httpclient`/`.multisync`
  plumbing via `client.request` â€” exactly the call where the AV occurred.
  Raising exceptions out of that callback is fragile and is the prime suspect.

Impact: an access violation on the speed-test worker thread is an unhandled
fault â€” it terminates the entire NetEye process (GUI included), losing the
session, the tray icon and any unsaved state. A button on the main screen can
kill the app. Because the same path also carries the (untested) HTTPS traffic,
this is both a stability bug and the app's one real "remote data" path.

Even once the crash is fixed, the code regresses the previously working test.
Required before release: remove the trace scaffolding, prove the crash fixed
in a real HTTPS run, and confirm the cancel path works, e.g. drop the ambient
`SpeedTestAbort`-from-callback design (poll a cancel flag between chunks
instead of throwing through the httpclient).

Classification: critical defect (crash), release-blocking.

**Status: FIXED (2026-12-08).** The exception-based abort was removed entirely;
the download now streams the response body itself:

* `request()` is called with the client's private body switch off
  (`getBody` is not exported by std/httpclient â€” reached via a typed
  `fieldPairs` loop, `disableBodyReading`), so the call returns right after the
  response headers and leaves the body unread on the socket;
* the body is then read with bounded 16 KiB `recv` calls (750 ms soft timeout)
  and decoded for all three framings (Content-Length, `Transfer-Encoding:
  chunked`, close-delimited). CANCEL and the 10 s budget are re-checked before
  every read, so no exception ever crosses the httpclient/multisync frames;
* upload keeps the existing per-chunk POST loop but with the callback (and
  `SpeedTestAbort`) deleted; partial transfers of either phase are still
  recorded;
* all `[trace]` echoes, `import std/syncio` and the `when declared(...)` line
  are gone; interval timing moved from `epochTime()` (fed by
  `getSystemTimeAsFileTime`, ~15 ms ticks â€” it reported 0 s for short
  transfers) to `getMonoTime()`.

Verified at runtime on this machine with a throwaway harness (not committed):
full HTTPS run against the real endpoint (exact byte counts, no crash),
mid-download and mid-upload CANCEL (returns in <1.6 s, keeps partial data, no
error), time-budget cut-off at 10 s with partial data, chunked /
close-delimited / malformed-chunk responses against a local raw server, and a
clean full `build.bat` link. C-1's crash itself was never reproduced on demand,
so "fixed" means the fragile construct is gone and the replacement path is
proven to work, not that the old stack was diagnostically nailed.

### C-2. All HTTPS ran on end-of-life OpenSSL 1.1.1, with no upgrade path wired

The installer (`NetEye.iss`) and the repo (`libssl-1_1-x64.dll`,
`libcrypto-1_1-x64.dll`) shipped **OpenSSL 1.1.1w** â€” the final 1.1.1 release,
and the whole 1.1.1 series reached end-of-life on 2023-09-11 and receives no
further security fixes. The build was pinned to it:

* `build.bat` compiled with plain `-d:ssl` and no `-d:sslVersion=â€¦`, so Nim's
  Win64 default applied: the wrapper loaded `libssl-1_1-x64.dll` /
  `libcrypto-1_1-x64.dll` (see `P:\Tools\nim-2.4.2\lib\wrappers\openssl.nim`).
* The only flag that moves to OpenSSL 3 (`-d:sslVersion=3` / `-d:useOpenssl3`,
  which also changes the DLL names to `libssl-3-x64.dll` /
  `libcrypto-3-x64.dll`) was not set anywhere, and the 1.1.1 DLLs were what got
  shipped.

Practical meaning: every TLS connection NetEye makes â€” currently the
speed-test handshake to `speed.cloudflare.com` â€” is protected by an
unmaintained crypto library. Certificate *verification* is on (stdlib default
`CVerifyPeer`), so this is not a silent MitM hole, but the TLS stack below it
will never be patched again, and any future vulnerability in OpenSSL 1.1.1 is
permanent for this app. Nim 2.4.2 supports OpenSSL 3; the app just isn't built
for it.

Required: rebuild with `-d:useOpenssl3` (or `-d:sslVersion=3`), ship the
OpenSSL 3 DLLs, and confirm `CVerifyPeer` still validates (it does by default);
update `NetEye.iss` accordingly.

Classification: critical vulnerability class (unpatchable dependency).

**Status: FIXED (2026-12-08).** Moved to **OpenSSL 3.5.9**:

* `build.bat` now passes `-d:sslVersion=3-x64` alongside `-d:ssl`. The flag
  value is not cosmetic: the wrapper builds the DLL names verbatim from it
  (`"libssl-" & sslVersion & ".dll"`), and `useOpenssl3` is derived as
  `sslVersion.startsWith('3')`, so this single define both selects the 3.x
  DLL names and switches the cert-validation symbol to
  `SSL_get1_peer_certificate` (`openssl.nim:843`). `-d:useOpenssl3` alone
  would only flip the cert path and keep loading the 1.1 DLLs;
* `libssl-3-x64.dll` + `libcrypto-3-x64.dll` (3.5.9) are now in the repo and
  shipped by `NetEye.iss` in place of the 1.1.1w pair (which was deleted);
* the vendored pair comes from the git-for-windows `ucrt64` build, chosen over
  the available Python build because its imports are OS-only
  (`api-ms-win-crt-*`, `KERNEL32`/`ADVAPI32`/`CRYPT32`/`WS2_32`/`USER32`); the
  Python build additionally needs `VCRUNTIME140.dll`, i.e. an installed VC++
  redistributable.

Verified on this machine:

* build succeeds and the exe contains `libssl-3-x64.dll` /
  `libcrypto-3-x64.dll` and `SSL_get1_peer_certificate`;
* started the built app: `tasklist /m` shows it loaded exactly
  `libssl-3-x64.dll` + `libcrypto-3-x64.dll`, and it ran stably;
* the C-1 harness recompiled against OpenSSL 3 still passes: full HTTPS
  transfer with exact byte counts, mid-download CANCEL, mid-upload CANCEL,
  and the three framings (chunked / close-delimited / malformed â†’ clean
  error);
* OpenSSL reports itself as `3.5.9` at runtime, `https://speed.cloudflare.com`
  returns 200, and **`self-signed.badssl.com` and `wrong.host.badssl.com` are
  both rejected** â€” peer verification is still enforced, the upgrade did not
  silently disable it.

Caveats: 3.5.9 is what this machine had; it is patched relative to 1.1.1 but
still a pinned copy that will itself age, so the DLLs should be refreshed
periodically. Inno Setup is not installed here, so `NetEye.iss` was updated
but not compiled.

Compatibility note: the two DLL names change, so an exe built this way never
looks at the old names; `NetEye.iss` gained an `[InstallDelete]` entry that
removes a stale `libssl-1_1-x64.dll` / `libcrypto-1_1-x64.dll` from an older
install on upgrade.

---

### C-3. A regression made every custom-drawn button dead (self-inflicted, found by the user)

The GUI has no native controls; each button is a hit-tested rectangle checked
in `WM_MOUSEMOVE` / `WM_LBUTTONDOWN` / `WM_LBUTTONUP` against the id recorded
on press. The click handler released the mouse capture *first*:

```nim
of WM_LBUTTONUP:
  discard releaseCapture()
  ...
  if b == gUiPressed and b != 0:   # gUiPressed was already 0 here
```

`ReleaseCapture()` posts `WM_CAPTURECHANGED` to the *same* window
synchronously, and that handler exists to cancel a press when the capture is
stolen, so it zeroed `gTitlePressed` / `gUiPressed` before the comparison ran.
The result: hover feedback worked, presses looked registered, but no button -
RUN, BACK, gear, toggles, minimize, close - ever fired. Instrumenting the
message flow showed it directly:

```
DOWN p=110,105 / pressed=1
UP start uipressed=1
CAPCHG ui=1
UP after release uipressed=0      -> no action
```

**Status: FIXED (2026-12-08).** The pressed ids are snapshotted *before*
`releaseCapture()` and compared against the snapshots. A press genuinely
cancelled earlier by a capture steal already has the state cleared, so the
snapshot reads 0 and the click is still correctly cancelled - the
cancel-on-steal semantics are preserved rather than dropped.

Verified with real injected mouse input (topmost window, `SetCursorPos` +
`mouse_event`, per-pixel frame diff to prove the screen changed): RUN (and the
speed-test row it writes to the DB), BACK, gear, autorun toggle, unit cycle,
third settings row, settings back, minimize -> tray + hide, `WM_APP_RESTORE`
restore, close -> process exit. Every one acted.

---

## FUNCTIONAL BUGS (re-audit 2026-12-08; C-4..C-8 FIXED)

These are real, reachable defects that break a feature or silently lose data.
None of them crashes the process, so they sit below C-1..C-3.

### C-4. Traffic + usage silently read zero on any machine whose adapter is not literally "Wi-Fi" (FIXED)

`traffic.nim:35-43` (`readCounters`) passes `cfg.adapterName` to
`neta_read()`; `netadapter.c` matches the alias with `wcsicmp` and returns `2`
when nothing matches, which `readCounters` turns into `ok: false`, and
`traffic.nim:77-78` then returns `(false, 0, 0, 0, 0)`. `engine.nim:331-343`
only updates `downBps`/`upBps` and only adds `dIn`/`dOut` to the usage
counters inside `if ok`, so a mismatch means: speed bars frozen at 0, the
speed pill dead, `speed_samples` empty, `usage_daily` never incremented - all
while the status stays "online" and latency keeps updating (the TCP probe is a
different code path and does not care about the adapter).

Triggers: the default `adapterName` is hard-coded `"Wi-Fi"`
(`config.nim:65`) and there was **no UI at all** to change it - the settings
screen had exactly five rows (`gui_win32.nim:1748-1768`: autostart, speed
pill, three unit dropdowns). Any install on Ethernet, a USB tether (this
machine has `PdaNet Broadband Connection`), a VPN or a renamed/localised
adapter gets zero traffic data until someone hand-edits
`NetEye_config.json`. No fallback adapter and no "adapter not found" hint
exists.

Runtime proof (same load, same machine, 12 s each):
* `adapter_name = "Wi-Fi"` -> `down_bps 4048570`, `up_bps 104125`, status online.
* `adapter_name = "Bogus-Adapter-XYZ"` -> `down_bps 0.0`, `up_bps 0.0`, status
  online, `latency_ms 54` (traffic ~10 MB/s generated during the run).

Fix (implemented, 2026-12-08): the wildcard alias is gone. Adapter choice is
now an explicit mode in `netadapter.c`: `0` auto (adapter of the default route,
via `GetBestInterfaceEx` on 1.1.1.1:443 then 8.8.8.8:53), `1` pick one adapter
(by LUID, alias only as a legacy fallback), `2` sum every `Up` non-loopback
adapter (opt-in, because summing double counts VPN/tunnel/virtual adapters).
Any miss runs the chain pick -> default route -> first usable adapter and
`neta_read()` reports the adapter it actually used, so a stale or renamed
selection degrades instead of zeroing. `TrafficSampler` keeps the selected
LUID and drops the baseline when the *used* interface changes, so no spike
across an interface switch. Settings gained a sixth row (`UI_SET_ADAPTER`)
cycling auto -> all -> each adapter -> auto, and the dashboard shows a red
"none found" instead of silent zeros when nothing is usable.

Runtime proof after the fix (mode `1`, `adapter_name = "Bogus-Adapter-XYZ"`,
`adapter_luid = 0`, ~10 MB/s load for 10 s): `down_bps 4065320`,
`up_bps 1291644`, status online - the bogus pick fell back to a real adapter
instead of reporting 0. Settings row clicked twice under real injected mouse
input: mode went `0 -> 2 -> 1` (auto -> all -> pick) with the chosen adapter's
name and LUID persisted to `NetEye_config.json`.

### C-5. BACK on any screen silently cancels a running speed test (FIXED)

`gui_win32.nim:2808-2811`:

```nim
of UI_BACK:
  if gTestRunning:
    requestSpeedTest()   # tombol START berubah jadi CANCEL
  switchScreen(hwnd, scDashboard)
```

`UI_BACK` is shared by two screens (`uiButtonAt`, lines 1199 and 1204): the
speed screen's own BACK and the settings screen's BACK. On the speed screen
"back = cancel" is defensible; on the settings screen it is not. The titlebar
gear is clickable from every screen (line 2792) and the test keeps running
while settings is open, so the sequence "start test -> gear -> change a unit ->
BACK" cancels the measurement, drops the user on the dashboard and shows no
message on that screen.

Fix (implemented, 2026-12-08): the cancel is now gated on the screen that
owns BACK:

```nim
of UI_BACK:
  # BACK hanya membatalkan tes bila BACK itu milik layar tes. BACK
  # dari settings tidak boleh menyentuh tes yang jalan di latar.
  if gScreen == scSpeedTest and gTestRunning:
    requestSpeedTest()   # tombol START berubah jadi CANCEL
  switchScreen(hwnd, scDashboard)
```

`speedtest_enabled` is untouched; the test keeps running in its worker thread
while settings is open, so BACK lands on the dashboard with the measurement
still progressing.

Runtime proof (real injected mouse input, topmost window): (a) RUN on the
dashboard, 1.2 s later gear, 1.2 s later BACK on settings -> `last_test` was
still `null` 2 s later and then filled in with a *complete* result
(`down_bytes 4177920`, `up_bytes 1048576`, timestamp after the clicks), i.e.
the test survived the settings BACK. (b) Same sequence without the gear: RUN,
1.5 s, BACK on the speed screen -> result stays `null` (cancelled, no `ok`
row), so the speed-screen "back = cancel" semantics are preserved. No crash in
either run.

### C-6. `speedtest_enabled` is a switch with no switch; turning it off makes the speed screen unreachable (FIXED)

`config.nim:18/106/202` carries `speedtest_enabled` and defaults it to `true`,
but nothing in the UI ever writes it - `settingsMenuCommand`
(`gui_win32.nim:2067-2090`) only handles AUTORUN / SPEEDPILL / PILL_UNIT /
DASH_UNIT / TEST_UNIT. Once it is `false` (hand-edited config):
* the dashboard hides RUN and prints `Speed test disabled in settings`
  (lines 1184-1186, 1442) although the settings screen has no such control;
* RUN is the only entry point to `scSpeedTest` (`switchScreen` call sites:
  2792, 2804, 2811), so the whole speed-test screen becomes unreachable;
* `startSpeedTestThread` returns early and is never restarted
  (`engine.nim:371-372`, called once at `nettime.nim:67`), so a
  `testRequest` would never be consumed.

Fix (implemented, 2026-12-08): the flag was completed rather than dropped -
it is advertised on the dashboard, gates a whole screen and is already
persisted, so removing it would have been a feature regression.

* UI: a new `Speed test` toggle row is the third settings row
  (`UI_SET_SPEEDTEST = 10`, `settingsRow` at `BTN_SET_ROW3_Y`); the rows below
  shifted down, BACK moved to `y = 434`, and `uiButtonAt` /
  `settingsMenuCommand` dispatch the new id. The dashboard keeps hiding RUN and
  prints `Speed test disabled in settings` when off, which is now true again.
* Engine: `getSpeedtestEnabled` / `setSpeedtestEnabled` (`engine.nim`,
  `cfgLock`-guarded, persisting through `cfgSaver`) replace direct field access.
  The worker thread is now started unconditionally - joining it from the GUI
  thread on every toggle risks freezing the window on a stalled link - and the
  flag instead governs behaviour: `runLoop` only consumes `testRequest` while
  the feature is on, so a stray request cannot run invisibly, and turning the
  feature off cancels a test that is already running.

Runtime proof (real injected mouse input, window moved to 40,40 and raised,
probe pixel confirmed the window was actually on top): RUN text present
(124 green px) and switch green (412 px) with `speedtest_enabled: true`;
one click on the row -> switch green 0, config `false`; BACK -> dashboard RUN
green 0, i.e. the button is gone, and a click on the old RUN position changed
0 pixels (no navigation to the speed screen); clicking the row again ->
config `true` and RUN green back to 124. Process still alive, clean exit.

### C-7. A cancel click can be swallowed at test start (FIXED)

`engine.nim:353-359` sets `testState.running = true` under the lock and
releases the lock, and only afterwards calls `runSpeedTest`, which resets
`st.cancel = false` (`speedtest.nim:200`). `requestSpeedTest`
(`gui_win32.nim:1262-1268`) cancels when it sees `running`, so a click that
lands between the two points sets `cancel = true` and then has it cleared -
the START/CANCEL button flips back and the test runs on. Window is small
(lock release -> worker hop -> prologue) but the click is exactly what a user
does right after pressing START to change their mind.

Fix (implemented, 2026-12-08): the reset moved to the moment the request is
*consumed*, the only point that is atomic with respect to the GUI. `runLoop`
now clears `cancel` **and** sets `running` inside the same critical section
that takes the request:

```nim
withLock(e.lock):
  if testOn and e.testRequest and not e.testState.running:
    e.testRequest = false
    e.testState.cancel = false   # reset atomik bersama running
    e.testState.running = true   # tombol langsung jadi CANCEL
    e.testStart = true
```

`running` therefore becomes visible to the GUI *before* the worker is even
woken, so an early click is already routed down the cancel branch, and because
`runSpeedTest` no longer touches `cancel` (the prologue carries a comment
saying why) nothing wipes it afterwards. Cancelling at the first phase
boundary makes `runSpeedTest` return before any transfer, so the run ends
`ok = false` and nothing is persisted. `setSpeedtestEnabled(false)` now also
drops a still-queued `testStart`, so no test can start after the feature was
switched off.

Residual window: a click landing in the ~100 ms *before* the request is
consumed (the app has not accepted the START yet) sets `testRequest = true`
again and is a no-op rather than a cancel. Acceptable - the request is not
lost and no running test can have been shown yet.

Runtime proof (injected clicks on the raised window, the 204x44 START button
sampled for red/green pixels): control run - RUN with no cancel gave a red
button (216 px) that cleared 400 ms after an explicit late cancel; then five
attempts of "RUN, then CANCEL 90 ms later" produced a green (idle) button
every time, 0/5 swallowed. The identical harness against a build with the fix
reverted gave 2/3 swallowed, i.e. the race reproduced. `last_test` stayed
`null` throughout (cancelled runs persist nothing) and the process survived
every attempt.

### C-8. The SQLite handle is never closed, WAL is never checkpointed (low, FIXED)

`storage.nim:384-387` defines `close*`, and no caller exists: `stopEngine`
(`engine.nim:465-502`) flushes and writes state but never closes, and
`nettime.nim:76` returns right after it. `sqlite3_close_v2` is therefore dead
code, the `-wal`/`-shm` files survive the exit (103 KB observed) and the last
committed frames are only folded back on the next start.

Fix (implemented, 2026-12-08): `stopEngine` now ends with `e.store.close()`,
after the final flush, the shutdown event and the state JSON write - i.e. after
every remaining write and with the monitor loop already joined. `Storage.close`
itself first runs `PRAGMA wal_checkpoint(TRUNCATE)`, so the frames are folded
back into the `.db` and `-wal` is emptied instead of merely abandoned, then
calls `sqlite3_close_v2`. A hard kill still leaves a WAL behind, but that is
SQLite's own recovery path and unchanged.

Runtime proof (graceful `WM_CLOSE`, sizes in bytes):

| | `.db` | `-wal` | `-shm` |
|---|---|---|---|
| before fix, while running | 2482176 | 1685112 | 32768 |
| before fix, after exit | 2482176 | 1718072 | 32768 |
| after fix, after exit | 2486272 | absent | absent |

So the pre-fix build left a *growing* 1.7 MB WAL and 32 KB shm behind with the
database file untouched; the fixed build folded the frames in (+4096 bytes,
which includes the `shutdown` state event) and removed both sidecar files. A
restart afterwards read the database normally - `totals.all.online` came back
as 747210 s from the DB, i.e. not empty and not corrupt. No crash, clean exit,
nothing left running.

Re-checked 2026-12-08 after the 3.55.0 swap, because the data directory was
seen holding a `-wal` (0 bytes) and a `-shm` (32 KB) with no NetEye running.
The app is not the cause: two fresh start / graceful-exit cycles both ended
with exactly the five expected files and no sidecar, `quick_check` and
`integrity_check` returned ok, and all 285 event rows were intact. The
sidecars come from external read-only opens instead - each such check
recreates both, and deleting them while no process runs is safe. `openReadOnly`
is the only read-only path and has no in-app caller; it is kept for tooling.
After a read-only handle closes, SQLite leaves the empty pair behind, which is
harmless: the next write connection reuses them and the app still removes both
on exit.

---

### C-9. Mode AUTO follows a default route that carries no bytes, so a Wi-Fi Direct link reads 0 B/s (FIXED)

Reported as "connect Wi-Fi Direct, setting is already auto, data stays
undetected". AUTO resolved the adapter purely from `GetBestInterfaceEx`
(`netadapter.c`, `neta_best_ifindex` -> `neta_find_ifindex`). That is the OS
route, and the OS route is not necessarily the lane with the traffic: on this
machine a `PdaNet Broadband Adapter` (`ifIndex 12`, virtual,
`FilterInterface=0`, `HardwareInterface=0`, `OperStatusUp`) holds a 0-metric
default route (`InterfaceMetric 25`) while the Wi-Fi Direct association sits on
`Wi-Fi` (`ifIndex 19`, metric 55) and carries the real transfer. The PdaNet
adapter's `InOctets`/`OutOctets` are a permanent 0, so AUTO sampled counters
that never move: charts, pill, `speed_samples` and `usage_daily` all read 0
while latency stayed normal (the TCP probe is a different path) - the exact
symptom reported. Picking a single adapter by hand worked around it and ALL
mode masked it by summing everything.

Fix (implemented, 2026-12-08): AUTO now prefers a lane that is actually
carrying bytes. New `neta_pick_auto()` keeps the route interface only while it
has a non-zero byte total; if the route lane has 0 bytes and another listable
lane has some, it follows the busiest listable lane instead. When no lane has
bytes yet the route is still used (a just-connected, still silent adapter must
not be skipped), and a missing route ends at the busiest / first usable lane.
PICK mode keeps the explicit choice but now falls through to the same resolver
when the picked row is gone, instead of reporting "no adapter".

Runtime proof, on the reported setup (Wi-Fi Direct association `DIRECT-67-...`,
mode AUTO, real traffic): before the fix `state.json` held `down_bps 0.0` /
`up_bps 0.0` for the whole session; after it, `1253` / `2028` B/s at idle plus
background traffic and `5729` / `3738` B/s under a 1400-byte ping stream, with
the app alive and no crash. A standalone harness confirmed the underlying
facts: `GetBestInterfaceEx` returns 12 both before and after, PdaNet
`in/out = 0/0` twice 3 s apart, Wi-Fi `14809623 -> 14817569` in the same
interval - so no non-zero reading can have come from the route lane.

## NOT critical, flagged for awareness (not part of the above)

* Atomic config/state/window-position writes (FIXED 2026-12-08). `config.nim`
  wrote `NetEye_config.json` with plain `writeFile` (revision: line 219);
  `writeStateJson` and `saveWindowPos` did the same for `NetEye_state.json` and
  `NetEye_window.pos`. A crash (or a second writer) in the middle of a write
  truncated the target, and because the loader is defensive the impact was
  "settings silently reset" rather than data corruption. All three now call
  `resources.atomicWriteFile`: write to `<path>.tmp<N>` in the same directory,
  `flushFile`, then `moveFile` over the target. The suffix comes from a
  process-wide `Atomic[int]` counter, so the GUI thread (`saveWindowPos`) and
  the monitor thread (`writeStateJson`) can never share a temp name; on any
  failure the helper falls back to the old direct `writeFile` and removes the
  temp file, so a missing rename primitive degrades instead of losing the
  write. Still not security-relevant; the point is that a kill/crash cannot
  leave a half-written file behind.
  Runtime proof: monitor loop live (state JSON rewritten every iteration), 20
  polls over 5 s - the state file parsed as JSON on every poll (broken=0) and
  no `*.tmp` was ever observed left behind (max_tmp_seen=0). A GUI toggle of
  `show_speed_pill` persisted and left valid JSON on disk (value false -> true,
  post-toggle json=ok). The exit still wrote `NetEye_window.pos` (`40,40`,
  parses as `x,y`) and after shutdown the data dir held 0 `*.tmp` files with
  both JSON files valid and the process gone (exit_graceful=True).
* Repeated full-table scans of `state_events` (FIXED 2026-12-08). `writeStateJson`
  called `uptimeTotals` three times per loop iteration (all time / today /
  last 7 days) and every one of them ran its own `stateTotals` full scan of
  `state_events`; the dashboard refresh did the same with today / week / month.
  So 6 scans per second of an ever-growing table, only to produce three numbers
  each. Not a bug, but it degrades monotonically with install age. New
  `storage.stateTotalsMulti` returns every requested window from ONE scan:
  the windows are extra `SUM(MAX(0.0, <clip>))` columns of a single
  `GROUP BY` query, and `MAX(0.0, ...)` already clamps rows that fall outside a
  window to zero, so no per-window `WHERE` is needed. `engine.uptimeTotalsMany`
  wraps it with the same lock + live-session rules as before, and both call
  sites (`writeStateJson`, the dashboard refresh) now issue one call. The
  single-window `uptimeTotals` / `stateTotals` were kept: they are the
  documented reference semantics the multi variant mirrors.
  Proof of equivalence (not just "it compiles"): with the old build's state
  JSON as baseline, the new build kept running 10.7 s and its JSON totals moved
  by exactly the live session length for every window - `totals.all.online`
  +10.671 and `totals.today.online` +10.671 while `totals.offline` stayed at
  +0.000, and `totals.last7.online` moved -400.329, i.e. +10.671 gained minus
  the 411 s by which the 7-day cutoff had advanced since the baseline (app was
  down in between, so no online time was added for the gap). Distinct, correct
  bucket per column, no NaN, `all > last7 > today` preserved, JSON parseable
  before and after the graceful exit, no temp file, no WAL/SHM left.
* Taskbar speed pill kept its stale light/dark colours after a live Windows theme
  switch (FIXED 2026-12-08). `gui_win32.nim` cached the two theme-dependent values
  when the pill was created: `gLightTheme`, which drives the text and separator
  colour in `renderSpeedPill` (lines 2255-2256), and `gTaskbarColor`, the painted
  background (line 2257). Nothing re-read them, so after Settings > Colors the pill
  kept dark-on-dark (or washed-out) text until Explorer or NetEye was restarted; the
  taskbar itself repaints, so the mismatch is permanent, not a paint glitch.
  "Just repaint it" is not enough, because the sampled background colour is ALSO the
  layered colour key (`setLayeredWindowAttributes(..., LWA_COLORKEY)`, line 2419),
  and that key is fixed at creation: a partial refresh with a new colour and an old
  key would leave an opaque rectangle instead of transparent text. The fix therefore
  rebuilds the pill through the path already used after an Explorer restart. New
  `refreshTaskbarTheme` (line 2708) re-runs `findTaskbarParts()` (fresh `gLightTheme`
  + `sampleTaskbarColor()`), then `destroySpeedPill()` + `createSpeedPill()`, which
  re-applies the key, re-links the owner and re-positions; it is debounced 0.25 s
  (line 2717) because personalization broadcasts arrive in bursts. Two new wndProc
  cases call it: `WM_THEMECHANGED` (line 3008), and `WM_SETTINGCHANGE` only when
  lParam is "ImmersiveColorSet" (line 3011), so the unrelated areas Windows
  broadcasts (fonts, policy, tray settings) cost nothing.
  Runtime proof with the real message, both directions: with the pill up, the
  taskbar reference beside it was `101010`, the pill interior matched it pixel for
  pixel (5482 of 5880), and the text was `rgb(226,230,238)`. After
  `SystemUsesLightTheme` 0 -> 1 plus a real `WM_SETTINGCHANGE(ImmersiveColorSet)`
  broadcast (handled in 41-51 ms) the window handle changed (rebuild), the interior
  still matched the new taskbar colour exactly (same 5482 pixels, no opaque box) and
  the text became `rgb(20,20,20)`; switching 1 -> 0 and broadcasting again restored
  the light text with 5482 background matches. `WM_THEMECHANGED` alone behaved the
  same, the app stayed alive and responsive throughout and exited gracefully (no
  `-wal`/`-shm`, no temp file). Registry left at the original `SystemUsesLightTheme=0`.
* The Network adapter setting could be entered but not escaped ("stuck"), and the
  list it offered was mostly noise (FIXED 2026-12-08). On this machine
  `GetIfTable2` returns 44 rows and 11 of them are filter-miniport instances - one
  per filter driver per adapter (`-WFP Native MAC Layer LightWeight Filter-0000`,
  `-QoS Packet Scheduler-0000`, `-Native WiFi Filter Driver-0000`, ...) with
  `InterfaceAndOperStatusFlags.FilterInterface=1`, all `OperStatusUp`, each
  duplicating its parent's counters (Wi-Fi `in=324764607 out=543987770` was
  identical on all five of its clones). `neta_list_adapters` offered all of them, so
  the row cycled Auto -> All -> 16 entries, 11 of them look-alike
  `Local Area Connection* N-<filter>-0000` names; getting back to "Auto" took 10+
  clicks among entries that all look and behave the same, which is exactly the
  reported symptom. Two more defects hid behind the same rows: PICKing a clone of an
  idle lane measured a dead-flat 0.0 B/s while the row looked healthy, and ALL mode
  summed every clone, inflating it ~6x. New `neta_listable()` (line 55) is
  `neta_usable()` && `!FilterInterface`, now used by the ALL sum (line 187), by PICK
  resolution (line 203, so an old config pinned to a clone falls back to AUTO instead
  of showing zeros) and by `neta_list_adapters` (line 263). After the fix the list
  holds real adapters only: 3 clicks from the first pick back to Auto, and an ALL
  download peak matches AUTO within noise (4 054 253 vs 4 057 115 B/s = ratio 1.00,
  where the pre-fix sum was ~6x). A direct `neta_read(NETA_MODE_ALL)` harness backed
  that up with a stable pinned luid, `used_count=4` and monotonically rising deltas
  (~412-512 kB/s) during a download; the pill numbers were unaffected. Pinning a
  genuinely idle lane (`Local Area Connection* 8`) still reads ~160 kbps during a
  40 MB download - that is the lane, not a bug. Note for future measurements:
  `state.json` is only rewritten about once per check interval, so a short sample
  taken right after a mode switch can legitimately read 0.0 (baseline reset) and
  must not be mistaken for an ALL-mode failure.
* The stale `[trace]` instrumentation and the unused `syncio` import flagged
  earlier (part of C-1) are now cleaned up: no `[trace]` output remains in the
  sources, and `std/syncio` is imported because `resources.atomicWriteFile` and
  `saveWindowPos` / `loadWindowPos` really do use `writeFile` / `readFile` /
  `flushFile`.
* Shipped `sqlite3_64.dll` was SQLite 3.31.1 from January 2020 - six years behind.
  Nothing in NetEye triggered the corruption bugs fixed since (savepoint rollback
  with `temp_store=MEMORY` 3.37.2, custom page cache 3.39.4, `ALTER TABLE DROP
  COLUMN` 3.35.5), and the one that does matter at scale - the WAL-reset
  corruption bug, present in every release from 3.7.0 through 3.51.2 - needs two
  or more connections on the same WAL database, while NetEye runs a single
  FULLMUTEX connection. So: worth fixing, not an emergency. UPGRADED 2026-12-08
  to 3.55.0 (2026-12-07) anyway, because the swap is ABI-compatible (the bindings
  use ~20 ancient, still-exported symbols) and the old build simply predates all
  of it. Build provenance: official `sqlite-amalgamation-3550000.zip`, size
  3076745, SHA3-256 `d1ae05ff834bde94ce8d795034d3727ea12fae09711b96703539ba580b824214`
  (verified), compiled with MinGW-w64 `-O2 -shared -D_WIN32_WINNT=0x0601
  -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_COLUMN_METADATA` (THREADSAFE=1 keeps
  `SQLITE_OPEN_FULLMUTEX` meaningful; 0x0601 enables the SRW-lock mutex fast
  path), version resource stamped so the file properties name 3.55.0, installed
  as `sqlite3_64.dll` (same name, so `csqlite.nim` and `NetEye.iss` are
  untouched). The old DLL is kept as `sqlite3_64-3.31.1.dll.bak` in the project
  (not installed) for rollback, and `build_sqlite_dll.bat` now reproduces exactly
  this build - same flags, same stamped resource - so the next refresh is two
  commands plus the checks below.
  Verification: the app opened, ran and quit on the new library - 281 event rows,
  `PRAGMA quick_check(10)` and `PRAGMA integrity_check(10)` both "ok" before and
  after a live run, `journal_mode` still `wal`, state counters moved correctly
  (all/today online +10.684 s, offline +0.000), restart resumed from the
  persisted total (747293.769 -> 747293.787), graceful exit left no `-wal`/`-shm`
  and no temp file, no crash. The DLL finally shipped was rebuilt by that script
  and re-verified end to end (8 s run, totals.all.online +5.332 s, graceful exit,
  no -wal/-shm, integrity_check ok, 283 rows); quick_check/integrity_check had
  already returned ok on the hand-built DLL and on the unmodified database.
  Rule going forward: refresh this DLL together with the pinned OpenSSL DLLs, and
  never open a second connection to the live database while the app runs (that is
  what would re-introduce the WAL-reset exposure).

---

## Verified sound (checked and OK; listed so scope is clear)

* SQL is always value-interpolated, never string-built with raw input
  (`storage.nim`); busy-timeout (2 s) + bounded retry, WAL, FULLMUTEX.
* Storage error path is lock-guarded; GUI failure badge can't deadlock the
  storage threads; callback invoked outside the lock.
* Thread topology (engine / speed-test worker / GUI): state published via
  `e.lock`, GUI reads via snapshot/lock; speed-test completion is detected by
  a monotonically increasing `gen`, not by a racy running-flag edge.
* Traffic counter deltas handle counter resets/wraps; no divide-by-zero
  (`traffic.nim`).
* UTF-8/UTF-16 conversion handles surrogate pairs; SSID WLAN data is clamped
  to 32 bytes and decoded lossily; WLAN struct offsets match the
  `WLAN_CONNECTION_ATTRIBUTES` layout.
* Registry writes only to `HKCU\...\Run`, value validated against the real exe
  path (`isAutostartOn`), no elevation requested (`PrivilegesRequired=lowest`).
* Window-position file is validated against the virtual screen bounds before
  use; no out-of-screen restore.
* GDI/GDI+ object lifetimes on the paint path are balanced (bitmaps, brushes,
  fonts, region, GDI+ token).
* `file is valid UTF-8` â€” the odd glyphs seen in the console are cp437
  display artifacts, not corrupt source.
* HTTPS default `verifyMode` is `CVerifyPeer` (checked in the installed
  `nim-2.4.2` `httpclient.nim`) â€” certificate verification is on. The problem
  is the library underneath it (C-2), not disabled verification.

---

## Caveats

* Static review only; the deleted test harness is not resurrected here.
* Deleted `PLAN.md` and `tests/` are backed up at
  `C:\Users\Administrator\AppData\Local\hermes\cache\scratch\neteye-backup-20261207\tests-and-plan.zip`.
* Backup of this file was not taken; it is a new document.
