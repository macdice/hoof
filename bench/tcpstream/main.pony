// TCP throughput through net, one connection over loopback: the client
// sends 2 GB in 64 KB writes of one array, the server counts what it
// receives.  The bytes aren't looked at: this measures the I/O path.
use "net"

primitive Total fun apply(): USize => 2048 * 1024 * 1024

actor Server is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _out: OutStream
  let _listen: Listen
  var _got: USize = 0
  var _reads: USize = 0

  new create(auth: TCPServerAuth, fd: U32, out: OutStream, listen: Listen) =>
    _out = out
    _listen = listen
    _tcp = TCPConnection.server(auth, fd, this, this)

  fun ref _connection(): TCPConnection => _tcp

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _got = _got + data.size()
    _reads = _reads + 1
    if _got >= Total() then _tcp.close() end
    KeepReading

  fun ref _on_closed() =>
    _out.print("server got " + _got.string() + " bytes")
    _listen.dispose()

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

  fun ref _on_accept(fd: U32): Server => Server(_server_auth, fd, _out, this)

  fun ref _on_listening() =>
    try
      (_, let port) = _tcp_listener.local_address().name()?
      Client(_connect_auth, port)
    end

  fun ref _on_listen_failure() => _out.print("not listening")

actor Client is (TCPConnectionActor & ClientLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _chunk: Array[U8] val = recover val Array[U8].init(7, 65536) end
  var _sent: USize = 0

  new create(auth: TCPConnectAuth, port: String) =>
    _tcp = TCPConnection.client(auth, "127.0.0.1", port, "", this, this)

  fun ref _connection(): TCPConnection => _tcp

  fun ref _on_connected() => _pump()
  fun ref _on_unthrottled() => _pump()

  fun ref _pump() =>
    while _sent < Total() do
      match _tcp.send(_chunk)
      | SendAccepted => _sent = _sent + _chunk.size()
      else return
      end
    end

  fun ref _on_received(data: Array[U8] iso): ReadAction => KeepReading

  fun ref _on_connection_failure(reason: ConnectionFailureReason) => None

actor Main
  new create(env: Env) =>
    Listen(TCPListenAuth(env.root), TCPConnectAuth(env.root), env.out)
