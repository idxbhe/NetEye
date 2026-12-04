# Shared day boundaries for statistics and usage buckets.
# Keep the existing fixed UTC+7 convention independent of the Windows timezone.
const
  SecondsPerDay = 86400'i64
  LocalOffsetSeconds = 7'i64 * 3600

proc localDayStart*(timestamp: float64): int64 =
  ## Unix timestamp of midnight WIB containing a modern Unix timestamp.
  let shifted = int64(timestamp) + LocalOffsetSeconds
  shifted - shifted mod SecondsPerDay - LocalOffsetSeconds
