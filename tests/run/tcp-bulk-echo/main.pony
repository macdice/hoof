// Bulk data both ways at once through ponyc's net (8 MB echoed): with
// more than one worker this lost a one-shot event's other direction,
// and pending writes held only as pointers were collected.
use "net"

class _Srv is TCPConnectionNotify
  fun ref received(conn: TCPConnection ref, data: Array[U8] iso, times: USize): Bool =>
    conn.write(consume data)
    true
  fun ref connect_failed(conn: TCPConnection ref) => None

class _L is TCPListenNotify
  let _env: Env
  let _main: Main
  new create(env: Env, main: Main) =>
    _env = env
    _main = main
  fun ref listening(l: TCPListener ref) => Client(_env, _main, 8 * 1024 * 1024)
  fun ref connected(l: TCPListener ref): TCPConnectionNotify iso^ => _Srv
  fun ref not_listening(l: TCPListener ref) => _env.out.print("not listening")

actor Client
  let _env: Env
  new create(env: Env, main: Main, total: USize) =>
    _env = env
    TCPConnection(TCPConnectAuth(env.root), recover _Echo(env, main, total) end,
      "127.0.0.1", "47812")

class _Echo is TCPConnectionNotify
  let _env: Env
  let _main: Main
  let _total: USize
  var _got: USize = 0
  var _sum_sent: U64 = 0
  var _sum_got: U64 = 0
  var _pos: USize = 0
  new create(env: Env, main: Main, total: USize) =>
    _env = env
    _main = main
    _total = total
  fun ref connected(conn: TCPConnection ref) =>
    let chunk: USize = 65536
    while _pos < _total do
      let a = recover Array[U8].>undefined(chunk) end
      var i: USize = 0
      while i < chunk do
        let v = ((_pos + i) * 7).u8()
        try a(i)? = v end
        _sum_sent = _sum_sent + v.u64()
        i = i + 1
      end
      _pos = _pos + chunk
      conn.write(consume a)
    end
  fun ref received(conn: TCPConnection ref, data: Array[U8] iso, times: USize): Bool =>
    for v in (consume data).values() do
      _sum_got = _sum_got + v.u64()
      _got = _got + 1
    end
    if _got >= _total then
      _env.out.print("client: echoed " + _got.string() + " bytes, sums "
        + (if _sum_got == _sum_sent then "match" else "DIFFER" end))
      conn.dispose()
      _main.done()
    end
    true
  fun ref connect_failed(conn: TCPConnection ref) =>
    _env.out.print("client: connect failed")

actor Main
  var _l: (TCPListener | None) = None
  new create(env: Env) =>
    _l = TCPListener(TCPListenAuth(env.root), recover _L(env, this) end,
      "127.0.0.1", "47812")
  be done() => match _l | let l: TCPListener => l.dispose() end
