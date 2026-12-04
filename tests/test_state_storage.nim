# SQLite regression tests use a fresh in-memory database for each case.
import std/[random, unittest]
import ../nettime/[storage, csqlite]

suite "Stored session statistics":
  setup:
    var store = initStorage(":memory:", retentionDays = 0)
    require store.db != nil

  teardown:
    store.close()

  test "transition durations belong to the previous state":
    store.addEvent(1000, "offline", "online", 600.0, "timeout/mati")
    store.addEvent(1300, "online", "offline", 300.0, "terhubung")
    let totals = store.stateTotals()
    check totals.online == 600.0
    check totals.offline == 300.0

  test "a session crossing the lower bound contributes only its overlap":
    store.addEvent(900, "online", "online", 600.0, "shutdown")
    let totals = store.stateTotals(600, 1200)
    check totals.online == 300.0
    check totals.offline == 0.0

  test "a completed session is split across hours under its previous state":
    const day = 1796230800'i64
    store.addEvent(day + 2 * 3600, "offline", "online", 2 * 3600.0)
    let hours = store.statePerHour(day)
    check hours[0].online == 3600.0
    check hours[1].online == 3600.0
    for hour in 0 ..< 24:
      check hours[hour].offline == 0.0
      if hour >= 2:
        check hours[hour].online == 0.0

  test "a session crossing the upper bound is clipped":
    store.addEvent(1200, "online", "online", 600.0, "shutdown")
    check store.stateTotals(300, 900).online == 300.0

  test "a session spanning both bounds contributes the window length":
    store.addEvent(1500, "offline", "online", 1200.0)
    check store.stateTotals(600, 1200).online == 600.0

  test "adjacent sessions use half-open bounds without extra duration":
    store.addEvent(600, "offline", "online", 300.0)
    store.addEvent(900, "online", "offline", 300.0)
    store.addEvent(1200, "offline", "online", 300.0)
    let totals = store.stateTotals(600, 900)
    check totals.online == 0.0
    check totals.offline == 300.0

  test "empty and reversed windows return zero":
    store.addEvent(900, "offline", "online", 600.0)
    for bounds in [(600'i64, 600'i64), (900'i64, 600'i64)]:
      let totals = store.stateTotals(bounds[0], bounds[1])
      check totals.online == 0.0
      check totals.offline == 0.0

  test "either bound can be omitted":
    store.addEvent(900, "offline", "online", 600.0)
    check store.stateTotals(-1, 600).online == 300.0
    check store.stateTotals(600, -1).online == 300.0
    check store.stateTotals().online == 600.0

  test "fractional durations survive aggregation and clipping":
    store.addEvent(1000, "offline", "online", 600.25)
    check store.stateTotals().online == 600.25
    check store.stateTotals(400, 1001).online == 600.0

  test "empty or NULL legacy previous states fall back without a migration":
    store.addEvent(1000, "online", "", 60.0)
    let sql = "INSERT INTO state_events(ts,state,prev_state,duration_sec,reason) " &
              "VALUES(1100,'online',NULL,30,'legacy')"
    require sqlite3_exec(store.db, sql.cstring, nil, nil, nil) == SQLITE_OK
    check store.stateTotals().online == 60.0 + 30.0
    var stmt: PSqlite3Stmt
    require sqlite3_prepare_v2(store.db,
      "SELECT COUNT(*) FROM state_events WHERE prev_state IS NULL OR prev_state=''",
      -1, addr stmt, nil) == SQLITE_OK
    require sqlite3_step(stmt) == SQLITE_ROW
    check sqlite3_column_int64(stmt, 0) == 2
    check sqlite3_finalize(stmt) == SQLITE_OK

  test "unknown previous states and nonpositive durations are excluded":
    store.addEvent(1000, "online", "starting", 60.0)
    store.addEvent(1100, "online", "online", -30.0)
    store.addEvent(1200, "offline", "offline", 0.0)
    let totals = store.stateTotals()
    check totals.online == 0.0
    check totals.offline == 0.0

  test "an offline shutdown session keeps its attribution":
    store.addEvent(1000, "offline", "offline", 60.0, "shutdown")
    let totals = store.stateTotals()
    check totals.online == 0.0
    check totals.offline == 60.0

  test "a session from the previous day contributes after midnight":
    const day = 1796230800'i64
    store.addEvent(day + 1800, "offline", "online", 3600.0)
    let hours = store.statePerHour(day)
    check hours[0].online == 1800.0
    for hour in 1 ..< 24:
      check hours[hour].online == 0.0

  test "a session continuing tomorrow is clipped at the end of today":
    const day = 1796230800'i64
    store.addEvent(day + 86400 + 1800, "online", "offline", 3600.0)
    let hours = store.statePerHour(day)
    check hours[23].offline == 1800.0
    for hour in 0 ..< 23:
      check hours[hour].offline == 0.0

  test "a multi-day session contributes at most one hour to each bucket":
    const day = 1796230800'i64
    store.addEvent(day + 2 * 86400, "offline", "online", 3 * 86400.0)
    let hours = store.statePerHour(day)
    for hour in 0 ..< 24:
      check hours[hour].online == 3600.0
      check hours[hour].offline == 0.0

  test "hour totals equal the clipped day totals":
    const day = 1796230800'i64
    store.addEvent(day + 3600, "offline", "online", 2 * 3600.0)
    store.addEvent(day + 86400 + 3600, "online", "offline", 86400.0)
    let totals = store.stateTotals(day, day + 86400)
    let hours = store.statePerHour(day)
    var online, offline: float64
    for bucket in hours:
      online += bucket.online
      offline += bucket.offline
    check online == totals.online
    check offline == totals.offline

  test "seeded intervals match an independent per-second oracle":
    const day = 1796230800'i64
    var rng = initRand(314159)
    var expected: array[24, tuple[online, offline: float64]]
    for index in 0 ..< 32:
      let start = rng.rand(-7200 .. 90000)
      let duration = rng.rand(0 .. 7200)
      let finish = start + duration
      let state = if index mod 2 == 0: "online" else: "offline"
      let nextState = if state == "online": "offline" else: "online"
      store.addEvent(day + finish.int64, nextState, state, duration.float64)
      # Count individual seconds, independently of the production overlap math.
      for second in 0 ..< 86400:
        if second >= start and second < finish:
          if state == "online": expected[second div 3600].online += 1.0
          else: expected[second div 3600].offline += 1.0
    check store.statePerHour(day) == expected
    var online, offline: float64
    for bucket in expected:
      online += bucket.online
      offline += bucket.offline
    let totals = store.stateTotals(day, day + 86400)
    check totals.online == online
    check totals.offline == offline

  test "events entirely outside the day contribute no hourly duration":
    const day = 1796230800'i64
    store.addEvent(day, "offline", "online", 3600.0)
    store.addEvent(day + 86400 + 3600, "online", "offline", 3600.0)
    let hours = store.statePerHour(day)
    for bucket in hours:
      check bucket.online == 0.0
      check bucket.offline == 0.0
