// Bulk TCP through ponyc's net: the client sends 800 KB, the server
// checks it, sends back 1 MB and a summary, and closes at once, so what
// it wrote must still arrive.  Writes outrun the socket on both sides.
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

class Server is TCPConnectionNotify
  let _out: OutStream
  var _got: USize = 0
  var _bad: USize = 0

  new iso create(out: OutStream) => _out = out

  fun ref received(conn: TCPConnection ref, data: Array[U8] iso,
    times: USize): Bool
  =>
    for b in (consume data).values() do
      if b != Pattern.byte(_got) then _bad = _bad + 1 end
      _got = _got + 1
    end
    if _got == 819200 then
      var sent_bytes: USize = 0
      while sent_bytes < 1048576 do
        conn.write_final(Pattern.chunk(sent_bytes, 8192))
        sent_bytes = sent_bytes + 8192
      end
      // write_final writes now (write is a behaviour, so it would come
      // after the close, and be dropped).
      conn.write_final("|server got " + _got.string() + " bytes, "
        + _bad.string() + " wrong\n")
      conn.close()
    end
    true

  fun ref connect_failed(conn: TCPConnection ref) => None

class Listen is TCPListenNotify
  let _out: OutStream
  let _auth: TCPConnectAuth
  new iso create(out: OutStream, auth: TCPConnectAuth) =>
    _out = out
    _auth = auth

  fun ref listening(listen: TCPListener ref) =>
    try
      (_, let port) = listen.local_address().name()?
      TCPConnection(_auth, Client(_out, listen), "127.0.0.1", port)
    end

  fun ref not_listening(listen: TCPListener ref) => _out.print("not listening")

  fun ref connected(listen: TCPListener ref): TCPConnectionNotify iso^ =>
    Server(_out)

class Client is TCPConnectionNotify
  let _out: OutStream
  let _listener: TCPListener
  var _got: USize = 0
  var _bad: USize = 0
  let _tail: String ref = String

  new iso create(out: OutStream, listener: TCPListener) =>
    _out = out
    _listener = listener

  fun ref connected(conn: TCPConnection ref) =>
    var sent_bytes: USize = 0
    while sent_bytes < 819200 do
      conn.write(Pattern.chunk(sent_bytes, 4096))
      sent_bytes = sent_bytes + 4096
    end

  fun ref received(conn: TCPConnection ref, data: Array[U8] iso,
    times: USize): Bool
  =>
    for b in (consume data).values() do
      if _got < 1048576 then
        if b != Pattern.byte(_got) then _bad = _bad + 1 end
      else
        _tail.push(b)
      end
      _got = _got + 1
    end
    true

  fun ref closed(conn: TCPConnection ref) =>
    _out.print("client got " + (_got.min(1048576)).string() + " bytes, "
      + _bad.string() + " wrong")
    _out.write(_tail.clone())
    _listener.dispose()

  fun ref connect_failed(conn: TCPConnection ref) =>
    _out.print("client: connect failed")

actor Main
  new create(env: Env) =>
    TCPListener(TCPListenAuth(env.root), Listen(env.out,
      TCPConnectAuth(env.root)), "127.0.0.1", "0")
