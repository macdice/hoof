"""
hoof's runtime: socket I/O by completion, underneath ponyc's readiness
interface.  In completion mode (HOOF_ASIO=completion or auto), a
connected stream socket's event is "managed":

- Reads: the runtime keeps a receive posted (io_uring RECV, or aio_read
  on FreeBSD, whose aio handles sockets natively) into a buffer of its
  own.  A finished receive is the readable notification the owner
  expects (following libponyrt's rule: only when the owner has said the
  event isn't readable), and `pony_os_recv` copies from the buffer with
  no system call, posting the next receive when it's empty.
- Writes: `pony_os_writev` copies into a send buffer and starts a send
  (SEND, or aio_write) if none is going; while one is, it collects the
  next.  When the buffer is full it takes what fits, a partial write,
  so the owner holds back as ponyc's TCPConnection does; a finished
  send that makes room is the writeable notification.  Until the first
  write, the socket's writability comes from epoll or kqueue as usual,
  which is how TCPConnection learns that a connection was made.
- Closing: shutdown and close wait until what was written is sent (the
  program stays alive for it), and a posted receive is cancelled, so
  the peer sees the connection close.

Listening and datagram sockets aren't managed: they stay readiness
based.  The buffers are never freed (there's no GC yet).

The state of a managed socket (the event points to it at byte 64, and
the descriptor table at byte 240 of the runtime's state maps
descriptors to it):
     0  event                 8  receive buffer      16  start, 24  end
    32  receive flags: 1 posted, 2 end of stream, 4 error, 8 cancelled
    36  send flags: 1 in flight, 2 error, 4 shut down after, 8 close after
    40  in-flight buffer     48  its length          56  sent of it
    64  next buffer          72  its length
    80  connected (written to, or read from)?
    84  file descriptor
    96  FreeBSD: the receive's aiocb (160)   256  the send's aiocb (160)
User data and aio values tell operations apart by the low bits of the
event's address (events are 16-byte aligned): 1 receive, 2 send,
3 cancel.
"""

