# Test pelaporan error SQLite (P1-07): kegagalan dilaporkan secara dapat
# diamati lewat hook + lastStorageError/errorCount (bukan echo yang tak
# terlihat di GUI), dan jalur sukses tidak menghasilkan error palsu.
# Semua memakai DB sementara / path invalid - tidak menyentuh DB produksi.
import std/[os, strutils, tempfiles, unittest]
import ../nettime/[storage, speedtest]

var hookCalls: int = 0
var hookLastOp: string = ""
var hookLastDetail: string = ""

proc countingHandler(op, detail: string) {.gcsafe.} =
  # Test hook: single-threaded, so suppress the gcsafe check on the globals.
  {.cast(gcsafe).}:
    inc hookCalls
    hookLastOp = op
    hookLastDetail = detail

suite "SQLite error reporting and success path":
  setup:
    hookCalls = 0
    hookLastOp = ""
    hookLastDetail = ""
    clearStorageError()
    onStorageError(countingHandler)

  teardown:
    onStorageError(nil)
    clearStorageError()

  test "successful writes and reads produce no error":
    var s = initStorage(":memory:", retentionDays = 0)
    require s.db != nil
    s.addEvent(1000, "online", "offline", 60.0, "test")
    discard s.stateTotals()
    discard s.statePerHour(1796230800'i64)
    let r = SpeedTestResult(ts: 2000, pingMs: 1.0, jitterMs: 0.1,
                            downBps: 1000.0, upBps: 500.0,
                            downBytes: 100, upBytes: 50,
                            downSec: 1.0, upSec: 1.0,
                            pingOk: true, downOk: true, upOk: true, ok: true)
    s.addSpeedTest(r)
    let got = s.getLastSpeedTestDetail()
    check got.ts == 2000
    s.setUsageDay(3000, 111, 222)
    let u = s.getUsageDay(3000)
    check u.inBytes == 111
    check u.outBytes == 222
    s.close()
    check storageErrorCount() == 0
    check hookCalls == 0
    check lastStorageError() == ""

  test "opening an unwritable path is reported as an error":
    # A directory path cannot be opened as a SQLite DB file.
    let dir = createTempDir("neteye-p107-bad-", "", getAppDir())
    onStorageError(nil) # initStorage reports before we arm the counting hook
    clearStorageError()
    let s = initStorage(dir, retentionDays = 0)
    onStorageError(countingHandler)
    check s.db == nil
    check storageErrorCount() > 0
    check lastStorageError().len > 0
    removeDir(dir)

  test "a failed write is reported through the hook and last error":
    # A read-only connection opens fine but rejects any INSERT, exercising the
    # real prepare/step failure path (reported, no crash, no resource leak).
    let dir = createTempDir("neteye-p107-ro-", "", getAppDir())
    let path = dir / "seed.db"
    var seed = initStorage(path, retentionDays = 0)
    require seed.db != nil
    seed.close()
    # Reopen the same file read-only by patching the handle through a Storage.
    var ro = openReadOnly(path)
    require ro.db != nil
    ro.addEvent(1000, "online", "offline", 60.0, "must fail (readonly)")
    check storageErrorCount() > 0
    check hookCalls > 0
    check hookLastOp.startsWith("addEvent")
    check lastStorageError().len > 0
    ro.close()
    removeDir(dir)

  test "error handler is not invoked after being cleared":
    var s = initStorage(":memory:", retentionDays = 0)
    require s.db != nil
    onStorageError(nil)
    clearStorageError()
    s.addEvent(1000, "online", "offline", 60.0, "test")
    s.close()
    check storageErrorCount() == 0
    check hookCalls == 0

  test "storageErrorCount accumulates across multiple failures":
    # Two consecutive opens of an unwritable path -> two reported errors.
    let dir = createTempDir("neteye-p107-bad2-", "", getAppDir())
    clearStorageError()
    onStorageError(nil)
    discard initStorage(dir, retentionDays = 0)
    discard initStorage(dir, retentionDays = 0)
    check storageErrorCount() >= 2
    removeDir(dir)
