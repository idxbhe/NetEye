# config.nim - load/save NetEye_config.json (port 1:1 dari Python).
import std/json
import std/os
import std/strutils
import std/sequtils

import resources

type Config* = object
  checkIntervalOnlineS*: int64
  checkIntervalOfflineS*: int64
  tcpTimeoutS*: int64
  offlineConfirmCycles*: int64
  hosts*: seq[string]
  adapterName*: string             # alias override (mode 1) + nama tampilan
  adapterMode*: int                # 0 = auto (default route), 1 = pilih satu, 2 = semua
  adapterLuid*: uint64             # LUID adapter pilihan (mode 1), diutamakan
  trafficSampleIntervalS*: int64
  trafficFlushSamples*: int64
  speedtestEnabled*: bool          # manual (user-triggered) test tersedia
  speedtestDownloadBytes*: int64
  speedtestUploadBytes*: int64
  speedtestTimeoutS*: int64
  displayRefreshS*: float64
  retentionDays*: int64
  startMinimized*: bool           # start hidden in the tray (no dashboard)
  showSpeedPill*: bool            # live speed indicator on the taskbar
  # Speed display units, one mode per UI area. 0 = Mbps/kbps (bits, 1000),
  # 1 = MB/s / KB/s (bytes, 1024), 2 = MB/s / KB/s (bytes, 1000).
  speedPillUnit*: int
  dashboardSpeedUnit*: int
  speedTestUnit*: int

proc sameConfig*(a, b: Config): bool =
  ## Field-wise comparison (used to detect whether loading changed the config).
  a.checkIntervalOnlineS == b.checkIntervalOnlineS and
  a.checkIntervalOfflineS == b.checkIntervalOfflineS and
  a.tcpTimeoutS == b.tcpTimeoutS and
  a.offlineConfirmCycles == b.offlineConfirmCycles and
  a.hosts == b.hosts and
  a.adapterName == b.adapterName and
  a.adapterMode == b.adapterMode and
  a.adapterLuid == b.adapterLuid and
  a.trafficSampleIntervalS == b.trafficSampleIntervalS and
  a.trafficFlushSamples == b.trafficFlushSamples and
  a.speedtestEnabled == b.speedtestEnabled and
  a.speedtestDownloadBytes == b.speedtestDownloadBytes and
  a.speedtestUploadBytes == b.speedtestUploadBytes and
  a.speedtestTimeoutS == b.speedtestTimeoutS and
  a.displayRefreshS == b.displayRefreshS and
  a.retentionDays == b.retentionDays and
  a.startMinimized == b.startMinimized and
  a.showSpeedPill == b.showSpeedPill and
  a.speedPillUnit == b.speedPillUnit and
  a.dashboardSpeedUnit == b.dashboardSpeedUnit and
  a.speedTestUnit == b.speedTestUnit

proc defaultConfig*(): Config =
  Config(
    checkIntervalOnlineS: 5,
    checkIntervalOfflineS: 3,
    tcpTimeoutS: 3,
    offlineConfirmCycles: 2,
    hosts: @["1.1.1.1:443", "8.8.8.8:53",
             "cloudflare-dns.com:443", "one.one.one.one:53"],
    adapterName: "Wi-Fi",
    adapterMode: 0,
    adapterLuid: 0,
    trafficSampleIntervalS: 1,
    trafficFlushSamples: 15,
    speedtestEnabled: true,
    speedtestDownloadBytes: 5242880,
    speedtestUploadBytes: 1048576,
    speedtestTimeoutS: 45,
    displayRefreshS: 0.5,
    retentionDays: 180,
    startMinimized: false,
    showSpeedPill: true,
    speedPillUnit: 1,
    dashboardSpeedUnit: 0,
    speedTestUnit: 1,
  )

proc configPath*(): string =
  dataDir() / "NetEye_config.json"

