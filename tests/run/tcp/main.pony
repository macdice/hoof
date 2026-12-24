// TCP through ponyc's own net package: a listener on an ephemeral
// localhost port, and a client that sends lines and gets them back.
// Only the client prints, so the order of lines doesn't depend on how
// the two sides are scheduled.
use "net"

actor Echo is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()

  new create(auth: TCPServerAuth, fd: U32) =>
    _tcp = TCPConnection.server(auth, fd, this, this)

  fun ref _connection(): TCPConnection => _tcp

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _tcp.send(consume data)
    KeepReading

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

  fun ref _on_accept(fd: U32): Echo => Echo(_server_auth, fd)

  fun ref _on_listening() =>
    _out.print("listening")
    try
      (_, let port) = _tcp_listener.local_address().name()?
      Client(_connect_auth, port, _out, this)
    end

  fun ref _on_listen_failure() =>
    _out.print("not listening")

actor Client is (TCPConnectionActor & ClientLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _out: OutStream
  let _listener: Listen
  var _got: String ref = String

  new create(auth: TCPConnectAuth, port: String, out: OutStream, listener: Listen) =>
    _out = out
    _listener = listener
    _tcp = TCPConnection.client(auth, "127.0.0.1", port, "", this, this)

  fun ref _connection(): TCPConnection => _tcp

  fun ref _on_connected() =>
    _out.print("client: connected")
    _tcp.send("hello\n")
    _tcp.send("world\n")

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _got.append(consume data)
    if _got.size() == 12 then
      _out.print("client: got back " + _got.size().string() + " bytes")
      _out.print(_got.clone())
      _tcp.close()
      _listener.dispose()
    end
    KeepReading

  fun ref _on_closed() =>
    _out.print("client: closed")

  fun ref _on_connection_failure(reason: ConnectionFailureReason) =>
    _out.print("client: connect failed")

actor Main
  new create(env: Env) =>
    Listen(TCPListenAuth(env.root), TCPConnectAuth(env.root), env.out)
