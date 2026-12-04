# engine.nim - loop utama: cek koneksi + sampling + speed test + tulis DB.
import std/os
import std/times
import std/locks
import std/json

import config
import connmon
import speedtest
import storage
import traffic
import daytime

type Engine* = object
  cfg*: Config
  store*: Storage
  monitor*: ConnectivityMonitor
  sampler*: TrafficSampler
  # state
  current*: string          # "online" / "offline" / "starting"
  sinceTs*: float64
  consecOk*: int
  consecFail*: int
  lastSpeedtestTs*: float64
  sampleBuf*: seq[tuple[down, up: float64]]
  stopFlag*: bool
  lock*: Lock
  cfgLock*: Lock                # guards cfg (GUI mutates on settings toggles)
  # Persistence for the settings toggles is injected by the host (main wires
  # it to saveConfig(configPath())). Default is a no-op so the engine never
  # touches disk on its own - and tests stay hermetic.
  cfgSaver*: proc(cfg: Config) {.gcsafe.}
  # live values for dashboard
  latencyMs*: float64
  downBps*: float64
  upBps*: float64
  lastTest*: tuple[ok: bool, ts: int64, downBps, upBps: float64]  # compat lama
  lastDetail*: SpeedTestResult        # hasil lengkap tes terakhir
  testState*: TestState               # progres + hasil, dipakai GUI
  testRequest*: bool                  # GUI menyetel ini untuk memulai tes
  testStart*: bool                    # engine -> worker: jalankan tes
  testResult*: SpeedTestResult        # hasil dari worker thread
  testResultReady*: bool              # worker -> engine: ada hasil baru
  testThread*: Thread[ptr Engine]     # thread khusus speed test
  testThreadStarted*: bool
  engineThread*: Thread[ptr Engine]   # loop monitor (di-join saat shutdown)
  engineThreadStarted*: bool
  statePath*: string
  sessionClosed: bool             # final session already persisted at shutdown
  lowPower*: bool          # true saat GUI minimize ke tray: hemat CPU/disk
  # internet usage (byte totals, authoritative for the current local day)
  usageDayTs*: int64
  usageInToday*, usageOutToday*: uint64

proc initEngine*(cfg: Config, dbPath, statePath: string): Engine =
  result.cfg = cfg
  result.store = initStorage(dbPath, cfg.retentionDays)
  result.monitor = initConnectivityMonitor(cfg.hosts, cfg.tcpTimeoutS.int)
  result.sampler = initTrafficSampler(cfg.adapterName)
  result.current = "starting"
  result.sinceTs = epochTime()
  result.consecOk = 0
  result.consecFail = 0
  result.lastSpeedtestTs = 0.0
  result.sampleBuf = @[]
  result.stopFlag = false
  result.latencyMs = 0.0
  result.downBps = 0.0
  result.upBps = 0.0
  result.lastDetail = result.store.getLastSpeedTestDetail()
  result.lastTest = (result.lastDetail.ok, result.lastDetail.ts,
                     result.lastDetail.downBps, result.lastDetail.upBps)
  result.testState = TestState(phase: tpIdle)
  result.testRequest = false
  result.testStart = false
  result.testResultReady = false
  result.testThreadStarted = false
  result.engineThreadStarted = false
  result.statePath = statePath
  result.sessionClosed = false
  result.lowPower = false
  result.usageDayTs = localDayStart(epochTime())
  let u0 = result.store.getUsageDay(result.usageDayTs)
  result.usageInToday = u0.inBytes
  result.usageOutToday = u0.outBytes
  initLock(result.lock)
  initLock(result.cfgLock)
  # Default: no persistence. The host (main) injects the real saver via
  # setCfgSaver so the engine never touches disk unless wired up.
  result.cfgSaver = proc(cfg: Config) {.gcsafe.} = discard

proc snapshotCfg*(e: var Engine): Config =
  ## Copy cfg under cfgLock so one thread can read a consistent snapshot while
  ## the other mutates it (GUI settings toggles run on the GUI thread).
  withLock(e.cfgLock):
    result = e.cfg

## Inject the persistence callback for settings toggles. The host wires this
## to saveConfig(configPath()); tests leave it at the no-op default so they
## never touch disk.
proc setCfgSaver*(e: var Engine, saver: proc(cfg: Config) {.gcsafe.}) =
  withLock(e.cfgLock):
    e.cfgSaver = saver

## Concrete setters for the only cfg fields the GUI mutates at runtime. Each
## writes under cfgLock and persists via the injected cfgSaver, returning the
## new value. The engine loop reads disjoint cfg fields, so these guards keep
## every cfg access on one side of the lock without generic closures.
proc setShowSpeedPill*(e: var Engine, v: bool): bool =
  withLock(e.cfgLock):
    e.cfg.showSpeedPill = v
    e.cfgSaver(e.cfg)
    result = e.cfg.showSpeedPill

