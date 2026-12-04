# Exercise the real engine without running its network loop or worker threads.
import std/[json, locks, os, tempfiles, times, unittest]
import ../nettime/[config, daytime, engine, storage]

suite "Live session statistics":
  setup:
    let testDir = createTempDir("neteye-p003-", "", getAppDir())
    var cfg = defaultConfig()
    cfg.retentionDays = 0
    cfg.speedtestEnabled = false
    var e = initEngine(cfg, ":memory:", testDir / "state.json")
    require e.store.db != nil

  teardown:
    e.store.close()
    deinitLock(e.lock)
    deinitLock(e.cfgLock)
    removeDir(testDir)

  test "state JSON includes the current online session before a transition":
    e.current = "online"
    e.sinceTs = epochTime() - 600.0
    e.writeStateJson()
    let state = parseFile(e.statePath)
    let elapsed = state["current_session_sec"].getFloat()
    check elapsed >= 600.0
    check abs(state["totals"]["all"]["online"].getFloat() - elapsed) < 0.001
    check state["totals"]["all"]["offline"].getFloat() == 0.0

  test "shutdown persists the final session without counting it twice":
    e.current = "online"
    e.sinceTs = epochTime() - 600.0
    e.stopEngine()
    let stored = e.store.stateTotals()
    let state = parseFile(e.statePath)
    check stored.online >= 600.0
    check abs(state["totals"]["all"]["online"].getFloat() - stored.online) < 0.001
    check e.uptimeTotals(now = epochTime() + 60.0).online == stored.online

  test "repeated shutdown does not append a duplicate final session":
    e.current = "offline"
    e.sinceTs = epochTime() - 600.0
    e.stopEngine()
    let first = e.store.stateTotals()
    e.stopEngine()
    check e.store.stateTotals() == first

  test "an active session crossing midnight is clipped for totals and hours":
    const day = 1796230800'i64
    let now = (day + 3600 + 900).float64
    e.current = "offline"
    e.sinceTs = (day - 1800).float64
    let totals = e.uptimeTotals(day, day + 86400, now)
    let hours = e.uptimePerHour(day, now)
    check totals.offline == 3600.0 + 900.0
    check totals.online == 0.0
    check hours[0].offline == 3600.0
    check hours[1].offline == 900.0
    for hour in 2 ..< 24:
      check hours[hour].offline == 0.0

  test "an active session spanning a week is limited to the week window":
    const day = 1796230800'i64
    e.current = "online"
    e.sinceTs = (day - 8 * 86400).float64
    let totals = e.uptimeTotals(day - 7 * 86400, day, day.float64)
    check totals.online == 7 * 86400.0
    check totals.offline == 0.0

  test "unknown and future sessions contribute no live duration":
    e.current = "starting"
    e.sinceTs = 1000.0
    check e.uptimeTotals(now = 2000.0).online == 0.0
    check e.uptimeTotals(now = 2000.0).offline == 0.0
    e.current = "online"
    check e.uptimeTotals(now = 900.0).online == 0.0
    check e.uptimeTotals(3000, 4000, 2000.0).online == 0.0
    check e.uptimeTotals(2000, 1500, 3000.0).online == 0.0

  test "reading an active snapshot never persists or duplicates it":
    e.current = "online"
    e.sinceTs = 1000.0
    check e.uptimeTotals(now = 1600.0).online == 600.0
    check e.uptimeTotals(now = 1600.0).online == 600.0
    check e.store.stateTotals().online == 0.0

  test "completed history and the current session are combined once":
    e.store.addEvent(1000, "offline", "online", 600.0)
    e.current = "offline"
    e.sinceTs = 1000.0
    let totals = e.uptimeTotals(now = 1300.0)
    check totals.online == 600.0
    check totals.offline == 300.0

  test "hourly snapshots stop growing after shutdown":
    e.current = "offline"
    e.sinceTs = epochTime() - 600.0
    e.stopEngine()
    let day = localDayStart(epochTime())
    check e.uptimePerHour(day, epochTime() + 7200.0) == e.store.statePerHour(day)

  test "reopened history does not invent downtime between app runs":
    e.store.close()
    let dbPath = testDir / "history.db"
    e.store = initStorage(dbPath, retentionDays = 0)
    require e.store.db != nil
    e.store.addEvent(1000, "offline", "online", 600.0)
    e.store.addEvent(1300, "offline", "offline", 300.0, "shutdown")
    e.store.close()
    e.store = initStorage(dbPath, retentionDays = 0)
    require e.store.db != nil
    # initEngine starts as 'starting': no inferred state between launches.
    check e.current == "starting"
    let totals = e.uptimeTotals(now = 10000.0)
    check totals.online == 600.0
    check totals.offline == 300.0
