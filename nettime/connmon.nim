# connmon.nim - deteksi konektivitas via TCP connect (hampir 0 byte).
import std/net
import std/strutils
import std/times

type ConnectivityMonitor* = object
  hosts*: seq[string]
  timeoutMs*: int   # timeout TCP dalam milidetik

proc initConnectivityMonitor*(hosts: seq[string], timeoutSec: int): ConnectivityMonitor =
  ConnectivityMonitor(hosts: hosts, timeoutMs: timeoutSec * 1000)

proc checkOnce*(m: ConnectivityMonitor): tuple[online: bool, latencyMs: float64] =
  ## Coba TCP connect ke setiap host. Return (online, latency_ms).
  ## online = true bila ada satu host saja yang menerima koneksi.
  for hostport in m.hosts:
    let idx = hostport.rfind(':')
    if idx < 0:
      continue
    let host = hostport[0 ..< idx]
    let portStr = hostport[(idx + 1) .. ^1]
    let portNum = try: parseInt(portStr) except CatchableError: continue
    if portNum < 1 or portNum > 65535:
      continue
    let port = Port(portNum)
    let t0 = epochTime()
    var sock: Socket
    try:
      sock = newSocket()
      sock.connect(host, port, m.timeoutMs)
      sock.close()
      let lat = (epochTime() - t0) * 1000.0
      return (true, lat)
    except CatchableError:
      try: sock.close() except CatchableError: discard
      continue
  (false, 0.0)