proc cycleSpeedPillUnit*(e: var Engine): int =
  withLock(e.cfgLock):
    e.cfg.speedPillUnit = (e.cfg.speedPillUnit + 1) mod 3
    e.cfgSaver(e.cfg)
    result = e.cfg.speedPillUnit

proc cycleDashboardUnit*(e: var Engine): int =
  withLock(e.cfgLock):
    e.cfg.dashboardSpeedUnit = (e.cfg.dashboardSpeedUnit + 1) mod 3
    e.cfgSaver(e.cfg)
    result = e.cfg.dashboardSpeedUnit

proc cycleTestUnit*(e: var Engine): int =
  withLock(e.cfgLock):
    e.cfg.speedTestUnit = (e.cfg.speedTestUnit + 1) mod 3
    e.cfgSaver(e.cfg)
    result = e.cfg.speedTestUnit

proc setStopFlag*(e: var Engine) =
  withLock(e.lock):
    e.stopFlag = true

proc isStopped*(e: var Engine): bool =
  withLock(e.lock):
    result = e.stopFlag

proc setLowPower*(e: var Engine, v: bool) =
  withLock(e.lock):
    e.lowPower = v

proc getLowPower*(e: var Engine): bool =
  withLock(e.lock):
    result = e.lowPower

type LiveSnapshot* = object
  current*: string
  sinceTs*: float64
  latencyMs*: float64
  downBps*, upBps*: float64
  lastTest*: tuple[ok: bool, ts: int64, downBps, upBps: float64]
  lastDetail*: SpeedTestResult
  usageDayTs*: int64
  usageInToday*, usageOutToday*: uint64

proc snapshotLive*(e: var Engine): LiveSnapshot =
  ## One consistent copy of the dashboard live fields. Engine thread writes
  ## these (runLoop/sampleTraffic/persistSpeedTest) while the GUI thread reads
  ## them; taking them together under the lock prevents torn reads.
  withLock(e.lock):
    result.current = e.current
    result.sinceTs = e.sinceTs
    result.latencyMs = e.latencyMs
    result.downBps = e.downBps
    result.upBps = e.upBps
    result.lastTest = e.lastTest
    result.lastDetail = e.lastDetail
    result.usageDayTs = e.usageDayTs
    result.usageInToday = e.usageInToday
    result.usageOutToday = e.usageOutToday

proc transitionU(e: var Engine, newState, reason: string) =
  ## transition without taking the lock - only call while holding e.lock.
  ## Publish the completed event and the new live session as one operation.
  if e.sessionClosed: return
  let now = epochTime()
  let dur = now - e.sinceTs
  if e.current != "starting" and e.current != newState:
    e.store.addEvent(int64(now), newState, e.current, dur, reason)
  e.current = newState
  e.sinceTs = now

proc transition(e: var Engine, newState, reason: string) =
  withLock(e.lock):
    e.transitionU(newState, reason)

proc flushUsageU(e: var Engine) =
  ## flushUsage without taking the lock - only call while holding e.lock.
  if e.store.db == nil: return
  e.store.setUsageDay(e.usageDayTs, e.usageInToday, e.usageOutToday)

proc flushUsage*(e: var Engine) =
  withLock(e.lock):
    e.flushUsageU()

proc rollUsageDayU(e: var Engine) =
  ## rollUsageDay without taking the lock - only call while holding e.lock.
  ## At local midnight, persist the finished day and start a fresh bucket.
  let d = localDayStart(epochTime())
  if d != e.usageDayTs:
    e.flushUsageU()
    e.usageDayTs = d
    e.usageInToday = 0
    e.usageOutToday = 0

proc rollUsageDay*(e: var Engine) =
  ## Usage counters and the day stamp are guarded by e.lock.
  withLock(e.lock):
    e.rollUsageDayU()

proc flushSamplesU(e: var Engine) =
  ## flushSamples without taking the lock - only call while holding e.lock.
  if e.sampleBuf.len == 0: return
  var dsum, usum = 0.0
  for s in e.sampleBuf:
    dsum += s.down
    usum += s.up
  let n = e.sampleBuf.len.float64
  e.store.addSpeed(int64(epochTime()), "traffic",
                   dsum / n, usum / n)
  e.sampleBuf = @[]
  # Persist the current day's byte totals on the same cadence.
  e.flushUsageU()

proc flushSamples*(e: var Engine) =
  withLock(e.lock):
    e.flushSamplesU()

