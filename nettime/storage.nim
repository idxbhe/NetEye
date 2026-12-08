# storage.nim - SQLite persistence (port dari Python Storage class).
import std/times
import std/locks
import std/os
import csqlite
import speedtest

type Storage* = object
  db*: PSqlite3
  retentionDays*: int64

# --- error reporting (dapat diamati, bukan sekadar echo) -------------------
#
# Aplikasi ini GUI-subsystem: `echo` tidak terlihat. Penyimpanan melaporkan
# kegagalan lewat hook opsional + status terakhir yang bisa dibaca, keduanya
# dijaga lock karena store dipakai thread monitor dan thread GUI.

var gStorageErrLock: Lock
var gLastStorageErr: string = ""
var gStorageErrCount: int64 = 0
var gStorageErrHandler: proc(op, detail: string) {.gcsafe.} = nil

initLock(gStorageErrLock)

proc onStorageError*(handler: proc(op, detail: string) {.gcsafe.}) =
  ## Pasang callback yang dipanggil tiap kegagalan operasi SQLite. Bila nil
  ## (default), kegagalan tetap tercatat di lastStorageError()/errorCount().
  withLock(gStorageErrLock):
    gStorageErrHandler = handler

proc lastStorageError*(): string =
  withLock(gStorageErrLock):
    result = gLastStorageErr

proc storageErrorCount*(): int64 =
  withLock(gStorageErrLock):
    result = gStorageErrCount

proc clearStorageError*() =
  withLock(gStorageErrLock):
    gLastStorageErr = ""
    gStorageErrCount = 0

proc reportErr(op, detail: string) =
  var h: proc(op, detail: string) {.gcsafe.} = nil
  withLock(gStorageErrLock):
    gLastStorageErr = op & ": " & detail
    inc gStorageErrCount
    h = gStorageErrHandler
  # Callback di luar lock agar handler bebas memanggil API storage lain.
  if h != nil:
    h(op, detail)

# --- internal helpers ---

## Max time a write waits on a contended lock before giving up. SQLite's built
## in busy handler retries internally for this long; stepWrite() adds a few
## bounded extra attempts on top so a brief contention never fails a write,
## while the UI can never freeze indefinitely.
const BusyTimeoutMs = 2000.cint
const BusyMaxRetries = 3
const BusyRetrySleepMs = 25

proc isBusy(rc: cint): bool =
  rc == SQLITE_BUSY or rc == SQLITE_LOCKED

proc dbErr(db: PSqlite3, what: string) =
  let msg = if db != nil: $sqlite3_errmsg(db) else: "no database handle"
  reportErr(what, msg)

proc dbExec(db: PSqlite3, sql: string): bool =
  var errmsg: cstring = nil
  let rc = sqlite3_exec(db, cstring(sql), nil, nil, addr errmsg)
  if rc != SQLITE_OK:
    dbErr(db, "exec: " & sql)
    if errmsg != nil:
      sqlite3_free(cast[pointer](errmsg))
    return false
  return true

# --- checked statement helpers (cek return code, laporkan kegagalan) -------

proc prep(s: Storage, sql: string, op: string,
          stmt: ptr PSqlite3Stmt): bool =
  ## prepare_v2 yang melaporkan kegagalan. false = jangan lanjut.
  if sqlite3_prepare_v2(s.db, cstring(sql), -1, stmt, nil) != SQLITE_OK:
    dbErr(s.db, op & " prepare")
    return false
  true

proc bindInt(s: Storage, stmt: PSqlite3Stmt, idx: cint, v: int64, op: string) =
  if sqlite3_bind_int64(stmt, idx, v) != SQLITE_OK:
    dbErr(s.db, op & " bind_int64 " & $idx)

proc bindDbl(s: Storage, stmt: PSqlite3Stmt, idx: cint, v: float64, op: string) =
  if sqlite3_bind_double(stmt, idx, v) != SQLITE_OK:
    dbErr(s.db, op & " bind_double " & $idx)

proc bindTxt(s: Storage, stmt: PSqlite3Stmt, idx: cint, v: string, op: string) =
  if sqlite3_bind_text(stmt, idx, cstring(v), -1, SqliteTransient) != SQLITE_OK:
    dbErr(s.db, op & " bind_text " & $idx)

