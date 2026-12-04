# Pause a real transition after SQLite INSERT, before the live state changes.
# The wrapper only adds a scheduling gate; persistence uses the actual storage.
import std/[locks, os, times, unittest]
import ../nettime/storage

type TransitionGate = object
  lock: Lock
  changed: Cond
  persisted, releaseWriter, readerStarted, readerDone: bool

var transitionGate: ptr TransitionGate

proc addEvent(s: Storage, ts: int64, state, prevState: string,
              durationSec: float64, reason: string = "") =
  storage.addEvent(s, ts, state, prevState, durationSec, reason)
  if transitionGate != nil:
    withLock(transitionGate[].lock):
      transitionGate[].persisted = true
      broadcast(transitionGate[].changed)
      while not transitionGate[].releaseWriter:
        wait(transitionGate[].changed, transitionGate[].lock)

include ../nettime/engine

type ReaderArgs = object
  engine: ptr Engine
  gate: ptr TransitionGate
  now: float64
  hourly: bool
  online, offline: float64

proc transitionThread(e: ptr Engine) {.thread.} =
  {.cast(gcsafe).}:
    e[].transition("offline", "test transition")

proc shutdownThread(e: ptr Engine) {.thread.} =
  {.cast(gcsafe).}:
    e[].stopEngine()

proc snapshotThread(args: ptr ReaderArgs) {.thread.} =
  {.cast(gcsafe).}:
    withLock(args[].gate[].lock):
      args[].gate[].readerStarted = true
      broadcast(args[].gate[].changed)
    if args[].hourly:
      let buckets = args[].engine[].uptimePerHour(localDayStart(args[].now), args[].now)
      for bucket in buckets:
        args[].online += bucket.online
        args[].offline += bucket.offline
    else:
      let totals = args[].engine[].uptimeTotals(now = args[].now)
      args[].online = totals.online
      args[].offline = totals.offline
    withLock(args[].gate[].lock):
      args[].gate[].readerDone = true
      broadcast(args[].gate[].changed)

proc checkPausedTransition(hourly: bool, shutdown: bool = false):
    tuple[blocked: bool, durationError: float64] =
  var cfg = defaultConfig()
  cfg.retentionDays = 0
  cfg.speedtestEnabled = false
  var e = initEngine(cfg, ":memory:", "")
  require e.store.db != nil
  e.current = "online"
  e.sinceTs = epochTime() - 600.0
  let originalStart = e.sinceTs
  var gate: TransitionGate
  initLock(gate.lock)
  initCond(gate.changed)
  transitionGate = addr gate
  var writer: Thread[ptr Engine]
  if shutdown:
    createThread(writer, shutdownThread, addr e)
  else:
    createThread(writer, transitionThread, addr e)
  withLock(gate.lock):
    while not gate.persisted:
      wait(gate.changed, gate.lock)
  var args = ReaderArgs(engine: addr e, gate: addr gate,
                        now: epochTime() + 1.0, hourly: hourly)
  var reader: Thread[ptr ReaderArgs]
  createThread(reader, snapshotThread, addr args)
  withLock(gate.lock):
    while not gate.readerStarted:
      wait(gate.changed, gate.lock)
  # The writer is deliberately paused with history/live state inconsistent.
  # The reader must not complete until that transition is published atomically.
  sleep(100)
  withLock(gate.lock):
    result.blocked = not gate.readerDone
    gate.releaseWriter = true
    broadcast(gate.changed)
  joinThread(writer)
  joinThread(reader)
  if hourly:
    # Existing event endpoints have whole-second precision. Compare hourly
    # history with a separately clipped day-total query, including at midnight.
    let day = localDayStart(args.now)
    let expected = e.store.stateTotals(day, day + 86400)
    let liveOffline = if shutdown: 0.0
                      else: max(0.0, min(args.now, (day + 86400).float64) -
                                     max(e.sinceTs, day.float64))
    result.durationError = abs(args.online - expected.online) +
                           abs(args.offline - expected.offline - liveOffline)
  elif shutdown:
    let expected = e.store.stateTotals()
    result.durationError = abs(args.online - expected.online) +
                           abs(args.offline - expected.offline)
  else:
    result.durationError = abs(args.online + args.offline - (args.now - originalStart))
  transitionGate = nil
  deinitCond(gate.changed)
  deinitLock(gate.lock)
  e.store.close()
  deinitLock(e.lock)
  deinitLock(e.cfgLock)