proc uptimeTotals*(e: var Engine, tsMin: int64 = -1, tsMax: int64 = -1,
                   now: float64 = epochTime()): tuple[online, offline: float64] =
  ## Completed history plus the unpersisted part of the current session.
  ## Keep the DB query and live-state read atomic with transition publication.
  withLock(e.lock):
    result = e.store.stateTotals(tsMin, tsMax)
    if e.sessionClosed: return
    let start = if tsMin >= 0: max(e.sinceTs, tsMin.float64) else: e.sinceTs
    let finish = if tsMax >= 0: min(now, tsMax.float64) else: now
    let duration = max(0.0, finish - start)
    if e.current == "online":
      result.online += duration
    elif e.current == "offline":
      result.offline += duration

proc uptimePerHour*(e: var Engine, dayTs: int64, now: float64 = epochTime()):
    array[24, tuple[online, offline: float64]] =
  ## Use the same live-session rules as uptimeTotals(), bucketed by hour.
  withLock(e.lock):
    result = e.store.statePerHour(dayTs)
    if e.sessionClosed: return
    for hour in 0 ..< 24:
      let hourStart = (dayTs + hour.int64 * 3600).float64
      let duration = max(0.0, min(now, hourStart + 3600.0) - max(e.sinceTs, hourStart))
      if e.current == "online":
        result[hour].online += duration
      elif e.current == "offline":
        result[hour].offline += duration

proc writeStateJson*(e: var Engine) =
  # Also persist the running daily byte totals here. This runs every loop
  # (throttled in low-power mode), so usage survives an unexpected exit with
  # at most one loop of data lost, independent of the bps-sample flush cadence.
  e.flushUsage()
  let now = epochTime()
  let allT = e.uptimeTotals(now = now)
  let dayStart = localDayStart(now)
  let todayT = e.uptimeTotals(dayStart, -1, now)
  let last7 = int64(now) - 7 * 86400
  let weekT = e.uptimeTotals(last7, -1, now)
  let node = %*{
    "status": e.current,
    "since_ts": e.sinceTs,
    "since": $fromUnix(int64(e.sinceTs)).local(),
    "current_session_sec": now - e.sinceTs,
    "down_bps": e.downBps,
    "up_bps": e.upBps,
    "latency_ms": e.latencyMs,
    "last_test": (if e.lastTest.ok:
      %*{"ts": e.lastDetail.ts, "down_bps": e.lastDetail.downBps,
         "up_bps": e.lastDetail.upBps, "ping_ms": e.lastDetail.pingMs,
         "jitter_ms": e.lastDetail.jitterMs,
         "down_bytes": e.lastDetail.downBytes, "up_bytes": e.lastDetail.upBytes,
         "down_sec": e.lastDetail.downSec, "up_sec": e.lastDetail.upSec}
    else: newJNull()),
    "totals": %*{
      "all": %*{"online": allT.online, "offline": allT.offline},
      "today": %*{"online": todayT.online, "offline": todayT.offline},
      "last7": %*{"online": weekT.online, "offline": weekT.offline},
    },
    "updated": $(fromUnix(int64(now)).local()),
  }
  try:
    writeFile(e.statePath, node.pretty(1))
  except CatchableError:
    discard

proc sampleTraffic(e: var Engine, cfg: Config) =
  let (ok, down, up, dIn, dOut) = e.sampler.sample()
  if ok:
    withLock(e.lock):
      rollUsageDayU(e)
      e.usageInToday += dIn
      e.usageOutToday += dOut
      e.downBps = down
      e.upBps = up
      if e.current == "online":
        e.sampleBuf.add((down, up))
        if e.sampleBuf.len >= cfg.trafficFlushSamples:
          e.flushSamplesU()

proc speedTestWorker(e: ptr Engine) {.thread.} =
  ## Thread khusus speed test. Dengan tes berjalan di sini, loop engine tetap
  ## menyampling trafik & menulis state JSON, sehingga indikator kecepatan di
  ## taskbar tidak berhenti selama pengukuran berlangsung.
  while true:
    var doTest = false
    var cfg: Config
    cfg = e[].snapshotCfg()   # cfg is GUI-mutable, read under cfgLock
    withLock(e[].lock):
      if e[].stopFlag: break
      if e[].testStart:
        e[].testStart = false
        e[].testState.running = true   # tampil langsung di GUI
        doTest = true
    if doTest:
      var ctx = TestContext(state: addr e[].testState, lock: addr e[].lock)
      let r = runSpeedTest(ctx, cfg.speedtestTimeoutS.int,
                           cfg.speedtestDownloadBytes.int,
                           cfg.speedtestUploadBytes.int)
      withLock(e[].lock):
        e[].testResult = r
        e[].testResultReady = true
    # Idle poll: 100 ms keeps test start latency imperceptible while avoiding
    # a busy 30 ms lock ping-pong with the engine and GUI threads.
    sleep(100)

proc startSpeedTestThread*(e: ptr Engine) =
  ## Dipanggil sekali dari main sebelum engine thread dimulai.
  if not e[].cfg.speedtestEnabled: return
  createThread(e[].testThread, speedTestWorker, e)
  e[].testThreadStarted = true