proc stepDone(s: Storage, stmt: PSqlite3Stmt, op: string) =
  ## Jalankan statement tulis; wajib berakhir SQLITE_DONE. Bila lock sempat
  ## sibuk (BUSY/LOCKED), coba ulang terbatas (di luar busy_timeout bawaan
  ## SQLite) supaya kontensi singkat tak menggagalkan tulisan, namun tetap
  ## berbatas agar UI tak pernah membeku tanpa batas.
  var rc = sqlite3_step(stmt)
  var tries = 0
  while isBusy(rc) and tries < BusyMaxRetries:
    inc tries
    sleep(BusyRetrySleepMs)
    discard sqlite3_reset(stmt)
    rc = sqlite3_step(stmt)
  if rc != SQLITE_DONE:
    dbErr(s.db, op & " step rc=" & $rc &
      (if tries > 0: " (after " & $tries & " busy retries)" else: ""))

proc pruneRetention*(s: Storage): bool =
  ## Delete rows scheduled for expiry (older than retentionDays). No-op when
  ## retentionDays <= 0 (unlimited retention) or the DB is unavailable.
  ## Called once at startup (initStorage) and once per day by the engine
  ## loop, so a long-running process does not grow the DB without bound.
  if s.db == nil: return false
  if s.retentionDays <= 0: return true
  let cutoff = int64(epochTime()) - s.retentionDays * 86400
  let ok1 = dbExec(s.db, "DELETE FROM state_events WHERE ts < " & $cutoff)
  let ok2 = dbExec(s.db, "DELETE FROM speed_samples WHERE ts < " & $cutoff)
  let ok3 = dbExec(s.db, "DELETE FROM usage_daily WHERE day_ts < " & $cutoff)
  let ok4 = dbExec(s.db, "DELETE FROM speed_tests WHERE ts < " & $cutoff)
  result = ok1 and ok2 and ok3 and ok4

proc initStorage*(dbPath: string, retentionDays: int64 = 180): Storage =
  var db: PSqlite3
  let rc = sqlite3_open_v2(cstring(dbPath), addr db,
    SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_FULLMUTEX, nil)
  if rc != SQLITE_OK:
    dbErr(db, "open " & dbPath & " rc=" & $rc)
    if db != nil:
      discard sqlite3_close_v2(db)
    return Storage(db: nil, retentionDays: 0)
  # Finite busy timeout: a concurrent writer (second handle / another process)
  # makes writes wait up to BusyTimeoutMs instead of failing instantly or
  # hanging forever. Bounded so the UI can never freeze indefinitely.
  discard sqlite3_busy_timeout(db, BusyTimeoutMs)
  discard dbExec(db, "PRAGMA journal_mode=WAL")
  # schema
  discard dbExec(db,
    "CREATE TABLE IF NOT EXISTS state_events (id INTEGER PRIMARY KEY, ts INTEGER, state TEXT, prev_state TEXT, duration_sec REAL, reason TEXT)")
  discard dbExec(db,
    "CREATE TABLE IF NOT EXISTS speed_samples (id INTEGER PRIMARY KEY, ts INTEGER, kind TEXT, down_bps REAL, up_bps REAL, note TEXT)")
  # One row per local day, overwritten with the latest running total. This
  # keeps internet-usage history compact (one row/day) while allowing daily,
  # weekly and monthly totals to be answered with a cheap SUM.
  discard dbExec(db,
    "CREATE TABLE IF NOT EXISTS usage_daily (day_ts INTEGER PRIMARY KEY, in_bytes INTEGER, out_bytes INTEGER)")
  # Full detail for user-triggered speed tests (one row per test).
  discard dbExec(db,
    "CREATE TABLE IF NOT EXISTS speed_tests (id INTEGER PRIMARY KEY, ts INTEGER, " &
    "ping_ms REAL, jitter_ms REAL, down_bps REAL, up_bps REAL, " &
    "down_bytes INTEGER, up_bytes INTEGER, down_sec REAL, up_sec REAL, " &
    "ping_ok INTEGER, down_ok INTEGER, up_ok INTEGER, ok INTEGER)")
  discard dbExec(db,
    "CREATE INDEX IF NOT EXISTS idx_ev_ts ON state_events(ts)")
  discard dbExec(db,
    "CREATE INDEX IF NOT EXISTS idx_st_ts ON speed_tests(ts)")
  discard dbExec(db,
    "CREATE INDEX IF NOT EXISTS idx_sp_ts ON speed_samples(ts)")
  let pruned = Storage(db: db, retentionDays: retentionDays)
  if retentionDays > 0:
    discard pruneRetention(pruned)
  pruned

