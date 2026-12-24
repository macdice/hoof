// UDP through ponyc's own net package: an echo server and a client on
// ephemeral localhost ports; each reply makes the client send the next.
use "net"

class EchoServer is UDPNotify
  let _out: OutStream
  let _auth: UDPAuth
  new iso create(out: OutStream, auth: UDPAuth) =>
    _out = out
    _auth = auth

  fun ref listening(sock: UDPSocket ref) =>
    _out.print("server listening")
    UDPSocket(_auth, Client(_out, sock.local_address(), sock), "127.0.0.1", "0")

  fun ref not_listening(sock: UDPSocket ref) => _out.print("server not listening")

  fun ref received(sock: UDPSocket ref, data: Array[U8] iso, from: NetAddress) =>
    let reply = recover String end
    reply.append("echo: ")
    reply.append(consume data)
    sock.write(consume reply, from)

class Client is UDPNotify
  let _out: OutStream
  let _server: NetAddress
  let _server_sock: UDPSocket
  var _n: USize = 0
  new iso create(out: OutStream, server: NetAddress, server_sock: UDPSocket) =>
    _out = out
    _server = server
    _server_sock = server_sock

  fun ref listening(sock: UDPSocket ref) =>
    _out.print("client listening")
    sock.write("datagram 1", _server)

  fun ref not_listening(sock: UDPSocket ref) => _out.print("client not listening")

  fun ref received(sock: UDPSocket ref, data: Array[U8] iso, from: NetAddress) =>
    _out.print(String.from_array(consume data))
    _n = _n + 1
    if _n < 3 then
      sock.write("datagram " + (_n + 1).string(), _server)
    else
      sock.dispose()
      _server_sock.dispose()
    end

  fun ref closed(sock: UDPSocket ref) => _out.print("client closed")

actor Main
  new create(env: Env) =>
    UDPSocket(UDPAuth(env.root), EchoServer(env.out, UDPAuth(env.root)),
      "127.0.0.1", "0")