primitive _SockIO
  fun rbuf_size(): USize => 16384
  fun sbuf_size(): USize => 65536

  // ---- Which sockets ----

  fun eligible(fd: USize): Bool =>
    """A connected-or-connecting stream socket (not a listener)."""
    if (_Asio._mode(fd) and 0xF000) != 0xC000 then return false end
    if fd >= 1024 then return false end
    (_sockopt(fd, ifdef freebsd then 0x1008 else 3 end) == 1)        // SO_TYPE
      and (_sockopt(fd, ifdef freebsd then 0x0002 else 30 end) == 0) // SO_ACCEPTCONN

  fun _sockopt(fd: USize, opt: USize): U32 =>
    let st = _Hoof.state()
    let v = st + 3880
    let len = st + 3888
    _Hoof.store32(v, 0xFFFF_FFFF)
    _Hoof.store32(len, 4)
    let lvl: USize = ifdef freebsd then 0xFFFF else 1 end
    _Os.getsockopt(fd, lvl, opt, v, len)
    _Hoof.load32(v)

  fun _table(): USize =>
    let st = _Hoof.state()
    var t = _Hoof.load64(st + 240)
    if t == 0 then
      t = _Rt.alloc(1024 * 8)
      _Hoof.store64(st + 240, t)
    end
    t

  fun of_fd(fd: USize): USize =>
    if fd >= 1024 then 0 else _Hoof.load64(_table() + (fd * 8)) end

  fun attach(ev: USize) =>
    let s = _Rt.alloc(416)
    let fd = _Hoof.load64(ev + 16)
    _Hoof.store64(s, ev)
    _Hoof.store64(s + 8, _Rt.alloc(rbuf_size()))
    _Hoof.store64(s + 40, _Rt.alloc(sbuf_size()))
    _Hoof.store64(s + 64, _Rt.alloc(sbuf_size()))
    _Hoof.store32(s + 84, fd.u32())
    _Hoof.store64(ev + 64, s)
    _Hoof.store64(_table() + (fd * 8), s)
    _post_recv(s)

  fun managed(ev: USize): USize => if ev == 0 then 0 else _Hoof.load64(ev + 64) end

  fun connected(s: USize): Bool => _Hoof.load32(s + 80) != 0

  // ---- Submitting ----

  fun _post_recv(s: USize) =>
    let f = _Hoof.load32(s + 32)
    if (f and 0xF) != 0 then return end          // posted, ended or failed
    _Hoof.store32(s + 32, f or 1)
    let ev = _Hoof.load64(s)
    let fd = _Hoof.load32(s + 84)
    ifdef freebsd then
      if not _aio(s + 96, 0, fd, _Hoof.load64(s + 8), rbuf_size(), ev + 1) then
        _Hoof.store32(s + 32, (_Hoof.load32(s + 32) and not U32(1)) or 4)
      end
    else
      let sqe = _Asio._sqe()
      _Hoof.store8(sqe, 27)                                // IORING_OP_RECV
      _Hoof.store32(sqe + 4, fd)
      _Hoof.store64(sqe + 16, _Hoof.load64(s + 8))
      _Hoof.store32(sqe + 24, rbuf_size().u32())
      _Hoof.store64(sqe + 32, ev + 1)
    end

  fun _post_send(s: USize) =>
    """Send what's left of the in-flight buffer."""
    let ev = _Hoof.load64(s)
    let fd = _Hoof.load32(s + 84)
    let sent = _Hoof.load64(s + 56)
    let p = _Hoof.load64(s + 40) + sent
    let n = _Hoof.load64(s + 48) - sent
    _Hoof.store32(s + 36, _Hoof.load32(s + 36) or 1)
    _pending(1)
    ifdef freebsd then
      if not _aio(s + 256, 1, fd, p, n, ev + 2) then       // aio_write
        _send_done(s, -1)
      end
    else
      let sqe = _Asio._sqe()
      _Hoof.store8(sqe, 26)                                // IORING_OP_SEND
      _Hoof.store32(sqe + 4, fd)
      _Hoof.store64(sqe + 16, p)
      _Hoof.store32(sqe + 24, n.u32())
      _Hoof.store32(sqe + 28, 0x4000)                      // MSG_NOSIGNAL
      _Hoof.store64(sqe + 32, ev + 2)
    end

  fun _aio(cb: USize, call: USize, fd: U32, buf: USize, len: USize,
    value: USize): Bool
  =>
    """FreeBSD: start aio_read (call 0) or aio_write (1), done via kqueue."""
    var i: USize = 0
    while i < 160 do
      _Hoof.store8(cb + i, 0)
      i = i + 1
    end
    _Hoof.store32(cb, fd)
    _Hoof.store64(cb + 16, buf)
    _Hoof.store64(cb + 24, len)
    _Hoof.store32(cb + 80, 3)                              // SIGEV_KEVENT
    _Hoof.store32(cb + 84, _Hoof.load64(_Hoof.state() + 136).u32())
    _Hoof.store64(cb + 88, value)
    not _Os.failed(if call == 0 then _Os.aio_read(cb) else _Os.aio_write(cb) end)

  fun _pending(delta: I64) =>
    """Sends in flight keep the program alive, to flush what was written."""
    let st = _Hoof.state()
    _Hoof.store64(st + 248, (_Hoof.load64(st + 248).i64() + delta).usize())

  // ---- The owner's calls ----

  fun recv(s: USize, buf: USize, len: USize): USize ? =>
    let start = _Hoof.load64(s + 16)
    let avail = _Hoof.load64(s + 24) - start
    if avail == 0 then
      let f = _Hoof.load32(s + 32)
      if (f and 6) != 0 then error end                     // ended or failed
      _post_recv(s)
      return 0
    end
    _Hoof.store32(s + 80, 1)
    let n = avail.min(len)
    _Rt.memmove(buf, _Hoof.load64(s + 8) + start, n)
    _Hoof.store64(s + 16, start + n)
    if n == avail then
      _Hoof.store64(s + 16, 0)
      _Hoof.store64(s + 24, 0)
      _post_recv(s)
    end
    n

  fun writev(s: USize, iov: USize, count: USize): USize ? =>
    if (_Hoof.load32(s + 36) and 2) != 0 then error end
    _Hoof.store32(s + 80, 1)
    // Into the next buffer, as much as fits.
    let next = _Hoof.load64(s + 64)
    var have = _Hoof.load64(s + 72)
    var taken: USize = 0
    var i: USize = 0
    while (i < count) and (have < sbuf_size()) do
      let p = _Hoof.load64(iov + (i * 16))
      let n = _Hoof.load64(iov + (i * 16) + 8)
      let k = n.min(sbuf_size() - have)
      _Rt.memmove(next + have, p, k)
      have = have + k
      taken = taken + k
      if k < n then break end
      i = i + 1
    end
    _Hoof.store64(s + 72, have)
    if (_Hoof.load32(s + 36) and 1) == 0 then _swap_and_send(s) end
    taken

  fun _swap_and_send(s: USize) =>
    """Start sending the next buffer, if there's anything in it."""
    let len = _Hoof.load64(s + 72)
    if len == 0 then return end
    let a = _Hoof.load64(s + 40)
    _Hoof.store64(s + 40, _Hoof.load64(s + 64))
    _Hoof.store64(s + 64, a)
    _Hoof.store64(s + 48, len)
    _Hoof.store64(s + 56, 0)
    _Hoof.store64(s + 72, 0)
    _post_send(s)

  fun busy(s: USize): Bool =>
    ((_Hoof.load32(s + 36) and 1) != 0) or (_Hoof.load64(s + 72) != 0)

  fun shutdown(s: USize, fd: USize) =>
    if busy(s) and ((_Hoof.load32(s + 36) and 2) == 0) then
      _Hoof.store32(s + 36, _Hoof.load32(s + 36) or 4)
    else
      _Os.shutdown(fd, 1)
    end

  fun close(s: USize, fd: USize) =>
    // Stop the receive, then close now or once the data is sent.
    if (_Hoof.load32(s + 32) and 1) != 0 then
      _Hoof.store32(s + 32, _Hoof.load32(s + 32) or 8)
      let ev = _Hoof.load64(s)
      ifdef freebsd then
        @aio_cancel(fd.i32(), s + 96)
      else
        let sqe = _Asio._sqe()
        _Hoof.store8(sqe, 14)                              // ASYNC_CANCEL
        _Hoof.store32(sqe + 4, U32.max_value())
        _Hoof.store64(sqe + 8, ev + 1)                     // what to cancel
        _Hoof.store64(sqe + 32, ev + 3)
      end
    end
    if busy(s) and ((_Hoof.load32(s + 36) and 2) == 0) then
      _Hoof.store32(s + 36, _Hoof.load32(s + 36) or 8)
    else
      _close_now(s, fd)
    end

  fun _close_now(s: USize, fd: USize) =>
    _Hoof.store64(_table() + (fd * 8), 0)
    _Os.close(fd)

  // ---- Readiness, from completions ----

  fun resubscribe(s: USize, ev: USize) =>
    """The owner waits for reads or writes: say so now if it already can."""
    let flags = _Hoof.load32(ev + 12)
    if ((flags and _AsioFlags.read()) != 0) and not _Asio.get_readable(ev)
      and _can_read(s)
    then
      _Asio.set_readable(ev, true)
      _Asio._notify(ev, _AsioFlags.read(), 0)
    end
    if connected(s) and ((flags and _AsioFlags.write()) != 0)
      and not _Asio.get_writeable(ev) and _can_write(s)
    then
      _Asio.set_writeable(ev, true)
      _Asio._notify(ev, _AsioFlags.write(), 0)
    end

  fun _can_read(s: USize): Bool =>
    (_Hoof.load64(s + 24) > _Hoof.load64(s + 16)) or ((_Hoof.load32(s + 32) and 6) != 0)

  fun _can_write(s: USize): Bool =>
    (_Hoof.load64(s + 72) < sbuf_size()) or ((_Hoof.load32(s + 36) and 2) != 0)

  fun completed(ud: USize, res: I64) =>
    """A receive, send or cancel finished (from io_uring or kqueue)."""
    let ev = ud and not USize(15)
    let s = managed(ev)
    if s == 0 then return end
    match ud and 15
    | 1 => _recv_done(s, res)
    | 2 => _send_done(s, res)
    end

  fun _recv_done(s: USize, res: I64) =>
    let f = _Hoof.load32(s + 32) and not U32(1)
    if (f and 8) != 0 then
      _Hoof.store32(s + 32, f)
      return                                               // cancelled: closing
    end
    if res > 0 then
      _Hoof.store64(s + 16, 0)
      _Hoof.store64(s + 24, res.usize())
      _Hoof.store32(s + 80, 1)
      _Hoof.store32(s + 32, f)
    elseif res == 0 then
      _Hoof.store32(s + 32, f or 2)
    else
      _Hoof.store32(s + 32, f or 4)
    end
    let ev = _Hoof.load64(s)
    if (_Hoof.load32(ev + 24) != 0)
      and ((_Hoof.load32(ev + 12) and _AsioFlags.read()) != 0)
      and not _Asio.get_readable(ev)
    then
      _Asio.set_readable(ev, true)
      _Asio._notify(ev, _AsioFlags.read(), 0)
    end

  fun _send_done(s: USize, res: I64) =>
    _pending(-1)
    _Hoof.store32(s + 36, _Hoof.load32(s + 36) and not U32(1))
    if res < 0 then
      // Failed: what's waiting won't be sent; the owner's next write
      // raises.
      _Hoof.store32(s + 36, _Hoof.load32(s + 36) or 2)
      _Hoof.store64(s + 72, 0)
    else
      let sent = _Hoof.load64(s + 56) + res.usize()
      _Hoof.store64(s + 56, sent)
      if sent < _Hoof.load64(s + 48) then
        _post_send(s)                                      // the rest
        return
      end
      _swap_and_send(s)
    end
    let fd = _Hoof.load32(s + 84).usize()
    if not busy(s) then
      let fl = _Hoof.load32(s + 36)
      if (fl and 4) != 0 then _Os.shutdown(fd, 1) end
      if (fl and 8) != 0 then
        _close_now(s, fd)
        return
      end
    end
    let ev = _Hoof.load64(s)
    if (_Hoof.load32(ev + 24) != 0)
      and ((_Hoof.load32(ev + 12) and _AsioFlags.write()) != 0)
      and not _Asio.get_writeable(ev) and _can_write(s)
    then
      _Asio.set_writeable(ev, true)
      _Asio._notify(ev, _AsioFlags.write(), 0)
    end
