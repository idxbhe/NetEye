# Test ketahanan konfigurasi (P1-05): JSON kosong/rusak, tipe salah, nilai
# di luar rentang, host invalid, volume berlebihan, dan unit di luar 0..2.
# Murni memakai applyJson/normalizeConfig/loadConfig pada file sementara -
# tidak pernah menyentuh NetEye_config.json produksi.
import std/[json, os, tempfiles, unittest]
import ../nettime/config

proc cfgFrom(node: JsonNode): Config =
  result = defaultConfig()
  applyJson(result, node)
  normalizeConfig(result)

suite "Config validation and normalization":
  test "default config is already normalized":
    var d = defaultConfig()
    normalizeConfig(d)
    check d == defaultConfig()

  test "valid user choices are preserved":
    var node = %*{
      "check_interval_online_s": 7,
      "check_interval_offline_s": 4,
      "tcp_timeout_s": 5,
      "offline_confirm_cycles": 3,
      "hosts": ["9.9.9.9:443"],
      "adapter_name": "Ethernet",
      "traffic_sample_interval_s": 2,
      "traffic_flush_samples": 10,
      "speedtest_enabled": false,
      "speedtest_download_bytes": 10485760,
      "speedtest_upload_bytes": 2097152,
      "speedtest_timeout_s": 30,
      "display_refresh_s": 1.0,
      "retention_days": 90,
      "start_minimized": true,
      "show_speed_pill": false,
      "speed_pill_unit": 0,
      "dashboard_speed_unit": 2,
      "speed_test_unit": 1,
    }
    let c = cfgFrom(node)
    check c.checkIntervalOnlineS == 7
    check c.checkIntervalOfflineS == 4
    check c.tcpTimeoutS == 5
    check c.offlineConfirmCycles == 3
    check c.hosts == @["9.9.9.9:443"]
    check c.adapterName == "Ethernet"
    check c.trafficSampleIntervalS == 2
    check c.trafficFlushSamples == 10
    check c.speedtestEnabled == false
    check c.speedtestDownloadBytes == 10485760
    check c.speedtestUploadBytes == 2097152
    check c.speedtestTimeoutS == 30
    check c.displayRefreshS == 1.0
    check c.retentionDays == 90
    check c.startMinimized == true
    check c.showSpeedPill == false
    check c.speedPillUnit == 0
    check c.dashboardSpeedUnit == 2
    check c.speedTestUnit == 1

  test "wrong-typed fields fall back to default, others still apply":
    var node = %*{
      "check_interval_online_s": "fast",
      "speedtest_enabled": "yes",
      "display_refresh_s": "soon",
      "adapter_name": 42,
      "traffic_sample_interval_s": 3,
    }
    let c = cfgFrom(node)
    # Wrong types keep the defaults.
    check c.checkIntervalOnlineS == defaultConfig().checkIntervalOnlineS
    check c.speedtestEnabled == defaultConfig().speedtestEnabled
    check c.displayRefreshS == defaultConfig().displayRefreshS
    check c.adapterName == defaultConfig().adapterName
    # A valid field in the same object still applies.
    check c.trafficSampleIntervalS == 3

  test "zero and negative intervals are clamped to safe minimums":
    var node = %*{
      "check_interval_online_s": 0,
      "check_interval_offline_s": -5,
      "tcp_timeout_s": 0,
      "offline_confirm_cycles": 0,
      "traffic_sample_interval_s": -1,
      "traffic_flush_samples": 0,
      "speedtest_timeout_s": 0,
    }
    let c = cfgFrom(node)
    check c.checkIntervalOnlineS >= 1
    check c.checkIntervalOfflineS >= 1
    check c.tcpTimeoutS >= 1
    check c.offlineConfirmCycles >= 1
    check c.trafficSampleIntervalS >= 1
    check c.trafficFlushSamples >= 1
    check c.speedtestTimeoutS >= 1

  test "extremely large intervals are clamped to sane maximums":
    var node = %*{
      "check_interval_online_s": 999999,
      "check_interval_offline_s": 999999,
      "tcp_timeout_s": 999999,
      "offline_confirm_cycles": 999999,
      "traffic_sample_interval_s": 999999,
      "traffic_flush_samples": 999999,
      "speedtest_timeout_s": 999999,
    }
    let c = cfgFrom(node)
    check c.checkIntervalOnlineS <= 3600
    check c.checkIntervalOfflineS <= 3600
    check c.tcpTimeoutS <= 30
    check c.offlineConfirmCycles <= 20
    check c.trafficSampleIntervalS <= 60
    check c.trafficFlushSamples <= 1000
    check c.speedtestTimeoutS <= 300

  test "oversized speedtest volumes are clamped":
    var node = %*{
      "speedtest_download_bytes": 1099511627776,
      "speedtest_upload_bytes": 1099511627776,
    }
    let c = cfgFrom(node)
    check c.speedtestDownloadBytes <= 268435456
    check c.speedtestUploadBytes <= 268435456

  test "units outside 0..2 are clamped into range":
    var node = %*{
      "speed_pill_unit": 9,
      "dashboard_speed_unit": -3,
      "speed_test_unit": 100,
    }
    let c = cfgFrom(node)
    check c.speedPillUnit >= 0 and c.speedPillUnit <= 2
    check c.dashboardSpeedUnit >= 0 and c.dashboardSpeedUnit <= 2
    check c.speedTestUnit >= 0 and c.speedTestUnit <= 2

  test "invalid hosts are dropped, all-invalid falls back to defaults":
    var someValid = %*{"hosts": ["1.1.1.1:443", "no-port", "", "host:abc", "8.8.8.8:53"]}
    let c1 = cfgFrom(someValid)
    check c1.hosts == @["1.1.1.1:443", "8.8.8.8:53"]

    var allInvalid = %*{"hosts": ["no-port", "host:0", "host:70000", ":443", ""]}
    let c2 = cfgFrom(allInvalid)
    check c2.hosts == defaultConfig().hosts

  test "isValidHostPort accepts domain and IP with valid port":
    check isValidHostPort("1.1.1.1:443")
    check isValidHostPort("cloudflare-dns.com:443")
    check not isValidHostPort("1.1.1.1:0")
    check not isValidHostPort("1.1.1.1:65536")
    check not isValidHostPort("1.1.1.1:abc")
    check not isValidHostPort("1.1.1.1")
    check not isValidHostPort(":443")
    check not isValidHostPort("")

  test "empty adapter name falls back to default":
    var node = %*{"adapter_name": ""}
    let c = cfgFrom(node)
    check c.adapterName == defaultConfig().adapterName

  test "retention_days of 0 (unlimited) is preserved, negatives clamped":
    var zero = %*{"retention_days": 0}
    check cfgFrom(zero).retentionDays == 0
    var neg = %*{"retention_days": -10}
    check cfgFrom(neg).retentionDays == 0

  test "loadConfig returns defaults for malformed JSON file":
    let dir = createTempDir("neteye-p105-", "", getAppDir())
    let path = dir / "c.json"
    writeFile(path, "{ this is not valid json ]")
    let c = loadConfig(path)
    check c == defaultConfig()
    removeDir(dir)

  test "loadConfig returns defaults for empty file":
    let dir = createTempDir("neteye-p105-", "", getAppDir())
    let path = dir / "c.json"
    writeFile(path, "")
    let c = loadConfig(path)
    check c == defaultConfig()
    removeDir(dir)

  test "loadConfig normalizes out-of-range values from a file":
    let dir = createTempDir("neteye-p105-", "", getAppDir())
    let path = dir / "c.json"
    writeFile(path, """{"check_interval_online_s": 0, "speed_pill_unit": 42}""")
    let c = loadConfig(path)
    check c.checkIntervalOnlineS >= 1
    check c.speedPillUnit >= 0 and c.speedPillUnit <= 2
    removeDir(dir)

  test "loadConfig on a non-existent path writes defaults (round-trip)":
    let dir = createTempDir("neteye-p105-", "", getAppDir())
    let path = dir / "c.json"
    let c = loadConfig(path)
    check c == defaultConfig()
    check fileExists(path)
    # The written file must load back identically.
    let again = loadConfig(path)
    check again == c
    removeDir(dir)

  test "save/load round-trips a non-default config":
    let dir = createTempDir("neteye-p105-", "", getAppDir())
    let path = dir / "c.json"
    var c = defaultConfig()
    c.checkIntervalOnlineS = 11
    c.hosts = @["9.9.9.9:443", "one.one.one.one:53"]
    c.adapterName = "Ethernet 2"
    c.speedtestEnabled = false
    c.dashboardSpeedUnit = 2
    c.retentionDays = 0
    saveConfig(path, c)
    let back = loadConfig(path)
    check back == c
    removeDir(dir)