suite "Atomic history plus live snapshots":
  test "totals cannot read a half-published transition":
    let observed = checkPausedTransition(false)
    check observed.blocked
    check observed.durationError < 0.001
  test "hour buckets cannot read a half-published transition":
    let observed = checkPausedTransition(true)
    check observed.blocked
    check observed.durationError < 0.001
  test "totals cannot count a half-published shutdown session twice":
    let observed = checkPausedTransition(false, shutdown = true)
    check observed.blocked
    check observed.durationError < 0.001
  test "a late transition cannot append a session after finalization":
    var cfg = defaultConfig()
    cfg.retentionDays = 0
    cfg.speedtestEnabled = false
    var e = initEngine(cfg, ":memory:", "")
    require e.store.db != nil
    e.current = "online"
    e.sinceTs = epochTime() - 600.0
    e.stopEngine()
    let closed = e.store.stateTotals()
    e.transition("offline", "late connectivity result")
    check e.store.stateTotals() == closed
    check e.uptimeTotals(now = epochTime() + 60.0) == closed
    check e.current == "online"
    e.store.close()
    deinitLock(e.lock)
    deinitLock(e.cfgLock)

  test "hour buckets cannot count a half-published shutdown session twice":
    let observed = checkPausedTransition(true, shutdown = true)
    check observed.blocked
    check observed.durationError < 0.001

# ---------------------------------------------------------------------------
# P0-04: cross-thread flags, config, snapshot consistency, stop ordering.
# ---------------------------------------------------------------------------

suite "Cross-thread flags and config are guarded":
  setup:
    var cfg = defaultConfig()
    cfg.retentionDays = 0
    cfg.speedtestEnabled = false
    var e = initEngine(cfg, ":memory:", "")
    require e.store.db != nil
  teardown:
    e.store.close()
    deinitLock(e.lock)
    deinitLock(e.cfgLock)

  test "stopFlag round-trips through the guarded accessor":
    check not e.isStopped()
    e.setStopFlag()
    check e.isStopped()

  test "lowPower round-trips through the guarded accessor":
    check not e.getLowPower()
    e.setLowPower(true)
    check e.getLowPower()
    e.setLowPower(false)
    check not e.getLowPower()

  test "config setters mutate and persist under cfgLock":
    # Inject a recorder saver: proves the setters push the new cfg through the
    # persistence callback (which main wires to saveConfig) without touching
    # disk. The default cfgSaver is a no-op, so nothing is written.
    var saverCalls = 0
    var saverLastPill = true
    e.setCfgSaver(proc(c: Config) {.gcsafe.} =
      {.cast(gcsafe).}:
        inc saverCalls
        saverLastPill = c.showSpeedPill)
    let base = e.snapshotCfg()
    check base.showSpeedPill == true
    let shown = e.setShowSpeedPill(false)
    check shown == false
    check e.snapshotCfg().showSpeedPill == false
    check e.cycleSpeedPillUnit() == (base.speedPillUnit + 1) mod 3
    check e.cycleDashboardUnit() == (base.dashboardSpeedUnit + 1) mod 3
    check e.cycleTestUnit() == (base.speedTestUnit + 1) mod 3
    # Every setter pushed the mutated cfg through the injected saver.
    check saverCalls == 4
    check saverLastPill == false

  test "snapshotLive returns the live fields consistently":
    e.current = "online"
    e.sinceTs = epochTime() - 600.0
    e.downBps = 100.0
    e.upBps = 50.0
    e.usageInToday = 42'u64
    let snap = e.snapshotLive()
    check snap.current == "online"
    check snap.downBps == 100.0
    check snap.upBps == 50.0
    check snap.usageInToday == 42'u64

  test "stopEngine is idempotent and joins a registered monitor thread":
    # Simulate the real shutdown: a runLoop on a separate thread, registered
    # like main() does, so stopEngine must join it before finalizing.
    e.current = "online"
    e.sinceTs = epochTime() - 600.0
    proc loopFunc(en: ptr Engine) {.thread.} =
      {.cast(gcsafe).}:
        en[].runLoop()
    createThread(e.engineThread, loopFunc, addr e)
    e.engineThreadStarted = true
    e.stopEngine()
    e.stopEngine() # second call is a no-op via sessionClosed
    let closed = e.store.stateTotals()
    # After shutdown, a late connectivity result must not append a session.
    e.transition("offline", "late result after shutdown")
    check e.store.stateTotals() == closed
    check e.current == "online"
    check e.engineThreadStarted == false

  test "cancel request is observed under the lock":
    e.testState.running = true
    # Mimic requestSpeedTest(): cancel a running test under the lock.
    withLock(e.lock):
      if e.testState.running:
        e.testState.cancel = true
      else:
        e.testRequest = true
    check e.testState.cancel == true
    check e.testRequest == false

  test "request is queued when no test is running":
    withLock(e.lock):
      if e.testState.running:
        e.testState.cancel = true
      else:
        e.testRequest = true
    check e.testRequest == true
