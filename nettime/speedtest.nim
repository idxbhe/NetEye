# speedtest.nim - active speed test ke Cloudflare (latency + download + upload).
#
# Berbeda dari versi lama, modul ini:
#   * mengukur latency (TCP connect, beberapa sampel) + jitter,
#   * streaming download supaya progres bisa ditampilkan,
#   * melaporkan byte & durasi tiap fase,
#   * bisa dibatalkan lewat flag di TestState,
#   * memperbarui TestState secara aman lintas-thread lewat Lock milik Engine.
import std/httpclient
import std/net
import std/locks
import std/times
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

  ## Raised from the httpclient progress callback to abort a transfer when the
  ## user cancels or the download time budget expires.
  SpeedTestAbort = object of CatchableError

  SpeedTestResult* = object
    ts*: int64
    pingMs*, jitterMs*: float64
    downBps*, upBps*: float64
    downBytes*, upBytes*: uint64
    downSec*, upSec*: float64
    pingOk*, downOk*, upOk*: bool
    errPing*, errDown*, errUp*: int
    ok*: bool

proc acquireCtx(ctx: TestContext) = acquire(ctx.lock[])
proc releaseCtx(ctx: TestContext) = release(ctx.lock[])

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

proc measurePing(ctx: TestContext, timeoutMs: int): tuple[ok: bool, avg, jitter: float64] =
  var samples: seq[float64] = @[]
  for i in 0 ..< PingCount:
    if ctx.isCancelled(): break
    let t0 = epochTime()
    var sock = newSocket()
    try:
      sock.connect(PingHost, PingPort, timeoutMs)
      samples.add((epochTime() - t0) * 1000.0)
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
                   downloadBytes, uploadBytes: int): SpeedTestResult =
  ## Jalankan seluruh rangkaian tes di thread pemanggil. Progres dan hasil
  ## antara ditulis ke ctx.state setelah mengambil ctx.lock.
  result = SpeedTestResult(ts: int64(epochTime()))

  ctx.acquireCtx()
  # state reset (lock dipegang selama inisialisasi)
  let st = ctx.state
  st.running = true
  st.cancel = false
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
  let ping = ctx.measurePing(max(1000, min(timeoutSec, 5) * 1000))
  result.pingOk = ping.ok
  result.pingMs = ping.avg
  result.jitterMs = ping.jitter
  if not ping.ok:
    result.errPing = 1

  # ---- 2. download (bounded by TIME, cancellable mid-transfer) ------------
  # std/httpclient buffers the entire response inside request(), so reading
  # bodyStream afterwards can never report progress or react to CANCEL while
  # a slow server is still sending. Instead we drive the transfer from the
  # onProgressChanged callback (fired as bytes arrive) and:
  #   * publish real progress,
  #   * raise SpeedTestAbort to stop immediately on CANCEL or when the time
  #     budget is reached. Throwing unwinds request() into our catch below.
  # Measuring bytes over a fixed window is both bounded and representative
  # of link speed even when the connection is slow (no 45 s hang).
  if ctx.isCancelled(): return
  ctx.setPhase(tpDownload, 0.0)
  block download:
    let expected = downloadBytes.float64
    let budget = min(DownloadBudgetSec, timeoutSec.float64)
    var received: int64 = 0
    var firstByte = 0.0
    var client: HttpClient = nil
    defer:
      if client != nil: client.close()
    try:
      # Short per-recv timeout keeps CANCEL responsive if bytes stop arriving
      # entirely; without it a stalled socket could block for `timeoutSec`.
      client = newHttpClient(timeout = max(2000, min(timeoutSec, 5) * 1000))
      client.onProgressChanged = proc(total, progress, speed: BiggestInt) =
        received = progress
        if firstByte == 0.0: firstByte = epochTime()
        let frac = (if expected > 0.0:
                      max(0.0, min(1.0, progress.float64 / expected))
                    else: 0.0)
        ctx.setPhase(tpDownload, frac)
        if ctx.isCancelled() or (epochTime() - firstByte) >= budget:
          raise newException(SpeedTestAbort, "abort")
      discard client.request(DownUrl & $downloadBytes)
    except SpeedTestAbort:
      discard  # cancelled or time budget reached: keep the bytes we got
    except CatchableError:
      result.errDown = 1
    let elapsed = (if firstByte > 0.0: epochTime() - firstByte else: 0.0)
    if elapsed > 0.0 and received > 0:
      result.downOk = true
      result.downBytes = uint64(received)
      result.downSec = elapsed
      result.downBps = received.float64 * 8.0 / elapsed

  # ---- 3. upload (chunked POSTs: bounded, cancellable) --------------------
  # httpclient's progress callback only fires while RECEIVING, so a single
  # blocking post() of the whole payload can never react to CANCEL (and its
  # socket send has no timeout - the old "cannot cancel during upload" and
  # "app hangs on exit" bugs). Instead the payload is sent as several smaller
  # POSTs; between chunks we check cancel + a time budget, and the response
  # read of each chunk still goes through onProgressChanged for live progress.
  if ctx.isCancelled(): return
  ctx.setPhase(tpUpload, 0.0)
  block upload:
    let uploadLen = min(uploadBytes, 25 * 1024 * 1024)
    let budget = min(UploadBudgetSec, timeoutSec.float64)
    let chunkSize = min(UploadChunk, uploadLen)
    if chunkSize <= 0: break upload
    let payload = 'x'.repeat(chunkSize)
    var sent: int64 = 0
    var t0 = 0.0
    var client: HttpClient = nil
    defer:
      if client != nil: client.close()
    try:
      client = newHttpClient(timeout = max(2000, min(timeoutSec, 5) * 1000))
      t0 = epochTime()
      while sent < uploadLen:
        if ctx.isCancelled(): break
        if sent > 0 and (epochTime() - t0) >= budget:
          break
        client.onProgressChanged = proc(total, progress, speed: BiggestInt) =
          # Fired while reading each chunk's small response; use it to abort
          # mid-chunk on cancel.
          if ctx.isCancelled():
            raise newException(SpeedTestAbort, "abort")
        let remaining = uploadLen - int(sent)
        let n = min(chunkSize, remaining)
        discard client.post(UpUrl, body = payload[0 ..< n])
        sent += n
        let frac = (if uploadLen > 0:
                      max(0.0, min(1.0, sent.float64 / uploadLen.float64))
                    else: 0.0)
        ctx.setPhase(tpUpload, frac)
      let elapsed = (if sent > 0: epochTime() - t0 else: 0.0)
      if elapsed > 0.0 and sent > 0:
        result.upOk = true
        result.upBytes = uint64(sent)
        result.upSec = elapsed
        result.upBps = sent.float64 * 8.0 / elapsed
    except SpeedTestAbort:
      # Cancelled mid-chunk: keep what already completed, measured from t0.
      if sent > 0 and t0 > 0.0:
        let elapsed = epochTime() - t0
        if elapsed > 0.0:
          result.upOk = true
          result.upBytes = uint64(sent)
          result.upSec = elapsed
          result.upBps = sent.float64 * 8.0 / elapsed
    except CatchableError:
      if sent > 0 and t0 > 0.0:
        # Network died partway: report the partial upload, not a clean fail.
        let elapsed = epochTime() - t0
        if elapsed > 0.0:
          result.upOk = true
          result.upBytes = uint64(sent)
          result.upSec = elapsed
          result.upBps = sent.float64 * 8.0 / elapsed
      else:
        result.errUp = 1

  result.ok = result.downOk and result.upOk
