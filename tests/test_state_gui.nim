# Test dashboard data collection without creating a window or starting threads.
import std/[os, tempfiles, unittest]
import ../nettime/config
include ../nettime/gui_win32

suite "Dashboard session statistics":
  setup:
    let testDir = createTempDir("neteye-p003-gui-", "", getAppDir())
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

  test "hour buckets include the same active session as the Today total":
    e.current = "online"
    e.sinceTs = epochTime() - 2 * 3600.0
    collectData(e)
    var hourlyOnline: float64
    for bucket in gHours:
      hourlyOnline += bucket.online
    check gTodayOn > 0.0
    check abs(hourlyOnline - gTodayOn) < 0.001
