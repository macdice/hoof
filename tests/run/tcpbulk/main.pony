// Bulk TCP through ponyc's net: the client sends 800 KB, the server
// checks it, sends back 1 MB and a summary, and closes at once, so what
// it wrote must still arrive.  Writes outrun the socket on both sides:
// a send the socket won't take now waits for _on_unthrottled.
use "net"

primitive Pattern
  fun byte(i: USize): U8 => ((i * 7) + (i >> 9)).u8()

  fun chunk(start: USize, len: USize): Array[U8] val =>
    recover val
      let a = Array[U8](len)
      var i: USize = 0
      while i < len do
        a.push(byte(start + i))
        i = i + 1
      end
      a
    end

actor Server is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  var _got: USize = 0
  var _bad: USize = 0
  var _sent: USize = 0
  var _sending: Bool = false

  new create(auth: TCPServerAuth, fd: U32) =>
    _tcp = TCPConnection.server(auth, fd, this, this)

  fun ref _connection(): TCPConnection => _tcp

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    for b in (consume data).values() do
      if b != Pattern.byte(_got) then _bad = _bad + 1 end
      _got = _got + 1
    end
    if (_got == 819200) and not _sending then
      _sending = true
      _pump()
    end
    KeepReading

  fun ref _on_unthrottled() => if _sending then _pump() end

  fun ref _pump() =>
    while _sent < 1048576 do
      match _tcp.send(Pattern.chunk(_sent, 8192))
      | SendAccepted => _sent = _sent + 8192
      else return
      end
    end
    if _sent == 1048576 then
      match _tcp.send("|server got " + _got.string() + " bytes, "
        + _bad.string() + " wrong\n")
      | SendAccepted =>
        _sent = _sent + 1
        _tcp.close()
      end
    end

  fun ref _on_start_failure(reason: StartFailureReason) => None

actor Listen is TCPListenerActor
  var _tcp_listener: TCPListener = TCPListener.none()
  let _out: OutStream
  let _server_auth: TCPServerAuth
  let _connect_auth: TCPConnectAuth

  new create(auth: TCPListenAuth, connect_auth: TCPConnectAuth, out: OutStream) =>
    _out = out
    _server_auth = TCPServerAuth(auth)
    _connect_auth = connect_auth
    _tcp_listener = TCPListener(auth, "127.0.0.1", "0", this)

  fun ref _listener(): TCPListener => _tcp_listener

  fun ref _on_accept(fd: U32): Server => Server(_server_auth, fd)

  fun ref _on_listening() =>
    try
      (_, let port) = _tcp_listener.local_address().name()?
      Client(_connect_auth, port, _out, this)
    end

  fun ref _on_listen_failure() => _out.print("not listening")

actor Client is (TCPConnectionActor & ClientLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _out: OutStream
  let _listener: Listen
  var _got: USize = 0
  var _bad: USize = 0
  var _sent: USize = 0
  let _tail: String ref = String

  new create(auth: TCPConnectAuth, port: String, out: OutStream, listener: Listen) =>
    _out = out
    _listener = listener
    _tcp = TCPConnection.client(auth, "127.0.0.1", port, "", this, this)

  fun ref _connection(): TCPConnection => _tcp

  fun ref _on_connected() => _pump()
  fun ref _on_unthrottled() => _pump()

  fun ref _pump() =>
    while _sent < 819200 do
      match _tcp.send(Pattern.chunk(_sent, 4096))
      | SendAccepted => _sent = _sent + 4096
      else return
      end
    end

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    for b in (consume data).values() do
      if _got < 1048576 then
        if b != Pattern.byte(_got) then _bad = _bad + 1 end
      else
        _tail.push(b)
      end
      _got = _got + 1
    end
    KeepReading

  fun ref _on_closed() =>
    _out.print("client got " + (_got.min(1048576)).string() + " bytes, "
      + _bad.string() + " wrong")
    _out.write(_tail.clone())
    _listener.dispose()

  fun ref _on_connection_failure(reason: ConnectionFailureReason) =>
    _out.print("client: connect failed")

actor Main
  new create(env: Env) =>
    Listen(TCPListenAuth(env.root), TCPConnectAuth(env.root), env.out)
