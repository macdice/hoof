// UDP through ponyc's own net package: an echo server and a client on
// ephemeral localhost ports; each reply makes the client send the next.
use "net"

actor EchoServer is (UDPSocketActor & UDPLifecycleEventReceiver)
  var _udp: UDPSocket = UDPSocket.none()
  let _out: OutStream
  let _auth: UDPAuth

  new create(auth: UDPAuth, out: OutStream) =>
    _out = out
    _auth = auth
    _udp = UDPSocket(auth, "127.0.0.1", "0", this, this)

  fun ref _socket(): UDPSocket => _udp

  fun ref _on_bound() =>
    _out.print("server listening")
    Client(_auth, _out, _udp.local_address(), this)

  fun ref _on_bind_failure() => _out.print("server not listening")

  fun ref _on_received(data: Array[U8] iso, from: NetAddress val): ReadAction =>
    let reply = recover String end
    reply.append("echo: ")
    reply.append(consume data)
    _udp.send_to(consume reply, from)
    KeepReading

actor Client is (UDPSocketActor & UDPLifecycleEventReceiver)
  var _udp: UDPSocket = UDPSocket.none()
  let _out: OutStream
  let _server: NetAddress
  let _server_actor: EchoServer
  var _n: USize = 0

  new create(auth: UDPAuth, out: OutStream, server: NetAddress,
    server_actor: EchoServer)
  =>
    _out = out
    _server = server
    _server_actor = server_actor
    _udp = UDPSocket(auth, "127.0.0.1", "0", this, this)

  fun ref _socket(): UDPSocket => _udp

  fun ref _on_bound() =>
    _out.print("client listening")
    _udp.send_to("datagram 1", _server)

  fun ref _on_bind_failure() => _out.print("client not listening")

  fun ref _on_received(data: Array[U8] iso, from: NetAddress val): ReadAction =>
    _out.print(String.from_array(consume data))
    _n = _n + 1
    if _n < 3 then
      _udp.send_to("datagram " + (_n + 1).string(), _server)
    else
      _udp.close()
      _server_actor.dispose()
    end
    KeepReading

  fun ref _on_closed() => _out.print("client closed")

actor Main
  new create(env: Env) =>
    EchoServer(UDPAuth(env.root), env.out)