proc applyJson*(cfg: var Config, node: JsonNode) =
  ## Update field cfg dari node JSON bila key-nya ada. Setiap field dijaga
  ## tipe: bila tipenya salah (mis. string untuk field angka), field itu
  ## mempertahankan nilainya sebelumnya (default) alih-alih melempar error
  ## yang membatalkan seluruh pemuatan.
  if "check_interval_online_s" in node and node["check_interval_online_s"].kind == JInt:
    cfg.checkIntervalOnlineS = node["check_interval_online_s"].getInt(10)
  if "check_interval_offline_s" in node and node["check_interval_offline_s"].kind == JInt:
    cfg.checkIntervalOfflineS = node["check_interval_offline_s"].getInt(5)
  if "tcp_timeout_s" in node and node["tcp_timeout_s"].kind == JInt:
    cfg.tcpTimeoutS = node["tcp_timeout_s"].getInt(3)
  if "offline_confirm_cycles" in node and node["offline_confirm_cycles"].kind == JInt:
    cfg.offlineConfirmCycles = node["offline_confirm_cycles"].getInt(2)
  if "hosts" in node and node["hosts"].kind == JArray:
    cfg.hosts = @[]
    for item in node["hosts"]:
      if item.kind == JString:
        cfg.hosts.add(item.getStr())
  if "adapter_name" in node and node["adapter_name"].kind == JString:
    cfg.adapterName = node["adapter_name"].getStr("Wi-Fi")
  if "adapter_mode" in node and node["adapter_mode"].kind == JInt:
    cfg.adapterMode = node["adapter_mode"].getInt(0)
  if "adapter_luid" in node and node["adapter_luid"].kind in {JInt, JFloat}:
    cfg.adapterLuid = uint64(node["adapter_luid"].getBiggestInt(0))
  if "traffic_sample_interval_s" in node and node["traffic_sample_interval_s"].kind == JInt:
    cfg.trafficSampleIntervalS = node["traffic_sample_interval_s"].getInt(3)
  if "traffic_flush_samples" in node and node["traffic_flush_samples"].kind == JInt:
    cfg.trafficFlushSamples = node["traffic_flush_samples"].getInt(5)
  if "speedtest_enabled" in node and node["speedtest_enabled"].kind == JBool:
    cfg.speedtestEnabled = node["speedtest_enabled"].getBool(true)
  if "speedtest_download_bytes" in node and node["speedtest_download_bytes"].kind == JInt:
    cfg.speedtestDownloadBytes = node["speedtest_download_bytes"].getInt(5242880)
  if "speedtest_upload_bytes" in node and node["speedtest_upload_bytes"].kind == JInt:
    cfg.speedtestUploadBytes = node["speedtest_upload_bytes"].getInt(1048576)
  if "speedtest_timeout_s" in node and node["speedtest_timeout_s"].kind == JInt:
    cfg.speedtestTimeoutS = node["speedtest_timeout_s"].getInt(45)
  if "display_refresh_s" in node and node["display_refresh_s"].kind in {JFloat, JInt}:
    cfg.displayRefreshS = node["display_refresh_s"].getFloat(1.5)
  if "retention_days" in node and node["retention_days"].kind == JInt:
    cfg.retentionDays = node["retention_days"].getInt(180)
  if "start_minimized" in node and node["start_minimized"].kind == JBool:
    cfg.startMinimized = node["start_minimized"].getBool(false)
  if "show_speed_pill" in node and node["show_speed_pill"].kind == JBool:
    cfg.showSpeedPill = node["show_speed_pill"].getBool(true)
  if "speed_pill_unit" in node and node["speed_pill_unit"].kind == JInt:
    cfg.speedPillUnit = node["speed_pill_unit"].getInt(1)
  if "dashboard_speed_unit" in node and node["dashboard_speed_unit"].kind == JInt:
    cfg.dashboardSpeedUnit = node["dashboard_speed_unit"].getInt(0)
  if "speed_test_unit" in node and node["speed_test_unit"].kind == JInt:
    cfg.speedTestUnit = node["speed_test_unit"].getInt(1)

proc isValidHostPort*(s: string): bool =
  ## true bila s berformat "host:port" dengan port 1..65535. Host non-empty
  ## dan port numerik wajib; host boleh nama domain atau IP.
  let idx = s.rfind(':')
  if idx <= 0 or idx == s.len - 1:
    return false
  let host = s[0 ..< idx]
  let portStr = s[(idx + 1) .. ^1]
  if host.len == 0:
    return false
  let port = try: parseInt(portStr) except CatchableError: return false
  port >= 1 and port <= 65535

