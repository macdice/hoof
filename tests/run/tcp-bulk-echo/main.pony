// Bulk data both ways at once through ponyc's net (8 MB echoed): with
// more than one worker this lost a one-shot event's other direction,
// and pending writes held only as pointers were collected.  The server
// stops reading while it can't send, and the client sends as the socket
// takes it.
use "net"

actor Echo is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _held: Array[Array[U8] val] = Array[Array[U8] val]

  new create(auth: TCPServerAuth, fd: U32) =>
    _tcp = TCPConnection.server(auth, fd, this, this)

  fun ref _connection(): TCPConnection => _tcp

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _held.push(consume data)
    _flush()
    KeepReading

  fun ref _on_unthrottled() => _flush()

  fun ref _flush() =>
    while _held.size() > 0 do
      try
        match _tcp.send(_held(0)?)
        | SendAccepted => _held.shift()?
        else
          _tcp.mute()
          return
        end
      end
    end
    _tcp.unmute()

  fun ref _on_start_failure(reason: StartFailureReason) => None

actor Listen is TCPListenerActor
  var _tcp_listener: TCPListener = TCPListener.none()
  let _env: Env
  let _server_auth: TCPServerAuth

  new create(env: Env) =>
    _env = env
    let auth = TCPListenAuth(env.root)
    _server_auth = TCPServerAuth(auth)
    _tcp_listener = TCPListener(auth, "127.0.0.1", "47812", this)

  fun ref _listener(): TCPListener => _tcp_listener

  fun ref _on_accept(fd: U32): Echo => Echo(_server_auth, fd)

  fun ref _on_listening() =>
    Client(_env, this, 8 * 1024 * 1024)

  fun ref _on_listen_failure() => _env.out.print("not listening")

actor Client is (TCPConnectionActor & ClientLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _env: Env
  let _listener: Listen
  let _total: USize
  var _got: USize = 0
  var _sum_sent: U64 = 0
  var _sum_got: U64 = 0
  var _pos: USize = 0

  new create(env: Env, listener: Listen, total: USize) =>
    _env = env
    _listener = listener
    _total = total
    _tcp = TCPConnection.client(TCPConnectAuth(env.root), "127.0.0.1", "47812",
      "", this, this)

  fun ref _connection(): TCPConnection => _tcp

  fun ref _on_connected() => _pump()
  fun ref _on_unthrottled() => _pump()

  fun ref _pump() =>
    let chunk: USize = 65536
    while _pos < _total do
      let start = _pos
      let a = recover val
          let b = Array[U8].>undefined(chunk)
          var i: USize = 0
          while i < chunk do
            try b(i)? = ((start + i) * 7).u8() end
            i = i + 1
          end
          b
        end
      match _tcp.send(a)
      | SendAccepted =>
        for v in a.values() do _sum_sent = _sum_sent + v.u64() end
        _pos = _pos + chunk
      else return
      end
    end

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    for v in (consume data).values() do
      _sum_got = _sum_got + v.u64()
      _got = _got + 1
    end
    if _got >= _total then
      _env.out.print("client: echoed " + _got.string() + " bytes, sums "
        + (if _sum_got == _sum_sent then "match" else "DIFFER" end))
      _tcp.close()
      _listener.dispose()
    end
    KeepReading

  fun ref _on_connection_failure(reason: ConnectionFailureReason) =>
    _env.out.print("client: connect failed")

actor Main
  new create(env: Env) => Listen(env)
