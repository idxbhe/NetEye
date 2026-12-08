# gui_win32.nim - Win32 GUI: dark dashboard drawn directly into a back-buffered
# DC (GDI + GDI+ for antialiasing).
#
# The whole client area is painted by hand; there is no retained control tree.
# Rounded cards, live throughput meters and the rolling taskbar speed pill are
# all drawn here. Runtime dependencies beyond this file: sqlite3_64.dll and,
# for HTTPS speed tests, the OpenSSL 3 DLLs (see nettime.nim / README.md).

import std/math
import std/strutils
import std/times
import std/locks
import std/os
import std/syncio

import config
import engine
import fmt
import resources
import speedtest
import storage
import traffic
import daytime

# ---------------------------------------------------------------------------
# Win32 types
# ---------------------------------------------------------------------------
type
  WndClassEx = object
    cbSize: cuint
    style: cuint
    lpfnWndProc: pointer
    cbClsExtra: cint
    cbWndExtra: cint
    hInstance: pointer
    hIcon: pointer
    hCursor: pointer
    hbrBackground: pointer
    lpszMenuName: ptr uint16
    lpszClassName: ptr uint16
    hIconSm: pointer

  MsgStruct = object
    hwnd: pointer
    message: cuint
    wParam: uint
    lParam: int
    time: cuint
    ptX: cint
    ptY: cint

  RectStruct = object
    left: cint
    top: cint
    right: cint
    bottom: cint

  PaintStruct = object
    hdc: pointer
    fErase: cint
    rcPaint: RectStruct
    fRestore: cint
    fIncUpdate: cint
    rgbReserved: array[0 .. 31, uint8]

  TriVertex = object
    x: cint
    y: cint
    red: uint16
    green: uint16
    blue: uint16
    alpha: uint16

  GradientRect = object
    a: cuint
    b: cuint

  PointStruct = object
    x: cint
    y: cint

  TrackMouseEventStruct = object
    cbSize: cuint
    dwFlags: cuint
    hwndTrack: pointer
    dwHoverTime: cuint

  GuiScreen = enum
    scDashboard, scSpeedTest, scSettings

  AppBarData = object
    cbSize: cuint
    hWnd: pointer
    uCallbackMessage: cuint
    uEdge: cuint
    rc: RectStruct
    lParam: int

  IconInfo = object
    fIcon: cint
    xHotspot: cuint
    yHotspot: cuint
    hbmMask: pointer
    hbmColor: pointer

  NotifyIconDataW = object
    cbSize: cuint
    hWnd: pointer
    uID: cuint
    uFlags: cuint
    uCallbackMessage: cuint
    hIcon: pointer
    szTip: array[0 .. 127, uint16]
    dwState: cuint
    dwStateMask: cuint
    szInfo: array[0 .. 255, uint16]
    uTimeoutOrVersion: cuint
    szInfoTitle: array[0 .. 63, uint16]
    dwInfoFlags: cuint
    guidItem: array[0 .. 15, uint8]
    hBalloonIcon: pointer

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
const
  SW_HIDE = 0
  SW_SHOW = 5
  SW_RESTORE = 9
  WM_NULL = 0x0000
  WM_CREATE = 0x0001
  WM_NCHITTEST = 0x0084
  HTTRANSPARENT = -1
  HTCLIENT = 1
  HTCAPTION = 2
  WM_NCMOUSEMOVE = 0x00A0
  WM_NCLBUTTONDBLCLK = 0x00A3
  WM_MOUSEMOVE = 0x0200
  WM_LBUTTONDOWN = 0x0201
  WM_MOUSELEAVE = 0x02A3
  TME_LEAVE = 0x00000002
  WM_DESTROY = 0x0002
  WM_PAINT = 0x000F
  WM_CLOSE = 0x0010
  WM_ERASEBKGND = 0x0014
  WM_SIZE = 0x0005
  WM_SYSCOMMAND = 0x0112
  WM_COMMAND = 0x0111
  WM_TIMER = 0x0113
  SC_MINIMIZE = 0xF020
  WM_LBUTTONUP = 0x0202
  WM_LBUTTONDBLCLK = 0x0203
  WM_RBUTTONUP = 0x0205
  WM_USER = 0x0400
  WM_TRAYICON = WM_USER + 1
  WM_APP = 0x8000
  WM_APP_RESTORE = WM_APP + 1
  WM_APP_ZORDER = WM_APP + 2   # posted by the WinEvent hook thread
  WM_QUIT = 0x0012
  WM_CAPTURECHANGED = 0x0215
  WM_SETTINGCHANGE = 0x001A
  WM_THEMECHANGED = 0x031A
  SIZE_MINIMIZED = 6
  SIZE_RESTORED = 0
  SIZE_MAXIMIZED = 2
  SIZE_MAXSHOW = 3
  SIZE_MAXHIDE = 4

  NIM_ADD = 0
  NIM_DELETE = 2
  NIF_MESSAGE = 0x1
  NIF_ICON = 0x2
  NIF_TIP = 0x4
  TPM_RIGHTBUTTON = 0x2
  MF_STRING = 0
  IDI_APPLICATION = 32512

  WS_OVERLAPPED = 0x00000000
  WS_POPUP = 0x80000000
  WS_CAPTION = 0x00C00000
  WS_SYSMENU = 0x00080000
  WS_MINIMIZEBOX = 0x00020000
  WS_VISIBLE = 0x10000000

  WS_CHILD = 0x40000000
  WS_EX_TRANSPARENT = 0x00000020
  WS_EX_TOOLWINDOW = 0x00000080
  WS_EX_APPWINDOW = 0x00040000   # borderless window still gets a taskbar button
  WS_EX_TOPMOST = 0x00000008
  WS_EX_NOACTIVATE = 0x08000000
  WS_EX_LAYERED = 0x00080000
  LWA_COLORKEY = 0x00000001

  GWLP_HWNDPARENT = -8
  GWL_EXSTYLE = -20
  GW_HWNDPREV = 3
  SWP_NOOWNERZORDER = 0x0200

  # WinEvent hooks (event-driven taskbar Z-order monitoring)
  EVENT_SYSTEM_FOREGROUND = 0x0003
  EVENT_OBJECT_REORDER = 0x8004
  WINEVENT_OUTOFCONTEXT = 0x0000
  WINEVENT_SKIPOWNPROCESS = 0x0002

  HKEY_CURRENT_USER = 0x80000001
  KEY_READ = 0x00020019
  KEY_WRITE = 0x00020006
  REG_SZ = 1

  SWP_NOSIZE = 0x0001
  SWP_NOMOVE = 0x0002
  SWP_NOZORDER = 0x0004
  SWP_NOACTIVATE = 0x0010

  ABM_GETTASKBARPOS = 5
  ABE_LEFT = 0
  ABE_TOP = 1
  ABE_RIGHT = 2
  ABE_BOTTOM = 3

  CS_HREDRAW = 0x0002
  CS_VREDRAW = 0x0001
  IDC_ARROW = 32512

  TRANSPARENT = 1
  SRCCOPY = 0x00CC0020
  PS_SOLID = 0
  NULL_BRUSH = 5
  DI_NORMAL = 3
  SM_CXSCREEN = 0
  SM_CYSCREEN = 1
  SM_CXICON = 11         # system large icon width (usually 32)
  SM_CXSMICON = 49       # system small icon width (usually 16)
  SM_XVIRTUALSCREEN = 76
  SM_YVIRTUALSCREEN = 77
  SM_CXVIRTUALSCREEN = 78
  SM_CYVIRTUALSCREEN = 79
  IMAGE_ICON = 1
  LR_LOADFROMFILE = 0x0010

  DT_LEFT = 0x00000000
  DT_CENTER = 0x00000001
  DT_RIGHT = 0x00000002
  DT_VCENTER = 0x00000004
  DT_END_ELLIPSIS = 0x00008000
  DT_SINGLELINE = 0x00000020
  DT_NOPREFIX = 0x00000800
  DT_TOP = 0x00000000
  DT_CALCRECT = 0x00000400
  DT_WORDBREAK = 0x00000010

  GRADIENT_FILL_RECT_V = 1

  FW_NORMAL = 400
  FW_SEMIBOLD = 600
  FW_BOLD = 700
  OUT_TT_PRECIS = 4
  CLIP_DEFAULT_PRECIS = 0
  CLEARTYPE_QUALITY = 5
  ANTIALIASED_QUALITY = 4
  DEFAULT_PITCH = 0
  FF_SWISS = 0x22
  CW_USEDEFAULT = -2147483648
  # GDI+ smoothing / units (for anti-aliased circles)
  GDIP_SMOOTH_HIGH_QUALITY = 2
  GDIP_UNIT_PIXEL = 2

  WIN_W = 470
  WIN_H = 660

  # Custom titlebar geometry (compact band; the app icon is drawn in it).
  TITLE_H = 40
  TB_BTN_W = 40
  TB_BTN_H = 26
  TB_BTN_Y = 6
  TB_CLOSE_X = WIN_W - 10 - TB_BTN_W
  TB_MIN_X = TB_CLOSE_X - 4 - TB_BTN_W
  # Setting gear: frame hover sama dengan minimize/exit (40x26), tepat di kiri minimize
  GEAR_BTN_W = TB_BTN_W      # 40
  GEAR_BTN_H = TB_BTN_H      # 26
  GEAR_BTN_X = TB_MIN_X - GEAR_BTN_W
  GEAR_BTN_Y = TB_BTN_Y
  # Ikon di tengah frame dengan padding
  GEAR_ICON_W = 16
  GEAR_ICON_H = 16
  GEAR_ICON_X = GEAR_BTN_X + (GEAR_BTN_W - GEAR_ICON_W) div 2
  GEAR_ICON_Y = GEAR_BTN_Y + (GEAR_BTN_H - GEAR_ICON_H) div 2

  # Client-area buttons
  UI_NONE = 0
  UI_RUN = 1          # dashboard: open speed test
  UI_START = 2        # test screen: start / cancel
  UI_BACK = 3         # test screen: back to dashboard
  # Dashboard RUN button lives in the top Speed Test card. These MUST match
  # the coordinates passed to uiButton in renderDashboard, otherwise the
  # clickable region stays at the old bottom-of-screen spot.
  BTN_DASH_X = 40
  BTN_DASH_Y = 90   # center vertikal sejajar group teks di kanan (ping/↓↑)
  BTN_DASH_W = 140
  BTN_DASH_H = 30
  BTN_START_X = 22
  BTN_START_Y = 456
  BTN_START_W = 426    # full card width: START/CANCEL spans the card
  BTN_START_H = 44

  # Settings screen: two toggles + four speed-unit / adapter rows + back.
  # The Speed test flag stays in the config but no longer has a row here.
  UI_SET_AUTORUN = 4     # Start with Windows (as tray)
  UI_SET_SPEEDPILL = 5   # Speed indicator on taskbar
  UI_SET_PILL_UNIT = 6   # Taskbar speed pill unit (dropdown)
  UI_SET_DASH_UNIT = 7   # Dashboard / history / console unit (dropdown)
  UI_SET_TEST_UNIT = 8   # Speed-test screen result unit (dropdown)
  UI_SET_ADAPTER = 9     # Network adapter source (dropdown)
  UI_SET_SPEEDTEST = 10  # Fitur speed test on/off (tanpa baris di layar)
  # Row Y/H are derived at runtime: an entry is exactly as tall as its wrapped
  # description, so text can never run underneath a toggle or a dropdown.
  BTN_SET_ROW1_X = 22
  BTN_SET_ROW1_Y = 90
  BTN_SET_ROW_W = 426
  SET_TEXT_X = 40         # left edge of title and description text
  SET_PAD_TOP = 7         # space above the title
  SET_TITLE_H = 17        # one title line
  SET_DESC_GAP = 1        # title -> description
  SET_DESC_LINE_H = 15    # one description line (detail font)
  SET_PAD_BOTTOM = 7      # space under the description
  SET_ROW_GAP = 13        # vertical padding between entries
  SET_TOGGLE_ZONE = 56    # toggle (34) + right margin (22)
  SET_FIELD_ZONE = 170    # dropdown field (140) + margins
  SET_TEXT_GAP = 14       # gap between text and the control zone
  # Back affordance fused with the page title ("< Settings"): the chevron sits
  # inline before the heading and the hover box wraps the whole cluster.
  SET_HDR_X = 16          # hover box left edge (chevron keeps a 6 px inset)
  SET_HDR_Y = 50
  SET_HDR_H = 28
  SET_HDR_W = 141
  SET_HDR_ICON_X = 22
  SET_HDR_ICON_Y = 56
  SET_HDR_TEXT_X = 42
  SET_HDR_TEXT_W = 108
  SET_BACK_DEFAULT_Y = 464  # default only; the real Y follows the last entry

type
  SetKind = enum skToggle, skDropdown
  SetEntry = object
    id: int
    kind: SetKind
    title: string
    desc: string

const
  SET_ENTRIES = [
    SetEntry(id: UI_SET_AUTORUN, kind: skToggle,
             title: "Start with Windows (as tray)",
             desc: "Launch NetEye hidden in the tray when you sign in."),
    SetEntry(id: UI_SET_SPEEDPILL, kind: skToggle,
             title: "Speed indicator on taskbar",
             desc: "Live download / upload speeds beside the tray clock."),
    SetEntry(id: UI_SET_PILL_UNIT, kind: skDropdown,
             title: "Taskbar speed unit",
             desc: "Display unit for the taskbar speed pill."),
    SetEntry(id: UI_SET_DASH_UNIT, kind: skDropdown,
             title: "Dashboard speed unit",
             desc: "Traffic, history and dashboard output."),
    SetEntry(id: UI_SET_TEST_UNIT, kind: skDropdown,
             title: "Speed test result unit",
             desc: "Numbers shown on the speed test screen."),
    SetEntry(id: UI_SET_ADAPTER, kind: skDropdown,
             title: "Network adapter",
             desc: "Auto follows the active route; pick one or all adapters."),
  ]

  PILL_W = 196
  PILL_H = 30

proc rgb(r, g, b: int): cuint =
  cuint(r or (g shl 8) or (b shl 16))

# -- palette: deep navy dashboard --
const
  C_BG       = rgb(12, 16, 25)    # page
  C_TITLE    = rgb(18, 23, 34)    # custom titlebar band
  C_CARD     = rgb(22, 28, 41)    # card body
  C_CARD_TOP = rgb(29, 36, 52)    # card gradient top
  C_STROKE   = rgb(43, 53, 73)    # hairline borders
  C_TEXT     = rgb(233, 237, 246) # primary text
  C_MUTED    = rgb(145, 155, 176) # secondary text
  C_DIM      = rgb(96, 106, 128)  # tertiary text
  C_GREEN    = rgb(46, 204, 113)
  C_RED      = rgb(255, 94, 94)
  C_BLUE     = rgb(77, 163, 255)
  C_PURPLE   = rgb(179, 136, 255)
  C_YELLOW   = rgb(241, 196, 15)
  C_TRACK    = rgb(38, 47, 65)

# ---------------------------------------------------------------------------
# Win32 FFI
# ---------------------------------------------------------------------------
{.push stdcall.}
proc registerClassExW(wc: ptr WndClassEx): uint16 {.dynlib: "user32", importc: "RegisterClassExW".}
proc createWindowExW(exStyle: cuint, cls: ptr uint16, name: ptr uint16,
  style: cuint, x: cint, y: cint, w: cint, h: cint, parent: pointer,
  menu: pointer, inst: pointer, param: pointer): pointer {.dynlib: "user32", importc: "CreateWindowExW".}
proc showWindow(h: pointer, cmd: cint): cint {.dynlib: "user32", importc: "ShowWindow".}
proc updateWindow(h: pointer): cint {.dynlib: "user32", importc: "UpdateWindow".}
proc getMessageW(msg: ptr MsgStruct, h: pointer, mn, mx: cuint): cint {.dynlib: "user32", importc: "GetMessageW".}
proc translateMessage(msg: ptr MsgStruct): cint {.dynlib: "user32", importc: "TranslateMessage".}
proc dispatchMessageW(msg: ptr MsgStruct): cuint {.dynlib: "user32", importc: "DispatchMessageW".}
proc postQuitMessage(code: cint) {.dynlib: "user32", importc: "PostQuitMessage".}
proc postMessageW(h: pointer, msg: cuint, wp: uint, lp: int): cint {.
  dynlib: "user32", importc: "PostMessageW".}
proc sendMessageW(h: pointer, msg: cuint, wp: uint, lp: int): int {.
  dynlib: "user32", importc: "SendMessageW".}
proc defWindowProcW(h: pointer, msg: cuint, wp: uint, lp: int): int {.dynlib: "user32", importc: "DefWindowProcW".}
proc setTimer(h: pointer, id: cuint, ms: cuint, fn: pointer): uint {.dynlib: "user32", importc: "SetTimer".}
proc killTimer(h: pointer, id: uint): cint {.dynlib: "user32", importc: "KillTimer".}
proc loadCursorW(inst: pointer, name: pointer): pointer {.dynlib: "user32", importc: "LoadCursorW".}
proc invalidateRect(h: pointer, r: ptr RectStruct, erase: cint): cint {.dynlib: "user32", importc: "InvalidateRect".}
proc beginPaint(h: pointer, ps: ptr PaintStruct): pointer {.dynlib: "user32", importc: "BeginPaint".}
proc endPaint(h: pointer, ps: ptr PaintStruct): cint {.dynlib: "user32", importc: "EndPaint".}
proc getSystemMetrics(index: cint): cint {.dynlib: "user32", importc: "GetSystemMetrics".}
proc getClientRect(h: pointer, r: ptr RectStruct): cint {.dynlib: "user32", importc: "GetClientRect".}
proc setProcessDPIAware(): cint {.dynlib: "user32", importc: "SetProcessDPIAware".}
proc setWindowPos(h, after: pointer, x, y, cx, cy: cint, flags: cuint): cint {.
  dynlib: "user32", importc: "SetWindowPos".}
proc getDC(h: pointer): pointer {.dynlib: "user32", importc: "GetDC".}
proc releaseDC(h, dc: pointer): cint {.dynlib: "user32", importc: "ReleaseDC".}
proc createPopupMenu(): pointer {.dynlib: "user32", importc: "CreatePopupMenu".}
proc appendMenuW(menu: pointer, flags, id: cuint, caption: ptr uint16): cint {.
  dynlib: "user32", importc: "AppendMenuW".}
proc trackPopupMenu(menu: pointer, flags: cuint, x, y, reserved: cint,
  hwnd: pointer, rect: ptr RectStruct): cint {.dynlib: "user32", importc: "TrackPopupMenu".}
proc getCursorPos(pt: ptr PointStruct): cint {.dynlib: "user32", importc: "GetCursorPos".}
proc clientToScreen(hwnd: pointer, p: ptr PointStruct): cint {.
  dynlib: "user32", importc: "ClientToScreen".}
proc trackMouseEvent(tme: ptr TrackMouseEventStruct): cint {.dynlib: "user32", importc: "TrackMouseEvent".}
proc setForegroundWindow(h: pointer): cint {.dynlib: "user32", importc: "SetForegroundWindow".}
proc loadIconW(inst: pointer, name: pointer): pointer {.dynlib: "user32", importc: "LoadIconW".}
proc loadImageW(inst: pointer, name: ptr uint16, typ: cuint, cx, cy: cint,
  fuLoad: cuint): pointer {.dynlib: "user32", importc: "LoadImageW".}
proc drawIconEx(hdc: pointer, x, y: cint, icon: pointer, cx, cy: cint,
  step: cuint, br: pointer, flags: cuint): cint {.
  dynlib: "user32", importc: "DrawIconEx".}
proc createIconIndirect(info: ptr IconInfo): pointer {.dynlib: "user32", importc: "CreateIconIndirect".}
proc destroyIcon(icon: pointer): cint {.dynlib: "user32", importc: "DestroyIcon".}
proc destroyMenu(menu: pointer): cint {.dynlib: "user32", importc: "DestroyMenu".}
proc destroyWindow(h: pointer): cint {.dynlib: "user32", importc: "DestroyWindow".}
proc getModuleHandleW(name: pointer): pointer {.dynlib: "kernel32", importc: "GetModuleHandleW".}
proc getModuleFileNameW(hModule: pointer, buf: ptr uint16, size: cuint): cuint {.dynlib: "kernel32", importc: "GetModuleFileNameW".}
# WLAN API - dipakai untuk membaca SSID jaringan yang sedang tersambung.
proc wlanOpenHandle(ver: cint, reserved: pointer, negVer: ptr cint,
  handle: ptr pointer): cint {.dynlib: "wlanapi", importc: "WlanOpenHandle".}
proc wlanEnumInterfaces(handle, reserved: pointer, list: ptr pointer): cint {.
  dynlib: "wlanapi", importc: "WlanEnumInterfaces".}
proc wlanQueryInterface(handle, guid: pointer, opcode: cint, reserved: pointer,
  size: ptr cint, data: ptr pointer, reason: ptr cint): cint {.
  dynlib: "wlanapi", importc: "WlanQueryInterface".}
proc wlanFreeMemory(mem: pointer) {.dynlib: "wlanapi", importc: "WlanFreeMemory".}
proc wlanCloseHandle(handle, reserved: pointer): cint {.
  dynlib: "wlanapi", importc: "WlanCloseHandle".}
proc setWindowRgn(h, rgn: pointer, redraw: cint): cint {.dynlib: "user32", importc: "SetWindowRgn".}
proc findWindowW(cls, name: ptr uint16): pointer {.dynlib: "user32", importc: "FindWindowW".}
proc getWindowRect(h: pointer, r: ptr RectStruct): cint {.dynlib: "user32", importc: "GetWindowRect".}
proc enumChildWindows(h: pointer, cb: pointer, param: int): cint {.
  dynlib: "user32", importc: "EnumChildWindows".}
proc getClassNameW(h: pointer, cls: ptr uint16, max: cint): cint {.
  dynlib: "user32", importc: "GetClassNameW".}
