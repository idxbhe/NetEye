# speedtest.nim - active speed test ke Cloudflare (latency + download + upload).
#
# Berbeda dari versi lama, modul ini:
#   * mengukur latency (TCP connect, beberapa sampel) + jitter,
#   * streaming download tanpa callback (baca socket langsung, lihat catatan
#     di fase download) supaya progres & CANCEL bisa ditangani per-baca,
#   * melaporkan byte & durasi tiap fase,
#   * bisa dibatalkan lewat flag di TestState,
#   * memperbarui TestState secara aman lintas-thread lewat Lock milik Engine.
import std/httpclient
import std/net
import std/locks
import std/times
import std/monotimes
import std/strutils

const
  DownUrl  = "https://speed.cloudflare.com/__down?bytes="
  UpUrl    = "https://speed.cloudflare.com/__up"
  PingHost = "speed.cloudflare.com"
  PingPort = Port(443)
  PingCount = 3
  DownloadBudgetSec = 10.0   # cap the download phase even on a slow link
  UploadBudgetSec = 10.0     # same for upload: bounded and cancellable
  UploadChunk = 256 * 1024   # per-request chunk so CANCEL can act between sends
  DownReadSize = 16 * 1024   # bytes per socket read while streaming download
  DownReadTimeoutMs = 750    # soft per-read timeout: bounds CANCEL latency

type
  TestPhase* = enum
    tpIdle, tpPing, tpDownload, tpUpload, tpFinished

  ## State bersama antara thread engine (penulis) dan GUI (pembaca).
  ## Hanya berisi tipe primitif; seluruh akses dilindungi oleh Engine.lock.
  TestState* = object
    running*: bool
    cancel*: bool
    phase*: TestPhase
    phaseProgress*: float64      # 0..1 untuk fase berjalan
    pingMs*, jitterMs*: float64
    downBps*, upBps*: float64
    downBytes*, upBytes*: uint64
    downSec*, upSec*: float64
    pingOk*, downOk*, upOk*: bool
    errPing*, errDown*, errUp*: int  # 0 = ok, 1 = gagal
    ts*: int64                       # waktu mulai tes (dipakai GUI saat selesai)
    gen*: uint64                     # nomor urut tes, untuk deteksi selesai di GUI
    ok*: bool                        # ringkasan: download & upload berhasil

  TestContext* = object
    state*: ptr TestState
    lock*: ptr Lock

  SpeedTestResult* = object
    ts*: int64
    pingMs*, jitterMs*: float64
    downBps*, upBps*: float64
    downBytes*, upBytes*: uint64
    downSec*, upSec*: float64
    pingOk*, downOk*, upOk*: bool
    errPing*, errDown*, errUp*: int
    ok*: bool

  ReadStatus = enum
    rsData, rsTimeout, rsEof, rsError

proc acquireCtx(ctx: TestContext) = acquire(ctx.lock[])
proc releaseCtx(ctx: TestContext) = release(ctx.lock[])

proc secondsSince(now, then: MonoTime): float64 =
  ## Sub-second interval in seconds. `epochTime()` alone is too coarse here:
  ## on Windows it is fed by getSystemTimeAsFileTime (~15 ms ticks), which
  ## reports 0 s for short transfers.
  (now - then).inNanoseconds.float64 / 1e9

proc setPhase*(ctx: TestContext, phase: TestPhase, frac = 0.0) =
  ctx.acquireCtx()
  defer: ctx.releaseCtx()
  ctx.state.phase = phase
  ctx.state.phaseProgress = max(0.0, min(1.0, frac))

proc isCancelled*(ctx: TestContext): bool =
  ctx.acquireCtx()
  defer: ctx.releaseCtx()
  ctx.state.cancel

proc publishPing(ctx: TestContext, avg, jitter: float64, ok: bool) =
  ## Make latency visible to the GUI the moment the ping phase finishes,
  ## instead of waiting until the whole test (download + upload) ends.
  ctx.acquireCtx()
  ctx.state.pingMs = avg
  ctx.state.jitterMs = jitter
  ctx.state.pingOk = ok
  ctx.releaseCtx()