proc persistSpeedTest(e: var Engine, r: SpeedTestResult) =
  ## Tulis hasil ke DB dari thread engine (pemilik store), bukan dari worker.
  e.store.addSpeedTest(r)
  # Baris lama tetap ditulis agar lastSpeedTest()/pembaca lama tidak putus.
  e.store.addSpeed(r.ts, "down_test", r.downBps, r.upBps, "manual")
  # lastDetail/lastTest dibaca GUI via snapshotLive (di bawah lock).
  withLock(e.lock):
    e.lastDetail = r
    e.lastTest = (r.ok, r.ts, r.downBps, r.upBps)
    e.lastSpeedtestTs = epochTime()
  e.writeStateJson()

proc runLoop*(e: var Engine) =
  var loopCount = 0
  while not e.isStopped():
    # Ambil hasil tes yang sudah selesai dari worker thread lalu simpan.
    var finished: SpeedTestResult
    var hasResult = false
    withLock(e.lock):
      if e.testResultReady:
        finished = e.testResult
        e.testResultReady = false
        hasResult = true
    if hasResult:
      e.persistSpeedTest(finished)

    # Speed test sepenuhnya di-trigger user. Cek permintaan lebih dulu agar
    # responsnya cepat (maks 100 ms dari klik). Tes dijalankan worker thread,
    # jadi loop ini tetap bebas menyampling trafik (indikator tetap hidup).
    withLock(e.lock):
      if e.testRequest and not e.testState.running:
        e.testRequest = false
        e.testStart = true

    # cfg snapshot once per iteration: the GUI thread mutates cfg under
    # cfgLock, so never read e.cfg fields directly from this thread.
    let cfg = e.snapshotCfg()

    # 1. cek konektivitas
    let (online, lat) = e.monitor.checkOnce()
    withLock(e.lock):
      e.latencyMs = lat
      if online:
        e.consecOk.inc
        e.consecFail = 0
        if e.current != "online":
          e.transitionU("online", "terhubung")
      else:
        e.consecFail.inc
        e.consecOk = 0
        if e.current != "offline" and
           e.consecFail >= cfg.offlineConfirmCycles:
          e.transitionU("offline", "timeout/mati")

    # 4. tulis state JSON (jarang saat di tray untuk hemat disk I/O)
    loopCount.inc
    if not e.getLowPower() or loopCount mod 10 == 0:
      e.writeStateJson()

    # 5. tidur sambil sampling trafik pasif pada intervalnya sendiri.
    #    Saat di-tray pengecekan konektivitas diperbesar agar ringan, tetapi
    #    sampling trafik tetap 1 detik supaya pill taskbar tetap hidup
    #    (sampleTraffic cuma membaca counter adapter - sangat murah).
    let lowPower = e.getLowPower()
    let checkS = if lowPower: 30'i64
                 else: (if online: cfg.checkIntervalOnlineS
                        else: cfg.checkIntervalOfflineS)
    let sampleEveryMs = if lowPower: 1000
                        else: max(200, int(cfg.trafficSampleIntervalS * 1000))
    let sleepMs = int(checkS * 1000)
    var sinceSampleMs = 0
    var requestedTest = false
    for _ in 0 ..< sleepMs div 100:
      if e.isStopped(): break
      withLock(e.lock):
        # Jangan hapus flag di sini: biarkan loop atas yang mengonsumsi dan
        # menjalankan tes. Menghapusnya di sini membuat permintaan hilang.
        if e.testRequest and not e.testState.running:
          requestedTest = true
      if requestedTest: break
      sleep(100)
      sinceSampleMs += 100
      if sinceSampleMs >= sampleEveryMs:
        sinceSampleMs = 0
        e.sampleTraffic(cfg)
    if requestedTest:
      continue

proc stopEngine*(e: var Engine) =
  withLock(e.lock):
    if e.sessionClosed: return
    # Batalkan tes yang sedang berjalan dan hentikan worker thread.
    e.testState.cancel = true
    e.stopFlag = true
  if e.testThreadStarted:
    joinThread(e.testThread)
    e.testThreadStarted = false
  # Stop and fully join the monitor loop BEFORE flushing/finalizing, so no
  # runLoop sample/transition can race the flush or the shutdown event.
  if e.engineThreadStarted:
    joinThread(e.engineThread)
    e.engineThreadStarted = false
  e.flushSamples()
  e.flushUsage()
  # Publish the final event and closure flag atomically to uptime readers.
  # Worker joins and JSON output stay outside the lock to avoid nested locks.
  withLock(e.lock):
    if not e.sessionClosed:
      if e.current != "starting":
        let now = epochTime()
        e.store.addEvent(int64(now), e.current, e.current,
                         now - e.sinceTs, "shutdown")
      e.sessionClosed = true
  e.writeStateJson()
