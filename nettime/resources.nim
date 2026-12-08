# resources.nim - runtime data + embedded-asset locations.
#
# Two concerns live here:
#
# 1. User data (config, DB, live state, window position) lives under
#    %LOCALAPPDATA%\NetEye so the install folder under Program Files stays
#    read-only and the app never needs elevation to run. MigrateLegacyData()
#    moves files written by older builds (which stored them beside the exe).
#
# 2. Fonts and the app icon are embedded in the binary via staticRead and
#    extracted to %LOCALAPPDATA%\NetEye\assets on first run, so no font/icon
#    file ships in the install folder. The icon is ALSO a Win32 resource
#    (NetEye.rc -> NetEye_res.o, linked by build.bat); the file copy in
#    assets exists only because the GUI loads it with LR_LOADFROMFILE.
import std/os
import std/syncio
import std/atomics

const
  # Embedded at compile time; nothing on disk needs to ship with the app.
  # (The app icon is NOT here: it's a Win32 resource in the exe, loaded via
  # loadIconFromResource, so no .ico file is shipped or extracted.)
  latoRegularBytes* = staticRead("../Lato-Regular.ttf")
  latoBoldBytes* = staticRead("../Lato-Bold.ttf")
  settingNormalBytes* = staticRead("../setting_normal.png")
  settingHoverBytes* = staticRead("../setting_hover.png")
  settingDisableBytes* = staticRead("../setting_disable.png")
  backNormalBytes* = staticRead("../back_normal.png")
  backHoverBytes* = staticRead("../back_hover.png")
  backDisableBytes* = staticRead("../back_disable.png")
  downNormalBytes* = staticRead("../down_normal.png")
  downHoverBytes* = staticRead("../down_hover.png")
  downPressBytes* = staticRead("../down_press.png")

proc dataDir*(): string =
  ## %LOCALAPPDATA%\NetEye - writable per-user home for config/DB/state.
  result = getEnv("LOCALAPPDATA")
  if result.len == 0:
    result = getHomeDir() / "AppData" / "Local"
  result = result / "NetEye"

proc assetsDir*(): string = dataDir() / "assets"
proc fontsDir*(): string = assetsDir() / "fonts"
proc iconsDir*(): string = assetsDir() / "icons"

proc statePath*(): string = dataDir() / "NetEye_state.json"
proc dbPath*(): string = dataDir() / "NetEye.db"
proc windowPosPath*(): string = dataDir() / "NetEye_window.pos"

var gTmpSeq: Atomic[int]

proc atomicWriteFile*(path, content: string) =
  ## Tulis `content` ke `path` secara atomik: berkas sementara di direktori yang
  ## sama, flush ke disk, lalu rename menimpa. Crash di tengah tulis tidak bisa
  ## meninggalkan berkas separuh - pembaca hanya melihat versi lama atau versi
  ## baru yang utuh.
  ##
  ## Nama berkas sementara unik per panggilan, supaya dua penulis (mis. thread
  ## GUI dan thread monitor untuk berkas yang sama) tidak saling menimpa tmp.
  let tmp = path & ".tmp" & $gTmpSeq.fetchAdd(1)
  var f: File
  if not open(f, tmp, fmWrite):
    writeFile(path, content)      # fallback: masih lebih baik daripada gagal
    return
  try:
    f.write(content)
    f.flushFile()
  finally:
    f.close()
  try:
    moveFile(tmp, path)           # menimpa tujuan, atomik di NTFS
  except OSError:
    # Rename bisa gagal (mis. berkas dipegang antivirus): jangan buang data.
    try: writeFile(path, content) except CatchableError: discard
    try: removeFile(tmp) except CatchableError: discard

proc extractAsset(dest, bytes: string) =
  ## Write an embedded asset to disk on first run (no-op if already there).
  ## If the app is updated and the asset changes, delete the file under
  ## %LOCALAPPDATA%\NetEye\assets to force a re-extract.
  if fileExists(dest):
    return
  try:
    createDir(splitFile(dest).dir)
    writeFile(dest, bytes)
  except CatchableError:
    discard

proc extractEmbeddedAssets*() =
  ## Materialise embedded fonts and setting-gear icons under assetsDir(),
  ## each in its own subfolder so the runtime tree stays tidy.
  extractAsset(fontsDir() / "Lato-Regular.ttf", latoRegularBytes)
  extractAsset(fontsDir() / "Lato-Bold.ttf", latoBoldBytes)
  extractAsset(iconsDir() / "setting_normal.png", settingNormalBytes)
  extractAsset(iconsDir() / "setting_hover.png", settingHoverBytes)
  extractAsset(iconsDir() / "setting_disable.png", settingDisableBytes)
  extractAsset(iconsDir() / "back_normal.png", backNormalBytes)
  extractAsset(iconsDir() / "back_hover.png", backHoverBytes)
  extractAsset(iconsDir() / "back_disable.png", backDisableBytes)
  extractAsset(iconsDir() / "down_normal.png", downNormalBytes)
  extractAsset(iconsDir() / "down_hover.png", downHoverBytes)
  extractAsset(iconsDir() / "down_press.png", downPressBytes)

proc migrateLegacyData*() =
  ## Older builds stored config/DB/state beside the exe. Move any such files
  ## into dataDir() on first run so existing history isn't stranded. Safe to
  ## call every start: it only acts when a legacy file exists and the new one
  ## doesn't. The exe dir may be read-only (Program Files), so a failed move
  ## is swallowed.
  let exe = getAppFilename()
  if exe.len == 0:
    return
  let old = splitFile(exe).dir
  if old == dataDir():
    return
  createDir(dataDir())
  for name in ["NetEye_config.json", "NetEye_state.json",
               "NetEye_window.pos", "NetEye.db",
               "NetEye.db-wal", "NetEye.db-shm"]:
    let src = old / name
    let dst = dataDir() / name
    if fileExists(src) and not fileExists(dst):
      try:
        moveFile(src, dst)
      except CatchableError:
        discard
