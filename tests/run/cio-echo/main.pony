// hoof's completion I/O with no copies (hoof_cio.pony), used directly:
// a server receiving into blocks of its own and sending them back from
// where they are, to ponyc's net as the client.  hoof only.
use "net"
use @pony_os_listen_tcp[AsioEventID](owner: AsioEventNotify, host: Pointer[U8] tag,
  service: Pointer[U8] tag)
use @pony_os_accept[I32](event: AsioEventID)
use @pony_asio_event_create[AsioEventID](owner: AsioEventNotify, fd: U32,
  flags: U32, nsec: U64, noisy: Bool)
use @pony_asio_event_unsubscribe[None](event: AsioEventID)
use @pony_asio_event_destroy[None](event: AsioEventID)
use @pony_os_socket_close[None](fd: U32)
use @hoof_io_open[U32](event: AsioEventID, block: USize)
use @hoof_io_give[None](event: AsioEventID, id: U32, buf: Pointer[U8] tag)
use @hoof_io_send[U8](event: AsioEventID, iov: Pointer[(Pointer[U8] tag, USize)] tag,
  n: I32)

actor Server is AsioEventNotify
  let _env: Env
  var _listen: AsioEventID = AsioEvent.none()
  var _conn: AsioEventID = AsioEvent.none()
  var _fd: U32 = 0
  let _pool: Array[Array[U8] iso] = Array[Array[U8] iso]
  let _queued: Array[Array[U8] val] = Array[Array[U8] val]
  var _sending: Array[Array[U8] val] = Array[Array[U8] val]
  var _received: USize = 0

  new create(env: Env) =>
    _env = env
    _listen = @pony_os_listen_tcp(this, "127.0.0.1".cstring(), "47813".cstring())
    Client(env, 8 * 1024 * 1024)

  be _event_notify(event: AsioEventID, flags: U32, arg: U32) =>
    if event is _listen then
      if (flags and 1) != 0 then
        let fd = @pony_os_accept(event)
        if fd > 0 then _accepted(fd.u32()) end
      end
      return
    end
    if flags == 0 then
      @pony_asio_event_destroy(event)
      @pony_os_socket_close(_fd)
      _env.out.print("server: closed after " + _received.string() + " bytes")
      @pony_asio_event_unsubscribe(_listen)
      return
    end
    if (flags and 32) != 0 then
      let id = (arg >> 20).usize()
      let n = (arg and 0xFFFFF).usize()
      try
        let b = _pool.update(id, recover Array[U8].>undefined(16384) end)?
        b.truncate(n)
        @hoof_io_give(event, id.u32(), _pool(id)?.cpointer())
        _received = _received + n
        _queued.push(consume b)

        _flush()
      end
    elseif (flags and 128) != 0 then
      if (flags and 64) != 0 then _env.out.print("server: send failed " + arg.string()) end
      _sending = Array[Array[U8] val]
      _flush()
    elseif (flags and 64) != 0 then
      _env.out.print("server: end of stream (" + arg.string() + ")")
      @pony_asio_event_unsubscribe(event)
    end

  fun ref _accepted(fd: U32) =>
    _fd = fd
    _conn = @pony_asio_event_create(this, fd, 1, 0, true)
    let n = @hoof_io_open(_conn, 16384)
    _env.out.print("server: completion blocks " + n.string())
    var i: U32 = 0
    while i < n do
      let b = recover Array[U8].>undefined(16384) end
      @hoof_io_give(_conn, i, b.cpointer())
      _pool.push(consume b)
      i = i + 1
    end

  fun ref _flush() =>
    if (_sending.size() > 0) or (_queued.size() == 0) then return end
    let iov = Array[(Pointer[U8] tag, USize)]
    let batch = Array[Array[U8] val]
    while (batch.size() < 64) and (_queued.size() > 0) do
      try
        let b = _queued.shift()?
        iov.push((b.cpointer(), b.size()))
        batch.push(b)
      end
    end
    match @hoof_io_send(_conn, iov.cpointer(), iov.size().i32())
    | 0 => _sending = batch
    | let r: U8 => _env.out.print("server: send gave " + r.string())
    end

actor Client is (TCPConnectionActor & ClientLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _env: Env
  let _total: USize
  var _got: USize = 0
  var _sum_sent: U64 = 0
  var _sum_got: U64 = 0
  var _pos: USize = 0

  new create(env: Env, total: USize) =>
    _env = env
    _total = total
    _tcp = TCPConnection.client(TCPConnectAuth(env.root), "127.0.0.1", "47813",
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
    end
    KeepReading

  fun ref _on_connection_failure(reason: ConnectionFailureReason) =>
    _env.out.print("client: connect failed")

actor Main
  new create(env: Env) => Server(env)