proc isWindow(h: pointer): cint {.dynlib: "user32", importc: "IsWindow".}
proc isWindowVisible(h: pointer): cint {.dynlib: "user32", importc: "IsWindowVisible".}
proc getWindow(h: pointer, cmd: cint): pointer {.dynlib: "user32", importc: "GetWindow".}
proc getWindowLongPtrW(h: pointer, index: cint): int {.
  dynlib: "user32", importc: "GetWindowLongPtrW".}
proc setWindowLongPtrW(h: pointer, index: cint, value: int): int {.
  dynlib: "user32", importc: "SetWindowLongPtrW".}
proc setCapture(h: pointer): pointer {.dynlib: "user32", importc: "SetCapture".}
proc releaseCapture(): cint {.dynlib: "user32", importc: "ReleaseCapture".}
proc setLayeredWindowAttributes(h: pointer, key: cuint, alpha: uint8,
  flags: cuint): cint {.dynlib: "user32", importc: "SetLayeredWindowAttributes".}
proc setWinEventHook(eventMin, eventMax: cuint, hmod: pointer, cb: pointer,
                     pid, tid: cuint, flags: cuint): pointer {.
  dynlib: "user32", importc: "SetWinEventHook".}
proc unhookWinEvent(h: pointer): cint {.dynlib: "user32", importc: "UnhookWinEvent".}
proc getDesktopWindow(): pointer {.dynlib: "user32", importc: "GetDesktopWindow".}
proc peekMessageW(msg: ptr MsgStruct, h: pointer, mn, mx, remove: cuint): cint {.
  dynlib: "user32", importc: "PeekMessageW".}
proc postThreadMessageW(tid: cuint, msg: cuint, wp: uint, lp: int): cint {.
  dynlib: "user32", importc: "PostThreadMessageW".}
proc getCurrentThreadId(): cuint {.dynlib: "kernel32", importc: "GetCurrentThreadId".}
proc getWindowBand(h: pointer, band: ptr cuint): cint {.
  dynlib: "user32", importc: "GetWindowBand".}
{.pop.}
# Registry (detect light/dark taskbar theme so the pill blends in).
proc regOpenKeyExW(key: pointer, sub: ptr uint16, opts, sam: cuint,
  outKey: ptr pointer): cint {.dynlib: "advapi32", importc: "RegOpenKeyExW", stdcall.}
proc regQueryValueExW(key: pointer, name: ptr uint16, reserved: ptr cint,
  typ: ptr cuint, data: ptr uint8, size: ptr cuint): cint {.
  dynlib: "advapi32", importc: "RegQueryValueExW", stdcall.}
proc regCloseKey(key: pointer): cint {.dynlib: "advapi32", importc: "RegCloseKey", stdcall.}
proc regSetValueExW(key: pointer, name: ptr uint16, reserved: cuint,
  typ: cuint, data: ptr uint8, size: cuint): cint {.
  dynlib: "advapi32", importc: "RegSetValueExW", stdcall.}
proc regDeleteValueW(key: pointer, name: ptr uint16): cint {.
  dynlib: "advapi32", importc: "RegDeleteValueW", stdcall.}
proc regCreateKeyExW(parent: pointer, sub: ptr uint16, reserved: cuint,
  cls: ptr uint16, opts: cuint, sam: cuint, sec: pointer,
  outKey: ptr pointer, disp: ptr cuint): cint {.
  dynlib: "advapi32", importc: "RegCreateKeyExW", stdcall.}
proc shellNotifyIconW(msg: cuint, data: ptr NotifyIconDataW): cint {.
  dynlib: "shell32", importc: "Shell_NotifyIconW", stdcall.}
proc shAppBarMessage(msg: cuint, data: ptr AppBarData): uint {.
  dynlib: "shell32", importc: "SHAppBarMessage", stdcall.}
# Dark title bar on Windows 10 1809+ (harmless no-op on older builds).
proc dwmSetWindowAttribute(hwnd: pointer, attr: cuint, value: ptr cint,
  size: cuint): cint {.dynlib: "dwmapi", importc: "DwmSetWindowAttribute", stdcall.}

type
  GdiplusStartupInput = object
    gdiplusVersion: uint32
    debugEventCallback: pointer
    suppressBackgroundThread: cint
    suppressExternalCodecs: cint

# GDI+ flat API: GDI Ellipse/Pie are always aliased; GDI+ draws with AA.
proc gdiplusStartup(token: ptr culong, input: ptr GdiplusStartupInput,
  output: pointer): cint {.dynlib: "gdiplus", importc: "GdiplusStartup".}
proc gdiplusShutdown(token: culong) {.dynlib: "gdiplus", importc: "GdiplusShutdown".}
proc gdipCreateFromHdc(hdc: pointer, gfx: ptr pointer): cint {.
  dynlib: "gdiplus", importc: "GdipCreateFromHDC".}
proc gdipDeleteGraphics(gfx: pointer): cint {.dynlib: "gdiplus", importc: "GdipDeleteGraphics".}
proc gdipSetSmoothingMode(gfx: pointer, mode: cint): cint {.
  dynlib: "gdiplus", importc: "GdipSetSmoothingMode".}
proc gdipCreatePen1(color: cuint, width: cfloat, unit: cint,
  pen: ptr pointer): cint {.dynlib: "gdiplus", importc: "GdipCreatePen1".}
proc gdipDeletePen(pen: pointer): cint {.dynlib: "gdiplus", importc: "GdipDeletePen".}
proc gdipCreateSolidFill(color: cuint, brush: ptr pointer): cint {.
  dynlib: "gdiplus", importc: "GdipCreateSolidFill".}
proc gdipDeleteBrush(brush: pointer): cint {.dynlib: "gdiplus", importc: "GdipDeleteBrush".}
proc gdipFillEllipse(gfx, brush: pointer, x, y, w, h: cfloat): cint {.
  dynlib: "gdiplus", importc: "GdipFillEllipse".}
proc gdipDrawEllipse(gfx, pen: pointer, x, y, w, h: cfloat): cint {.
  dynlib: "gdiplus", importc: "GdipDrawEllipse".}
proc gdipFillRectangle(gfx, brush: pointer, x, y, w, h: cfloat): cint {.
  dynlib: "gdiplus", importc: "GdipFillRectangle".}
proc gdipDrawLine(gfx, pen: pointer, x1, y1, x2, y2: cfloat): cint {.
  dynlib: "gdiplus", importc: "GdipDrawLine".}
proc gdipDrawArc(gfx, pen: pointer, x, y, w, h, start, sweep: cfloat): cint {.
  dynlib: "gdiplus", importc: "GdipDrawArc".}

# GDI+ image loading + drawing (PNG with alpha).
proc gdipLoadImageFromFile(filename: ptr uint16, image: ptr pointer): cint {.
  dynlib: "gdiplus", importc: "GdipLoadImageFromFile".}
proc gdipGetImageWidth(image: pointer, width: ptr uint): cint {.
  dynlib: "gdiplus", importc: "GdipGetImageWidth".}
proc gdipGetImageHeight(image: pointer, height: ptr uint): cint {.
  dynlib: "gdiplus", importc: "GdipGetImageHeight".}
proc gdipDrawImageI(gfx: pointer, image: pointer, x, y: cint): cint {.
  dynlib: "gdiplus", importc: "GdipDrawImageI".}
proc gdipDisposeImage(image: pointer): cint {.
  dynlib: "gdiplus", importc: "GdipDisposeImage".}

# Font embedding: load custom TTF from app dir at runtime via GDI32.
const FR_PRIVATE = 0x10'u32
proc addFontResourceExW(name: ptr uint16, fl: cuint, pdv: pointer): cuint {.
  dynlib: "gdi32", importc: "AddFontResourceExW", stdcall.}
proc removeFontResourceExW(name: ptr uint16, fl: cuint, pdv: pointer): cint {.
  dynlib: "gdi32", importc: "RemoveFontResourceExW", stdcall.}

{.push stdcall.}
proc createSolidBrush(color: cuint): pointer {.dynlib: "gdi32", importc: "CreateSolidBrush".}
proc getStockObject(index: cint): pointer {.dynlib: "gdi32", importc: "GetStockObject".}
proc createPen(style, width: cint, color: cuint): pointer {.dynlib: "gdi32", importc: "CreatePen".}
proc selectObject(dc, obj: pointer): pointer {.dynlib: "gdi32", importc: "SelectObject".}
proc deleteObject(obj: pointer): cint {.dynlib: "gdi32", importc: "DeleteObject".}
proc deleteDC(dc: pointer): cint {.dynlib: "gdi32", importc: "DeleteDC".}
proc fillRect(dc: pointer, r: ptr RectStruct, brush: pointer): cint {.dynlib: "user32", importc: "FillRect".}
proc roundRect(dc: pointer, x1, y1, x2, y2, w, h: cint): cint {.dynlib: "gdi32", importc: "RoundRect".}
proc ellipse(dc: pointer, x1, y1, x2, y2: cint): cint {.dynlib: "gdi32", importc: "Ellipse".}
proc setTextColor(dc: pointer, color: cuint): cuint {.dynlib: "gdi32", importc: "SetTextColor".}
proc setBkMode(dc: pointer, mode: cint): cint {.dynlib: "gdi32", importc: "SetBkMode".}
proc createFontW(h, w, esc, orient, weight: cint, italic, under, strike, charset,
  outp, clip, quality, pitchfam: cuint, face: ptr uint16): pointer {.dynlib: "gdi32", importc: "CreateFontW".}
proc drawTextW(dc: pointer, txt: ptr uint16, count: cint, r: ptr RectStruct,
  flags: cuint): cint {.dynlib: "user32", importc: "DrawTextW".}
proc moveToEx(dc: pointer, x, y: cint, old: ptr cint): cint {.dynlib: "gdi32", importc: "MoveToEx".}
proc lineTo(dc: pointer, x, y: cint): cint {.dynlib: "gdi32", importc: "LineTo".}
proc createRoundRectRgn(x1, y1, x2, y2, w, h: cint): pointer {.dynlib: "gdi32", importc: "CreateRoundRectRgn".}
proc selectClipRgn(dc: pointer, rgn: pointer): cint {.dynlib: "gdi32", importc: "SelectClipRgn".}
proc createCompatibleDC(dc: pointer): pointer {.dynlib: "gdi32", importc: "CreateCompatibleDC".}
proc createCompatibleBitmap(dc: pointer, w, h: cint): pointer {.dynlib: "gdi32", importc: "CreateCompatibleBitmap".}
proc createBitmap(w, h, planes, bpp: cint, bits: pointer): pointer {.dynlib: "gdi32", importc: "CreateBitmap".}
proc bitBlt(dst: pointer, x, y, w, h: cint, src: pointer, sx, sy: cint,
  rop: cuint): cint {.dynlib: "gdi32", importc: "BitBlt".}
{.pop.}
proc getPixel(dc: pointer, x, y: cint): cuint {.dynlib: "gdi32", importc: "GetPixel"}
proc gradientFill(dc: pointer, vert: ptr TriVertex, nVert: cuint,
  mesh: ptr GradientRect, nMesh: cuint, mode: cuint): cint {.
  dynlib: "msimg32", importc: "GradientFill", stdcall.}

