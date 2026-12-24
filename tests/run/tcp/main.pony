// TCP through ponyc's own net package: a listener on an ephemeral
// localhost port, and a client that sends lines and gets them back.
// Only the client prints, so the order of lines doesn't depend on how
// the two sides are scheduled.
use "net"

class Echo is TCPConnectionNotify
  let _out: OutStream
  new iso create(out: OutStream) => _out = out

  fun ref received(conn: TCPConnection ref, data: Array[U8] iso,
    times: USize): Bool
  =>
    conn.write(consume data)
    true

  fun ref closed(conn: TCPConnection ref) => None

  fun ref connect_failed(conn: TCPConnection ref) => None

class Listen is TCPListenNotify
  let _out: OutStream
  let _auth: TCPConnectAuth
  new iso create(out: OutStream, auth: TCPConnectAuth) =>
    _out = out
    _auth = auth

  fun ref listening(listen: TCPListener ref) =>
    _out.print("listening")
    try
      (_, let port) = listen.local_address().name()?
      TCPConnection(_auth, Client(_out, listen), "127.0.0.1", port)
    end

  fun ref not_listening(listen: TCPListener ref) =>
    _out.print("not listening")

  fun ref connected(listen: TCPListener ref): TCPConnectionNotify iso^ =>
    Echo(_out)

class Client is TCPConnectionNotify
  let _out: OutStream
  let _listener: TCPListener
  var _got: String ref = String

  new iso create(out: OutStream, listener: TCPListener) =>
    _out = out
    _listener = listener

  fun ref connected(conn: TCPConnection ref) =>
    _out.print("client: connected")
    conn.write("hello\n")
    conn.write("world\n")

  fun ref received(conn: TCPConnection ref, data: Array[U8] iso,
    times: USize): Bool
  =>
    _got.append(consume data)
    if _got.size() == 12 then
      _out.print("client: got back " + _got.size().string() + " bytes")
      _out.print(_got.clone())
      conn.close()
      _listener.dispose()
    end
    true

  fun ref closed(conn: TCPConnection ref) =>
    _out.print("client: closed")

  fun ref connect_failed(conn: TCPConnection ref) =>
    _out.print("client: connect failed")

actor Main
  new create(env: Env) =>
    TCPListener(TCPListenAuth(env.root), Listen(env.out,
      TCPConnectAuth(env.root)), "127.0.0.1", "0")
