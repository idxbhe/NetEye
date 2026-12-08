# NetEye - Windows network monitor (GUI only).
#
# Release builds use --passL:-mwindows (see build.bat) so no console window is
# created. The Win32 entry point comes from stdlib's windows.nim.

import std/os

import nettime/config
import nettime/engine
import nettime/gui_win32
import nettime/resources

const ERROR_ALREADY_EXISTS = 183'u32

proc createMutexW(attrs: pointer, initiallyOwned: cint,
                  name: ptr uint16): pointer {.dynlib: "kernel32",
                    importc: "CreateMutexW", stdcall.}
proc getLastError(): cuint {.dynlib: "kernel32", importc: "GetLastError", stdcall.}

proc toWideAscii(s: string): seq[uint16] =
  result = newSeq[uint16](s.len + 1)
  for i, c in s:
    result[i] = uint16(ord(c))
  result[s.len] = 0'u16

# Held for the whole lifetime of the process: if a second NetEye instance is
# launched we restore the existing window (also from the tray) and exit.
var gSingleInstanceMutex: pointer = nil

proc acquireSingleInstance(): bool =
  let name = toWideAscii("Local\\NetEye.SingleInstance")
  gSingleInstanceMutex = createMutexW(nil, 1, cast[ptr uint16](addr name[0]))
  let err = getLastError()
  if gSingleInstanceMutex == nil or err == ERROR_ALREADY_EXISTS:
    return false
  true

proc engineThreadFunc(e: ptr Engine) {.thread.} =
  {.cast(gcsafe).}:
    e[].runLoop()

proc main() =
  if not acquireSingleInstance():
    discard notifyExistingInstance()
    return

  # Move config/DB/state written by older builds (beside the exe) into
  # %LOCALAPPDATA%\NetEye, then materialise embedded fonts + icon there.
  migrateLegacyData()
  extractEmbeddedAssets()

  let cfg = loadConfig(config.configPath())
  # "--tray" (registered by the autostart toggle) forces tray start for this
  # launch only; the user's start_minimized preference is untouched.
  var trayRequested = false
  for arg in commandLineParams():
    if arg == "--tray": trayRequested = true
  if cfg.startMinimized or trayRequested:
    setStartInTray(true)

  var engine = initEngine(cfg, dbPath(), statePath())
  # Wire settings-toggle persistence: toggles mutate cfg under cfgLock, then
  # hand it to this saver, which writes %LOCALAPPDATA%\NetEye\NetEye_config.json.
  engine.setCfgSaver(proc(c: Config) {.gcsafe.} =
    saveConfig(config.configPath(), c))
  var e = addr engine
  startSpeedTestThread(e)
  # Register the monitor thread so stopEngine can fully join it before
  # flushing/finalizing (prevents a runLoop sample racing the shutdown event).
  createThread(engine.engineThread, engineThreadFunc, e)
  engine.engineThreadStarted = true
  runGuiWin32(e)

  # Flush pending samples and the current day's usage on the way out.
  # stopEngine joins the speed-test worker AND the monitor loop.
  stopEngine(engine)

when isMainModule:
  main()
