# fmt.nim - helper format waktu & kecepatan (port 1:1 dari nettime.py).

import std/math
import std/strutils
import std/times

# Speed display modes. Stored as plain ints in NetEye_config.json so old
# configs and hand-edited files remain valid.
const
  SPEED_UNIT_BITS* = 0        # Mbps / kbps - bits per second, base 1000
  SPEED_UNIT_BYTES_1024* = 1  # MB/s / KB/s - bytes per second, base 1024
  SPEED_UNIT_BYTES_1000* = 2  # MB/s / KB/s - bytes per second, base 1000

proc fmtSec*(secIn: float64): string =
  ## "DDd HH:MM:SS" atau "HH:MM:SS" (dihapus jika 0 hari).
  let sec = max(0, int64(secIn))
  let d = sec div 86400
  let rem1 = sec mod 86400
  let h = rem1 div 3600
  let rem2 = rem1 mod 3600
  let m = rem2 div 60
  let s = rem2 mod 60
  if d > 0:
    return "$1d $2:$3:$4" % [$d, align($h, 2, '0'),
                              align($m, 2, '0'), align($s, 2, '0')]
  return "$1:$2:$3" % [align($h, 2, '0'),
                        align($m, 2, '0'), align($s, 2, '0')]

proc fmtSec*(secIn: int64): string =
  fmtSec(secIn.float64)

proc fmtDurShort*(secIn: float64): string =
  ## Contoh: "3h 12m" / "45m" / "30d 4h" / "40s"
  let sec = max(0, int64(secIn))
  if sec < 60:
    return $sec & "s"
  let d = sec div 86400
  let rem1 = sec mod 86400
  let h = rem1 div 3600
  let rem2 = rem1 mod 3600
  let m = rem2 div 60
  var parts: seq[string] = @[]
  if d > 0:
    parts.add($d & "d")
  if h > 0 or d > 0:
    parts.add($h & "h")
  parts.add($m & "m")
  result = parts.join(" ")

proc fmtDurShort*(secIn: int64): string =
  fmtDurShort(secIn.float64)

proc fmtBps*(bpsIn: float64): string =
  let bps = if bpsIn != bpsIn: 0.0 else: bpsIn  # NaN guard
  if bps >= 1_000_000.0:
    return (bps / 1_000_000.0).formatFloat(ffDecimal, 2) & " Mbps"
  if bps >= 1_000.0:
    return (bps / 1_000.0).formatFloat(ffDecimal, 1) & " kbps"
  return $int64(bps) & " bps"

proc fmtBps*(bpsIn: int64): string =
  fmtBps(bpsIn.float64)

proc fmtBytesPerSec*(bpsIn: float64, base: int = 1000): string =
  ## Format a bits/sec value as bytes/sec. Labels stay MB/s, KB/s, B/s
  ## regardless of base, matching the Windows-style display convention.
  let bps = if bpsIn != bpsIn: 0.0 else: max(0.0, bpsIn)  # NaN / negative guard
  let bytes = bps / 8.0
  let unit = base.float64
  if bytes >= unit * unit:
    return (bytes / (unit * unit)).formatFloat(ffDecimal, 2) & " MB/s"
  if bytes >= unit:
    return (bytes / unit).formatFloat(ffDecimal, 1) & " KB/s"
  return $int64(bytes) & " B/s"

proc fmtSpeed*(bps: float64, mode: int): string =
  ## Single entry point for every speed UI. `bps` is always bits/sec;
  ## conversion happens only at display time.
  case mode
  of SPEED_UNIT_BYTES_1024: fmtBytesPerSec(bps, 1024)
  of SPEED_UNIT_BYTES_1000: fmtBytesPerSec(bps, 1000)
  else: fmtBps(bps)

proc speedUnitLabel*(mode: int): string =
  case mode
  of SPEED_UNIT_BYTES_1024: "MB/s / KB/s (1024)"
  of SPEED_UNIT_BYTES_1000: "MB/s / KB/s (1000)"
  else: "Mbps / kbps"

proc speedUnitPlaceholder*(mode: int): string =
  case mode
  of SPEED_UNIT_BYTES_1024, SPEED_UNIT_BYTES_1000: "-- MB/s"
  else: "-- Mbps"

proc fmtMs*(ms: float64): string =
  ## Latency with a sensible number of decimals.
  if ms >= 100.0:
    (ms).formatFloat(ffDecimal, 0) & " ms"
  else:
    max(0.0, ms).formatFloat(ffDecimal, 1) & " ms"

proc fmtBytes*(bytesIn: float64, base: int = 1000): string =
  ## Format a byte volume: "1.25 GB", "340.5 MB", "12.3 KB", "999 B".
  ## Decimal (1000) by default; pass 1024 for the Windows-style convention.
  let bytes = if bytesIn != bytesIn: 0.0 else: max(0.0, bytesIn)
  let unit = base.float64
  if bytes >= unit * unit * unit * unit:
    return (bytes / (unit * unit * unit * unit)).formatFloat(ffDecimal, 2) & " TB"
  if bytes >= unit * unit * unit:
    return (bytes / (unit * unit * unit)).formatFloat(ffDecimal, 2) & " GB"
  if bytes >= unit * unit:
    return (bytes / (unit * unit)).formatFloat(ffDecimal, 1) & " MB"
  if bytes >= unit:
    return (bytes / unit).formatFloat(ffDecimal, 1) & " KB"
  return $int64(bytes) & " B"

proc fmtBytes*(bytesIn: int64, base: int = 1000): string =
  fmtBytes(bytesIn.float64, base)

proc fmtBytes*(bytesIn: uint64, base: int = 1000): string =
  fmtBytes(bytesIn.float64, base)

proc fmtSize*(bytesIn: uint64, mode: int): string =
  ## Byte volume rendered with the same base as the selected speed unit.
  case mode
  of SPEED_UNIT_BYTES_1024: fmtBytes(bytesIn, 1024)
  of SPEED_UNIT_BYTES_1000: fmtBytes(bytesIn, 1000)
  else: fmtBytes(bytesIn, 1000)

proc fmtTs*(ts: int64): string =
  ## "YYYY-MM-DD HH:MM:SS" (local time)
  fromUnix(ts).local().format("yyyy-MM-dd HH:mm:ss")

proc fmtTsShort*(ts: int64): string =
  ## "HH:MM:SS" (local time)
  fromUnix(ts).local().format("HH:mm:ss")

proc bar*(value: float64, peak: float64, width = 30): string =
  ## Bar "#" sebanyak n karakter, proporsional terhadap peak.
  if peak == 0.0:
    return ""
  let ratio = max(0.0, min(1.0, value / peak))
  let n = round(ratio * width.float64).int
  result = ""
  for _ in 0 ..< n:
    result.add('#')