proc readSome(sock: Socket, n: int, timeoutMs: int):
              tuple[status: ReadStatus, data: string] =
  ## One bounded socket read. A timeout is reported as a status instead of
  ## an exception so the caller can re-check CANCEL/budget and retry.
  try:
    let d = sock.recv(n, timeoutMs)
    if d.len == 0: (rsEof, "") else: (rsData, d)
  except TimeoutError:
    (rsTimeout, "")
  except CatchableError:
    (rsError, "")

proc readLineSoft(sock: Socket, timeoutMs: int):
                  tuple[status: ReadStatus, line: string] =
  ## Same as readSome, for CRLF-terminated protocol lines (chunk headers).
  try:
    let l = sock.recvLine(timeoutMs)
    if l.len == 0: (rsEof, "") else: (rsData, l)
  except TimeoutError:
    (rsTimeout, "")
  except CatchableError:
    (rsError, "")

proc disableBodyReading(client: HttpClient) =
  ## request() must return right after the headers, leaving the body unread on
  ## the socket. std/httpclient keeps that switch in the private field
  ## `getBody` (only its own downloadFile may touch it), so reach it through
  ## fieldPairs: the assignment is type-checked (bool fields only) and simply
  ## degrades to full buffering if the field ever gets renamed.
  for name, value in fieldPairs(client[]):
    when typeof(value) is bool:
      if name == "getBody":
        value = false

proc parseChunkSize(line: string): int64 =
  ## Decodes a chunk-size line (hex, optional ";extensions"). -1 = invalid.
  var i = 0
  var v: int64 = 0
  while i < line.len:
    let c = line[i]
    var digit: int64
    case c
    of '0'..'9': digit = int64(ord(c) - ord('0'))
    of 'a'..'f': digit = int64(ord(c) - ord('a') + 10)
    of 'A'..'F': digit = int64(ord(c) - ord('A') + 10)
    of ' ', '\t', ';': break
    else: return -1
    if v > (high(int64) shr 4): return -1
    v = (v shl 4) or digit
    inc i
  if i == 0: return -1
  v

proc measurePing(ctx: TestContext, timeoutMs: int, host: string,
                 port: Port): tuple[ok: bool, avg, jitter: float64] =
  var samples: seq[float64] = @[]
  for i in 0 ..< PingCount:
    if ctx.isCancelled(): break
    let t0 = getMonoTime()
    var sock = newSocket()
    try:
      sock.connect(host, port, timeoutMs)
      samples.add(secondsSince(getMonoTime(), t0) * 1000.0)
    except CatchableError:
      discard
    finally:
      sock.close()
    ctx.setPhase(tpPing, (i + 1).float64 / PingCount.float64)
    # Show a running average after every probe so the number appears live.
    if samples.len > 0:
      var run = 0.0
      for v in samples: run += v
      publishPing(ctx, run / samples.len.float64, 0.0, true)
  if samples.len == 0:
    publishPing(ctx, 0.0, 0.0, false)
    return (false, 0.0, 0.0)
  var total = 0.0
  var lo = samples[0]
  var hi = samples[0]
  for v in samples:
    total += v
    lo = min(lo, v)
    hi = max(hi, v)
  let avg = total / samples.len.float64
  let jitter = hi - lo
  publishPing(ctx, avg, jitter, true)
  (true, avg, jitter)