proc normalizeConfig*(cfg: var Config) =
  ## Jepit setiap field ke rentang aman sehingga config rusak/ekstrem tidak
  ## bisa membuat loop engine membagi dengan nol atau melakukan I/O tak masuk
  ## akal. Pilihan pengguna yang valid dipertahankan apa adanya.
  let d = defaultConfig()
  cfg.checkIntervalOnlineS = clamp(cfg.checkIntervalOnlineS, 1, 3600)
  cfg.checkIntervalOfflineS = clamp(cfg.checkIntervalOfflineS, 1, 3600)
  cfg.tcpTimeoutS = clamp(cfg.tcpTimeoutS, 1, 30)
  cfg.offlineConfirmCycles = clamp(cfg.offlineConfirmCycles, 1, 20)
  # Buang host:port yang tidak valid; bila semuanya invalid, pakai default.
  cfg.hosts = cfg.hosts.filter(isValidHostPort)
  if cfg.hosts.len == 0:
    cfg.hosts = d.hosts
  if cfg.adapterName.len == 0:
    cfg.adapterName = d.adapterName
  cfg.adapterMode = clamp(cfg.adapterMode, 0, 2)
  if cfg.adapterMode != 1:
    cfg.adapterLuid = 0
  cfg.trafficSampleIntervalS = clamp(cfg.trafficSampleIntervalS, 1, 60)
  cfg.trafficFlushSamples = clamp(cfg.trafficFlushSamples, 1, 1000)
  cfg.speedtestDownloadBytes = clamp(cfg.speedtestDownloadBytes, 65536, 268435456)
  cfg.speedtestUploadBytes = clamp(cfg.speedtestUploadBytes, 65536, 268435456)
  cfg.speedtestTimeoutS = clamp(cfg.speedtestTimeoutS, 5, 300)
  cfg.displayRefreshS = clamp(cfg.displayRefreshS, 0.1, 60.0)
  # 0 berarti retensi tanpa batas (tidak pernah dipangkas) - sah.
  cfg.retentionDays = clamp(cfg.retentionDays, 0, 3650)
  cfg.speedPillUnit = clamp(cfg.speedPillUnit, 0, 2)
  cfg.dashboardSpeedUnit = clamp(cfg.dashboardSpeedUnit, 0, 2)
  cfg.speedTestUnit = clamp(cfg.speedTestUnit, 0, 2)

proc saveConfig*(path: string, cfg: Config)
proc loadConfig*(path: string): Config =
  ## Muat config dari file; jika tidak ada, tulis default lalu kembalikan.
  ## JSON rusak kembali ke default. Nilai di luar rentang dinormalisasi.
  result = defaultConfig()
  if fileExists(path):
    try:
      let content = readFile(path)
      let node = parseJson(content)
      if node.kind == JObject:
        applyJson(result, node)
        normalizeConfig(result)
    except CatchableError:
      result = defaultConfig()
  else:
    try:
      saveConfig(path, result)
    except CatchableError:
      discard

proc saveConfig*(path: string, cfg: Config) =
  ## Tulis cfg ke file JSON dengan indent=2.
  var node = newJObject()
  node["check_interval_online_s"] = %(cfg.checkIntervalOnlineS)
  node["check_interval_offline_s"] = %(cfg.checkIntervalOfflineS)
  node["tcp_timeout_s"] = %(cfg.tcpTimeoutS)
  node["offline_confirm_cycles"] = %(cfg.offlineConfirmCycles)
  var hostsArr = newJArray()
  for h in cfg.hosts:
    hostsArr.add(%h)
  node["hosts"] = hostsArr
  node["adapter_name"] = %(cfg.adapterName)
  node["adapter_mode"] = %(cfg.adapterMode)
  node["adapter_luid"] = %(cfg.adapterLuid)
  node["traffic_sample_interval_s"] = %(cfg.trafficSampleIntervalS)
  node["traffic_flush_samples"] = %(cfg.trafficFlushSamples)
  node["speedtest_enabled"] = %(cfg.speedtestEnabled)
  node["speedtest_download_bytes"] = %(cfg.speedtestDownloadBytes)
  node["speedtest_upload_bytes"] = %(cfg.speedtestUploadBytes)
  node["speedtest_timeout_s"] = %(cfg.speedtestTimeoutS)
  node["display_refresh_s"] = %(cfg.displayRefreshS)
  node["retention_days"] = %(cfg.retentionDays)
  node["start_minimized"] = %(cfg.startMinimized)
  node["show_speed_pill"] = %(cfg.showSpeedPill)
  node["speed_pill_unit"] = %(cfg.speedPillUnit)
  node["dashboard_speed_unit"] = %(cfg.dashboardSpeedUnit)
  node["speed_test_unit"] = %(cfg.speedTestUnit)
  # configPath() now points into %LOCALAPPDATA%\NetEye, which may not exist yet
  # (first run). Ensure the parent folder is there before writing.
  try:
    createDir(splitFile(path).dir)
  except CatchableError:
    discard
  atomicWriteFile(path, node.pretty(2))