proc openReadOnly*(dbPath: string): Storage =
  ## Open an existing DB read-only (FULLMUTEX), reporting failure the same
  ## observable way as initStorage. Used to exercise write-failure paths.
  var db: PSqlite3
  let rc = sqlite3_open_v2(cstring(dbPath), addr db,
    SQLITE_OPEN_READONLY or SQLITE_OPEN_FULLMUTEX, nil)
  if rc != SQLITE_OK:
    dbErr(db, "openReadOnly " & dbPath & " rc=" & $rc)
    if db != nil:
      discard sqlite3_close_v2(db)
    return Storage(db: nil, retentionDays: 0)
  discard sqlite3_busy_timeout(db, BusyTimeoutMs)
  Storage(db: db, retentionDays: 0)

proc addEvent*(s: Storage, ts: int64, state, prevState: string,
               durationSec: float64, reason: string = "") =
  if s.db == nil: return
  var stmt: PSqlite3Stmt
  if not s.prep("INSERT INTO state_events(ts,state,prev_state,duration_sec," &
                "reason) VALUES(?,?,?,?,?)", "addEvent", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  s.bindInt(stmt, 1, ts, "addEvent")
  s.bindTxt(stmt, 2, state, "addEvent")
  s.bindTxt(stmt, 3, prevState, "addEvent")
  s.bindDbl(stmt, 4, durationSec, "addEvent")
  s.bindTxt(stmt, 5, reason, "addEvent")
  s.stepDone(stmt, "addEvent")

proc addSpeed*(s: Storage, ts: int64, kind: string,
               downBps, upBps: float64, note: string = "") =
  if s.db == nil: return
  var stmt: PSqlite3Stmt
  if not s.prep("INSERT INTO speed_samples(ts,kind,down_bps,up_bps,note) " &
                "VALUES(?,?,?,?,?)", "addSpeed", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  s.bindInt(stmt, 1, ts, "addSpeed")
  s.bindTxt(stmt, 2, kind, "addSpeed")
  s.bindDbl(stmt, 3, downBps, "addSpeed")
  s.bindDbl(stmt, 4, upBps, "addSpeed")
  s.bindTxt(stmt, 5, note, "addSpeed")
  s.stepDone(stmt, "addSpeed")

proc rowToSpeedTest(stmt: PSqlite3Stmt): SpeedTestResult =
  result.ts = sqlite3_column_int64(stmt, 0)
  result.pingMs = sqlite3_column_double(stmt, 1)
  result.jitterMs = sqlite3_column_double(stmt, 2)
  result.downBps = sqlite3_column_double(stmt, 3)
  result.upBps = sqlite3_column_double(stmt, 4)
  result.downBytes = uint64(sqlite3_column_int64(stmt, 5))
  result.upBytes = uint64(sqlite3_column_int64(stmt, 6))
  result.downSec = sqlite3_column_double(stmt, 7)
  result.upSec = sqlite3_column_double(stmt, 8)
  result.pingOk = sqlite3_column_int64(stmt, 9) != 0
  result.downOk = sqlite3_column_int64(stmt, 10) != 0
  result.upOk = sqlite3_column_int64(stmt, 11) != 0
  result.ok = sqlite3_column_int64(stmt, 12) != 0

const SpeedTestCols =
  "ts,ping_ms,jitter_ms,down_bps,up_bps,down_bytes,up_bytes,down_sec,up_sec," &
  "ping_ok,down_ok,up_ok,ok"

proc addSpeedTest*(s: Storage, r: SpeedTestResult) =
  if s.db == nil: return
  var stmt: PSqlite3Stmt
  if not s.prep("INSERT INTO speed_tests(" & SpeedTestCols & ") " &
                "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)", "addSpeedTest", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  s.bindInt(stmt, 1, r.ts, "addSpeedTest")
  s.bindDbl(stmt, 2, r.pingMs, "addSpeedTest")
  s.bindDbl(stmt, 3, r.jitterMs, "addSpeedTest")
  s.bindDbl(stmt, 4, r.downBps, "addSpeedTest")
  s.bindDbl(stmt, 5, r.upBps, "addSpeedTest")
  s.bindInt(stmt, 6, int64(r.downBytes), "addSpeedTest")
  s.bindInt(stmt, 7, int64(r.upBytes), "addSpeedTest")
  s.bindDbl(stmt, 8, r.downSec, "addSpeedTest")
  s.bindDbl(stmt, 9, r.upSec, "addSpeedTest")
  s.bindInt(stmt, 10, (if r.pingOk: 1'i64 else: 0'i64), "addSpeedTest")
  s.bindInt(stmt, 11, (if r.downOk: 1'i64 else: 0'i64), "addSpeedTest")
  s.bindInt(stmt, 12, (if r.upOk: 1'i64 else: 0'i64), "addSpeedTest")
  s.bindInt(stmt, 13, (if r.ok: 1'i64 else: 0'i64), "addSpeedTest")
  s.stepDone(stmt, "addSpeedTest")

proc getLastSpeedTestDetail*(s: Storage): SpeedTestResult =
  if s.db == nil: return
  var stmt: PSqlite3Stmt
  if not s.prep("SELECT " & SpeedTestCols &
                " FROM speed_tests ORDER BY ts DESC LIMIT 1",
                "getLastSpeedTestDetail", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  if sqlite3_step(stmt) == SQLITE_ROW:
    result = rowToSpeedTest(stmt)

proc recentSpeedTests*(s: Storage, limit: int): seq[SpeedTestResult] =
  result = @[]
  if s.db == nil: return
  var stmt: PSqlite3Stmt
  if not s.prep("SELECT " & SpeedTestCols &
                " FROM speed_tests ORDER BY ts DESC LIMIT " & $max(1, limit),
                "recentSpeedTests", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  while sqlite3_step(stmt) == SQLITE_ROW:
    result.add(rowToSpeedTest(stmt))

proc stateTotals*(s: Storage, tsMin: int64 = -1,
                  tsMax: int64 = -1): tuple[online, offline: float64] =
  ## Sum completed-session overlap with [tsMin, tsMax); -1 is unbounded.
  if s.db == nil: return
  if tsMin >= 0 and tsMax >= 0 and tsMax <= tsMin: return
  # A transition records the duration of prev_state, not the new state.
  # Empty legacy prev_state values fall back to the recorded state.
  let sessionState = "COALESCE(NULLIF(prev_state,''),state)"
  let startExpr = if tsMin >= 0: "MAX(ts-duration_sec," & $tsMin & ")"
                  else: "ts-duration_sec"
  let endExpr = if tsMax >= 0: "MIN(ts," & $tsMax & ")" else: "ts"
  var sql = "SELECT " & sessionState & ", SUM(MAX(0.0,(" & endExpr &
            ")-(" & startExpr & "))) FROM state_events WHERE duration_sec > 0"
  if tsMin >= 0: sql.add(" AND ts > " & $tsMin)
  if tsMax >= 0: sql.add(" AND ts-duration_sec < " & $tsMax)
  sql.add(" GROUP BY " & sessionState)
  var stmt: PSqlite3Stmt
  if not s.prep(sql, "stateTotals", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  while sqlite3_step(stmt) == SQLITE_ROW:
    let st = $cast[cstring](sqlite3_column_text(stmt, 0))
    let dur = sqlite3_column_double(stmt, 1)
    if st == "online":
      result.online = dur
    elif st == "offline":
      result.offline = dur

proc stateTotalsMulti*(s: Storage, tsMins: openArray[int64],
                       tsMax: int64 = -1): seq[tuple[online, offline: float64]] =
  ## stateTotals() for several lower bounds in a single table scan (shared
  ## upper bound, -1 = unbounded). MAX(0.0, ...) already clamps rows that lie
  ## outside a window to zero, so no per-window WHERE is needed and every
  ## window is served by the same pass. Clipping and the prev_state fallback
  ## are identical to stateTotals().
  result = newSeq[tuple[online, offline: float64]](tsMins.len)
  if tsMins.len == 0: return
  if s.db == nil: return
  let sessionState = "COALESCE(NULLIF(prev_state,''),state)"
  let endExpr = if tsMax >= 0: "MIN(ts," & $tsMax & ")" else: "ts"
  var sql = "SELECT " & sessionState
  for tsMin in tsMins:
    let startExpr = if tsMin >= 0: "MAX(ts-duration_sec," & $tsMin & ")"
                    else: "ts-duration_sec"
    sql.add(", SUM(MAX(0.0,(" & endExpr & ")-(" & startExpr & ")))")
  sql.add(" FROM state_events WHERE duration_sec > 0")
  if tsMax >= 0: sql.add(" AND ts-duration_sec < " & $tsMax)
  sql.add(" GROUP BY " & sessionState)
  var stmt: PSqlite3Stmt
  if not s.prep(sql, "stateTotalsMulti", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  while sqlite3_step(stmt) == SQLITE_ROW:
    let st = $cast[cstring](sqlite3_column_text(stmt, 0))
    if st == "online":
      for i in 0 ..< tsMins.len:
        result[i].online = sqlite3_column_double(stmt, (i + 1).cint)
    elif st == "offline":
      for i in 0 ..< tsMins.len:
        result[i].offline = sqlite3_column_double(stmt, (i + 1).cint)

proc setUsageDay*(s: Storage, dayTs: int64, inBytes, outBytes: uint64) =
  ## Upsert the running byte totals for one local day.
  if s.db == nil: return
  var stmt: PSqlite3Stmt
  if not s.prep("INSERT OR REPLACE INTO usage_daily(day_ts,in_bytes,out_bytes) " &
                "VALUES(?,?,?)", "setUsageDay", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  s.bindInt(stmt, 1, dayTs, "setUsageDay")
  s.bindInt(stmt, 2, int64(inBytes), "setUsageDay")
  s.bindInt(stmt, 3, int64(outBytes), "setUsageDay")
  s.stepDone(stmt, "setUsageDay")

proc getUsageDay*(s: Storage, dayTs: int64): tuple[inBytes, outBytes: uint64] =
  if s.db == nil: return
  var stmt: PSqlite3Stmt
  if not s.prep("SELECT in_bytes, out_bytes FROM usage_daily WHERE day_ts=?",
                "getUsageDay", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  s.bindInt(stmt, 1, dayTs, "getUsageDay")
  if sqlite3_step(stmt) == SQLITE_ROW:
    let i = sqlite3_column_int64(stmt, 0)
    let o = sqlite3_column_int64(stmt, 1)
    result = ((if i > 0: uint64(i) else: 0'u64),
              (if o > 0: uint64(o) else: 0'u64))

proc usageSum*(s: Storage, tsMin, tsMax: int64): tuple[inBytes, outBytes: uint64] =
  ## Sum byte totals for days in [tsMin, tsMax). -1 means unbounded on that
  ## side, matching stateTotals().
  if s.db == nil: return
  var sql = "SELECT SUM(in_bytes), SUM(out_bytes) FROM usage_daily WHERE 1=1"
  if tsMin >= 0: sql.add(" AND day_ts >= " & $tsMin)
  if tsMax >= 0: sql.add(" AND day_ts < " & $tsMax)
  var stmt: PSqlite3Stmt
  if not s.prep(sql, "usageSum", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  if sqlite3_step(stmt) == SQLITE_ROW:
    let i = sqlite3_column_int64(stmt, 0)
    let o = sqlite3_column_int64(stmt, 1)
    result = ((if i > 0: uint64(i) else: 0'u64),
              (if o > 0: uint64(o) else: 0'u64))

proc lastSpeedTest*(s: Storage): tuple[ok: bool, ts: int64,
                                        downBps, upBps: float64] =
  if s.db == nil: return
  var stmt: PSqlite3Stmt
  if not s.prep("SELECT ts, down_bps, up_bps FROM speed_samples" &
                " WHERE kind='down_test' ORDER BY ts DESC LIMIT 1",
                "lastSpeedTest", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  if sqlite3_step(stmt) == SQLITE_ROW:
    result = (true,
              sqlite3_column_int64(stmt, 0),
              sqlite3_column_double(stmt, 1),
              sqlite3_column_double(stmt, 2))

proc statePerHour*(s: Storage, dayTs: int64):
    array[24, tuple[online, offline: float64]] =
  ## Clip each completed session against each hour of [dayTs, dayTs+86400).
  if s.db == nil: return
  let sql =
    "SELECT COALESCE(NULLIF(prev_state,''),state), ts-duration_sec, ts" &
    " FROM state_events WHERE duration_sec > 0" &
    " AND ts > ?1 AND ts-duration_sec < ?2"
  var stmt: PSqlite3Stmt
  if not s.prep(sql, "statePerHour", addr stmt): return
  defer: discard sqlite3_finalize(stmt)
  s.bindInt(stmt, 1, dayTs, "statePerHour")
  s.bindInt(stmt, 2, dayTs + 86400'i64, "statePerHour")
  while sqlite3_step(stmt) == SQLITE_ROW:
    let state = $cast[cstring](sqlite3_column_text(stmt, 0))
    let start = sqlite3_column_double(stmt, 1)
    let finish = sqlite3_column_double(stmt, 2)
    for hour in 0 ..< 24:
      let hourStart = (dayTs + hour.int64 * 3600).float64
      let dur = max(0.0, min(finish, hourStart + 3600.0) - max(start, hourStart))
      if state == "online":
        result[hour].online += dur
      elif state == "offline":
        result[hour].offline += dur

proc close*(s: var Storage) =
  ## Tutup handle DB dan rapikan WAL. Checkpoint TRUNCATE memindahkan seluruh
  ## frame WAL ke berkas .db lalu mengosongkan -wal, sehingga data sudah utuh
  ## di satu berkas dan tidak ada -wal/-shm yang tertinggal setelah keluar.
  if s.db != nil:
    discard dbExec(s.db, "PRAGMA wal_checkpoint(TRUNCATE)")
    discard sqlite3_close_v2(s.db)
    s.db = nil