# ---------------------------------------------------------------------------
# UTF-8 -> UTF-16 (so labels may use arrows / bullets)
# ---------------------------------------------------------------------------
proc toWide(s: string): seq[uint16] =
  result = newSeq[uint16](s.len * 2 + 1)
  var i, k = 0
  while i < s.len:
    let b = uint8(s[i])
    var cp: uint32
    var n: int
    if b <= 0x7f'u8:
      cp = uint32(b); n = 1
    elif (b and 0xe0'u8) == 0xc0'u8:
      cp = uint32(b and 0x1f'u8); n = 2
    elif (b and 0xf0'u8) == 0xe0'u8:
      cp = uint32(b and 0x0f'u8); n = 3
    elif (b and 0xf8'u8) == 0xf0'u8:
      cp = uint32(b and 0x07'u8); n = 4
    else:
      cp = 0xfffd; n = 1
    i += 1
    var j = 1
    while j < n and i < s.len:
      let c = uint8(s[i])
      if (c and 0xc0'u8) == 0x80'u8:
        cp = (cp shl 6) or uint32(c and 0x3f'u8)
        i += 1
      else:
        break
      j += 1
    if cp <= 0xffff:
      result[k] = uint16(cp); k += 1
    else:
      cp -= 0x10000
      result[k] = uint16(0xd800'u32 or (cp shr 10)); k += 1
      result[k] = uint16(0xdc00'u32 or (cp and 0x3ff'u32)); k += 1
  result[k] = 0

proc bytesToUtf8Lossy(bytes: openArray[byte]): string =
  ## Decode a raw byte string that is supposed to be UTF-8 (the 802.11 SSID
  ## ucSSID field is raw bytes, NOT UTF-16). If the whole range is valid
  ## UTF-8 it is returned unchanged; otherwise each byte is decoded as
  ## Latin-1, which is how legacy networks encode non-ASCII SSIDs. The
  ## result is always valid UTF-8, safe for toWide().
  proc isValidUtf8(bs: openArray[byte]): bool =
    var i = 0
    while i < bs.len:
      let b = bs[i]
      if b < 0x80'u8:
        inc i
      elif (b and 0xe0'u8) == 0xc0'u8 and i + 1 < bs.len and
           (bs[i + 1] and 0xc0'u8) == 0x80'u8 and (b and 0x1e'u8) != 0:
        i += 2
      elif (b and 0xf0'u8) == 0xe0'u8 and i + 2 < bs.len and
           (bs[i + 1] and 0xc0'u8) == 0x80'u8 and
           (bs[i + 2] and 0xc0'u8) == 0x80'u8:
        i += 3
      elif (b and 0xf8'u8) == 0xf0'u8 and i + 3 < bs.len and
           (bs[i + 1] and 0xc0'u8) == 0x80'u8 and
           (bs[i + 2] and 0xc0'u8) == 0x80'u8 and
           (bs[i + 3] and 0xc0'u8) == 0x80'u8:
        i += 4
      else:
        return false
    true
  if isValidUtf8(bytes):
    result = newString(bytes.len)
    for i, b in bytes:
      result[i] = char(b)
    return
  # Legacy fallback: every byte is a Latin-1 codepoint (U+0000..U+00FF).
  result = ""
  for b in bytes:
    let cp = uint32(b)
    if cp < 0x80:
      result.add(char(cp))
    elif cp < 0x800:
      result.add(char(0xc0'u32 or (cp shr 6)))
      result.add(char(0x80'u32 or (cp and 0x3f'u32)))
    else:
      result.add(char(0xe0'u32 or (cp shr 12)))
      result.add(char(0x80'u32 or ((cp shr 6) and 0x3f'u32)))
      result.add(char(0x80'u32 or (cp and 0x3f'u32)))

proc wideToUtf8(p: ptr uint16, maxUnits: int = -1): string =
  ## UTF-16 -> UTF-8. Stops at a NUL (or maxUnits). Surrogate pairs are
  ## combined, so non-ASCII paths, host names and SSIDs stay intact.
  result = ""
  let u = cast[ptr UncheckedArray[uint16]](p)
  var i = 0
  while maxUnits < 0 or i < maxUnits:
    let unit = u[i]
    if unit == 0: break
    inc i
    var cp: uint32
    if unit >= 0xd800'u16 and unit <= 0xdbff'u16 and
       (maxUnits < 0 or i < maxUnits):
      let lo = u[i]
      if lo >= 0xdc00'u16 and lo <= 0xdfff'u16:
        inc i
        cp = 0x10000'u32 + ((uint32(unit) - 0xd800'u32) shl 10) +
             (uint32(lo) - 0xdc00'u32)
      else:
        cp = 0xfffd'u32        # high surrogate without a pair
    elif unit >= 0xdc00'u16 and unit <= 0xdfff'u16:
      cp = 0xfffd'u32          # stray low surrogate
    else:
      cp = uint32(unit)
    if cp < 0x80:
      result.add(char(cp))
    elif cp < 0x800:
      result.add(char(0xc0'u32 or (cp shr 6)))
      result.add(char(0x80'u32 or (cp and 0x3f)))
    elif cp < 0x10000:
      result.add(char(0xe0'u32 or (cp shr 12)))
      result.add(char(0x80'u32 or ((cp shr 6) and 0x3f)))
      result.add(char(0x80'u32 or (cp and 0x3f)))
    else:
      result.add(char(0xf0'u32 or (cp shr 18)))
      result.add(char(0x80'u32 or ((cp shr 12) and 0x3f)))
      result.add(char(0x80'u32 or ((cp shr 6) and 0x3f)))
      result.add(char(0x80'u32 or (cp and 0x3f)))

# ---------------------------------------------------------------------------
# Global resources + cached snapshot
# ---------------------------------------------------------------------------
var
  # One family, one coherent scale: value(16) / row(12) / label(10) /
  # tiny(9). The taskbar pill keeps its own antialiased faces.
  gFontValue, gFontRow, gFontRowVal, gFontLabel, gFontTiny: pointer = nil
  gFontDesc: pointer = nil      # settings descriptions (1 pt under row)
  gFontTraffic: pointer = nil   # 11px for UP / DOWN labels and their values
  gFontSpeed, gFontSpeedArrow: pointer = nil
  gBgBrush: pointer = nil
  gGdiplusToken: culong = 0
  gGdiplusOk = false
  gPaintGfx: pointer = nil   # one GDI+ Graphics per paint frame (borrowed DC)
  gEng: ptr Engine = nil

  # custom titlebar: 0 = none, 1 = minimize, 2 = close
  gTitleHover = 0
  gTitlePressed = 0

  # Embedded font files (loaded at startup, removed on exit).
  gFontRegularPath: string = ""
  gFontBoldPath: string = ""

  # Setting gear icons (PNG with alpha), loaded at startup.
  gSettingIconNormal: pointer = nil
  gSettingIconHover: pointer = nil
  gSettingIconDisable: pointer = nil
  gBackIconNormal: pointer = nil
  gBackIconHover: pointer = nil
  gBackIconDisable: pointer = nil
  gDownIconNormal: pointer = nil
  gDownIconHover: pointer = nil
  gDownIconPress: pointer = nil

  # screen navigation + client buttons
  gScreen = scDashboard
  gUiHover = UI_NONE
  gUiPressed = UI_NONE

  # settings dropdown (open list): UI_SET_* id of the row whose list is open,
  # hovered/pressed item index (-1 = none), and the current option set. The
  # option list is built once when the list opens, so a repaint never re-reads
  # the adapter table while the user is pointing at a row.
  gDropId = 0
  gDropHover = -1
  gDropPressed = -1
  gDropItems: seq[string] = @[]
  gDropLuids: seq[uint64] = @[]   # only for UI_SET_ADAPTER, parallel to items

  # speed test snapshot (dari Engine.testState / lastDetail)
  gTestRunning = false
  gTestPhase: TestPhase = tpIdle
  gTestProgress = 0.0
  gPing, gJitter = 0.0
  gTestDown, gTestUp = 0.0
  gTestDownBytes, gTestUpBytes: uint64 = 0
  gTestDownSec, gTestUpSec = 0.0
  gTestPingOk, gTestDownOk, gTestUpOk = false
  gLastSeenGen: uint64 = 0
  gLastDetail: SpeedTestResult
  gHist: seq[SpeedTestResult] = @[]
  gSpeedTargetDown: int64 = 0   # 0 = unknown; shown as the download target
  gSpeedTargetUp: int64 = 0

  # taskbar speed indicator (embedded as a child of Shell_TrayWnd)
  gSpeedHwnd: pointer = nil
  gTaskbarHwnd: pointer = nil
  gTrayHwnd: pointer = nil
  gLightTheme = false
  gTaskbarColor = rgb(32, 23, 33)
  gPillX = -1
  gPillY = -1
  gLastDownTxt = ""
  gLastUpTxt = ""
  gWatchdogTicks = 0

  # --- taskbar pill Z-order machinery (NetSpeedTray-style) -------------------
  # The pill is an OWNED window of the taskbar (GWLP_HWNDPARENT). The owner
  # link is the structural contract that keeps it above the taskbar; what is
  # FORBIDDEN is a periodic HWND_TOPMOST re-assert, which drags the taskbar's
  # whole owner-cluster above open shell menus (NetSpeedTray bug #200).
  gPillOwnerSet = false          # owner link established for this pill
  gZorderHookReorder: pointer = nil    # EVENT_OBJECT_REORDER (desktop-sourced)
  gZorderHookForeground: pointer = nil # EVENT_SYSTEM_FOREGROUND
  gZorderHookThread: Thread[void]      # hook owner thread
  gZorderHookThreadId: cuint = 0
  gZorderHookRun = false
  gZorderHookLock: Lock                # guards id publication + run flag across threads
  gZorderHookLockReady = false         # lazy init (module lifetime, never deinitialized)
  gZorderLastEmit: float64 = 0.0       # coalescing edge (epoch seconds)
  gZorderNotifyHwnd: pointer = nil     # where WM_APP_ZORDER is posted

  # system tray + taskbar button icon
  gTray: NotifyIconDataW
  gTrayIcon: pointer = nil
  gTrayIconOwned: bool = false
  gWindowIcon: pointer = nil
  gWindowIconOwned: bool = false
  gTitleIcon: pointer = nil   # small icon drawn inside the custom titlebar
  gTitleIconOwned: bool = false
  gTrayActive = false
  gMinimized = false
  gTrayTicks = 0
  gStartInTray = false        # set from start_minimized config in runGuiWin32

  gStatus = "STARTING"
  gStatusColor = C_YELLOW
  gStorageNotifyHwnd: pointer = nil  # window to repaint when a storage error lands
  gDur = 0.0
  gDown, gUp, gLat = 0.0
  gPeakDown = 1_000_000.0
  gPeakUp = 300_000.0
  gTestOk = false
  gTestDl, gTestUl = 0.0
  gTestTs: int64 = 0
  gTodayOn, gTodayOff = 0.0
  gWeekOn, gWeekOff = 0.0
  gMonthOn, gMonthOff = 0.0
  # 24h buckets are no longer rendered; engine.uptimePerHour() stays in the
  # engine as a tested API but is not queried per tick.
  # internet usage (bytes): today is live from the engine, 7/30 days from DB
  gUseTodayDown, gUseTodayUp: uint64 = 0
  gUseWeekDown, gUseWeekUp: uint64 = 0
  gUseMonthDown, gUseMonthUp: uint64 = 0
  gAdapter = ""            # adapter yang benar-benar dipakai sampler
  gAdapterOk = false       # false = belum ada jalur/adapter yang bisa dibaca
  gAdapterMode = 0
  gAdapterPickName = ""    # adapter pilihan user (mode pick), untuk label
  gAdapterPickLuid: uint64 = 0
  gAdapterList: seq[NetaAdapter] = @[]   # cache dropdown settings
  gNetworkName = ""
  gNow: int64 = 0
  # Render-side copy of the cfg fields painting needs. Refreshed from
  # snapshotCfg() on every tick, so no paint or hit-test path reads cfg owned
  # by the engine thread. Settings toggles update these immediately.
  gShowSpeedPill = true
  gSpeedtestEnabled = true
  gPillUnitMode = SPEED_UNIT_BYTES_1024
  gDashUnitMode = SPEED_UNIT_BITS
  gTestUnitMode = SPEED_UNIT_BYTES_1024

proc setStartInTray*(v: bool) =
  ## Called from nettime.nim before runGuiWin32: start hidden in the tray.
  gStartInTray = v

# ---------------------------------------------------------------------------
# Drawing helpers
# ---------------------------------------------------------------------------
proc argb(c: cuint): cuint =
  ## COLORREF (0x00BBGGRR) -> GDI+ ARGB (0xAARRGGBB).
  0xff000000'u32 or ((c and 0xff'u32) shl 16) or (c and 0xff00'u32) or
    ((c shr 16) and 0xff'u32)

proc gpBrush(c: cuint): pointer =
  var b: pointer = nil
  if gdipCreateSolidFill(argb(c), addr b) != 0: return nil
  b

proc gpPen(c: cuint, width: cfloat): pointer =
  var p: pointer = nil
  if gdipCreatePen1(argb(c), width, GDIP_UNIT_PIXEL, addr p) != 0: return nil
  p

proc beginPaintGfx(dc: pointer) =
  ## Bind ONE GDI+ Graphics to this frame's DC. Every helper below shares it,
  ## so anti-aliased drawing costs a single create/delete per paint.
  if not gGdiplusOk: return
  var gfx: pointer = nil
  if gdipCreateFromHdc(dc, addr gfx) == 0 and gfx != nil:
    discard gdipSetSmoothingMode(gfx, GDIP_SMOOTH_HIGH_QUALITY)
    gPaintGfx = gfx

proc endPaintGfx() =
  if gPaintGfx != nil:
    discard gdipDeleteGraphics(gPaintGfx)
    gPaintGfx = nil

proc rectFill(dc: pointer, x, y, w, h: int, color: cuint) =
  var r: RectStruct
  r.left = cint(x); r.top = cint(y)
  r.right = cint(x + w); r.bottom = cint(y + h)
  let br = createSolidBrush(color)
  discard fillRect(dc, addr r, br)
  discard deleteObject(br)

proc roundBox(dc: pointer, x, y, w, h, rad: int, color: cuint) =
  if gPaintGfx != nil:
    # Anti-aliased rounded rect = center rects + 4 corner ellipses.
    let b = gpBrush(color)
    if b != nil:
      let r = min(rad, min(w, h) div 2)
      let g = gPaintGfx
      discard gdipFillRectangle(g, b, cfloat(x + r), cfloat(y),
                                cfloat(w - 2 * r), cfloat(h))
      discard gdipFillRectangle(g, b, cfloat(x), cfloat(y + r),
                                cfloat(w), cfloat(h - 2 * r))
      if r > 0:
        discard gdipFillEllipse(g, b, cfloat(x), cfloat(y), cfloat(2*r), cfloat(2*r))
        discard gdipFillEllipse(g, b, cfloat(x + w - 2*r), cfloat(y), cfloat(2*r), cfloat(2*r))
        discard gdipFillEllipse(g, b, cfloat(x), cfloat(y + h - 2*r), cfloat(2*r), cfloat(2*r))
        discard gdipFillEllipse(g, b, cfloat(x + w - 2*r), cfloat(y + h - 2*r), cfloat(2*r), cfloat(2*r))
      discard gdipDeleteBrush(b)
    return
  # GDI fallback. RoundRect wants the corner ELLIPSE size; the GDI+ path
  # treats `rad` as a radius, so double it here to match.
  let fr = min(rad, min(w, h) div 2)
  let br = createSolidBrush(color)
  let old = selectObject(dc, br)
  discard roundRect(dc, cint(x), cint(y), cint(x + w), cint(y + h),
                    cint(2 * fr), cint(2 * fr))
  discard selectObject(dc, old)
  discard deleteObject(br)

proc roundBorder(dc: pointer, x, y, w, h, rad: int, color: cuint,
                 width = 1) =
  if gPaintGfx != nil:
    # Anti-aliased outline: 4 straight segments + 4 quarter arcs.
    let p = gpPen(color, cfloat(width))
    if p != nil:
      let g = gPaintGfx
      let r = min(rad, min(w, h) div 2)
      let di = 2 * r
      let d = cfloat(di)
      discard gdipDrawLine(g, p, cfloat(x + r), cfloat(y), cfloat(x + w - r), cfloat(y))
      discard gdipDrawLine(g, p, cfloat(x + w), cfloat(y + r), cfloat(x + w), cfloat(y + h - r))
      discard gdipDrawLine(g, p, cfloat(x + w - r), cfloat(y + h), cfloat(x + r), cfloat(y + h))
      discard gdipDrawLine(g, p, cfloat(x), cfloat(y + h - r), cfloat(x), cfloat(y + r))
      if r > 0:
        discard gdipDrawArc(g, p, cfloat(x + w - di), cfloat(y), d, d, 270, 90)
        discard gdipDrawArc(g, p, cfloat(x + w - di), cfloat(y + h - di), d, d, 0, 90)
        discard gdipDrawArc(g, p, cfloat(x), cfloat(y + h - di), d, d, 90, 90)
        discard gdipDrawArc(g, p, cfloat(x), cfloat(y), d, d, 180, 90)
      discard gdipDeletePen(p)
    return
  let pen = createPen(PS_SOLID, cint(width), color)
  let oldp = selectObject(dc, pen)
  let oldb = selectObject(dc, getStockObject(NULL_BRUSH))
  let fr = min(rad, min(w, h) div 2)   # match the GDI+ path: rad is a radius
  discard roundRect(dc, cint(x), cint(y), cint(x + w), cint(y + h),
                    cint(2 * fr), cint(2 * fr))
  discard selectObject(dc, oldb)
  discard selectObject(dc, oldp)
  discard deleteObject(pen)

proc gradientBox(dc: pointer, x, y, w, h: int, top, bottom: cuint) =
  var v: array[2, TriVertex]
  v[0].x = cint(x); v[0].y = cint(y)
  v[1].x = cint(x); v[1].y = cint(y + h)
  v[0].red = uint16(((top) and 0xff'u32) shl 8)
  v[0].green = uint16(((top shr 8) and 0xff'u32) shl 8)
  v[0].blue = uint16(((top shr 16) and 0xff'u32) shl 8)
  v[1].red = uint16(((bottom) and 0xff'u32) shl 8)
  v[1].green = uint16(((bottom shr 8) and 0xff'u32) shl 8)
  v[1].blue = uint16(((bottom shr 16) and 0xff'u32) shl 8)
  v[0].alpha = 0'u16; v[1].alpha = 0'u16
  var mesh: array[1, GradientRect]
  mesh[0].a = 0'u32; mesh[0].b = 1'u32
  discard gradientFill(dc, addr v[0], 2, addr mesh[0], 1,
                       cuint(GRADIENT_FILL_RECT_V))

proc card(dc: pointer, x, y, w, h, rad: int) =
  # Tighter corners everywhere: clamp the requested radius to a small maximum
  # so every card in the app shares the same subtle rounding.
  let rad = min(rad, 6)
  let rgn = createRoundRectRgn(cint(x), cint(y), cint(x + w), cint(y + h),
                               cint(rad), cint(rad))
  discard selectClipRgn(dc, rgn)
  gradientBox(dc, x, y, w, h, C_CARD_TOP, C_CARD)
  # Clear clipping explicitly. Restoring SelectClipRgn's return value is
  # unreliable here (it may report ERROR instead of NULL on 64-bit), which
  # would keep the last card's region active and hide later drawing.
  discard selectClipRgn(dc, nil)
  discard deleteObject(rgn)
  roundBorder(dc, x, y, w, h, rad, C_STROKE)

proc line(dc: pointer, x1, y1, x2, y2: int, color: cuint, width = 1) =
  if gPaintGfx != nil:
    let p = gpPen(color, cfloat(width))
    if p != nil:
      # +0.5 centres an odd-width stroke on the pixel grid (crisp AA line).
      let off = if width mod 2 == 1: 0.5 else: 0.0
      discard gdipDrawLine(gPaintGfx, p, cfloat(x1) + off, cfloat(y1) + off,
                           cfloat(x2) + off, cfloat(y2) + off)
      discard gdipDeletePen(p)
    return
  let pen = createPen(PS_SOLID, cint(width), color)
  let old = selectObject(dc, pen)
  discard moveToEx(dc, cint(x1), cint(y1), nil)
  discard lineTo(dc, cint(x2), cint(y2))
  discard selectObject(dc, old)
  discard deleteObject(pen)

proc circle(dc: pointer, cx, cy, radius: int, color: cuint, width = 1) =
  ## Outline circle via GDI+ (crisp anti-aliased ring).
  if gPaintGfx != nil:
    let p = gpPen(color, cfloat(width))
    if p != nil:
      discard gdipDrawEllipse(gPaintGfx, p, cfloat(cx - radius), cfloat(cy - radius),
                              cfloat(radius * 2), cfloat(radius * 2))
      discard gdipDeletePen(p)
    return
  let brush = getStockObject(NULL_BRUSH)
  let pen = createPen(PS_SOLID, cint(width), color)
  let oldB = selectObject(dc, brush)
  let oldP = selectObject(dc, pen)
  discard ellipse(dc, cint(cx - radius), cint(cy - radius),
                  cint(cx + radius), cint(cy + radius))
  discard selectObject(dc, oldP)
  discard selectObject(dc, oldB)
  discard deleteObject(pen)

proc text(dc: pointer, x, y, w, h: int, s: string, font: pointer,
          color: cuint, flags: uint = DT_LEFT or DT_VCENTER or
              DT_SINGLELINE or DT_NOPREFIX) =
  var r: RectStruct
  r.left = cint(x); r.top = cint(y)
  r.right = cint(x + w); r.bottom = cint(y + h)
  let ws = toWide(s)
  # A missing font must not leave the DC without one: fall back to the body
  # font so the run still draws with a sane face.
  let useFont = if font != nil: font else: gFontRow
  let old = if useFont != nil: selectObject(dc, useFont) else: nil
  discard setTextColor(dc, color)
  discard drawTextW(dc, cast[ptr uint16](addr ws[0]), cint(-1), addr r,
                    cuint(flags))
  if old != nil:
    discard selectObject(dc, old)

proc aaCircle(cx, cy, r: int, fill, outline: cuint,
              strokeW: cfloat = 0.0): bool =
  ## Anti-aliased circle via the frame's GDI+ Graphics (no per-call create).
  if not gGdiplusOk or gPaintGfx == nil: return false
  let gfx = gPaintGfx
  if fill != 0:
    let b = gpBrush(fill)
    if b != nil:
      discard gdipFillEllipse(gfx, b, cfloat(cx - r), cfloat(cy - r),
                              cfloat(r * 2), cfloat(r * 2))
      discard gdipDeleteBrush(b)
  if strokeW > 0.0 and outline != 0:
    let p = gpPen(outline, strokeW)
    if p != nil:
      # Inset by half the stroke so the line stays inside the bounding box.
      let rr = cfloat(r) - strokeW * 0.5
      discard gdipDrawEllipse(gfx, p, cfloat(cx) - rr, cfloat(cy) - rr,
                              rr * 2.0, rr * 2.0)
      discard gdipDeletePen(p)
  true

proc dot(dc: pointer, cx, cy, r: int, color: cuint) =
  if aaCircle(cx, cy, r, color, 0'u32): return
  let br = createSolidBrush(color)
  let old = selectObject(dc, br)
  discard ellipse(dc, cint(cx - r), cint(cy - r), cint(cx + r), cint(cy + r))
  discard selectObject(dc, old)
  discard deleteObject(br)

proc pill(dc: pointer, x, y, w, h: int, caption: string, color: cuint,
          font: pointer) =
  # Slightly rounded (not a full capsule) to match the tighter UI.
  let rad = min(5, h div 2)
  roundBox(dc, x, y, w, h, rad, rgb(32, 40, 56))
  roundBorder(dc, x, y, w, h, rad, C_STROKE)
  dot(dc, x + 14, y + h div 2, 4, color)
  text(dc, x + 24, y, w - 26, h, caption, font, color)

proc meter(dc: pointer, x, y, w, h: int, frac: float64, color: cuint) =
  let rad = min(3, h div 2)
  roundBox(dc, x, y, w, h, rad, C_TRACK)
  let fw = int(w.float64 * max(0.0, min(1.0, frac)))
  if fw >= h:
    roundBox(dc, x, y, fw, h, rad, color)

proc availability(on, off: float64): float64 =
  let total = on + off
  if total <= 0.0: 0.0 else: 100.0 * on / total

proc latencyColor(ms: float64): cuint =
  ## Green < 50 ms, yellow < 150 ms, red beyond. Zero/unmeasured = muted.
  if ms <= 0.0: C_DIM
  elif ms < 50.0: C_GREEN
  elif ms < 150.0: C_YELLOW
  else: C_RED

# ---------------------------------------------------------------------------
# Snapshot collection
# ---------------------------------------------------------------------------
proc collectTrafficLight(e: var Engine) =
  ## Tray-mode refresh for the taskbar pill ONLY: live counters from the
  ## engine, zero database work. The full collectData() (usage aggregates,
  ## per-hour buckets) stays on its slower schedule - none of it is visible
  ## while the dashboard is hidden in the tray.
  let snap = e.snapshotLive()
  let cfg = e.snapshotCfg()
  gDown = snap.downBps
  gUp = snap.upBps
  gLat = snap.latencyMs
  gStatus = snap.current
  gPillUnitMode = cfg.speedPillUnit
  gShowSpeedPill = cfg.showSpeedPill

proc collectData(e: var Engine) =
  let now = epochTime()
  gNow = int64(now)
  let cfg = e.snapshotCfg()
  let snap = e.snapshotLive()
  gDur = now - snap.sinceTs
  gStatus = snap.current
  gStatusColor =
    case snap.current
    of "online": C_GREEN
    of "offline": C_RED
    else: C_YELLOW
  gDown = snap.downBps
  gUp = snap.upBps
  gLat = snap.latencyMs
  # The DB snapshot can lag a test that just finished (the engine persists it
  # on its next loop pass), so only accept a snapshot at least as new as the
  # result already on screen. Otherwise a fresh result would be overwritten by
  # the previous one for the rest of the tick.
  if snap.lastDetail.ts >= gLastDetail.ts:
    gLastDetail = snap.lastDetail
  if snap.lastTest.ts >= gTestTs:
    gTestOk = snap.lastTest.ok
    gTestDl = snap.lastTest.downBps
    gTestUl = snap.lastTest.upBps
    gTestTs = snap.lastTest.ts

  let day0 = localDayStart(now)
  # Satu scan DB untuk today/week/month (dulu tiga scan penuh per tick).
  let tWin = e.uptimeTotalsMany([day0, int64(now) - 7 * 86400'i64,
                                 int64(now) - 30 * 86400'i64], now)
  let tToday = tWin[0]
  let tWeek = tWin[1]
  let tMonth = tWin[2]
  gTodayOn = tToday.online; gTodayOff = tToday.offline
  gWeekOn = tWeek.online; gWeekOff = tWeek.offline
  gMonthOn = tMonth.online; gMonthOff = tMonth.offline

  # Usage: past days come from the daily buckets in SQLite; today is the live
  # in-memory counter (exclude today's bucket from the SUM to avoid counting
  # it twice). Use the engine's day stamp so the boundary stays consistent.
  let todayTs = snap.usageDayTs
  gUseTodayDown = snap.usageInToday
  gUseTodayUp = snap.usageOutToday
  let w = e.store.usageSum(int64(now) - 7 * 86400'i64, todayTs)
  gUseWeekDown = w.inBytes + gUseTodayDown
  gUseWeekUp = w.outBytes + gUseTodayUp
  let m = e.store.usageSum(int64(now) - 30 * 86400'i64, todayTs)
  gUseMonthDown = m.inBytes + gUseTodayDown
  gUseMonthUp = m.outBytes + gUseTodayUp

  gPeakDown = max(max(gPeakDown * 0.998, gDown * 1.15), 1_000_000.0)
  gPeakUp = max(max(gPeakUp * 0.998, gUp * 1.15), 300_000.0)
  # Sumber counter trafik dipilih engine (auto/pick/all); tampilkan yang
  # benar-benar dipakai, bukan nama dari config.
  let astat = e.adapterStatus()
  gAdapterMode = astat.mode
  gAdapterPickName = cfg.adapterName
  gAdapterPickLuid = cfg.adapterLuid
  gAdapterOk = astat.ok
  gAdapter = if astat.active.len > 0: astat.active
             elif astat.mode == AdapterAll: "All adapters"
             else: "none found"
  gShowSpeedPill = cfg.showSpeedPill
  gSpeedtestEnabled = cfg.speedtestEnabled
  gPillUnitMode = cfg.speedPillUnit
  gDashUnitMode = cfg.dashboardSpeedUnit
  gTestUnitMode = cfg.speedTestUnit
  gSpeedTargetDown = cfg.speedtestDownloadBytes
  gSpeedTargetUp = cfg.speedtestUploadBytes

# ---------------------------------------------------------------------------
# Custom titlebar helpers
# ---------------------------------------------------------------------------
proc mouseClient(lp: int): tuple[x, y: int] =
  ## Lo/hi words of a mouse lParam are SIGNED 16-bit coordinates (client, or
  ## screen coords for WM_NCHITTEST - the caller converts those). Keeping the
  ## sign is what makes a window on a left/top monitor hit-testable.
  let u = cast[uint](lp)
  (int(cast[int16](u and 0xffff'u)),
   int(cast[int16]((u shr 16) and 0xffff'u)))

proc titleBtnAt(x, y: int): int =
  if y >= TB_BTN_Y and y < TB_BTN_Y + TB_BTN_H:
    if x >= TB_CLOSE_X and x < TB_CLOSE_X + TB_BTN_W: return 2
    if x >= TB_MIN_X and x < TB_MIN_X + TB_BTN_W: return 1
  if y >= GEAR_BTN_Y and y < GEAR_BTN_Y + GEAR_BTN_H:
    if x >= GEAR_BTN_X and x < GEAR_BTN_X + GEAR_BTN_W: return 3
  0

proc titleButton(dc: pointer, x, kind: int) =
  let hot = gTitleHover == kind
  let down = gTitlePressed == kind
  let bg: cuint =
    if down: rgb(60, 72, 96)
    elif hot: (if kind == 2: rgb(196, 50, 56) else: rgb(46, 58, 80))
    else: 0'u32
  if bg != 0'u32:
    # Slight rounding on the hover / press fill (full-size fill, no height change)
    roundBox(dc, x, TB_BTN_Y, TB_BTN_W, TB_BTN_H, 3, bg)
  let cx = x + TB_BTN_W div 2
  let cy = TB_BTN_Y + TB_BTN_H div 2
  let ink = C_TEXT
  if kind == 1:
    line(dc, cx - 7, cy, cx + 7, cy, ink, 2)
  elif kind == 3:
    # Settings gear: PNG with alpha; fall back to drawn gear if missing.
    var img: pointer = nil
    if down: img = gSettingIconDisable
    elif hot: img = gSettingIconHover
    else: img = gSettingIconNormal
    if img != nil and gGdiplusOk:
      var gfx: pointer = nil
      if gdipCreateFromHdc(dc, addr gfx) == 0 and gfx != nil:
        let ix = cx - 12   # 24px image centred in 40px button
        let iy = TB_BTN_Y + 1
        discard gdipDrawImageI(gfx, img, cast[cint](ix), cast[cint](iy))
        discard gdipDeleteGraphics(gfx)
    else:
      # Fallback: outer ring, eight teeth, centre hub.
      circle(dc, cx, cy, 5, ink, 2)
      for i in 0 ..< 8:
        let a = float(i) * (PI / 4.0)
        let dx = cos(a) * 7.0
        let dy = sin(a) * 7.0
        line(dc, cx + int(dx) - 1, cy + int(dy) - 1,
                 cx + int(dx * 1.55) - 1, cy + int(dy * 1.55) - 1, ink, 2)
      circle(dc, cx, cy, 1, ink, 0)
  else:
    line(dc, cx - 6, cy - 6, cx + 6, cy + 6, ink, 2)
    line(dc, cx + 6, cy - 6, cx - 6, cy + 6, ink, 2)

# ---------------------------------------------------------------------------
# Client-area UI buttons + screen state
# ---------------------------------------------------------------------------
proc settingsMenuCommand(hwnd: pointer, cmd: cuint)   # forward
proc closeDropdown()                                 # forward
proc pillUnitMode(): int                              # forward
proc dashUnitMode(): int                              # forward
proc testUnitMode(): int                              # forward

proc inRect(x, y, rx, ry, rw, rh: int): bool =
  x >= rx and x < rx + rw and y >= ry and y < ry + rh

# --- settings entry geometry ------------------------------------------------
# The entry list is fixed at compile time and measured once: each row grows
# with its wrapped description, so text never hides under a control.
var
  gSetRowY: array[SET_ENTRIES.len, int]
  gSetRowH: array[SET_ENTRIES.len, int]
  gSetBackY = SET_BACK_DEFAULT_Y
  gSetLayoutDone = false

proc setTextW(i: int): int =
  ## Lebar teks baris i: berhenti sebelum zona toggle / dropdown.
  let z = if SET_ENTRIES[i].kind == skDropdown: SET_FIELD_ZONE else: SET_TOGGLE_ZONE
  BTN_SET_ROW_W - (SET_TEXT_X - BTN_SET_ROW1_X) - z - SET_TEXT_GAP

proc measureLines(s: string, w: int, font: pointer): int =
  ## Jumlah baris hasil wrap GDI pada lebar w (DT_CALCRECT).
  let sdc = getDC(nil)
  if sdc == nil: return 1
  let old = if font != nil: selectObject(sdc, font) else: nil
  var r: RectStruct
  r.left = 0
  r.top = 0
  r.right = cint(w)
  r.bottom = 0
  let ws = toWide(s)
  discard drawTextW(sdc, cast[ptr uint16](addr ws[0]), cint(-1), addr r,
                    cuint(DT_CALCRECT or DT_WORDBREAK or DT_NOPREFIX))
  if old != nil:
    discard selectObject(sdc, old)
  discard releaseDC(nil, sdc)
  result = max(1, (int(r.bottom) - int(r.top) + SET_DESC_LINE_H - 1) div
                  SET_DESC_LINE_H)

proc buildSettingsLayout() =
  gSetLayoutDone = true
  var y = BTN_SET_ROW1_Y
  for i in 0 ..< SET_ENTRIES.len:
    let lines = measureLines(SET_ENTRIES[i].desc, setTextW(i), gFontDesc)
    gSetRowY[i] = y
    gSetRowH[i] = SET_PAD_TOP + SET_TITLE_H + SET_DESC_GAP +
                  lines * SET_DESC_LINE_H + SET_PAD_BOTTOM
    y += gSetRowH[i] + SET_ROW_GAP
  gSetBackY = y - SET_ROW_GAP + 12

proc ensureSettingsLayout() =
  if not gSetLayoutDone: buildSettingsLayout()

proc setRowIndex(id: int): int =
  for i in 0 ..< SET_ENTRIES.len:
    if SET_ENTRIES[i].id == id: return i
  -1

proc uiButtonAt(x, y: int): int =
  if gScreen == scDashboard:
    if gEng != nil and gSpeedtestEnabled and
       inRect(x, y, BTN_DASH_X, BTN_DASH_Y, BTN_DASH_W, BTN_DASH_H):
      return UI_RUN
  elif gScreen == scSettings:
    ensureSettingsLayout()
    for i in 0 ..< SET_ENTRIES.len:
      if inRect(x, y, BTN_SET_ROW1_X, gSetRowY[i], BTN_SET_ROW_W, gSetRowH[i]):
        return SET_ENTRIES[i].id
    if inRect(x, y, SET_HDR_X, SET_HDR_Y, SET_HDR_W, SET_HDR_H): return UI_BACK
  else:
    if inRect(x, y, SET_HDR_X, SET_HDR_Y, SET_HDR_W, SET_HDR_H): return UI_BACK
    if inRect(x, y, BTN_START_X, BTN_START_Y, BTN_START_W, BTN_START_H):
      return UI_START
  UI_NONE

proc uiButton(dc: pointer, x, y, w, h: int, caption: string,
              color: cuint, id: int) =
  let hot = gUiHover == id
  let down = gUiPressed == id
  let fill: cuint =
    if down: rgb(48, 60, 82)
    elif hot: color
    else: rgb(32, 40, 56)
  roundBox(dc, x, y, w, h, 5, fill)
  roundBorder(dc, x, y, w, h, 5,
              if hot or down: color else: C_STROKE)
  let ink = if hot or down: C_BG else: color
  text(dc, x, y, w, h, caption, gFontRow, ink,
       DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)

proc loadHistory(e: ptr Engine) =
  if e == nil: return
  gHist = e[].store.recentSpeedTests(3)

proc syncLastDetail(e: ptr Engine) =
  if e == nil: return
  withLock(e[].lock):
    gLastDetail = e[].lastDetail
    gLastSeenGen = e[].testState.gen

proc applyLastDetail() =
  ## Seed the live snapshot with the last persisted result (used when opening
  ## the screen and right after a test finishes).
  gPing = gLastDetail.pingMs
  gJitter = gLastDetail.jitterMs
  gTestDown = gLastDetail.downBps
  gTestUp = gLastDetail.upBps
  gTestDownBytes = gLastDetail.downBytes
  gTestUpBytes = gLastDetail.upBytes
  gTestDownSec = gLastDetail.downSec
  gTestUpSec = gLastDetail.upSec
  gTestPingOk = gLastDetail.pingOk
  gTestDownOk = gLastDetail.downOk
  gTestUpOk = gLastDetail.upOk
  gTestRunning = false
  gTestOk = gLastDetail.ts > 0
  gTestTs = max(gTestTs, gLastDetail.ts)
  gTestPhase = (if gLastDetail.ts > 0: tpFinished else: tpIdle)
  gTestProgress = (if gLastDetail.ts > 0: 1.0 else: 0.0)

proc switchScreen(hwnd: pointer, s: GuiScreen) =
  gScreen = s
  gUiHover = UI_NONE
  gUiPressed = UI_NONE
  closeDropdown()
  if s == scSpeedTest:
    syncLastDetail(gEng)
    applyLastDetail()
    loadHistory(gEng)
  elif s == scSettings:
    # Daftar adapter hanya dibaca saat layar dibuka, bukan tiap paint.
    gAdapterList = traffic.listAdapters()
  discard invalidateRect(hwnd, nil, 0)

proc requestSpeedTest() =
  if gEng == nil: return
  withLock(gEng[].lock):
    if gEng[].testState.running:
      gEng[].testState.cancel = true
    else:
      gEng[].testRequest = true

proc armMouseLeave(hwnd: pointer) =
  var tme: TrackMouseEventStruct
  tme.cbSize = cuint(sizeof(TrackMouseEventStruct))
  tme.dwFlags = cuint(TME_LEAVE)
  tme.hwndTrack = hwnd
  tme.dwHoverTime = 0
  discard trackMouseEvent(addr tme)

proc pollTestState(e: var Engine) =
  var justFinished = false
  withLock(e.lock):
    let s = e.testState
    let wasRunning = gTestRunning
    gTestRunning = s.running
    gTestPhase = s.phase
    gTestProgress = s.phaseProgress
    gPing = s.pingMs; gJitter = s.jitterMs
    gTestDown = s.downBps; gTestUp = s.upBps
    gTestDownBytes = s.downBytes; gTestUpBytes = s.upBytes
    gTestDownSec = s.downSec; gTestUpSec = s.upSec
    gTestPingOk = s.pingOk; gTestDownOk = s.downOk; gTestUpOk = s.upOk
    # Detect completion by a per-test generation counter, not by observing a
    # running -> stopped transition. A very fast (or instantly failing) test
    # can otherwise start and finish entirely between two GUI polls. The
    # wasRunning fallback also catches a test that finished while we were on
    # another screen (e.g. user pressed BACK mid-test).
    if s.gen > 0 and not s.running and (s.gen != gLastSeenGen or wasRunning):
      gLastSeenGen = s.gen
      # Snapshot the authoritative final result straight from the shared
      # state. The engine writes the DB row and e.lastDetail *after* clearing
      # running, so reading e.lastDetail here could still be stale.
      gLastDetail = SpeedTestResult(
        ts: s.ts, pingMs: s.pingMs, jitterMs: s.jitterMs,
        downBps: s.downBps, upBps: s.upBps,
        downBytes: s.downBytes, upBytes: s.upBytes,
        downSec: s.downSec, upSec: s.upSec,
        pingOk: s.pingOk, downOk: s.downOk, upOk: s.upOk,
        errPing: s.errPing, errDown: s.errDown, errUp: s.errUp,
        ok: s.ok)
      # Watermark for the snapshot path: the DB row lags this result, so a
      # collectData() before the engine persists it must not override it.
      gTestOk = s.ok
      gTestTs = s.ts
      justFinished = true
  if justFinished:
    applyLastDetail()
    loadHistory(gEng)
    # The DB write lags the running=false flag; make sure this run is visible
    # in the history list immediately instead of waiting for a screen switch.
    var seen = false
    for h in gHist:
      if h.ts == gLastDetail.ts: seen = true
    if not seen and gLastDetail.ts > 0:
      gHist.insert(gLastDetail, 0)
      if gHist.len > 3: gHist.setLen(3)

proc renderTitleBar(dc: pointer) =
  # --- custom titlebar (compact band + window controls) ---
  rectFill(dc, 0, 0, WIN_W, TITLE_H, C_TITLE)
  # App logo: draw the real NetEye.ico (fallback: the runtime "N" icon).
  if gTitleIcon != nil:
    discard drawIconEx(dc, 14, cint((TITLE_H - 22) div 2), gTitleIcon,
                       22, 22, 0, nil, cuint(DI_NORMAL))
  else:
    roundBox(dc, 14, (TITLE_H - 22) div 2, 22, 22, 6, C_GREEN)
    text(dc, 14, (TITLE_H - 22) div 2 - 2, 22, 22, "N", gFontValue, C_BG,
         DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  text(dc, 44, 4, 140, 20, "NetEye", gFontValue, C_TEXT)
  text(dc, 45, 24, 140, 12, "INTERNET MONITOR", gFontTiny, C_MUTED)
  # Storage-failure badge: shown whenever any persistence call has failed
  # this session. Passive indicator (no interactions); the count comes from
  # the storage error counter, which the engine/GUI both bump.
  let dbErrs = storageErrorCount()
  if dbErrs > 0:
    dot(dc, 250, TITLE_H div 2, 4, C_RED)
    text(dc, 258, TITLE_H div 2 - 7, 74, 14,
         "DB ERR " & $min(dbErrs, 9999'i64), gFontTiny, C_RED,
         DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  titleButton(dc, TB_MIN_X, 1)
  titleButton(dc, TB_CLOSE_X, 2)
  # --- gear button: lebih kecil, di samping kanan judul ---
  let gearHot = gTitleHover == 3
  let gearDown = gTitlePressed == 3
  let gearBg = if gearDown: rgb(60, 72, 96)
               elif gearHot: rgb(46, 58, 80)
               else: 0'u32
  if gearBg != 0'u32:
    roundBox(dc, GEAR_BTN_X, GEAR_BTN_Y, GEAR_BTN_W, GEAR_BTN_H, 3, gearBg)
  var gearImg: pointer = nil
  if gearDown: gearImg = gSettingIconDisable
  elif gearHot: gearImg = gSettingIconHover
  else: gearImg = gSettingIconNormal
  if gearImg != nil and gGdiplusOk:
    var gfx: pointer = nil
    if gdipCreateFromHdc(dc, addr gfx) == 0 and gfx != nil:
      # Ikon 16x16 di tengah frame hover 40x26.
      discard gdipDrawImageI(gfx, gearImg,
        cast[cint](GEAR_ICON_X), cast[cint](GEAR_ICON_Y))
      discard gdipDeleteGraphics(gfx)
  line(dc, 0, TITLE_H - 1, WIN_W, TITLE_H - 1, C_STROKE)

# ---------------------------------------------------------------------------
# Dashboard screen
# ---------------------------------------------------------------------------
proc latencyBadge(dc: pointer, cx, cy, r: int, ms: float64) =
  ## Anti-aliased circular latency badge (GDI+ smoothing). Ring/text colour
  ## tracks the measured value.
  let col = latencyColor(ms)
  if not aaCircle(cx, cy, r, rgb(20, 26, 38), col, 2.0):
    # Fallback: plain GDI (aliased) if GDI+ is unavailable.
    var br = createSolidBrush(rgb(20, 26, 38))
    var old = selectObject(dc, br)
    discard ellipse(dc, cint(cx - r), cint(cy - r), cint(cx + r), cint(cy + r))
    discard selectObject(dc, old)
    discard deleteObject(br)
    var pen = createPen(PS_SOLID, 2, col)
    old = selectObject(dc, pen)
    let oldb = selectObject(dc, getStockObject(NULL_BRUSH))
    discard ellipse(dc, cint(cx - r), cint(cy - r), cint(cx + r), cint(cy + r))
    discard selectObject(dc, oldb)
    discard selectObject(dc, old)
    discard deleteObject(pen)
  let val = if ms > 0.0: $int(ms) else: "--"
  text(dc, cx - r, cy - 12, r * 2, 14, val, gFontRowVal, col,
       DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  text(dc, cx - r, cy + 2, r * 2, 12, "ms", gFontTiny, C_DIM,
       DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)

proc thinBar(dc: pointer, x, y, w, h: int, frac: float64, color: cuint) =
  ## A thin capsule with NO background track - only the filled portion is
  ## drawn. Both ends are rounded: a full ellipse when the fill is short, a
  ## rounded box when it is long enough.
  let fw = int(w.float64 * max(0.0, min(1.0, frac)))
  if fw <= 0: return
  if fw < h:
    # Shorter than its own height: draw a perfect round dot.
    if not aaCircle(x + h div 2, y + h div 2, h div 2,
                    color, 0'u32):
      let br = createSolidBrush(color)
      let old = selectObject(dc, br)
      discard ellipse(dc, cint(x), cint(y), cint(x + h), cint(y + h))
      discard selectObject(dc, old)
      discard deleteObject(br)
  else:
    # roundBox takes a radius and doubles it, so rad = h yields a corner
    # ellipse equal to the bar height -> true semicircle caps.
    roundBox(dc, x, y, fw, h, h, color)

proc renderDashboard(dc: pointer) =
  # Vertical rhythm (same in every card):
  #   title = cardTop + 6, content = title + 12, last element = cardBottom - 12.
  #   Cards are 8px apart. Heights below are derived from their content.

  # --- speed test launcher: 52..140 ---
  card(dc, 22, 52, 426, 88, 6)
  text(dc, 40, 58, 240, 16, "SPEED TEST", gFontLabel, C_MUTED)
  if gEng == nil or gSpeedtestEnabled:
    uiButton(dc, BTN_DASH_X, BTN_DASH_Y, BTN_DASH_W, BTN_DASH_H,
             "RUN TEST", C_GREEN, UI_RUN)
    if gTestOk:
      text(dc, 190, 88, 240, 16,
           "↓ " & fmtSpeed(gLastDetail.downBps, dashUnitMode()) & "   ↑ " &
           fmtSpeed(gLastDetail.upBps, dashUnitMode()) & "   ping " &
           fmtMs(gLastDetail.pingMs),
           gFontTiny, C_MUTED,
           DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
      text(dc, 190, 106, 240, 16, fmtTs(gLastDetail.ts), gFontTiny, C_DIM,
           DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
    else:
      text(dc, 190, 96, 240, 32, "Not tested yet", gFontTiny, C_DIM,
           DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  else:
    text(dc, 40, 98, 390, 30, "Speed test disabled in settings",
         gFontTiny, C_DIM,
         DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)

  # --- status hero: 148..240 ---
  card(dc, 22, 148, 426, 92, 6)
  text(dc, 40, 154, 200, 14, "STATUS", gFontLabel, C_MUTED)
  dot(dc, 45, 183, 5, gStatusColor)
  text(dc, 56, 168, 200, 30, gStatus.toUpperAscii, gFontValue, gStatusColor)
  text(dc, 56, 210, 160, 18, fmtSec(gDur), gFontRowVal, C_TEXT)
  line(dc, 232, 160, 232, 228, C_STROKE)
  text(dc, 246, 160, 80, 14, "ADAPTER", gFontTiny, C_DIM)
  text(dc, 246, 174, 170, 18, gAdapter, gFontRowVal,
       (if gAdapterOk: C_TEXT else: C_RED))
  text(dc, 246, 196, 80, 14, "NETWORK", gFontTiny, C_DIM)
  text(dc, 246, 210, 170, 18,
       (if gNetworkName.len > 0: gNetworkName else: "Not connected"),
       gFontRowVal, C_TEXT)

  # --- traffic: 248..340 ---
  card(dc, 22, 248, 426, 92, 6)
  text(dc, 40, 254, 200, 16, "TRAFFIC", gFontLabel, C_MUTED)
  latencyBadge(dc, 72, 303, 22, gLat)
  text(dc, 112, 278, 130, 16, "DOWN", gFontTraffic, C_BLUE)
  text(dc, 282, 278, 148, 16, fmtSpeed(gDown, dashUnitMode()), gFontTraffic, C_BLUE,
       DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  thinBar(dc, 112, 294, 318, 7, gDown / gPeakDown, C_BLUE)
  text(dc, 112, 305, 130, 16, "UP", gFontTraffic, C_PURPLE)
  text(dc, 282, 305, 148, 16, fmtSpeed(gUp, dashUnitMode()), gFontTraffic, C_PURPLE,
       DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  thinBar(dc, 112, 321, 318, 7, gUp / gPeakUp, C_PURPLE)

  # --- uptime summary: 348..484 ---
  card(dc, 22, 348, 426, 136, 6)
  text(dc, 40, 354, 260, 16, "UPTIME", gFontLabel, C_MUTED)
  text(dc, 40, 378, 100, 14, "PERIOD", gFontTiny, C_DIM)
  text(dc, 136, 378, 80, 14, "ONLINE", gFontTiny, C_DIM,
       DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  text(dc, 232, 378, 80, 14, "OFFLINE", gFontTiny, C_DIM,
       DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  text(dc, 330, 378, 66, 14, "AVAIL.", gFontTiny, C_DIM,
       DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  let rows = @[
    ("Today", gTodayOn, gTodayOff, C_GREEN),
    ("Week", gWeekOn, gWeekOff, C_BLUE),
    ("Month", gMonthOn, gMonthOff, C_PURPLE),
  ]
  for i, row in rows:
    let ry = 400 + i * 26
    if i > 0:
      line(dc, 40, ry - 3, 430, ry - 3, C_STROKE)
    dot(dc, 44, ry + 10, 4, row[3])
    text(dc, 56, ry, 80, 20, row[0], gFontRow, C_TEXT)
    text(dc, 136, ry, 80, 20, fmtDurShort(row[1]), gFontRowVal, C_GREEN,
         DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
    text(dc, 232, ry, 80, 20, fmtDurShort(row[2]), gFontRowVal, C_MUTED,
         DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
    let av = availability(row[1], row[2])
    text(dc, 318, ry, 78, 20, $(av.formatFloat(ffDecimal, 1)) & "%",
         gFontRowVal, C_TEXT,
         DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
    meter(dc, 400, ry + 7, 30, 6, av / 100.0, row[3])

  # --- internet usage: 492..628 ---
  card(dc, 22, 492, 426, 136, 6)
  text(dc, 40, 498, 180, 16, "INTERNET USAGE", gFontLabel, C_MUTED)
  text(dc, 254, 498, 176, 16, "TOTAL TRANSFERRED", gFontTiny, C_DIM,
       DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  text(dc, 40, 522, 100, 14, "PERIOD", gFontTiny, C_DIM)
  text(dc, 150, 522, 120, 14, "DOWNLOAD", gFontTiny, C_DIM,
       DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  text(dc, 290, 522, 140, 14, "UPLOAD", gFontTiny, C_DIM,
       DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  let useRows = @[
    ("Today", gUseTodayDown, gUseTodayUp, C_GREEN),
    ("Week", gUseWeekDown, gUseWeekUp, C_BLUE),
    ("Month", gUseMonthDown, gUseMonthUp, C_PURPLE),
  ]
  for i, row in useRows:
    let ry = 544 + i * 26
    if i > 0:
      line(dc, 40, ry - 2, 430, ry - 2, C_STROKE)
    dot(dc, 44, ry + 10, 4, row[3])
    text(dc, 56, ry, 94, 20, row[0], gFontRow, C_TEXT)
    text(dc, 150, ry, 120, 20, fmtSize(row[1], dashUnitMode()), gFontRowVal, C_BLUE,
         DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
    text(dc, 290, ry, 140, 20, fmtSize(row[2], dashUnitMode()), gFontRowVal, C_PURPLE,
         DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)

  # --- footer: small centered credit ---
  text(dc, 0, 640, WIN_W, 14, "BY IDXBHE", gFontTiny, C_DIM,
       DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)

# ---------------------------------------------------------------------------
# Speed test screen
# ---------------------------------------------------------------------------
proc metricCard(dc: pointer, x: int, label, big, sub: string, color: cuint) =
  # 208..312. Title = +6, sub ends 12px above the bottom edge.
  card(dc, x, 208, 134, 104, 6)
  text(dc, x + 12, 214, 110, 16, label, gFontLabel, C_MUTED)
  text(dc, x + 12, 236, 110, 30, big, gFontValue, color)
  text(dc, x + 12, 276, 110, 18, sub, gFontTiny, C_DIM)

proc detailRow(dc: pointer, y: int, label, value: string) =
  text(dc, 40, y, 96, 18, label, gFontTiny, C_DIM)
  text(dc, 142, y, 288, 18, value, gFontRow, C_TEXT)

proc backChip(dc: pointer; label: string) =
  ## Back affordance: chevron + page title as one clickable cluster.
  let hot = gUiHover == UI_BACK
  let down = gUiPressed == UI_BACK
  let fill: cuint =
    if down: rgb(60, 72, 96)
    elif hot: rgb(46, 58, 80)
    else: 0'u32
  if fill != 0'u32:
    roundBox(dc, SET_HDR_X, SET_HDR_Y, SET_HDR_W, SET_HDR_H, 3, fill)
  var img: pointer = nil
  if down: img = gBackIconDisable
  elif hot: img = gBackIconHover
  else: img = gBackIconNormal
  if img != nil and gGdiplusOk:
    var gfx: pointer = nil
    if gdipCreateFromHdc(dc, addr gfx) == 0 and gfx != nil:
      discard gdipDrawImageI(gfx, img,
        cast[cint](SET_HDR_ICON_X), cast[cint](SET_HDR_ICON_Y))
      discard gdipDeleteGraphics(gfx)
  text(dc, SET_HDR_TEXT_X, SET_HDR_Y, SET_HDR_TEXT_W, SET_HDR_H, label,
       gFontValue, (if down: C_MUTED else: C_TEXT),
       DT_LEFT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)


proc renderSpeedScreen(dc: pointer) =
  # Same vertical rhythm as the dashboard:
  #   title = cardTop + 6, content = +12, last element = cardBottom - 12,
  #   8px between cards.
  let finished = gTestPhase == tpFinished or gLastDetail.ts > 0
  let failed = finished and not gTestRunning and not gLastDetail.ok
  let partial = failed and
                (gLastDetail.pingOk or gLastDetail.downOk or gLastDetail.upOk)
  let accent = if failed: C_RED else: C_BLUE

  # header (outside cards)
  backChip(dc, "SPEED TEST")
  if gTestRunning:
    pill(dc, 340, 56, 90, 22, "RUNNING", C_YELLOW, gFontRowVal)
  elif failed:
    pill(dc, 340, 56, 90, 22, "FAILED", C_RED, gFontRowVal)
  elif gLastDetail.ok:
    pill(dc, 340, 56, 90, 22, "DONE", C_GREEN, gFontRowVal)
  else:
    pill(dc, 340, 56, 90, 22, "READY", C_GREEN, gFontRowVal)

  # phase + progress: 108..200
  card(dc, 22, 108, 426, 92, 6)
  let phaseTxt =
    case gTestPhase
    of tpIdle: "Ready when you are"
    of tpPing: "Measuring latency..."
    of tpDownload: "Testing download..."
    of tpUpload: "Testing upload..."
    of tpFinished:
      if gLastDetail.ok: "Test complete"
      elif partial: "Partial result"
      else: "Test failed"
  text(dc, 40, 114, 280, 20, phaseTxt, gFontLabel,
       (if failed: C_RED else: C_TEXT))
  text(dc, 364, 114, 66, 20, $(int(gTestProgress * 100.0)) & "%",
       gFontRowVal, accent,
       DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  meter(dc, 40, 146, 390, 12, gTestProgress, accent)
  text(dc, 40, 170, 390, 18,
       (if gTestRunning: "Measuring live traffic to Cloudflare's global edge."
        elif failed: "Some measurements failed. Check your connection and retry."
        elif gLastDetail.ok: "Latest completed result shown below."
        else: "Press START TEST to measure your connection."),
       gFontTiny, (if failed: C_RED else: C_DIM))

  # headline metrics: ping / download / upload - 208..312
  metricCard(dc, 22, "PING",
             (if gTestPingOk: fmtMs(gPing) else: "-- ms"),
             (if gTestPingOk: "jitter " & fmtMs(gJitter) else: "jitter  --"),
             (if failed and not gTestPingOk: C_RED else: C_GREEN))
  metricCard(dc, 168, "DOWNLOAD",
             (if gTestDownOk: fmtSpeed(gTestDown, testUnitMode())
              else: speedUnitPlaceholder(testUnitMode())),
             (if gSpeedTargetDown > 0: "target " &
                fmtSize(uint64(gSpeedTargetDown), testUnitMode())
              else: "--"),
             (if failed and not gTestDownOk: C_RED else: C_BLUE))
  metricCard(dc, 314, "UPLOAD",
             (if gTestUpOk: fmtSpeed(gTestUp, testUnitMode())
              else: speedUnitPlaceholder(testUnitMode())),
             (if gSpeedTargetUp > 0: "target " &
                fmtSize(uint64(gSpeedTargetUp), testUnitMode())
              else: "--"),
             (if failed and not gTestUpOk: C_RED else: C_PURPLE))

  # detailed numbers: 320..448 (4 rows at 24px pitch)
  card(dc, 22, 320, 426, 128, 6)
  text(dc, 40, 326, 240, 16, "RESULT DETAILS", gFontLabel, C_MUTED)
  detailRow(dc, 350, "SERVER", "Cloudflare (global edge)")
  detailRow(dc, 374, "DOWNLOADED",
            (if gTestDownOk:
               fmtSize(gTestDownBytes, testUnitMode()) & "  in  " &
               gTestDownSec.formatFloat(ffDecimal, 1) & " s"
             elif not gTestRunning: "failed"
             else: "-"))
  detailRow(dc, 398, "UPLOADED",
            (if gTestUpOk:
               fmtSize(gTestUpBytes, testUnitMode()) & "  in  " &
               gTestUpSec.formatFloat(ffDecimal, 1) & " s"
             elif not gTestRunning: "failed"
             else: "-"))
  detailRow(dc, 422, "TESTED",
            (if gLastDetail.ts > 0: fmtTs(gLastDetail.ts) else: "-"))

  # actions: 456..500
  uiButton(dc, BTN_START_X, BTN_START_Y, BTN_START_W, BTN_START_H,
           (if gTestRunning: "CANCEL TEST" else: "START TEST"),
           (if gTestRunning: C_RED else: C_GREEN), UI_START)

  # recent history: 508..612
  card(dc, 22, 508, 426, 104, 6)
  text(dc, 40, 514, 240, 16, "RECENT TESTS", gFontLabel, C_MUTED)
  if gHist.len == 0:
    text(dc, 40, 538, 388, 18, "No previous tests yet", gFontTiny, C_DIM)
  else:
    for i, h in gHist:
      let ry = 538 + i * 22
      text(dc, 40, ry, 86, 18, fmtTsShort(h.ts), gFontTiny, C_DIM)
      if h.ok:
        text(dc, 130, ry, 100, 18, "v " & fmtSpeed(h.downBps, dashUnitMode()), gFontRow, C_BLUE)
        text(dc, 236, ry, 100, 18, "^ " & fmtSpeed(h.upBps, dashUnitMode()), gFontRow, C_PURPLE)
        text(dc, 340, ry, 90, 18, "ping " & fmtMs(h.pingMs), gFontRow, C_GREEN)
      else:
        text(dc, 130, ry, 280, 18, "FAILED", gFontRow, C_RED)

  text(dc, 22, 624, WIN_W - 44, 14,
       "Rates in Mbps / kbps and MB/s · byte volumes use decimal units",
       gFontTiny, C_DIM)

# ---------------------------------------------------------------------------
# Settings screen
# ---------------------------------------------------------------------------

proc isAutostartOn(): bool    # forward: defined with the registry helpers below

proc circleFill(dc: pointer, cx, cy, radius: int, color: cuint) =
  ## Filled circle via GDI+.
  if gPaintGfx != nil:
    let b = gpBrush(color)
    if b != nil:
      discard gdipFillEllipse(gPaintGfx, b, cfloat(cx - radius), cfloat(cy - radius),
                              cfloat(radius * 2), cfloat(radius * 2))
      discard gdipDeleteBrush(b)

proc switchState(dc: pointer, on: bool, x, y: int, accent: cuint) =
  ## iOS-style toggle: 34x18 rounded pill, knob slides left/right.
  const W = 34
  const H = 18
  let fill = if on: accent else: rgb(52, 60, 74)
  roundBox(dc, x, y, W, H, 9, fill)
  let kx = if on: x + W - 14 else: x + 2
  circleFill(dc, kx + 6, y + 9, 6, if on: C_BG else: rgb(160, 168, 182))

proc settingsRow(dc: pointer, i: int, on: bool) =
  ## Toggle entry: title + wrapped description left, switch right.
  let e = SET_ENTRIES[i]
  let y = gSetRowY[i]
  let h = gSetRowH[i]
  let hot = gUiHover == e.id or gUiPressed == e.id
  if hot:
    roundBox(dc, BTN_SET_ROW1_X, y, BTN_SET_ROW_W, h, 4, rgb(26, 32, 44))
  text(dc, SET_TEXT_X, y + SET_PAD_TOP, setTextW(i), SET_TITLE_H, e.title,
       gFontRow, C_TEXT)
  text(dc, SET_TEXT_X, y + SET_PAD_TOP + SET_TITLE_H + SET_DESC_GAP,
       setTextW(i), h - SET_PAD_TOP - SET_TITLE_H - SET_DESC_GAP, e.desc,
       gFontDesc, C_DIM, DT_LEFT or DT_TOP or DT_WORDBREAK or DT_NOPREFIX)
  switchState(dc, on, BTN_SET_ROW1_X + BTN_SET_ROW_W - 56, y + (h - 18) div 2,
              C_GREEN)

proc pillUnitMode(): int =
  gPillUnitMode

proc dashUnitMode(): int =
  gDashUnitMode

proc testUnitMode(): int =
  gTestUnitMode

proc adapterLabel(): string =
  ## Label baris adapter: Auto mengikuti default route OS.
  case gAdapterMode
  of AdapterAll: "All adapters"
  of AdapterPick:
    if gAdapterPickName.len > 0: gAdapterPickName else: "Auto (fallback)"
  else: "Auto (default route)"

proc dropdownValue(id: int): string =
  case id
  of UI_SET_PILL_UNIT: speedUnitLabel(pillUnitMode())
  of UI_SET_DASH_UNIT: speedUnitLabel(dashUnitMode())
  of UI_SET_TEST_UNIT: speedUnitLabel(testUnitMode())
  of UI_SET_ADAPTER: adapterLabel()
  else: ""

proc settingsDropdown(dc: pointer, i: int) =
  ## Dropdown entry: title + wrapped description left, value field right.
  ## Clicking the row opens the option list (see openDropdown / dropPanelRect).
  let e = SET_ENTRIES[i]
  let y = gSetRowY[i]
  let h = gSetRowH[i]
  let open = gDropId == e.id
  let hot = gUiHover == e.id or gUiPressed == e.id or open
  if hot:
    roundBox(dc, BTN_SET_ROW1_X, y, BTN_SET_ROW_W, h, 4, rgb(26, 32, 44))
  text(dc, SET_TEXT_X, y + SET_PAD_TOP, setTextW(i), SET_TITLE_H, e.title,
       gFontRow, C_TEXT, DT_LEFT or DT_VCENTER or DT_SINGLELINE or
       DT_NOPREFIX or DT_END_ELLIPSIS)
  text(dc, SET_TEXT_X, y + SET_PAD_TOP + SET_TITLE_H + SET_DESC_GAP,
       setTextW(i), h - SET_PAD_TOP - SET_TITLE_H - SET_DESC_GAP, e.desc,
       gFontDesc, C_DIM, DT_LEFT or DT_TOP or DT_WORDBREAK or DT_NOPREFIX)

  # Dropdown field on the right, vertically centred in the entry
  let fieldX = BTN_SET_ROW1_X + BTN_SET_ROW_W - 160
  let fieldW = 140
  let fieldH = 26
  let fieldY = y + (h - fieldH) div 2
  roundBox(dc, fieldX, fieldY, fieldW, fieldH, 3,
           if hot: rgb(38, 47, 65) else: rgb(22, 28, 41))
  roundBorder(dc, fieldX, fieldY, fieldW, fieldH, 3,
              if hot: C_GREEN else: C_STROKE)
  text(dc, fieldX + 10, fieldY, fieldW - 36, fieldH, dropdownValue(e.id),
       gFontRow, C_TEXT, DT_SINGLELINE or DT_VCENTER or DT_NOPREFIX or
       DT_END_ELLIPSIS)
  # Chevron icon (down.png derived): press / hot / idle
  var arrow: pointer = nil
  if gUiPressed == e.id: arrow = gDownIconPress
  elif hot: arrow = gDownIconHover
  else: arrow = gDownIconNormal
  if arrow != nil and gGdiplusOk:
    var gfx: pointer = nil
    if gdipCreateFromHdc(dc, addr gfx) == 0 and gfx != nil:
      discard gdipDrawImageI(gfx, arrow,
        cast[cint](fieldX + fieldW - 24), cast[cint](fieldY + 5))
      discard gdipDeleteGraphics(gfx)

# --- dropdown list (settings rows with options) ----------------------------
const
  DROP_ITEM_H = 28
  DROP_PAD = 5
  DROP_W = 260

proc settingsRowY(id: int): int =
  ## Top edge of the entry that owns this id (0 when unknown).
  let i = setRowIndex(id)
  if i < 0: 0 else: gSetRowY[i]

proc settingsRowH(id: int): int =
  let i = setRowIndex(id)
  if i < 0: 0 else: gSetRowH[i]

proc onSettingsRow(id, x, y: int): bool =
  let i = setRowIndex(id)
  if i < 0: return false
  x >= BTN_SET_ROW1_X and x < BTN_SET_ROW1_X + BTN_SET_ROW_W and
    y >= gSetRowY[i] and y < gSetRowY[i] + gSetRowH[i]

proc dropPanelRect(): tuple[x, y, w, h: int] =
  ## Panel list di-align ke tepi kanan baris pemiliknya. Kalau tidak ada ruang
  ## di bawah (baris terakhir menabrak tombol BACK), panel dibuka ke atas.
  ensureSettingsLayout()
  let y0 = settingsRowY(gDropId)
  let yh = settingsRowH(gDropId)
  let h = gDropItems.len * DROP_ITEM_H + 2 * DROP_PAD
  let x = BTN_SET_ROW1_X + BTN_SET_ROW_W - DROP_W
  let below = gSetBackY - 8 - (y0 + yh + 2)
  let y = if h <= below: y0 + yh + 2 else: max(48, y0 - 4 - h)
  (x, y, DROP_W, h)

proc dropItemAt(x, y: int): int =
  if gDropId == 0: return -1
  let r = dropPanelRect()
  if x < r.x or x >= r.x + r.w or y < r.y or y >= r.y + r.h: return -1
  let i = (y - r.y - DROP_PAD) div DROP_ITEM_H
  if i >= 0 and i < gDropItems.len: i else: -1

proc closeDropdown() =
  if gDropId == 0: return
  gDropId = 0
  gDropHover = -1
  gDropPressed = -1
  gDropItems = @[]
  gDropLuids = @[]

proc currentDropIndex(): int =
  ## Indeks opsi yang sedang berlaku, untuk dot penanda.
  case gDropId
  of UI_SET_PILL_UNIT: pillUnitMode()
  of UI_SET_DASH_UNIT: dashUnitMode()
  of UI_SET_TEST_UNIT: testUnitMode()
  of UI_SET_ADAPTER:
    if gAdapterMode == AdapterAuto: 0
    elif gAdapterMode == AdapterAll: 1
    else:
      var idx = -1
      for i, l in gDropLuids:
        if i >= 2 and l == gAdapterPickLuid: idx = i
      idx
  else: -1

proc openDropdown(id: int) =
  ## Buka daftar opsi. Daftar dibangun sekali di sini (bukan saat repaint),
  ## jadi tabel adapter tidak dibaca ulang tiap kali panel digambar.
  if gDropId == id:
    closeDropdown()
    return
  closeDropdown()
  gDropId = id
  if id == UI_SET_ADAPTER:
    gDropItems = @["Auto (default route)", "All adapters"]
    gDropLuids = @[0'u64, 0'u64]
    gAdapterList = traffic.listAdapters()
    for a in gAdapterList:
      gDropItems.add(a.name)
      gDropLuids.add(a.luid)
  else:
    gDropItems = @[speedUnitLabel(SPEED_UNIT_BITS),
                   speedUnitLabel(SPEED_UNIT_BYTES_1024),
                   speedUnitLabel(SPEED_UNIT_BYTES_1000)]
  gDropHover = -1
  gDropPressed = -1

proc applyDropdown(i: int) =
  if i < 0 or i >= gDropItems.len or gEng == nil: return
  case gDropId
  of UI_SET_PILL_UNIT:
    gPillUnitMode = gEng[].setSpeedPillUnit(i)
  of UI_SET_DASH_UNIT:
    gDashUnitMode = gEng[].setDashboardUnit(i)
  of UI_SET_TEST_UNIT:
    gTestUnitMode = gEng[].setTestUnit(i)
  of UI_SET_ADAPTER:
    # Opsi 0 = Auto, 1 = All, sisanya adapter tertentu (LUID tersimpan).
    var mode = AdapterAuto
    var name = ""
    var luid = 0'u64
    if i == 1:
      mode = AdapterAll
    elif i >= 2:
      mode = AdapterPick
      name = gDropItems[i]
      luid = gDropLuids[i]
    gEng[].setAdapterSelection(mode, name, luid)
    gAdapterMode = mode
    gAdapterPickName = if mode == AdapterPick: name else: ""
    gAdapterPickLuid = luid
  else:
    discard
  closeDropdown()

proc renderDropPanel(dc: pointer) =
  if gDropId == 0 or gDropItems.len == 0: return
  let r = dropPanelRect()
  roundBox(dc, r.x, r.y, r.w, r.h, 6, rgb(16, 21, 31))
  roundBorder(dc, r.x, r.y, r.w, r.h, 6, C_STROKE)
  let cur = currentDropIndex()
  for i, label in gDropItems:
    let iy = r.y + DROP_PAD + i * DROP_ITEM_H
    if gDropPressed == i or gDropHover == i:
      roundBox(dc, r.x + 3, iy + 1, r.w - 6, DROP_ITEM_H - 2, 4,
               if gDropPressed == i: rgb(40, 52, 72) else: rgb(26, 33, 46))
    if i == cur:
      circleFill(dc, r.x + 14, iy + DROP_ITEM_H div 2, 3, C_GREEN)
    text(dc, r.x + 26, iy, r.w - 34, DROP_ITEM_H, label, gFontRow,
         if i == cur: C_TEXT else: C_MUTED,
         DT_LEFT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX or DT_END_ELLIPSIS)

proc renderSettingsScreen(dc: pointer) =
  # header: back chevron fused with the title
  backChip(dc, "SETTINGS")

  ensureSettingsLayout()
  for i in 0 ..< SET_ENTRIES.len:
    case SET_ENTRIES[i].kind
    of skToggle:
      var on = gShowSpeedPill
      if SET_ENTRIES[i].id == UI_SET_AUTORUN: on = isAutostartOn()
      settingsRow(dc, i, on)
    of skDropdown:
      settingsDropdown(dc, i)

  # open option list last: it must cover the rows
  renderDropPanel(dc)

# ---------------------------------------------------------------------------
# Frame dispatch
# ---------------------------------------------------------------------------
proc render(dc: pointer) =
  beginPaintGfx(dc)
  discard setBkMode(dc, TRANSPARENT)
  rectFill(dc, 0, 0, WIN_W, WIN_H, C_BG)
  renderTitleBar(dc)
  if gScreen == scSpeedTest:
    renderSpeedScreen(dc)
  elif gScreen == scSettings:
    renderSettingsScreen(dc)
  else:
    renderDashboard(dc)
  endPaintGfx()

# ---------------------------------------------------------------------------
# System tray
# ---------------------------------------------------------------------------
proc drawNIcon(): pointer =
  ## Runtime-drawn green "N" icon owned by the caller. nil on failure.
  const S = 32
  let screenDc = getDC(nil)
  if screenDc == nil: return nil
  let colorBmp = createCompatibleBitmap(screenDc, S, S)
  let maskBmp = createBitmap(S, S, 1, 1, nil)
  let mdc = createCompatibleDC(screenDc)
  if colorBmp == nil or maskBmp == nil or mdc == nil:
    if colorBmp != nil: discard deleteObject(colorBmp)
    if maskBmp != nil: discard deleteObject(maskBmp)
    if mdc != nil: discard deleteDC(mdc)
    discard releaseDC(nil, screenDc)
    return nil
  let old = selectObject(mdc, colorBmp)
  rectFill(mdc, 0, 0, S, S, C_BG)
  roundBox(mdc, 1, 1, S - 2, S - 2, 8, C_GREEN)
  text(mdc, 1, 1, S - 2, S - 2, "N", gFontValue, C_BG,
       DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
  discard selectObject(mdc, old)
  discard deleteDC(mdc)
  let mdc2 = createCompatibleDC(screenDc)
  if mdc2 == nil:
    discard deleteObject(colorBmp)
    discard deleteObject(maskBmp)
    discard releaseDC(nil, screenDc)
    return nil
  let old2 = selectObject(mdc2, maskBmp)
  rectFill(mdc2, 0, 0, S, S, 0'u32)  # opaque mask
  discard selectObject(mdc2, old2)
  discard deleteDC(mdc2)
  discard releaseDC(nil, screenDc)

  var ii: IconInfo
  ii.fIcon = 1
  ii.xHotspot = 0
  ii.yHotspot = 0
  ii.hbmMask = maskBmp
  ii.hbmColor = colorBmp
  let icon = createIconIndirect(addr ii)
  # CreateIconIndirect copies both bitmaps, so ours are never needed again -
  # on success as well as on failure.
  discard deleteObject(colorBmp)
  discard deleteObject(maskBmp)
  icon

proc loadIconFromResource(px: int): pointer =
  ## Load the app icon straight from the exe's embedded ICON resource
  ## (NetEye.rc, resource ID 1). nil if unavailable. This avoids shipping or
  ## extracting NetEye.ico as a loose file - the icon lives inside the binary.
  let hInst = getModuleHandleW(nil)
  if hInst == nil: return nil
  # Resource ID 1 == MAKEINTRESOURCE(1): the pointer value IS the integer id.
  # fuLoad = 0 (no LR_LOADFROMFILE) => load from the module's own resources.
  loadImageW(hInst, cast[ptr uint16](1), cuint(IMAGE_ICON),
             cint(px), cint(px), cuint(0))

proc makeTrayIcon(): pointer =
  # Prefer the embedded app icon; fall back to runtime draw.
  let fromFile = loadIconFromResource(max(16, getSystemMetrics(SM_CXSMICON)))
  if fromFile != nil:
    gTrayIconOwned = true
    return fromFile
  let drawn = drawNIcon()
  if drawn != nil:
    gTrayIconOwned = true
    return drawn
  gTrayIconOwned = false
  loadIconW(nil, cast[pointer](uint(IDI_APPLICATION)))

proc makeWindowIcon(): pointer =
  ## Custom .ico first, then the runtime "N". Never a shared stock icon, so
  ## the caller can always destroy whatever is returned.
  let fromFile = loadIconFromResource(max(16, getSystemMetrics(SM_CXICON)))
  if fromFile != nil:
    gWindowIconOwned = true
    return fromFile
  let drawn = drawNIcon()
  if drawn != nil:
    gWindowIconOwned = true
    return drawn
  gWindowIconOwned = false
  nil

proc makeTitleIcon(): pointer =
  ## 24x24 version of the app icon for the compact titlebar. Owned by caller.
  let fromFile = loadIconFromResource(24)
  if fromFile != nil:
    gTitleIconOwned = true
    return fromFile
  let drawn = drawNIcon()
  if drawn != nil:
    gTitleIconOwned = true
    return drawn
  gTitleIconOwned = false
  nil

proc addTrayIcon(hwnd: pointer) =
  gTrayIcon = makeTrayIcon()
  gTray.cbSize = cuint(sizeof(NotifyIconDataW))
  gTray.hWnd = hwnd
  gTray.uID = 1
  gTray.uFlags = cuint(NIF_MESSAGE or NIF_ICON or NIF_TIP)
  gTray.uCallbackMessage = cuint(WM_TRAYICON)
  gTray.hIcon = gTrayIcon
  let tip = toWide("NetEye - Internet Monitor")
  for i in 0 ..< min(tip.len - 1, 128):
    gTray.szTip[i] = tip[i]
  # Only mark the tray icon as live when the shell actually added it;
  # otherwise exitTray would try to delete an icon that was never added.
  gTrayActive = shellNotifyIconW(NIM_ADD, addr gTray) != 0

proc removeTrayIcon() =
  if not gTrayActive:
    return
  discard shellNotifyIconW(NIM_DELETE, addr gTray)
  if gTrayIconOwned and gTrayIcon != nil:
    discard destroyIcon(gTrayIcon)
  gTrayIcon = nil
  gTrayIconOwned = false
  gTrayActive = false

proc enterTray(hwnd: pointer) =
  if gMinimized: return
  gMinimized = true
  gTrayTicks = 0
  if gEng != nil:
    gEng[].setLowPower(true)
  addTrayIcon(hwnd)
  # Hide directly instead of letting DefWindowProc minimize us: a minimized
  # window keeps a taskbar button, a hidden one does not.
  discard showWindow(hwnd, SW_HIDE)

proc exitTray() =
  if not gMinimized: return
  gMinimized = false
  gTrayTicks = 0
  if gEng != nil:
    gEng[].setLowPower(false)
  removeTrayIcon()

proc restoreWindow(hwnd: pointer) =
  exitTray()
  discard showWindow(hwnd, SW_SHOW)
  discard showWindow(hwnd, SW_RESTORE)
  discard setForegroundWindow(hwnd)
  discard invalidateRect(hwnd, nil, 1)

proc showTrayMenu(hwnd: pointer) =
  let menu = createPopupMenu()
  if menu == nil: return
  var openTxt = toWide("Open dashboard")
  var exitTxt = toWide("Exit")
  discard appendMenuW(menu, cuint(MF_STRING), 1'u32,
                      cast[ptr uint16](addr openTxt[0]))
  discard appendMenuW(menu, cuint(MF_STRING), 2'u32,
                      cast[ptr uint16](addr exitTxt[0]))
  var pt: PointStruct
  discard getCursorPos(addr pt)
  discard setForegroundWindow(hwnd)
  discard trackPopupMenu(menu, cuint(TPM_RIGHTBUTTON), pt.x, pt.y, 0,
                         hwnd, nil)
  # Required for notification-icon menus: posts a benign message to our
  # window so Windows fully dismisses the menu. Without this a "ghost menu"
  # stays modal and swallows the next clicks (taskbar appears frozen).
  discard postMessageW(hwnd, cuint(WM_NULL), 0'u, 0)
  discard destroyMenu(menu)

# ---------------------------------------------------------------------------
# Settings (toggle handlers shared by the settings screen)
# ---------------------------------------------------------------------------

proc createSpeedPill(inst: pointer)   # forward: defined further below

## Full path of the currently running .exe via GetModuleFileNameW.
## Used for the autostart registration (so a moved executable is always
## registered from its current location). Runtime data no longer lives here -
## it is under %LOCALAPPDATA%\NetEye (see resources.nim).
proc getExePath(): string =
  var buf: array[1024, uint16]
  let n = getModuleFileNameW(getModuleHandleW(nil), addr buf[0], cuint(len(buf)))
  if n == 0: return ""
  wideToUtf8(cast[ptr uint16](addr buf[0]), int(n))

proc normalizeExePath(p: string): string =
  ## Comparison key for exe paths: lower case, '/' -> '\', collapse doubled
  ## separators, strip any trailing backslash. Lets us recognize "the same"
  ## registration even if quoting or slashes differ.
  var s = p.strip().toLowerAscii().replace('/', '\\')
  while "\\\\" in s: s = s.replace("\\\\", "\\")
  while s.len > 3 and s.endsWith("\\"): s = s[0 ..< s.len - 1]
  s

proc autostartName(): seq[uint16] = toWide("NetEye")

proc autostartCommand(): string =
  ## The command line registered in HKCU\...\Run. The --tray flag starts the
  ## app hidden in the tray, which is what the settings row promises.
  let exe = getExePath()
  if exe == "": return ""
  "\"" & exe & "\" --tray"

proc autostartRegisteredPath(): string =
  ## The program part of the registered Run-key command (unquoted), or ""
  ## when the value is missing or unreadable.
  var key: pointer = nil
  let sub = toWide("Software\\Microsoft\\Windows\\CurrentVersion\\Run")
  var name = autostartName()
  if regOpenKeyExW(cast[pointer](uint(HKEY_CURRENT_USER)),
                   cast[ptr uint16](addr sub[0]), 0'u32,
                   cuint(KEY_READ), addr key) != 0:
    return ""
  defer: discard regCloseKey(key)
  var typ: cuint = 0
  var sz: cuint = 0
  if regQueryValueExW(key, cast[ptr uint16](addr name[0]), nil,
                      addr typ, nil, addr sz) != 0:
    return ""
  if typ != 1'u32:  # REG_SZ
    return ""
  if sz == 0: return ""
  var buf = newSeq[uint16](int(sz) div 2 + 1)
  var sz2 = sz
  if regQueryValueExW(key, cast[ptr uint16](addr name[0]), nil,
                      addr typ, cast[ptr uint8](addr buf[0]), addr sz2) != 0:
    return ""
  let s = wideToUtf8(cast[ptr uint16](addr buf[0]), int(sz2) div 2).strip()
  if s.startsWith("\""):
    let endq = s.find('"', 1)
    if endq > 1: return s[1 ..< endq]
    return s[1 .. ^1]
  let sp = s.find(' ')
  if sp < 0: return s
  s[0 ..< sp]

proc isAutostartOn(): bool =
  ## True only when the Run key holds a command line whose program part is
  ## THIS executable (normalized, case-insensitive comparison). A stale entry
  ## pointing at an old location reports false instead of lying.
  let registered = autostartRegisteredPath()
  if registered.len == 0: return false
  let current = getExePath()
  if current.len == 0: return false
  normalizeExePath(registered) == normalizeExePath(current)

proc setAutostart(on: bool) =
  var key: pointer = nil
  var disp: cuint = 0
  let sub = toWide("Software\\Microsoft\\Windows\\CurrentVersion\\Run")
  var name = autostartName()
  if on:
    # Resolve the .exe path at registration time so a moved executable is
    # always registered from its current location. Validate the file exists
    # before writing to the Run key so we never register a missing target.
    let exe = getExePath()
    if exe == "" or not fileExists(exe):
      return
    let cmd = autostartCommand()
    let w = toWide(cmd)
    let rcCreate = regCreateKeyExW(cast[pointer](uint(HKEY_CURRENT_USER)),
                       cast[ptr uint16](addr sub[0]), 0'u32, nil,
                       0'u32, cuint(KEY_WRITE), nil, addr key, addr disp)
    if rcCreate == 0:
      let rcSet = regSetValueExW(key, cast[ptr uint16](addr name[0]), 0'u32,
                             cuint(REG_SZ), cast[ptr uint8](addr w[0]),
                             cuint(w.len * 2))
      discard regCloseKey(key)
      if rcSet != 0: return
  else:
    let rcOpen = regOpenKeyExW(cast[pointer](uint(HKEY_CURRENT_USER)),
                     cast[ptr uint16](addr sub[0]), 0'u32,
                     cuint(KEY_WRITE), addr key)
    if rcOpen == 0:
      let rcDel = regDeleteValueW(key, cast[ptr uint16](addr name[0]))
      discard regCloseKey(key)
      # ERROR_FILE_NOT_FOUND (2) is fine: value simply isn't registered.
      if rcDel != 0 and rcDel != 2: return

proc settingsMenuCommand(hwnd: pointer, cmd: cuint) =
  ## Toggle handler for the settings SCREEN rows (IDs = UI_SET_*).
  ## Every cfg row goes through the engine setters, so the mutation happens
  ## under cfgLock and persistence stays on the injected cfgSaver. The GUI
  ## keeps its render copy in sync so the next paint shows the new value.
  if gEng == nil: return
  case cmd
  of UI_SET_AUTORUN:
    # Registry-only state: re-push cfg so any unrelated pending value is saved.
    setAutostart(not isAutostartOn())
    gEng[].persistCfg()
  of UI_SET_SPEEDPILL:
    gShowSpeedPill = gEng[].setShowSpeedPill(not gShowSpeedPill)
    if gShowSpeedPill:
      if gSpeedHwnd == nil:
        createSpeedPill(getModuleHandleW(nil))
      else:
        discard showWindow(gSpeedHwnd, SW_SHOW)
    else:
      if gSpeedHwnd != nil:
        discard showWindow(gSpeedHwnd, SW_HIDE)
  of UI_SET_SPEEDTEST:
    # Worker thread selalu hidup; flag ini yang mengatur UI dan apakah
    # permintaan tes dikonsumsi. Mematikan saat ada tes berjalan
    # membatalkannya supaya tidak ada tes "tak terlihat" di latar.
    gSpeedtestEnabled = gEng[].setSpeedtestEnabled(not gSpeedtestEnabled)
    if not gSpeedtestEnabled:
      gTestRunning = false
  of UI_SET_PILL_UNIT:
    gPillUnitMode = gEng[].cycleSpeedPillUnit()
  of UI_SET_DASH_UNIT:
    gDashUnitMode = gEng[].cycleDashboardUnit()
  of UI_SET_TEST_UNIT:
    gTestUnitMode = gEng[].cycleTestUnit()
  of UI_SET_ADAPTER:
    # Siklus: Auto (default route) -> All adapters -> tiap adapter -> Auto.
    gAdapterList = traffic.listAdapters()
    var nextMode = AdapterAuto
    var nextName = ""
    var nextLuid = 0'u64
    if gAdapterMode == AdapterAuto and gAdapterList.len > 0:
      nextMode = AdapterAll
    elif gAdapterMode == AdapterAll and gAdapterList.len > 0:
      nextMode = AdapterPick
      nextName = gAdapterList[0].name
      nextLuid = gAdapterList[0].luid
    elif gAdapterMode == AdapterPick:
      var idx = -1
      for i, a in gAdapterList:
        if a.luid == gAdapterPickLuid: idx = i
      if idx >= 0 and idx + 1 < gAdapterList.len:
        nextMode = AdapterPick
        nextName = gAdapterList[idx + 1].name
        nextLuid = gAdapterList[idx + 1].luid
      # habis / adapter hilang: kembali ke Auto
    gEng[].setAdapterSelection(nextMode, nextName, nextLuid)
    gAdapterMode = nextMode
    gAdapterPickName = nextName
    gAdapterPickLuid = nextLuid
  else:
    discard

# ---------------------------------------------------------------------------
# Taskbar speed indicator - embedded as a child window of Shell_TrayWnd
# ---------------------------------------------------------------------------
proc isSystemLightTheme(): bool =
  let sub = toWide("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize")
  let name = toWide("SystemUsesLightTheme")
  var key: pointer = nil
  if regOpenKeyExW(cast[pointer](uint(HKEY_CURRENT_USER)),
                   cast[ptr uint16](addr sub[0]), 0'u32, cuint(KEY_READ),
                   addr key) != 0:
    return false
  var val: cint = 0
  var typ: cuint = 0
  var sz: cuint = cuint(sizeof(val))
  let rc = regQueryValueExW(key, cast[ptr uint16](addr name[0]), nil,
                            addr typ, cast[ptr uint8](addr val), addr sz)
  discard regCloseKey(key)
  rc == 0 and val == 1

proc wideEq(a, b: ptr uint16): bool =
  let pa = cast[ptr UncheckedArray[uint16]](a)
  let pb = cast[ptr UncheckedArray[uint16]](b)
  var i = 0
  while true:
    if pa[i] != pb[i]: return false
    if pa[i] == 0'u16: return true
    i += 1

var
  gEnumClass: ptr uint16 = nil
  gEnumFound: pointer = nil

proc enumChildCb(h: pointer, param: int): cint {.stdcall.} =
  var buf: array[0 .. 255, uint16]
  discard getClassNameW(h, cast[ptr uint16](addr buf[0]), 256)
  if wideEq(cast[ptr uint16](addr buf[0]), gEnumClass):
    gEnumFound = h
    return 0
  return 1

proc sampleTaskbarColor() =
  # Sample the real composited taskbar colour from the screen so the colour
  # key makes our background disappear into the bar on any Windows theme.
  let hdc = getDC(nil)
  if hdc == nil: return
  var r: RectStruct
  if gTaskbarHwnd != nil and getWindowRect(gTaskbarHwnd, addr r) != 0:
    let sx = r.left + max(8, (r.right - r.left) div 2)
    let sy = r.top + (r.bottom - r.top) div 2
    if sy > 0 and sy < getSystemMetrics(SM_CYSCREEN):
      # GDI GetPixel returns 0xBBGGRR; rgb() also uses that layout.
      gTaskbarColor = getPixel(hdc, cint(sx), cint(sy)) and 0x00ffffff'u32
  discard releaseDC(nil, hdc)

proc findTaskbarParts() =
  let tbCls = toWide("Shell_TrayWnd")
  gTaskbarHwnd = findWindowW(cast[ptr uint16](addr tbCls[0]), nil)
  gTrayHwnd = nil
  gPillX = -1
  gPillY = -1
  gLightTheme = isSystemLightTheme()
  sampleTaskbarColor()

proc findTrayWnd(): pointer =
  if gTrayHwnd != nil and isWindow(gTrayHwnd) != 0:
    return gTrayHwnd
  if gTaskbarHwnd == nil: return nil
  let trayCls = toWide("TrayNotifyWnd")
  gEnumClass = cast[ptr uint16](addr trayCls[0])
  gEnumFound = nil
  discard enumChildWindows(gTaskbarHwnd, cast[pointer](enumChildCb), 0)
  gEnumClass = nil
  gTrayHwnd = gEnumFound
  gEnumFound

proc renderSpeedPill(dc: pointer, w, h: int) =
  discard setBkMode(dc, TRANSPARENT)
  # Background exactly matches the taskbar and is registered as a colour key,
  # so only the text/arrows are visible - it looks painted into the taskbar.
  let bg = gTaskbarColor
  let fg = if gLightTheme: rgb(20, 20, 20) else: rgb(226, 230, 238)
  let sep = if gLightTheme: rgb(150, 150, 150) else: rgb(70, 70, 70)
  rectFill(dc, 0, 0, w, h, bg)
  let half = w div 2
  line(dc, half, 5, half, h - 5, sep)
  let flagsCenter: uint = DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX
  let flagsLeft: uint = DT_LEFT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX
  text(dc, 4, 0, 20, h, "↓", gFontSpeedArrow, C_GREEN, flagsCenter)
  text(dc, 26, 0, half - 28, h, fmtSpeed(gDown, pillUnitMode()), gFontSpeed, fg, flagsLeft)
  text(dc, half + 2, 0, 20, h, "↑", gFontSpeedArrow, C_BLUE, flagsCenter)
  text(dc, half + 24, 0, half - 26, h, fmtSpeed(gUp, pillUnitMode()), gFontSpeed, fg, flagsLeft)

proc speedWndProc(hwnd: pointer, msg: cuint, wp: uint, lp: int): int {.stdcall.} =
  case msg
  of WM_PAINT:
    var ps: PaintStruct
    var cr: RectStruct
    discard getClientRect(hwnd, addr cr)
    let cw = max(1, cr.right - cr.left)
    let ch = max(1, cr.bottom - cr.top)
    let dc = beginPaint(hwnd, addr ps)
    if dc == nil:
      discard endPaint(hwnd, addr ps)
      return 0
    let mem = createCompatibleDC(dc)
    let bmp = if mem != nil: createCompatibleBitmap(dc, cw, ch) else: nil
    if mem == nil or bmp == nil:
      if bmp != nil: discard deleteObject(bmp)
      if mem != nil: discard deleteDC(mem)
      discard endPaint(hwnd, addr ps)
      return 0
    let oldBmp = selectObject(mem, bmp)
    beginPaintGfx(mem)
    renderSpeedPill(mem, cw, ch)
    endPaintGfx()
    discard bitBlt(dc, 0, 0, cw, ch, mem, 0, 0, cuint(SRCCOPY))
    discard selectObject(mem, oldBmp)
    discard deleteObject(bmp)
    discard deleteDC(mem)
    discard endPaint(hwnd, addr ps)
    return 0
  of WM_ERASEBKGND:
    return 1
  of WM_NCHITTEST:
    # WS_EX_TRANSPARENT already makes the window manager skip us for hit
    # testing; this is a constant-time fallback, never a blocking path.
    return HTTRANSPARENT
  of WM_DESTROY:
    return 0
  else:
    discard
  defWindowProcW(hwnd, msg, wp, lp)

proc computePillPos(): tuple[x, y: cint] =
  ## Screen coordinates, just left of the notification area. Only kernel-side
  ## rect reads (GetWindowRect / EnumChildWindows never send messages), so
  ## positioning costs zero synchronous calls into Explorer.
  var tbRect, trRect: RectStruct
  discard getWindowRect(gTaskbarHwnd, addr tbRect)
  let tbW = tbRect.right - tbRect.left
  let tbH = tbRect.bottom - tbRect.top
  let horizontal = tbH <= tbW
  let tray = findTrayWnd()
  var x, y: cint
  if horizontal:
    y = tbRect.top + (tbH - PILL_H) div 2
    if tray != nil:
      discard getWindowRect(tray, addr trRect)
      x = trRect.left - PILL_W - 6
    else:
      x = tbRect.right - PILL_W - 250
  else:
    x = tbRect.left + (tbW - PILL_W) div 2
    if tray != nil:
      discard getWindowRect(tray, addr trRect)
      y = trRect.top - PILL_H - 6
    else:
      y = tbRect.bottom - PILL_H - 250
  (max(0, x), max(0, y))

proc positionSpeedPill() =
  if gSpeedHwnd == nil or gTaskbarHwnd == nil: return
  let (x, y) = computePillPos()
  # Only call SetWindowPos when the dock position actually changes. This
  # touches ONLY our own window - never Explorer's.
  if x != gPillX or y != gPillY:
    discard setWindowPos(gSpeedHwnd, nil, x, y, 0, 0,
                         cuint(SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE))
    gPillX = x
    gPillY = y

proc saveWindowPos(hwnd: pointer) =
  ## Remember the last client-placed position (written on every exit path).
  ## Never raises: a read-only/locked pos file must not take the app down.
  try:
    var r: RectStruct
    if getWindowRect(hwnd, addr r) == 0: return
    # Screen coordinates, negative values allowed (secondary monitor).
    atomicWriteFile(windowPosPath(), $r.left & "," & $r.top)
  except CatchableError:
    discard

proc loadWindowPos(): tuple[x, y: int, ok: bool] =
  ## Read the saved position; reject it when the virtual screen no longer fits
  ## it (resolution / monitor removed) so the window never opens off-screen.
  result = (0, 0, false)
  let path = windowPosPath()
  if not fileExists(path): return
  let raw = try: readFile(path) except CatchableError: return
  let parts = raw.strip().split(',')
  if parts.len != 2: return
  let x = try: parseInt(parts[0].strip()) except CatchableError: return
  let y = try: parseInt(parts[1].strip()) except CatchableError: return
  # Coordinates may be negative on a monitor left of / above the primary one,
  # so validate against the whole virtual screen instead of rejecting x < 0.
  let vx = getSystemMetrics(SM_XVIRTUALSCREEN)
  let vy = getSystemMetrics(SM_YVIRTUALSCREEN)
  let vw = getSystemMetrics(SM_CXVIRTUALSCREEN)
  let vh = getSystemMetrics(SM_CYVIRTUALSCREEN)
  # Require the title band + a usable strip to overlap the virtual screen.
  if x + 120 < vx or y + 60 < vy: return
  if x >= vx + vw or y >= vy + vh: return
  result = (x, y, true)

proc reassertPillTop()

proc createSpeedPill(inst: pointer) =
  findTaskbarParts()
  if gTaskbarHwnd == nil: return
  let clsName = toWide("NetEyeSpeedPillWnd")
  var wc: WndClassEx
  wc.cbSize = cuint(sizeof(WndClassEx))
  wc.style = cuint(CS_HREDRAW or CS_VREDRAW)
  wc.lpfnWndProc = cast[pointer](speedWndProc)
  wc.hInstance = inst
  wc.hCursor = loadCursorW(nil, cast[pointer](uint(IDC_ARROW)))
  let clsBrush = createSolidBrush(gTaskbarColor)
  wc.hbrBackground = clsBrush
  wc.lpszClassName = cast[ptr uint16](addr clsName[0])
  # The class stays registered for the process lifetime (Explorer restarts
  # re-create only the window). A second RegisterClassExW fails, and the class
  # then still owns its first brush, so drop the fresh one.
  if registerClassExW(addr wc) == 0:
    discard deleteObject(clsBrush)
  # Standalone topmost overlay, OWNED by the taskbar (GWLP_HWNDPARENT). The
  # owner link is the structural z-order contract (an owned window is always
  # kept above its owner); it is set ONCE here and after an Explorer restart,
  # never re-asserted periodically (that dragged the taskbar's owner-cluster
  # above open shell menus - NetSpeedTray #200). Click-through is resolved by
  # the window manager via WS_EX_TRANSPARENT, so Explorer's hit-test never
  # calls our wndproc. Burial recovery is event-driven (WinEvent hooks).
  # (A WS_CHILD of Shell_TrayWnd was tried and rejected: Explorer's UI thread
  # and ours get their input queues attached, which froze the taskbar on
  # this machine as soon as the tray menu opened.)
  let ex = cuint(WS_EX_TOOLWINDOW or WS_EX_TOPMOST or WS_EX_NOACTIVATE or
                 WS_EX_LAYERED or WS_EX_TRANSPARENT)
  let (px, py) = computePillPos()
  gSpeedHwnd = createWindowExW(ex, cast[ptr uint16](addr clsName[0]), nil,
    cuint(WS_POPUP), px, py, PILL_W, PILL_H, nil, nil, inst, nil)
  if gSpeedHwnd != nil:
    gPillX = px
    gPillY = py
    # Colour key: the pill's background is painted in the sampled taskbar
    # colour and then made transparent, so only text/arrows remain.
    discard setLayeredWindowAttributes(gSpeedHwnd, gTaskbarColor, 0'u8,
                                       cuint(LWA_COLORKEY))
    discard invalidateRect(gSpeedHwnd, nil, 0)
    # Dock to the taskbar BEFORE showing: owner link + ONE topmost assert (see
    # reassertPillTop). This is the only moment we ever assert topmost, and
    # doing it before the first ShowWindow avoids a z-order flicker on screen.
    reassertPillTop()
    discard showWindow(gSpeedHwnd, SW_SHOW)

proc reassertPillTop() =
  ## Dock the pill to the taskbar (owner link) - the NetSpeedTray pattern.
  ## The GWLP_HWNDPARENT link is the CONTRACT: an owned window is always kept
  ## above its owner by the window manager. HWND_TOPMOST is asserted exactly
  ## ONCE, at the moment the link is (re)established - a periodic assert while
  ## owner-linked drags the taskbar's owner-cluster above open shell menus
  ## (NetSpeedTray #200: menu clipped 23/23 samples with the periodic assert).
  ## In steady state this proc does NOTHING.
  if gSpeedHwnd == nil or gTaskbarHwnd == nil: return
  if isWindow(gSpeedHwnd) == 0 or isWindow(gTaskbarHwnd) == 0: return
  if gPillOwnerSet: return
  discard setWindowLongPtrW(gSpeedHwnd, cint(GWLP_HWNDPARENT),
                            cast[int](gTaskbarHwnd))
  gPillOwnerSet = true
  discard setWindowPos(gSpeedHwnd, cast[pointer](-1), 0, 0, 0, 0,
    cuint(SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE or SWP_NOOWNERZORDER))

# --- Burial detection & reseat (event-driven, never periodic) ---------------

var
  # The taskbar's OWN normal Z-band, learned as the LOWEST band ever observed
  # (Win11 builds differ: this machine shows the taskbar in band 1 when idle
  # but keeps it in band 6 while engaged, so a hardcoded "band > 1 means
  # raised" would defer recovery forever - the pill would never come back).
  # Only a band ABOVE that learned normal band is a real raise (Start / Task
  # View); 0 = not observed yet.
  gTbBandNormal: cuint = 0
  # When the taskbar was first seen in a raised band, for the fallback below.
  gTbBandRaisedSince: float64 = 0.0

proc taskbarBandRaised(tb: pointer, now: float64): bool =
  ## NetSpeedTray _taskbar_band_raised: the taskbar sits ABOVE its normal band
  ## (Start / Task View lifted it). A fallback keeps recovery alive on a shell
  ## that keeps the taskbar raised: after 60 s treat the raised band as normal.
  var band: cuint = 0
  if getWindowBand(tb, addr band) == 0: return false  # API failed: not raised
  if gTbBandNormal == 0'u32:
    # First reading ever: adopt it as the normal band.
    gTbBandNormal = band
    gTbBandRaisedSince = 0.0
    return false
  if band <= gTbBandNormal:
    # A lower band observed than we thought normal: lower the baseline too.
    if band < gTbBandNormal: gTbBandNormal = band
    gTbBandRaisedSince = 0.0
    return false
  if gTbBandRaisedSince == 0.0: gTbBandRaisedSince = now
  if now - gTbBandRaisedSince > 60.0:
    # Stuck "raised" for over a minute: not Start / Task View - the shell
    # keeps it here. Adopt this band as normal and check the Z-order from
    # now on (NetSpeedTray _BAND_RAISED_FALLBACK_S).
    gTbBandNormal = band
    gTbBandRaisedSince = 0.0
    return false
  true

proc isPillBuried(): bool =
  ## True when the pill sits BELOW its taskbar in the Z-order: invisible
  ## although "visible". Pure GW_HWNDPREV walk from the taskbar towards the
  ## top - kernel-side reads only, no messages sent, a dozen steps typically.
  if gSpeedHwnd == nil or gTaskbarHwnd == nil: return false
  if isWindow(gSpeedHwnd) == 0 or isWindow(gTaskbarHwnd) == 0: return false
  # The actual owner may differ from the cached taskbar handle after a shell
  # re-order; trust the live owner link.
  let tb = getWindowLongPtrW(gSpeedHwnd, cint(GWLP_HWNDPARENT))
  var cur: pointer = gTaskbarHwnd
  if tb != 0 and isWindow(cast[pointer](tb)) != 0:
    cur = cast[pointer](tb)
  # A band above the taskbar's own normal band = Start / Task View raised it:
  # the walk cannot tell burial from "moved with the taskbar" - do not guess
  # and do not act (NetSpeedTray _taskbar_band_raised). The band dropping
  # back fires the foreground hook again, and that check catches any burial
  # the shell left behind.
  if taskbarBandRaised(cur, epochTime()): return false
  for _ in 0 ..< 256:
    cur = getWindow(cur, GW_HWNDPREV)
    if cur == nil: return true     # reached the top without finding the pill
    if cur == gSpeedHwnd: return false
  false

var
  gReseatBackoff: float64 = 1.0    # seconds; doubles on each lost fight
  gReseatLastTs: float64 = 0.0

proc getForegroundWindow(): pointer {.dynlib: "user32", importc: "GetForegroundWindow".}
proc isShellWindow(h: pointer): bool =
  ## Taskbar or desktop windows: a foreground switch to/from these means the
  ## USER clicked the taskbar / showed the desktop - a burial that follows is
  ## their doing, never a shell fight (NetSpeedTray _SHELL_FOREGROUND_CLASSES).
  if h == nil or isWindow(h) == 0: return false
  var buf: array[0 .. 63, uint16]
  if getClassNameW(h, cast[ptr uint16](addr buf[0]), 64) <= 0: return false
  const names = ["Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Progman", "WorkerW"]
  for n in names:
    let w = toWide(n)
    var i = 0
    while true:
      if buf[i] != w[i]: break
      if buf[i] == 0'u16: return true
      i += 1
  false

proc isPreviewOpen(): bool =
  ## True while a taskbar thumbnail preview (TaskListThumbnailWnd) is on
  ## screen. Hovering taskbar buttons re-orders the shell in bursts and the
  ## shell re-buries the pill on every preview switch; that is never a
  ## "fight" to back off from - the user is just looking at previews.
  let thumbCls = toWide("TaskListThumbnailWnd")
  let h = findWindowW(cast[ptr uint16](addr thumbCls[0]), nil)
  h != nil and isWindowVisible(h) != 0

proc reseatPillAboveTaskbar() =
  ## Insert the pill DIRECTLY above its taskbar - never at the top of the
  ## topmost band (NetSpeedTray's pasharm insertion point). Everything already
  ## above the taskbar (open menus, jump lists, tooltips, flyouts) stays above
  ## the pill, so this can never clip a menu or fight the shell.
  if gSpeedHwnd == nil or gTaskbarHwnd == nil: return
  if isWindow(gSpeedHwnd) == 0 or isWindow(gTaskbarHwnd) == 0: return
  let now = epochTime()
  # A burial found more than 2 s after our last reseat is a FRESH one (a user
  # action, not a fight): immediate, free, and the escalation resets. Only a
  # re-burial within the fight window (< 2 s) counts as the shell fighting us
  # and pays the exponential backoff (NetSpeedTray _BURIAL_FIGHT_WINDOW_S).
  # Exceptions (always free, however fast they repeat):
  #   * the foreground is the taskbar / desktop - the user just clicked there
  #     or showed the desktop (NetSpeedTray _shell_foreground_switch);
  #   * a thumbnail preview is open - hovering / switching previews re-buries
  #     the pill on every switch; that is the shell's doing, not a fight.
  let userSwitch = isShellWindow(getForegroundWindow())
  let previewOpen = isPreviewOpen()
  let exempt = userSwitch or previewOpen
  if gReseatLastTs > 0.0 and not exempt:
    if now - gReseatLastTs > 2.0:
      gReseatBackoff = 1.0
    elif now - gReseatLastTs < gReseatBackoff:
      return                    # sitting out a real fight
  let owner = cast[pointer](getWindowLongPtrW(gSpeedHwnd, cint(GWLP_HWNDPARENT)))
  var tb: pointer = gTaskbarHwnd
  if owner != nil and isWindow(owner) != 0: tb = owner
  # A fullscreen app took the taskbar out of the topmost band: following it
  # down would put the pill under that window - leave it alone.
  if (getWindowLongPtrW(tb, cint(GWL_EXSTYLE)) and WS_EX_TOPMOST) == 0: return
  # Do not follow the taskbar into a higher band (Start / Task View): a pill
  # cannot be seated into another band, and the shell drops it back in a
  # moment; the band-return then re-seats for free (see the exempt logic).
  if taskbarBandRaised(tb, now): return
  let prev = getWindow(tb, GW_HWNDPREV)   # window directly above the taskbar
  if prev == gSpeedHwnd: return           # already seated
  let insertAfter =
    if prev != nil: prev
    else: cast[pointer](-1)               # HWND_TOPMOST
  discard setWindowPos(gSpeedHwnd, insertAfter, 0, 0, 0, 0,
    cuint(SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE or SWP_NOOWNERZORDER))
  gReseatLastTs = now
  if exempt: gReseatBackoff = 1.0
  else: gReseatBackoff = min(60.0, gReseatBackoff * 2.0)

proc recoverPillIfBuried() =
  ## Event-driven guard: cheap burial check, reseat only when actually buried.
  if gSpeedHwnd == nil or gTaskbarHwnd == nil: return
  if gPillOwnerSet and isPillBuried():
    reseatPillAboveTaskbar()

# --- WinEvent hook thread (replaces ALL z-order polling) --------------------

proc zorderCallback(hHook: pointer, ev: cuint, hwnd: pointer, idObject: cint,
                    idChild: cint, threadId: cuint, ts: cuint) {.stdcall.} =
  ## Runs on the hook thread. Only desktop-sourced REORDER events and
  ## FOREGROUND changes pass; the filter keeps the stream tiny. The callback
  ## must do almost nothing: coalesce and post one message to the GUI thread.
  if ev == EVENT_OBJECT_REORDER:
    if hwnd != getDesktopWindow(): return
  if gZorderNotifyHwnd != nil:
    # Coalesce: at most one wake-up per 16 ms (one frame).
    let now = epochTime()
    if now - gZorderLastEmit >= 0.016:
      gZorderLastEmit = now
      discard postMessageW(gZorderNotifyHwnd, cuint(WM_APP_ZORDER), 0'u, 0)

proc zorderHookThread() {.thread.} =
  ## Owns the WinEvent hooks (they must be installed and unhooked on the
  ## thread whose message queue they ride on). Loop = GetMessage pump; exit
  ## is signalled by posting WM_QUIT to this thread's queue.
  # Force the message queue into existence BEFORE publishing the thread id,
  # so stop() can always deliver its WM_QUIT (never dropped).
  var msg: MsgStruct
  discard peekMessageW(addr msg, nil, 0, 0, 0)
  # Publish the id and the orphan verdict atomically w.r.t. stopZorderHook.
  # If stop() already gave up waiting (we scheduled too late), exit WITHOUT
  # entering GetMessage — no WM_QUIT will ever arrive in that case.
  var orphaned = false
  acquire(gZorderHookLock)
  gZorderHookThreadId = getCurrentThreadId()
  orphaned = not gZorderHookRun
  release(gZorderHookLock)
  if orphaned:
    acquire(gZorderHookLock)
    gZorderHookThreadId = 0
    release(gZorderHookLock)
    return
  gZorderHookReorder = setWinEventHook(cuint(EVENT_OBJECT_REORDER),
      cuint(EVENT_OBJECT_REORDER), nil, cast[pointer](zorderCallback),
      0, 0, cuint(WINEVENT_OUTOFCONTEXT or WINEVENT_SKIPOWNPROCESS))
  gZorderHookForeground = setWinEventHook(cuint(EVENT_SYSTEM_FOREGROUND),
      cuint(EVENT_SYSTEM_FOREGROUND), nil, cast[pointer](zorderCallback),
      0, 0, cuint(WINEVENT_OUTOFCONTEXT or WINEVENT_SKIPOWNPROCESS))
  while getMessageW(addr msg, nil, 0, 0) != 0:
    discard translateMessage(addr msg)
    discard dispatchMessageW(addr msg)
  if gZorderHookReorder != nil:
    discard unhookWinEvent(gZorderHookReorder)
  if gZorderHookForeground != nil:
    discard unhookWinEvent(gZorderHookForeground)
  gZorderHookReorder = nil
  gZorderHookForeground = nil
  acquire(gZorderHookLock)
  gZorderHookThreadId = 0
  release(gZorderHookLock)

proc ensureZorderHookLock() =
  if not gZorderHookLockReady:
    initLock(gZorderHookLock)
    gZorderHookLockReady = true

proc startZorderHook(notifyHwnd: pointer) =
  ensureZorderHookLock()
  gZorderNotifyHwnd = notifyHwnd
  acquire(gZorderHookLock)
  if not gZorderHookRun:
    gZorderHookRun = true
    createThread(gZorderHookThread, zorderHookThread)
  release(gZorderHookLock)

proc stopZorderHook() =
  ensureZorderHookLock()
  var haveThread = false
  acquire(gZorderHookLock)
  if gZorderHookRun:
    gZorderHookRun = false
    haveThread = true
  release(gZorderHookLock)
  if haveThread:
    # Bounded wait for the hook thread to publish its id (queue forced +
    # id stored). If it never publishes (thread never got scheduled), give
    # up instead of blocking shutdown forever — the thread's orphan check
    # makes it exit on its own without entering GetMessage.
    var id: cuint = 0
    for _ in 0 ..< 400:           # 400 * 5ms = 2000ms cap
      acquire(gZorderHookLock)
      id = gZorderHookThreadId
      release(gZorderHookLock)
      if id != 0: break
      sleep(5)
    if id != 0:
      discard postThreadMessageW(id, cuint(WM_QUIT), 0'u, 0)
      joinThread(gZorderHookThread)
  gZorderNotifyHwnd = nil

proc refreshSpeedPill() =
  if gSpeedHwnd == nil: return
  let d = fmtSpeed(gDown, pillUnitMode())
  let u = fmtSpeed(gUp, pillUnitMode())
  if d != gLastDownTxt or u != gLastUpTxt:
    gLastDownTxt = d
    gLastUpTxt = u
    discard invalidateRect(gSpeedHwnd, nil, 1)

proc destroySpeedPill() =
  if gSpeedHwnd != nil:
    discard destroyWindow(gSpeedHwnd)
    gSpeedHwnd = nil
    gTrayHwnd = nil
    gPillX = -1
    gPillY = -1
    gLastDownTxt = ""
    gLastUpTxt = ""
    gPillOwnerSet = false

var gThemeRefreshTs: float64 = 0.0

proc refreshTaskbarTheme() =
  ## The Windows theme / taskbar colour changed while we run. Both the
  ## light-dark verdict (text colour) and the sampled taskbar colour (painted
  ## background) are cached at pill creation, and the colour is ALSO the
  ## layered colour key, so a partial refresh would leave an opaque box or
  ## unreadable text until a shell restart. Rebuilding the pill through the
  ## same path used after an Explorer restart re-samples theme + colour,
  ## re-applies the colour key, re-links the owner and re-positions it.
  let now = epochTime()
  if now - gThemeRefreshTs < 0.25:
    return                      # personalization changes arrive in bursts
  gThemeRefreshTs = now
  findTaskbarParts()            # fresh theme verdict + taskbar colour
  if gSpeedHwnd == nil or not gShowSpeedPill:
    return                      # nothing to repaint (hidden pill / no bar)
  destroySpeedPill()
  if gTaskbarHwnd != nil and isWindow(gTaskbarHwnd) != 0:
    createSpeedPill(getModuleHandleW(nil))

# ---------------------------------------------------------------------------
# Window procedure
# ---------------------------------------------------------------------------
proc makeFontFace(sizeH, weight, quality: cint, faceName: string): pointer =
  let face = toWide(faceName)
  createFontW(sizeH, 0, 0, 0, weight, 0, 0, 0, 0,
              OUT_TT_PRECIS.cuint, CLIP_DEFAULT_PRECIS.cuint,
              cuint(quality), (FF_SWISS or DEFAULT_PITCH).cuint,
              cast[ptr uint16](addr face[0]))

proc makeFonts() =
  # Single family for the whole UI. Lato (open source, embedded) is used
  # when available; falls back to Segoe UI on Windows if font load failed.
  let face = "Lato"
  let f = proc(sizeH, weight: cint): pointer =
    makeFontFace(sizeH, weight, CLEARTYPE_QUALITY, face)
  # A short, deliberate scale instead of many ad-hoc sizes:
  #   16 display/value, 12 row, 10 label, 9 caption.
  gFontValue  = f(-16, FW_SEMIBOLD)
  gFontRow    = f(-12, FW_NORMAL)
  gFontRowVal = f(-12, FW_SEMIBOLD)
  gFontDesc   = f(-11, FW_NORMAL)   # settings descriptions: 1 pt smaller
  gFontLabel  = f(-10, FW_SEMIBOLD)
  gFontTiny   = f(-9,  FW_NORMAL)
  gFontTraffic = f(-11, FW_SEMIBOLD)
  # Grayscale AA avoids coloured ClearType fringes under the taskbar's
  # additive compositing of our child window.
  gFontSpeed = makeFontFace(-12, FW_SEMIBOLD, ANTIALIASED_QUALITY, face)
  gFontSpeedArrow = makeFontFace(-14, FW_BOLD, ANTIALIASED_QUALITY, face)

proc freeFonts() =
  ## Release every UI font. Called once from WM_DESTROY; the process paints
  ## nothing afterwards.
  for f in [gFontValue, gFontRow, gFontRowVal, gFontDesc, gFontLabel,
            gFontTiny, gFontTraffic, gFontSpeed, gFontSpeedArrow]:
    if f != nil:
      discard deleteObject(f)
  gFontValue = nil
  gFontRow = nil
  gFontRowVal = nil
  gFontDesc = nil
  gFontLabel = nil
  gFontTiny = nil
  gFontTraffic = nil
  gFontSpeed = nil
  gFontSpeedArrow = nil

proc wndProc(hwnd: pointer, msg: cuint, wp: uint, lp: int): int {.stdcall.} =
  case msg
  of WM_CREATE:
    makeFonts()
    gSetLayoutDone = false   # fonts changed: re-measure the settings entries
    return 0
  of WM_CLOSE:
    # Alt+F4 / system close: persist position before the window is gone.
    saveWindowPos(hwnd)
    discard destroyWindow(hwnd)
    return 0
  of WM_TIMER:
    case int(wp and 0xffff'u)
    of 2, 3, 4:
      # Staggered one-shot re-checks after a shell re-order burst (set by
      # WM_APP_ZORDER): animation frames often re-bury the pill right after
      # the first re-seat. Kill the timer first - one shot only.
      discard killTimer(hwnd, uint(wp and 0xffff'u))
      recoverPillIfBuried()
      return 0
    else:
      discard
    # Only ONE recurring timer now (the data-refresh tick). No 250 ms shell
    # watchdog: the WinEvent hooks watch the Z-order, event-driven.
    if gEng != nil:
      pollTestState(gEng[])
    # Hidden in the tray: nothing to repaint, so skip all GDI work.
    if not gMinimized:
      discard invalidateRect(hwnd, nil, 0)
    return 0
  of WM_NCHITTEST:
    # The borderless window has no native frame, so make the titlebar band a
    # drag caption. Buttons stay HTCLIENT so we get their mouse messages and
    # can paint hover / pressed feedback ourselves.
    var wr: RectStruct
    discard getWindowRect(hwnd, addr wr)
    let p = mouseClient(lp)
    let cx = p.x - wr.left
    let cy = p.y - wr.top
    if cy >= 0 and cy < TITLE_H:
      if titleBtnAt(cx, cy) == 0:
        return HTCAPTION
      return HTCLIENT
    return defWindowProcW(hwnd, msg, wp, lp)
  of WM_NCLBUTTONDBLCLK:
    # Fixed-size dashboard: no maximise on titlebar double-click.
    return 0
  of WM_NCMOUSEMOVE:
    if gTitleHover != 0 or gUiHover != 0:
      gTitleHover = 0
      gUiHover = 0
      discard invalidateRect(hwnd, nil, 0)
    return 0
  of WM_MOUSEMOVE:
    let p = mouseClient(lp)
    var changed = false
    if gDropId != 0:
      # Daftar terbuka: sorot item di bawah kursor, baris pemilik tetap
      # tersorot, dan tombol lain tidak ikut hot di bawah panel.
      let di = dropItemAt(p.x, p.y)
      if di != gDropHover:
        gDropHover = di
        changed = true
      let hov = if onSettingsRow(gDropId, p.x, p.y): gDropId else: UI_NONE
      if hov != gUiHover:
        gUiHover = hov
        changed = true
      if gTitleHover != 0:
        gTitleHover = 0; changed = true
    elif p.y >= 0 and p.y < TITLE_H:
      let h = titleBtnAt(p.x, p.y)
      if h != gTitleHover:
        gTitleHover = h; changed = true
      if gUiHover != 0:
        gUiHover = 0; changed = true
    else:
      let h = uiButtonAt(p.x, p.y)
      if h != gUiHover:
        gUiHover = h; changed = true
      if gTitleHover != 0:
        gTitleHover = 0; changed = true
    if changed:
      discard invalidateRect(hwnd, nil, 0)
      if gTitleHover != 0 or gUiHover != 0:
        armMouseLeave(hwnd)
    return 0
  of WM_MOUSELEAVE:
    # Panel daftar tetap terbuka (seperti dropdown asli); hanya sorotan item
    # yang dilepas bersama sorotan tombol.
    if gTitleHover != 0 or gUiHover != 0 or
       gTitlePressed != 0 or gUiPressed != 0 or gDropHover >= 0:
      gTitleHover = 0; gUiHover = 0
      gTitlePressed = 0; gUiPressed = 0
      gDropHover = -1
      discard invalidateRect(hwnd, nil, 0)
    return 0
  of WM_CAPTURECHANGED:
    # Capture stolen by another window (alt-tab, a dialog, ...): the mouse-up
    # for the press is lost, so clear the pressed state before it sticks.
    # gDropPressed is deliberately left alone: SetCapture on a window that
    # already has capture can still emit WM_CAPTURECHANGED (seen with the
    # dropdown item press), and the item must survive until its mouse-up.
    if gTitlePressed != 0 or gUiPressed != 0:
      gTitlePressed = 0; gUiPressed = 0
      discard invalidateRect(hwnd, nil, 0)
    return 0
  of WM_LBUTTONDOWN:
    let p = mouseClient(lp)
    if gDropId != 0:
      let di = dropItemAt(p.x, p.y)
      if di >= 0:
        gDropPressed = di
        discard invalidateRect(hwnd, nil, 0)
        discard setCapture(hwnd)
        return 0
      if onSettingsRow(gDropId, p.x, p.y):
        closeDropdown()   # klik baris pemilik: tutup (toggle)
        discard invalidateRect(hwnd, nil, 0)
        return 0
      closeDropdown()
      discard invalidateRect(hwnd, nil, 0)
      # jatuh ke penanganan normal: klik di luar panel langsung bekerja
    if p.y >= 0 and p.y < TITLE_H:
      let b = titleBtnAt(p.x, p.y)
      if b != 0:
        gTitlePressed = b
        discard invalidateRect(hwnd, nil, 0)
        discard setCapture(hwnd)
        return 0
    else:
      let b = uiButtonAt(p.x, p.y)
      if b != 0:
        gUiPressed = b
        discard invalidateRect(hwnd, nil, 0)
        discard setCapture(hwnd)
        return 0
  of WM_LBUTTONUP:
    # releaseCapture() below sends WM_CAPTURECHANGED to THIS window
    # synchronously, and that handler clears the pressed state - so snapshot
    # it first. A press cancelled earlier by a real capture steal already has
    # the state cleared, which still reads as "cancelled" here.
    let pressedTitle = gTitlePressed
    let pressedUi = gUiPressed
    let pressedDrop = gDropPressed
    discard releaseCapture()
    let p = mouseClient(lp)
    if pressedDrop >= 0:
      # Lepas di atas daftar: terapkan bila item dan indeksnya sama.
      gDropPressed = -1
      let di = dropItemAt(p.x, p.y)
      if di >= 0 and di == pressedDrop:
        applyDropdown(di)
        if gSpeedHwnd != nil:
          discard invalidateRect(gSpeedHwnd, nil, 0)
      discard invalidateRect(hwnd, nil, 0)
      return 0
    if p.y >= 0 and p.y < TITLE_H:
      let b = titleBtnAt(p.x, p.y)
      if b == pressedTitle and b != 0:
        gTitlePressed = 0
        discard invalidateRect(hwnd, nil, 0)
        if b == 1:
          enterTray(hwnd)
        elif b == 3:
          switchScreen(hwnd, scSettings)
        else:
          saveWindowPos(hwnd)
          discard destroyWindow(hwnd)
        return 0
    else:
      let b = uiButtonAt(p.x, p.y)
      if b == pressedUi and b != 0:
        gUiPressed = 0
        case b
        of UI_RUN:
          # Satu klik langsung membuka layar fokus dan memulai pengukuran.
          switchScreen(hwnd, scSpeedTest)
          requestSpeedTest()
        of UI_START:
          requestSpeedTest()
        of UI_BACK:
          # BACK hanya membatalkan tes bila BACK itu milik layar tes. BACK
          # dari settings tidak boleh menyentuh tes yang jalan di latar.
          if gScreen == scSpeedTest and gTestRunning:
            requestSpeedTest()   # tombol START berubah jadi CANCEL
          switchScreen(hwnd, scDashboard)
        of UI_SET_AUTORUN, UI_SET_SPEEDPILL:
          settingsMenuCommand(hwnd, cuint(b))
        of UI_SET_PILL_UNIT, UI_SET_DASH_UNIT, UI_SET_TEST_UNIT, UI_SET_ADAPTER:
          openDropdown(int(b))
          discard setCapture(hwnd)   # jaga agar klik item tetap sampai ke sini
        else:
          discard
        discard invalidateRect(hwnd, nil, 0)
        return 0
    if gTitlePressed != 0 or gUiPressed != 0:
      gTitlePressed = 0
      gUiPressed = 0
      discard invalidateRect(hwnd, nil, 0)
  of WM_SYSCOMMAND:
    # Intercept the real minimize button / system-menu command. Handling
    # WM_SIZE alone is too late: DefWindowProc still leaves a taskbar button.
    if (wp and 0xfff0'u) == cuint(SC_MINIMIZE):
      enterTray(hwnd)
      return 0
  of WM_SIZE:
    # Hiding to the tray uses SW_HIDE, which reports no SIZE_MINIMIZED, so a
    # stray resize while hidden must not clear tray mode (it would remove the
    # tray icon and leave the app invisible). Only a visibly restored window
    # leaves tray mode.
    if wp == cuint(SIZE_MINIMIZED):
      enterTray(hwnd)
    elif gMinimized:
      if isWindowVisible(hwnd) != 0:
        exitTray()
    elif hwnd != nil and isWindowVisible(hwnd) == 0:
      # Hidden without tray mode (lost state): reopen it instead of stranding.
      restoreWindow(hwnd)
    return 0
  of WM_TRAYICON:
    case lp
    of WM_LBUTTONDBLCLK, WM_LBUTTONUP:
      restoreWindow(hwnd)
    of WM_RBUTTONUP:
      showTrayMenu(hwnd)
    else:
      discard
    return 0
  of WM_APP_RESTORE:
    # A second launch asked us to come back: restore through the normal path
    # so the tray icon is removed and window state stays consistent.
    restoreWindow(hwnd)
    return 0
  of WM_APP_ZORDER:
    # The WinEvent hook saw shell Z-order activity (desktop REORDER /
    # foreground change): check the pill is still above its taskbar and
    # re-seat it directly above if the shell buried it. Cheap kernel-side
    # walk; no Explorer involvement.
    recoverPillIfBuried()
    # Shell animations (flyout, thumbnail preview) re-order in bursts: the
    # first re-seat is often buried again by the next animation frame. Re-check
    # in a short staggered burst so the pill settles on top as the animation
    # ends, without polling in steady state.
    if gPillOwnerSet:
      discard setTimer(hwnd, 2, 50, nil)
      discard setTimer(hwnd, 3, 150, nil)
      discard setTimer(hwnd, 4, 450, nil)
    return 0
  of WM_COMMAND:
    let id = int(wp and 0xffff'u)
    if id == 1:
      restoreWindow(hwnd)
    elif id == 2:
      saveWindowPos(hwnd)
      discard destroyWindow(hwnd)
    return 0
  of WM_PAINT:
    var ps: PaintStruct
    var cr: RectStruct
    discard getClientRect(hwnd, addr cr)
    let cw = max(1, cr.right - cr.left)
    let ch = max(1, cr.bottom - cr.top)
    let dc = beginPaint(hwnd, addr ps)
    if dc == nil:
      discard endPaint(hwnd, addr ps)
      return 0
    let mem = createCompatibleDC(dc)
    let bmp = if mem != nil: createCompatibleBitmap(dc, cw, ch) else: nil
    if mem == nil or bmp == nil:
      if bmp != nil: discard deleteObject(bmp)
      if mem != nil: discard deleteDC(mem)
      discard endPaint(hwnd, addr ps)
      return 0
    let oldBmp = selectObject(mem, bmp)
    render(mem)
    discard bitBlt(dc, 0, 0, cw, ch, mem, 0, 0, cuint(SRCCOPY))
    discard selectObject(mem, oldBmp)
    discard deleteObject(bmp)
    discard deleteDC(mem)
    discard endPaint(hwnd, addr ps)
    return 0
  of WM_ERASEBKGND:
    return 1
  of WM_THEMECHANGED:
    refreshTaskbarTheme()
    return 0
  of WM_SETTINGCHANGE:
    # Personalization / accent / taskbar colour change. lParam names the
    # changed area and only "ImmersiveColorSet" touches the pill; the other
    # areas Windows broadcasts (fonts, policy, tray settings) cost nothing.
    if lp != 0:
      let marker = toWide("ImmersiveColorSet")
      if wideEq(cast[ptr uint16](lp), cast[ptr uint16](addr marker[0])):
        refreshTaskbarTheme()
    return 0
  of WM_DESTROY:
    gStorageNotifyHwnd = nil
    discard killTimer(hwnd, 1)
    removeTrayIcon()
    if gWindowIconOwned and gWindowIcon != nil:
      discard destroyIcon(gWindowIcon)
    gWindowIcon = nil
    gWindowIconOwned = false
    if gTitleIconOwned and gTitleIcon != nil:
      discard destroyIcon(gTitleIcon)
    gTitleIcon = nil
    gTitleIconOwned = false
    destroySpeedPill()
    freeFonts()
    if gBgBrush != nil:
      discard deleteObject(gBgBrush)
      gBgBrush = nil
    postQuitMessage(0)
    return 0
  else:
    discard
  defWindowProcW(hwnd, msg, wp, lp)

proc notifyExistingInstance*(): bool =
  # Called by a second launch: ask the already-running GUI to restore itself
  # (works even when it is hidden in the tray) instead of opening a new one.
  # Retry briefly: at startup the first instance may still be registering its
  # window class, or the shell may be busy, so a single FindWindow can race.
  let clsName = toWide("NetEyeDashboardWnd")
  for attempt in 0 ..< 3:
    let hwnd = findWindowW(cast[ptr uint16](addr clsName[0]), nil)
    if hwnd != nil:
      discard postMessageW(hwnd, cuint(WM_APP_RESTORE), 0'u, 0)
      discard setForegroundWindow(hwnd)
      return true
    if attempt < 2:
      sleep(100)
  false

proc detectNetworkName(): string =
  ## Baca SSID jaringan Wi-Fi yang sedang tersambung lewat WLAN API.
  ## Return "" bila tidak tersambung / API gagal / bukan Wi-Fi.
  var h: pointer = nil
  var neg: cint = 0
  if wlanOpenHandle(2, nil, addr neg, addr h) != 0: return ""
  defer: discard wlanCloseHandle(h, nil)
  var listPtr: pointer = nil
  if wlanEnumInterfaces(h, nil, addr listPtr) != 0: return ""
  defer: wlanFreeMemory(listPtr)
  let base = cast[ptr uint8](listPtr)
  let count = cast[ptr cint](base)[]
  # WLAN_INTERFACE_INFO_LIST: dwNumberOfItems(4), dwIndex(4), then entries.
  # WLAN_INTERFACE_INFO: GUID(16) + WCHAR[256](512) + state(4) = 532 bytes.
  for i in 0 ..< count:
    let entry = cast[ptr uint8](cast[uint](base) + cuint(8 + i * 532))
    let state = cast[ptr cint](cast[uint](entry) + cuint(16 + 512))[]
    if state != 1: continue   # wlan_interface_state_connected
    let guid = cast[pointer](entry)
    var data: pointer = nil
    var sz: cint = 0
    var reason: cint = 0
    # wlan_intf_opcode_current_connection = 7
    if wlanQueryInterface(h, guid, 7, nil, addr sz, addr data, addr reason) != 0:
      continue
    defer: wlanFreeMemory(data)
    # WLAN_CONNECTION_ATTRIBUTES layout (wlanapi.h, verified against the
    # 10.0.19041.0 SDK):
    #   isState(4) + wlanConnectionMode(4) = 8
    #   strProfileName[WLAN_MAX_NAME_LENGTH=256] WCHAR = 512 bytes @ 8
    #   wlanAssociationAttributes @ 520:
    #     dot11Ssid @ 520: uSSIDLength ULONG @ 520, ucSSID[32] UCHAR @ 524
    # The SSID is a raw byte string (ASCII/UTF-8 in practice), NOT UTF-16;
    # decoding it as UTF-16 produces mojibake for anything past ASCII.
    let attr = cast[uint](data)
    let ssidLen = min(32, max(0, int(cast[ptr uint32](attr + 520)[])))
    if ssidLen <= 0: continue
    var raw = newSeq[byte](ssidLen)
    copyMem(addr raw[0], cast[pointer](attr + 524), ssidLen)
    let ssid = bytesToUtf8Lossy(raw)
    if ssid.len > 0: return ssid
  ""

## Load setting gear PNG icons (extracted to assets/icons on first run).
proc loadSettingIcons() =
  if not gGdiplusOk: return
  let iconDir = iconsDir()
  for (name, target) in [
      ("setting_normal.png", addr gSettingIconNormal),
      ("setting_hover.png", addr gSettingIconHover),
      ("setting_disable.png", addr gSettingIconDisable),
      ("back_normal.png", addr gBackIconNormal),
      ("back_hover.png", addr gBackIconHover),
      ("back_disable.png", addr gBackIconDisable),
      ("down_normal.png", addr gDownIconNormal),
      ("down_hover.png", addr gDownIconHover),
      ("down_press.png", addr gDownIconPress)]:
    let path = iconDir / name
    if not fileExists(path): continue
    let wpath = toWide(path)
    var img: pointer = nil
    if gdipLoadImageFromFile(cast[ptr uint16](addr wpath[0]), addr img) == 0:
      target[] = img

## Dispose setting gear icons.
proc freeSettingIcons() =
  for img in [gSettingIconNormal, gSettingIconHover, gSettingIconDisable,
    gBackIconNormal, gBackIconHover, gBackIconDisable,
    gDownIconNormal, gDownIconHover, gDownIconPress]:
    if img != nil:
      discard gdipDisposeImage(img)

## Load embedded Lato fonts (extracted to assets/fonts on first run).
proc loadEmbeddedFonts() =
  let fontDir = fontsDir()
  for (name, target) in [
      ("Lato-Regular.ttf", addr gFontRegularPath),
      ("Lato-Bold.ttf", addr gFontBoldPath)]:
    let path = fontDir / name
    if not fileExists(path): continue
    let wpath = toWide(path)
    target[] = path
    let n = addFontResourceExW(cast[ptr uint16](addr wpath[0]), FR_PRIVATE, nil)
    if n == 0:
      # Font already loaded or failed; path is still kept for cleanup attempt.
      discard

## Remove embedded fonts on exit.
proc freeEmbeddedFonts() =
  for path in [gFontRegularPath, gFontBoldPath]:
    if path != "":
      let wpath = toWide(path)
      discard removeFontResourceExW(cast[ptr uint16](addr wpath[0]), FR_PRIVATE, nil)

proc runGuiWin32*(e: ptr Engine) =
  gEng = e
  gStartInTray = e[].snapshotCfg().startMinimized
  discard setProcessDPIAware()
  # One-time GDI+ init for anti-aliased circles. Safe to ignore on old systems.
  var si: GdiplusStartupInput
  si.gdiplusVersion = 1
  gGdiplusOk = gdiplusStartup(addr gGdiplusToken, addr si, nil) == 0
  loadSettingIcons()
  loadEmbeddedFonts()
  collectData(e[])
  gNetworkName = detectNetworkName()
  let hInst = getModuleHandleW(nil)
  let clsName = toWide("NetEyeDashboardWnd")
  let appTitle = toWide("NetEye - Internet Monitor")
  # Created before the class so hbrBackground is a real brush; WM_ERASEBKGND
  # still returns 1 (render() paints every pixel), and WM_DESTROY frees it.
  gBgBrush = createSolidBrush(C_BG)
  var wc: WndClassEx
  wc.cbSize = cuint(sizeof(WndClassEx))
  wc.style = cuint(CS_HREDRAW or CS_VREDRAW)
  wc.lpfnWndProc = cast[pointer](wndProc)
  wc.hInstance = hInst
  wc.hCursor = loadCursorW(nil, cast[pointer](uint(IDC_ARROW)))
  wc.hbrBackground = gBgBrush
  wc.lpszClassName = cast[ptr uint16](addr clsName[0])
  discard registerClassExW(addr wc)

  # Borderless: every pixel is drawn by render(), including the titlebar.
  # WS_EX_APPWINDOW keeps the taskbar button a normal window would get.
  let style = cuint(WS_POPUP or WS_VISIBLE)
  let exStyle = cuint(WS_EX_APPWINDOW)
  let outW = cint(WIN_W)
  let outH = cint(WIN_H)
  let saved = loadWindowPos()
  let sx = cint(if saved.ok: saved.x else: (getSystemMetrics(SM_CXSCREEN) - outW) div 2)
  let sy = cint(if saved.ok: saved.y else: (getSystemMetrics(SM_CYSCREEN) - outH) div 2)
  let hwnd = createWindowExW(exStyle,
    cast[ptr uint16](addr clsName[0]),
    cast[ptr uint16](addr appTitle[0]),
    style, sx, sy, outW, outH, nil, nil, hInst, nil)
  if hwnd == nil:
    e[].setStopFlag()
    if gBgBrush != nil:
      discard deleteObject(gBgBrush)
      gBgBrush = nil
    return
  # Surface storage failures in the title bar: the badge reads
  # storageErrorCount() on every paint; this hook forces a repaint promptly
  # when an error lands on any thread. invalidateRect is thread-safe.
  gStorageNotifyHwnd = hwnd
  onStorageError(proc(op, detail: string) {.gcsafe.} =
    let target = gStorageNotifyHwnd
    if target != nil:
      discard invalidateRect(target, nil, 0))

  # The native frame no longer clips the corners, so round them ourselves.
  # SetWindowRgn takes ownership of the region - do not delete it here.
  let rgn = createRoundRectRgn(0, 0, cint(outW), cint(outH), 6, 6)
  if rgn != nil:
    discard setWindowRgn(hwnd, rgn, 1)

  # The taskbar button would otherwise show a generic application icon.
  gWindowIcon = makeWindowIcon()
  if gWindowIcon != nil:
    discard sendMessageW(hwnd, cuint(0x0080), 0'u, cast[int](gWindowIcon))  # ICON_SMALL
    discard sendMessageW(hwnd, cuint(0x0080), 1'u, cast[int](gWindowIcon))  # ICON_BIG
  # Small app icon drawn inside the custom titlebar.
  gTitleIcon = makeTitleIcon()

  let refreshMs = max(200, int(e[].snapshotCfg().displayRefreshS * 1000.0))
  # Single timer. An extra 250 ms watchdog used to fire collectData + taskbar
  # position checks 4x/s; removed because it caused CPU spikes / taskbar hangs.
  discard setTimer(hwnd, 1, cuint(refreshMs), nil)
  if gStartInTray:
    # start_minimized: launch directly into tray mode.
    discard showWindow(hwnd, SW_HIDE)
    enterTray(hwnd)
  else:
    discard showWindow(hwnd, SW_SHOW)
    discard updateWindow(hwnd)
  # Fonts/brush are ready now (created in WM_CREATE), so build the pill and
  # start the event-driven Z-order watcher for it.
  if gShowSpeedPill:
    createSpeedPill(hInst)
  startZorderHook(hwnd)

  var msg: MsgStruct
  while getMessageW(addr msg, nil, 0, 0) != 0:
    var gotData = false
    if msg.message == WM_TIMER and (msg.wParam and 0xffff'u) == 1'u:
      # Only the recurring data-refresh timer (id 1) drives data collection.
      # One-shot Z-order re-check timers (id 2/3/4) are handled in wndProc and
      # must not trigger a full collectData here.
      if gMinimized:
        # Tray mode: the pill follows the live traffic counters every tick
        # (~1 s, no DB work); the full dashboard data refresh stays at ~5 s
        # because none of it is visible while hidden.
        collectTrafficLight(e[])
        gTrayTicks.inc
        if gTrayTicks >= 10:
          gTrayTicks = 0
          collectData(e[])
        gotData = true
      else:
        collectData(e[])
        gotData = true
    if gotData:
      if gSpeedHwnd == nil or isWindow(gSpeedHwnd) == 0 or
         gTaskbarHwnd == nil or isWindow(gTaskbarHwnd) == 0:
        # Explorer/taskbar was restarted - re-embed into the new taskbar.
        # (Only when the speed indicator is enabled at all.)
        if gShowSpeedPill:
          destroySpeedPill()
          createSpeedPill(getModuleHandleW(nil))
      if gSpeedHwnd != nil and gShowSpeedPill:
        # Event-driven Z-order care (WinEvent hook does the watching). This
        # per-tick burial check is the safety net the reference design keeps
        # for anything the hooks may miss (e.g. the taskbar dropping back to
        # its normal band after a preview closes without a foreground change).
        # The walk is kernel-side reads only, so it is cheap enough to run
        # every tick. Reseat happens only when actually buried.
        recoverPillIfBuried()
        positionSpeedPill()
        refreshSpeedPill()
    discard translateMessage(addr msg)
    discard dispatchMessageW(addr msg)
  if gGdiplusOk:
    freeSettingIcons()
    freeEmbeddedFonts()
    gdiplusShutdown(gGdiplusToken)
    gGdiplusOk = false
  stopZorderHook()
  e[].setStopFlag()
