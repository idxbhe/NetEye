# traffic.nim - pembaca counter adapter via netadapter.c (GetIfTable2).
# Hitung throughput pasif dari delta InOctets/OutOctets.
{.compile: "netadapter.c".}
{.passL: "-liphlpapi".}

import std/times       # epochTime()
import std/widestrs    # newWideCString

type
  NetaResult* = object
    ok*: bool
    inOctets*: uint64
    outOctets*: uint64
    operStatus*: cuint

proc neta_read*(alias: WideCString,
                inOctets: ptr uint64,
                outOctets: ptr uint64,
                operStatus: ptr cuint): cint {.
  importc: "neta_read", cdecl.}

type
  TrafficSampler* = object
    adapterName*: string
    lastTs*: float64
    lastIn*: uint64
    lastOut*: uint64
    hasLast*: bool

proc initTrafficSampler*(adapterName: string): TrafficSampler =
  TrafficSampler(
    adapterName: adapterName, lastTs: 0.0,
    lastIn: 0, lastOut: 0, hasLast: false)

proc readCounters*(s: TrafficSampler): NetaResult =
  let wideAlias = newWideCString(s.adapterName)
  var inOct, outOct: uint64 = 0
  var oper: cuint = 0
  let rc = neta_read(wideAlias, addr inOct, addr outOct, addr oper)
  if rc != 0:
    NetaResult(ok: false)
  else:
    NetaResult(ok: true, inOctets: inOct, outOctets: outOct, operStatus: oper)

proc sample*(s: var TrafficSampler): tuple[ok: bool, downBps, upBps: float64,
                                           downBytes, upBytes: uint64] =
  ## Throughput plus the raw byte deltas since the previous sample. The byte
  ## deltas are what feed the daily/weekly/monthly internet usage counters.
  let now = epochTime()
  let res = readCounters(s)
  if not res.ok:
    return (false, 0.0, 0.0, 0'u64, 0'u64)
  if not s.hasLast:
    s.lastTs = now
    s.lastIn = res.inOctets
    s.lastOut = res.outOctets
    s.hasLast = true
    return (true, 0.0, 0.0, 0'u64, 0'u64)
  let dt = now - s.lastTs
  if dt <= 0.0:
    return (true, 0.0, 0.0, 0'u64, 0'u64)
  # Guard against a counter reset (adapter re-init / 64-bit wrap): an octet
  # value lower than the last one contributes no delta this interval.
  let dIn = if res.inOctets >= s.lastIn: res.inOctets - s.lastIn else: 0'u64
  let dOut = if res.outOctets >= s.lastOut: res.outOctets - s.lastOut else: 0'u64
  let downBps = max(0.0, dIn.float64 * 8.0 / dt)
  let upBps = max(0.0, dOut.float64 * 8.0 / dt)
  s.lastTs = now
  s.lastIn = res.inOctets
  s.lastOut = res.outOctets
  (true, downBps, upBps, dIn, dOut)