# Test SQLite busy timeout / retry terbatas (P1-08): kontensi direproduksi
# dengan koneksi kedua yang memegang lock. Tulisan harus berhasil setelah lock
# dilepas, dan gagal jelas (bukan membeku tanpa batas) saat lock ditahan
# melebihi busy timeout. Semua memakai DB sementara - bukan DB produksi.
import std/[os, tempfiles, times, unittest]
import ../nettime/[csqlite, storage]

# Bounded waits (>= the storage busy timeout) so the release-timeout case is
# deterministic without making the test hang if something goes wrong.
const ReleaseWaitMs = 6000
const HoldMs = 4000
# Upper bound for the give-up case: bounded busy_timeout (2s) + retries. The
# point is it returns and reports within a finite window, never hangs forever.
const GiveUpBoundMs = 15000

proc rawOpen(path: string): PSqlite3 =
  var db: PSqlite3
  let rc = sqlite3_open_v2(cstring(path), addr db,
    SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_FULLMUTEX, nil)
  check rc == SQLITE_OK
  db

proc rawExec(db: PSqlite3, sql: string) =
  var errmsg: cstring = nil
  let rc = sqlite3_exec(db, cstring(sql), nil, nil, addr errmsg)
  if rc != SQLITE_OK:
    echo "rawExec FAILED rc=", rc, ": ", sql
  check rc == SQLITE_OK

proc rawClose(db: PSqlite3) =
  discard sqlite3_close_v2(db)

proc timedWrite(path: string): tuple[ms: int, errCount: int64] =
  ## Open a fresh Storage on path and attempt one write, timing it.
  clearStorageError()
  let t0 = epochTime()
  var s = initStorage(path, retentionDays = 0)
  require s.db != nil
  s.addEvent(1000, "online", "offline", 60.0, "contended write")
  result.ms = int((epochTime() - t0) * 1000.0)
  result.errCount = storageErrorCount()
  s.close()

suite "SQLite busy timeout and bounded retry":
  test "write succeeds once a contending lock is released":
    let dir = createTempDir("neteye-p108-rel-", "", getAppDir())
    let path = dir / "c.db"
    var seed = initStorage(path, retentionDays = 0)
    require seed.db != nil
    seed.close()

    var locker = rawOpen(path)
    rawExec(locker, "BEGIN EXCLUSIVE")
    rawExec(locker, "CREATE TABLE IF NOT EXISTS hold(x)")

    var res: tuple[ms: int, errCount: int64]
    var writer: Thread[ptr tuple[path: string, res: ptr tuple[ms: int, errCount: int64]]]
    proc writerFunc(a: ptr tuple[path: string, res: ptr tuple[ms: int, errCount: int64]]) {.thread.} =
      {.cast(gcsafe).}:
        a[].res[] = timedWrite(a[].path)
    var args = (path: path, res: addr res)
    createThread(writer, writerFunc, addr args)

    # Hold the lock a while, then release; the writer's bounded wait should
    # carry it through to success.
    sleep(HoldMs)
    rawExec(locker, "COMMIT")
    rawClose(locker)

    joinThread(writer)
    check res.errCount == 0        # eventually succeeded, no error reported
    check res.ms >= HoldMs - 500   # it really did wait for the lock
    removeDir(dir)

  test "write held past the busy timeout fails clearly, does not hang":
    let dir = createTempDir("neteye-p108-timeout-", "", getAppDir())
    let path = dir / "c.db"
    var seed = initStorage(path, retentionDays = 0)
    require seed.db != nil
    seed.close()

    var locker = rawOpen(path)
    rawExec(locker, "BEGIN EXCLUSIVE")
    rawExec(locker, "CREATE TABLE IF NOT EXISTS hold(x)")

    var res: tuple[ms: int, errCount: int64]
    var writer: Thread[ptr tuple[path: string, res: ptr tuple[ms: int, errCount: int64]]]
    proc writerFunc(a: ptr tuple[path: string, res: ptr tuple[ms: int, errCount: int64]]) {.thread.} =
      {.cast(gcsafe).}:
        a[].res[] = timedWrite(a[].path)
    var args = (path: path, res: addr res)
    createThread(writer, writerFunc, addr args)

    # Hold well past the busy timeout so the write must give up and report.
    sleep(ReleaseWaitMs)

    joinThread(writer)
    # The write gave up within a bounded time (didn't hang) and reported.
    check res.errCount > 0
    check lastStorageError().len > 0
    check res.ms < GiveUpBoundMs   # bounded, not infinite

    rawExec(locker, "COMMIT")
    rawClose(locker)
    removeDir(dir)

  test "uncontended write is immediate with no error":
    let dir = createTempDir("neteye-p108-free-", "", getAppDir())
    let path = dir / "c.db"
    let res = timedWrite(path)
    check res.errCount == 0
    check res.ms < 2000
    removeDir(dir)
