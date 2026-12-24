// Many TCP connections through net over loopback, each a ping-pong of
// small messages: 200 clients, each sending a 64-byte message and
// waiting for its echo, 2,000 times.  This measures the cost of an
// event: wake-ups, system calls and messages, not bytes.
use "net"

primitive Clients fun apply(): USize => 200
primitive Rounds fun apply(): USize => 2000

actor Server is (TCPConnectionActor & ServerLifecycleEventReceiver)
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
  var _done: USize = 0
  var _rounds: USize = 0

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
      var i: USize = 0
      while i < Clients() do
        Client(_connect_auth, port, this)
        i = i + 1
      end
    end

  fun ref _on_listen_failure() => _out.print("not listening")

  be finished(rounds: USize) =>
    _done = _done + 1
    _rounds = _rounds + rounds
    if _done == Clients() then
      _out.print(_done.string() + " clients, " + _rounds.string() + " round trips")
      dispose()
    end

actor Client is (TCPConnectionActor & ClientLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _listen: Listen
  let _msg: Array[U8] val = recover val Array[U8].init(3, 64) end
  var _got: USize = 0
  var _rounds: USize = 0

  new create(auth: TCPConnectAuth, port: String, listen: Listen) =>
    _listen = listen
    _tcp = TCPConnection.client(auth, "127.0.0.1", port, "", this, this)

  fun ref _connection(): TCPConnection => _tcp

  fun ref _on_connected() => _tcp.send(_msg)

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _got = _got + data.size()
    while _got >= _msg.size() do
      _got = _got - _msg.size()
      _rounds = _rounds + 1
      if _rounds < Rounds() then
        _tcp.send(_msg)
      else
        _tcp.close()
        _listen.finished(_rounds)
      end
    end
    KeepReading

  fun ref _on_connection_failure(reason: ConnectionFailureReason) =>
    _listen.finished(0)

actor Main
  new create(env: Env) =>
    Listen(TCPListenAuth(env.root), TCPConnectAuth(env.root), env.out)
