# Regression tests run without the GUI, network probes, or a production DB.
import std/[times, unittest]
import ../nettime/daytime

proc utcTimestamp(value: string): float64 =
  parse(value, "yyyy-MM-dd'T'HH:mm:ss", utc()).toTime().toUnix().float64

suite "UTC+7 day boundaries":
  test "the day changes exactly at midnight WIB":
    let midnight = utcTimestamp("2026-12-02T17:00:00")
    check localDayStart(midnight) == int64(midnight)

  test "the final fractional second stays in the previous day":
    let midnight = utcTimestamp("2026-12-02T17:00:00")
    let previous = utcTimestamp("2026-12-01T17:00:00")
    check localDayStart(midnight - 0.25) == int64(previous)

  test "the first fractional second belongs to the new day":
    let midnight = utcTimestamp("2026-12-02T17:00:00")
    check localDayStart(midnight + 0.25) == int64(midnight)

  test "UTC midnight does not reset the WIB day":
    let midnight = utcTimestamp("2026-12-02T00:00:00")
    let expected = utcTimestamp("2026-12-01T17:00:00")
    check localDayStart(midnight - 0.25) == int64(expected)
    check localDayStart(midnight) == int64(expected)
    check localDayStart(midnight + 0.25) == int64(expected)

  test "a month changes at midnight WIB":
    let boundary = utcTimestamp("2026-11-30T17:00:00")
    check localDayStart(boundary - 0.25) ==
      int64(utcTimestamp("2026-11-29T17:00:00"))
    check localDayStart(boundary) == int64(boundary)

  test "a year changes at midnight WIB":
    let boundary = utcTimestamp("2026-12-31T17:00:00")
    check localDayStart(boundary - 0.25) ==
      int64(utcTimestamp("2026-12-30T17:00:00"))
    check localDayStart(boundary) == int64(boundary)

  test "leap day follows the same midnight rule":
    let boundary = utcTimestamp("2024-02-28T17:00:00")
    check localDayStart(boundary - 0.25) ==
      int64(utcTimestamp("2024-02-27T17:00:00"))
    check localDayStart(boundary) == int64(boundary)
    let march = utcTimestamp("2024-02-29T17:00:00")
    check localDayStart(march) == int64(march)

  test "every hour in one WIB day uses the same bucket":
    let midnight = utcTimestamp("2026-12-02T17:00:00")
    for hour in 0 ..< 24:
      let timestamp = midnight + hour.float64 * 3600 + 0.75
      check localDayStart(timestamp) == int64(midnight)
      check localDayStart(localDayStart(timestamp).float64) == int64(midnight)