proc runSpeedTest*(ctx: TestContext, timeoutSec: int,
                   downloadBytes, uploadBytes: int,
                   pingHost: string = PingHost, pingPort: Port = PingPort,
                   downUrl: string = "", upUrl: string = ""): SpeedTestResult =
  ## Jalankan seluruh rangkaian tes di thread pemanggil. Progres dan hasil
  ## antara ditulis ke ctx.state setelah mengambil ctx.lock.
  ## pingHost/pingPort/downUrl/upUrl hanya untuk pengujian (fake transport);
  ## string kosong berarti endpoint Cloudflare bawaan.
  result = SpeedTestResult(ts: int64(epochTime()))
  let realDownUrl = if downUrl.len > 0: downUrl else: DownUrl & $downloadBytes
  let realUpUrl = if upUrl.len > 0: upUrl else: UpUrl

  ctx.acquireCtx()
  # state reset (lock dipegang selama inisialisasi)
  let st = ctx.state
  st.running = true
  # st.cancel TIDAK direset di sini: pemanggil (engine.runLoop) sudah
  # meresetnya atomik bersama running, supaya cancel yang datang di antara
  # permintaan dan prolog ini tidak hilang.
  st.phase = tpPing
  st.phaseProgress = 0.0
  st.pingMs = 0.0; st.jitterMs = 0.0
  st.downBps = 0.0; st.upBps = 0.0
  st.downBytes = 0; st.upBytes = 0
  st.downSec = 0.0; st.upSec = 0.0
  st.pingOk = false; st.downOk = false; st.upOk = false
  st.errPing = 0; st.errDown = 0; st.errUp = 0
  st.ts = result.ts; st.ok = false
  st.gen.inc
  ctx.releaseCtx()

  defer:
    ctx.acquireCtx()
    st.running = false
    st.phase = tpFinished
    st.phaseProgress = 1.0
    st.pingMs = result.pingMs; st.jitterMs = result.jitterMs
    st.downBps = result.downBps; st.upBps = result.upBps
    st.downBytes = result.downBytes; st.upBytes = result.upBytes
    st.downSec = result.downSec; st.upSec = result.upSec
    st.pingOk = result.pingOk; st.downOk = result.downOk; st.upOk = result.upOk
    st.errPing = result.errPing; st.errDown = result.errDown; st.errUp = result.errUp
    st.ok = result.ok
    ctx.releaseCtx()

  # ---- 1. latency / jitter -------------------------------------------------
  # Bound each probe so an unreachable host cannot stall the whole test for
  # minutes (3 probes x up to 5 s here instead of the OS default ~20 s each).
  let ping = ctx.measurePing(max(1000, min(timeoutSec, 5) * 1000),
                             pingHost, pingPort)
  result.pingOk = ping.ok
  result.pingMs = ping.avg
  result.jitterMs = ping.jitter
  if not ping.ok:
    result.errPing = 1

  # ---- 2. download (bounded by TIME, cancellable mid-transfer) ------------
  # httpclient is asked to NOT read the body (getBody = false): request()
  # returns once the headers are in and leaves the body unread on the socket.
  # We then stream the body ourselves so CANCEL and the time budget act
  # between reads. This also avoids aborting the transfer by raising an
  # exception out of onProgressChanged (which unwinds through httpclient's
  # multisync frames and was the suspected crash site).
  if ctx.isCancelled(): return
  ctx.setPhase(tpDownload, 0.0)
  block download:
    let budget = min(DownloadBudgetSec, timeoutSec.float64)
    let tStart = getMonoTime()
    var received: int64 = 0
    var firstByte = MonoTime()
    var lastUi = MonoTime()
    var readFailed = false
    var client: HttpClient = nil
    defer:
      if client != nil: client.close()
    try:
      # Identity encoding keeps byte counts meaningful and skips gzip work.
      client = newHttpClient(
        timeout = max(2000, min(timeoutSec, 5) * 1000),
        headers = newHttpHeaders({"Accept-Encoding": "identity"}))
      client.disableBodyReading()
      let resp = client.request(realDownUrl)
      if resp.code == Http204:
        break download
      if not resp.code.is2xx:
        readFailed = true
      else:
        let sock = client.getSocket()
        var chunked = false
        var remaining: int64 = -1     # -1 = unknown (read until EOF)
        if resp.headers.getOrDefault("Transfer-Encoding").toLowerAscii()
             .contains("chunked"):
          chunked = true
        else:
          let cl = resp.headers.getOrDefault("Content-Length").strip()
          if cl.len > 0:
            try:
              remaining = parseInt(cl)
            except ValueError:
              readFailed = true
            if remaining < 0: readFailed = true
        var chunkLeft: int64 = 0
        var needCrlf = false          # sits between two chunks on the wire
        while not readFailed:
          if ctx.isCancelled(): break
          if secondsSince(getMonoTime(), tStart) >= budget: break
          if chunked:
            if chunkLeft == 0:
              if needCrlf:
                let sep = readLineSoft(sock, DownReadTimeoutMs)
                case sep.status
                of rsData: needCrlf = false
                of rsTimeout: continue
                of rsEof, rsError:
                  readFailed = true
                  break
              let sizeLine = readLineSoft(sock, DownReadTimeoutMs)
              case sizeLine.status
              of rsTimeout: continue
              of rsEof, rsError:
                readFailed = true
                break
              of rsData:
                chunkLeft = parseChunkSize(sizeLine.line)
                if chunkLeft < 0:
                  readFailed = true
                  break
                if chunkLeft == 0: break   # terminal chunk
            let r = readSome(sock, int(min(DownReadSize.int64, chunkLeft)),
                             DownReadTimeoutMs)
            case r.status
            of rsTimeout: continue
            of rsEof: break
            of rsError:
              readFailed = true
              break
            of rsData:
              received += int64(r.data.len)
              chunkLeft -= int64(r.data.len)
              if chunkLeft == 0: needCrlf = true
          elif remaining >= 0:
            if remaining == 0: break
            let r = readSome(sock, int(min(DownReadSize.int64, remaining)),
                             DownReadTimeoutMs)
            case r.status
            of rsTimeout: continue
            of rsEof: break
            of rsError:
              readFailed = true
              break
            of rsData:
              received += int64(r.data.len)
              remaining -= int64(r.data.len)
          else:
            let r = readSome(sock, DownReadSize, DownReadTimeoutMs)
            case r.status
            of rsTimeout: continue
            of rsEof: break
            of rsError:
              readFailed = true
              break
            of rsData: received += int64(r.data.len)
          let now = getMonoTime()
          if firstByte.ticks == 0: firstByte = now
          # ~5 Hz is plenty for the GUI; per-read locking would be wasteful.
          if lastUi.ticks == 0 or secondsSince(now, lastUi) >= 0.2:
            lastUi = now
            let frac = (if downloadBytes > 0:
                          received.float64 / downloadBytes.float64 else: 0.0)
            ctx.setPhase(tpDownload, frac)
    except CatchableError:
      readFailed = true
    let elapsed = (if firstByte.ticks != 0: secondsSince(getMonoTime(), firstByte)
                   else: 0.0)
    if elapsed > 0.0 and received > 0:
      # Keep whatever arrived (cancel, budget, or a network drop mid-way).
      result.downOk = true
      result.downBytes = uint64(received)
      result.downSec = elapsed
      result.downBps = received.float64 * 8.0 / elapsed
    if readFailed:
      result.errDown = 1

  # ---- 3. upload (__chunked POSTs: bounded, cancellable) --------------------
  # httpclient's progress callback only fires while RECEIVING, so a single
  # blocking post() of the whole payload can never react to CANCEL (and its
  # socket send has no timeout - the old "cannot cancel during upload" and
  # "app hangs on exit" bugs). Instead the payload is sent as several smaller
  # POSTs; between chunks we check cancel + a time budget. No callback and no
  # exception-based abort is used here either.
  if ctx.isCancelled(): return
  ctx.setPhase(tpUpload, 0.0)
  block upload:
    let uploadLen = min(uploadBytes, 25 * 1024 * 1024)
    let budget = min(UploadBudgetSec, timeoutSec.float64)
    let chunkSize = min(UploadChunk, uploadLen)
    if chunkSize <= 0: break upload
    let payload = 'x'.repeat(chunkSize)
    var sent: int64 = 0
    var t0 = MonoTime()
    var client: HttpClient = nil
    defer:
      if client != nil: client.close()
    try:
      client = newHttpClient(timeout = max(2000, min(timeoutSec, 5) * 1000))
      t0 = getMonoTime()
      while sent < uploadLen:
        if ctx.isCancelled(): break
        if sent > 0 and secondsSince(getMonoTime(), t0) >= budget:
          break
        let remaining = uploadLen - int(sent)
        let n = min(chunkSize, remaining)
        discard client.post(realUpUrl, body = payload[0 ..< n])
        sent += n
        let frac = (if uploadLen > 0:
                      max(0.0, min(1.0, sent.float64 / uploadLen.float64))
                    else: 0.0)
        ctx.setPhase(tpUpload, frac)
      let elapsed = (if sent > 0: secondsSince(getMonoTime(), t0) else: 0.0)
      if elapsed > 0.0 and sent > 0:
        result.upOk = true
        result.upBytes = uint64(sent)
        result.upSec = elapsed
        result.upBps = sent.float64 * 8.0 / elapsed
    except CatchableError:
      if sent > 0 and t0.ticks != 0:
        # Network died partway: report the partial upload, not a clean fail.
        let elapsed = secondsSince(getMonoTime(), t0)
        if elapsed > 0.0:
          result.upOk = true
          result.upBytes = uint64(sent)
          result.upSec = elapsed
          result.upBps = sent.float64 * 8.0 / elapsed
      else:
        result.errUp = 1

  result.ok = result.downOk and result.upOk
