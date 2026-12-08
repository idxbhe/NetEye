# traffic.nim - pembaca counter adapter via netadapter.c (GetIfTable2).
# Hitung throughput pasif dari delta InOctets/OutOctets.
#
# NetEye tidak terikat ke satu adapter: pemilihan jalur ada di netadapter.c
# (mode AUTO mengikuti default route, PICK satu adapter pilihan, ALL jumlahkan
# semuanya). Modul ini hanya meneruskan pilihan dan mereset baseline saat
# interface yang terpakai berganti.
{.compile: "netadapter.c".}
{.passL: "-liphlpapi".}
{.passL: "-lws2_32".}   # htons/inet_addr untuk probe GetBestInterfaceEx

import std/times       # epochTime()
import std/widestrs    # newWideCString

const
  AdapterAuto* = 0     # interface default route
  AdapterPick* = 1     # satu adapter pilihan user
  AdapterAll* = 2      # jumlahkan semua adapter Up (termasuk tunnel)

type
  NetaResult* = object
    ok*: bool
    rc*: cint
    inOctets*: uint64
    outOctets*: uint64
    usedLuid*: uint64
    usedAlias*: string
    usedCount*: int

  NetaAdapter* = object
    name*: string
    luid*: uint64

proc neta_read*(mode: cint,
                matchLuid: uint64,
                alias: WideCString,
                inOctets: ptr uint64,
                outOctets: ptr uint64,
                usedLuid: ptr uint64,
                usedAlias: ptr Utf16Char,
                usedAliasCch: cint,
                usedCount: ptr cuint): cint {.
  importc: "neta_read", cdecl.}

proc neta_list_adapters*(aliases: ptr Utf16Char, aliasesCch: cint,
                         luids: ptr uint64, maxItems: cint): cint {.
  importc: "neta_list_adapters", cdecl.}

type
  TrafficSampler* = object
    mode*: int
    adapterName*: string       # override alias (mode PICK)
    adapterLuid*: uint64       # override LUID (mode PICK, diutamakan)
    activeAlias*: string       # hasil pemilihan terakhir, untuk tampilan
    activeLuid*: uint64
    activeCount*: int
    lastTs*: float64
    lastIn*: uint64
    lastOut*: uint64
    hasLast*: bool

proc initTrafficSampler*(): TrafficSampler =
  TrafficSampler(mode: AdapterAuto, lastTs: 0.0, hasLast: false)

proc setSelection*(s: var TrafficSampler, mode: int, name: string, luid: uint64) =
  if s.mode == mode and s.adapterName == name and s.adapterLuid == luid:
    return
  s.mode = mode
  s.adapterName = name
  s.adapterLuid = luid
  # Counter milik interface lain tidak bisa dibandingkan: mulai baseline baru.
  s.hasLast = false

proc activeAdapter*(s: TrafficSampler): string =
  if s.mode == AdapterAll:
    if s.activeCount > 1: "All adapters (" & $s.activeCount & ")" else: s.activeAlias
  else:
    s.activeAlias

proc listAdapters*(): seq[NetaAdapter] =
  ## Adapter Up non-loopback yang tersedia sekarang, untuk dropdown settings.
  const MaxItems = 32
  var aliasBuf: array[2048, uint16]
  var luids: array[MaxItems, uint64]
  let n = neta_list_adapters(cast[ptr Utf16Char](addr aliasBuf[0]),
                             cint(aliasBuf.len), addr luids[0], cint(MaxItems))
  if n <= 0:
    return @[]
  var pos = 0
  for i in 0 ..< int(n):
    var name = ""
    while pos < aliasBuf.len and aliasBuf[pos] != 0'u16:
      # Alias adapter praktis ASCII; byte rendah cukup dan bebas alokasi.
      name.add(char(aliasBuf[pos] and 0xFF))
      inc pos
    inc pos   # lewati NUL
    result.add(NetaAdapter(name: name, luid: luids[i]))

proc readCounters*(s: var TrafficSampler): NetaResult =
  var wideAlias = newWideCString(s.adapterName)
  var inOct, outOct: uint64 = 0
  var usedLuid: uint64 = 0
  var usedBuf: array[260, uint16]
  var usedCount: cuint = 0
  let rc = neta_read(cint(s.mode), s.adapterLuid, wideAlias,
                     addr inOct, addr outOct, addr usedLuid,
                     cast[ptr Utf16Char](addr usedBuf[0]),
                     cint(usedBuf.len), addr usedCount)
  if rc != 0:
    return NetaResult(ok: false, rc: rc)
  var alias = ""
  var i = 0
  while i < usedBuf.len and usedBuf[i] != 0'u16:
    alias.add(char(usedBuf[i] and 0xFF))
    inc i
  # Interface yang terpakai berganti (Wi-Fi -> LAN, adapter dicabut, mode
  # berubah): delta dari counter interface lain akan meledak, jadi reset.
  if usedLuid != s.activeLuid:
    s.hasLast = false
    s.activeLuid = usedLuid
  s.activeAlias = alias
  s.activeCount = int(usedCount)
  NetaResult(ok: true, inOctets: inOct, outOctets: outOct,
             usedLuid: usedLuid, usedAlias: alias, usedCount: int(usedCount))

proc applySample*(s: var TrafficSampler, now: float64, curIn, curOut: uint64):
    tuple[ok: bool, downBps, upBps: float64, downBytes, upBytes: uint64] =
  ## Pure delta computation, separated from the OS counter read so the edge
  ## cases (first sample, non-advancing clock, counter reset) are unit-testable.
  ## `now` is a Unix timestamp in seconds (fractional allowed).
  if not s.hasLast:
    s.lastTs = now
    s.lastIn = curIn
    s.lastOut = curOut
    s.hasLast = true
    return (true, 0.0, 0.0, 0'u64, 0'u64)
  let dt = now - s.lastTs
  if dt <= 0.0:
    # Clock did not advance (or went backwards): keep the baseline untouched
    # so the next well-ordered sample still measures a sane interval.
    return (true, 0.0, 0.0, 0'u64, 0'u64)
  # Guard against a counter reset (adapter re-init / 64-bit wrap): an octet
  # value lower than the last one contributes no delta this interval.
  let dIn = if curIn >= s.lastIn: curIn - s.lastIn else: 0'u64
  let dOut = if curOut >= s.lastOut: curOut - s.lastOut else: 0'u64
  let downBps = max(0.0, dIn.float64 * 8.0 / dt)
  let upBps = max(0.0, dOut.float64 * 8.0 / dt)
  s.lastTs = now
  s.lastIn = curIn
  s.lastOut = curOut
  (true, downBps, upBps, dIn, dOut)

proc sample*(s: var TrafficSampler): tuple[ok: bool, downBps, upBps: float64,
                                           downBytes, upBytes: uint64] =
  ## Throughput plus the raw byte deltas since the previous sample. The byte
  ## deltas are what feed the daily/weekly/monthly internet usage counters.
  let res = readCounters(s)
  if not res.ok:
    return (false, 0.0, 0.0, 0'u64, 0'u64)
  applySample(s, epochTime(), res.inOctets, res.outOctets)
