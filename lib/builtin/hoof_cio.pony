"""
hoof's runtime: completion I/O for connected stream sockets, with the
kernel reading into and sending from the owner's own memory (Linux,
io_uring).

Why, when readiness (epoll, kqueue) is what ponyc does everywhere now
(its Windows backend left overlapped IOCP for readiness in 2026, to
keep the kernel off its buffers): readiness costs a copy of everything
written and a system call per read or write (receiving costs the
kernel's one copy into the buffer either way), and completion, done so
that the buffers stay Pony's, sends from the application's own array
(zero copy) and gathers system calls into the ring.  Both net packages (ponyc main's,
which is lori) already give the received bytes away as an
`Array[U8] iso` and keep what is being written until it's written, so
the kernel can fill the very array the application gets, and send
from the very array it wrote.  Completion is also where the rest of
zero copy lives: with kTLS (the kernel doing TLS's record layer once a
handshake in user space hands it the keys, and some network cards
doing the encryption), a TLS connection's bytes go from the
application's array to the wire with no copy and no pass by the CPU;
and registered buffers and descriptors (io_uring's, or Windows's
Registered I/O) take the kernel's per-operation bookkeeping away too.
Readiness is easy to give on top of completion, not the other way
round, so this is the layer to have underneath.

A library opts in for an event, and the bytes then reach it with no
copy:

- `hoof_io_open(ev, block)`: use completion I/O for this socket's
  event, in blocks of `block` bytes (at most 512 KB).  Gives the
  number of blocks the library should keep given, or 0 if it can't be
  done (another platform, an old kernel, a socket hoof_sockio manages):
  then the library reads and writes the ordinary way.
- `hoof_io_give(ev, id, buf)`: a block for the kernel to receive into,
  numbered `id` (below the number open gave).  The library keeps the
  block (an `Array[U8] iso` of its own, say) until the kernel gives it
  back, and touches it only then.
- `_event_notify(ev, 32, id << 20 | n)`: block `id` holds `n` bytes:
  it is the library's again, to hand on (as the `iso` its callback
  takes) and replace with another.
- `_event_notify(ev, 64, 0)`: the peer closed; `(ev, 64, 1)` an error.
- `hoof_io_send(ev, iov, n)`: send these `(pointer, size)` buffers,
  all of them, from where they are: 0 started, 1 a send is already
  going (try again after it), 2 an error.  The library keeps the
  buffers until `_event_notify(ev, 128, bytes)` says they're sent
  (`128 or 64`: failed, after `bytes`).
- Closing: the event is unsubscribed as usual, and the "disposable"
  notification (flags 0) comes only once the kernel has given back
  every block and buffer: until then the library keeps its blocks.

Underneath: one io_uring, shared by the workers under the event layer's
lock (its descriptor watched by epoll in readiness mode, so whichever
worker waits for events reaps its completions too).  Each socket has a
provided-buffer ring (group: its descriptor) the blocks go into, and
one multishot receive taking from it; sends are SENDMSG with
MSG_WAITALL, zero-copy (SENDMSG_ZC) from 16 KB, one at a time per
socket so that they stay in order.

The state (8 bytes at 3944 in the runtime's block points to it):
     0  the ring's event (for epoll: an event record the waits know)
A socket's record (the event points to it at byte 72):
     0  event       8  descriptor     16  block size     20  entries
    24  flags: 1 receive armed, 2 send going, 4 closing, 8 done,
        16 cancel sent
    28  blocks given                  32  blocks taken back
    40  the buffer ring (a page)      48  bid of entry 0 (the tail
        shares its word)              52  tail
    56  msghdr (56 bytes)            128  bytes to send   136  sent
   144  notifications to come (zero-copy)    148  send failed?
   152  iovecs in the send           256  the iovecs (64, to 1280)
User data: the record's address, plus 5 for the receive, 6 a send, 7 a
cancel.
"""

primitive _Cio
  fun _block(): USize =>
    let st = _Hoof.state()
    var b = _Hoof.load64(st + 3944)
    if b == 0 then
      b = _Rt.alloc(256)
      _Hoof.store64(st + 3944, b)
    end
    b

  fun of(ev: USize): USize => if ev == 0 then 0 else _Hoof.load64(ev + 72) end

  fun ring_event(): USize => _Hoof.load64(_block())

  // ---- Opening ----

  fun open(ev: USize, block: USize): U32 =>
    ifdef freebsd then return 0 end
    if (not _Asio.owned(ev)) or (_Hoof.load32(ev + 24) == 0) then return 0 end
    if (of(ev) != 0) or (_SockIO.managed(ev) != 0) then return 0 end
    if (block == 0) or (block > 524288) then return 0 end
    let fd = _Hoof.load64(ev + 16)
    if fd >= 65536 then return 0 end
    _Sched.io_lock()
    let ok = _ring()
    _Sched.io_unlock()
    if not ok then return 0 end
    let entries: USize = 16
    let r = _Rt.alloc(1280)
    _Hoof.store64(r, ev)
    _Hoof.store64(r + 8, fd)
    _Hoof.store32(r + 16, block.u32())
    _Hoof.store32(r + 20, entries.u32())
    let ring = _Os.mmap(4096)
    if _Os.failed(ring) then _Rt.free(r); return 0 end
    _Hoof.store64(r + 40, ring)
    // io_uring_buf_reg: the ring, its entries, the group.
    let reg = _Rt.alloc(64)
    _Hoof.store64(reg, ring)
    _Hoof.store32(reg + 8, entries.u32())
    _Hoof.store8(reg + 12, fd.u8())
    _Hoof.store8(reg + 13, (fd >> 8).u8())
    _Sched.io_lock()
    let got = _Os.uring_register(_ring_fd(), 22, reg, 1)   // REGISTER_PBUF_RING
    _Sched.io_unlock()
    _Rt.free(reg)
    if _Os.failed(got) then
      _Os.munmap(ring, 4096)
      _Rt.free(r)
      return 0
    end
    // Reads come from completions now, not readiness.
    _Sched.io_lock()
    _Hoof.store64(ev + 72, r)
    _Asio.resubscribe_write_only(ev)
    _Sched.io_unlock()
    entries.u32()

  fun _ring_fd(): USize => _Hoof.load64(_Hoof.state() + 144)

  fun _ring(): Bool =>
    """The ring, set up if it isn't, and watched by epoll (lock held)."""
    let st = _Hoof.state()
    if _Hoof.load64(st + 144) != 0 then return true end
    if not _Asio.uring_setup() then return false end
    // In readiness mode, waits are epoll's: watch the ring's descriptor,
    // level-triggered, through an event record of its own.
    if _Hoof.load32(st + 48) == 0 then
      let rev = _Rt.alloc(128)
      _Hoof.store32(rev + 12, 0x400)                      // the ring
      _Hoof.store32(rev + 24, 1)
      _Hoof.store64(rev + 16, _Hoof.load64(st + 144))
      _Hoof.store64(_block(), rev)
      _Asio.epoll_level(rev, _Hoof.load64(st + 144))
    end
    true

  // ---- Receiving ----

  fun give(ev: USize, id: U32, buf: USize) =>
    let r = of(ev)
    if (r == 0) or ((_Hoof.load32(r + 24) and 4) != 0) then return end
    let ring = _Hoof.load64(r + 40)
    let entries = _Hoof.load32(r + 20)
    if id >= entries then return end
    let tail = _Hoof.load32(r + 52)
    let at = ring + ((tail and (entries - 1)).usize() * 16)
    _Hoof.store64(at, buf)
    _Hoof.store32(at + 8, _Hoof.load32(r + 16))
    if at == ring then
      _Hoof.store32(r + 48, id)
      _Hoof.store32(at + 12, id or ((tail and 0xFFFF) << 16))
    else
      _Hoof.store8(at + 12, id.u8())
      _Hoof.store8(at + 13, (id >> 8).u8())
    end
    let t = (tail + 1) and 0xFFFF
    _Hoof.store32(r + 52, t)
    // The entry before the tail that shows it (bid 0's word holds it).
    _Hoof.fence()
    _Hoof.store32(ring + 12, _Hoof.load32(r + 48) or (t << 16))
    _Hoof.store32(r + 28, _Hoof.load32(r + 28) + 1)
    if (_Hoof.load32(r + 24) and 1) == 0 then
      _Sched.io_lock()
      _arm(r)
      _submit()
      _Sched.io_unlock()
    end

  fun _arm(r: USize) =>
    """A multishot receive into the socket's buffer ring (lock held)."""
    let sqe = _Asio.sqe()
    _Hoof.store8(sqe, 27)                                 // IORING_OP_RECV
    _Hoof.store8(sqe + 1, 32)                             // IOSQE_BUFFER_SELECT
    _Hoof.store8(sqe + 2, 2)                              // IORING_RECV_MULTISHOT
    _Hoof.store32(sqe + 4, _Hoof.load64(r + 8).u32())
    _Hoof.store64(sqe + 32, r + 5)
    let fd = _Hoof.load64(r + 8)
    _Hoof.store8(sqe + 40, fd.u8())                       // buf_group
    _Hoof.store8(sqe + 41, (fd >> 8).u8())
    _Hoof.store32(r + 24, _Hoof.load32(r + 24) or 1)

  fun _submit() =>
    """What's queued, to the kernel now (lock held)."""
    let st = _Hoof.state()
    let n = _Hoof.load32(st + 228).usize()
    if n == 0 then return end
    let got = _Os.uring_enter(_ring_fd(), n, 0, 0)
    if not _Os.failed(got) then
      _Hoof.store32(st + 228, _Hoof.load32(st + 228) - got.u32())
    end

  // ---- Sending ----

  fun send(ev: USize, iov: USize, n: USize): U8 =>
    let r = of(ev)
    if r == 0 then return 2 end
    let f = _Hoof.load32(r + 24)
    if (f and 4) != 0 then return 2 end
    if (f and 2) != 0 then return 1 end
    if (n == 0) or (n > 64) then return 2 end
    var total: USize = 0
    var i: USize = 0
    while i < n do
      let a = iov + (i * 16)
      _Hoof.store64(r + 256 + (i * 16), _Hoof.load64(a))
      _Hoof.store64(r + 264 + (i * 16), _Hoof.load64(a + 8))
      total = total + _Hoof.load64(a + 8)
      i = i + 1
    end
    _Hoof.store64(r + 128, total)
    _Hoof.store64(r + 136, 0)
    _Hoof.store32(r + 144, 0)
    _Hoof.store32(r + 148, 0)
    _Hoof.store32(r + 24, f or 2)
    _Sched.io_lock()
    _send_from(r, n, 0)
    _submit()
    _Sched.io_unlock()
    0

  fun _send_from(r: USize, n: USize, first: USize) =>
    """A SENDMSG of iovecs first to n (lock held)."""
    let m = r + 56
    var i: USize = 0
    while i < 56 do
      _Hoof.store8(m + i, 0)
      i = i + 1
    end
    _Hoof.store64(m + 16, r + 256 + (first * 16))         // msg_iov
    _Hoof.store64(m + 24, n - first)                      // msg_iovlen
    _Hoof.store32(r + 152, n.u32())                       // the count
    let left = _Hoof.load64(r + 128) - _Hoof.load64(r + 136)
    let zc = left >= 16384
    let sqe = _Asio.sqe()
    _Hoof.store8(sqe, if zc then 48 else 9 end)           // SENDMSG(_ZC)
    _Hoof.store32(sqe + 4, _Hoof.load64(r + 8).u32())
    _Hoof.store64(sqe + 16, m)
    _Hoof.store32(sqe + 24, 1)
    _Hoof.store32(sqe + 28, 0x4100)                       // MSG_NOSIGNAL|MSG_WAITALL
    _Hoof.store64(sqe + 32, r + 6)

  fun _sent(r: USize, res: I32, cflags: U32) =>
    let ev = _Hoof.load64(r)
    if (cflags and 8) != 0 then                           // IORING_CQE_F_NOTIF
      _Hoof.store32(r + 144, _Hoof.load32(r + 144) - 1)
    else
      // A zero-copy send's result: F_MORE says the kernel still holds
      // the buffers, and a notification will say when it lets go.
      if (cflags and 2) != 0 then _Hoof.store32(r + 144, _Hoof.load32(r + 144) + 1) end
      if res < 0 then
        _Hoof.store32(r + 148, (-res).u32())
      else
        let done = _Hoof.load64(r + 136) + res.usize()
        _Hoof.store64(r + 136, done)
        if (res > 0) and (done < _Hoof.load64(r + 128)) then
          // Short: the rest, from where it stopped.
          _advance(r, res.usize())
          _submit()
          return
        end
      end
    end
    if ((_Hoof.load32(r + 24) and 2) != 0) and (_Hoof.load32(r + 144) == 0)
      and _finished_send(r)
    then
      _Hoof.store32(r + 24, _Hoof.load32(r + 24) and (not U32(2)))
      let failed = _Hoof.load32(r + 148) != 0
      _Asio.notify(ev, if failed then 128 or 64 else 128 end,
        if failed then _Hoof.load32(r + 148) else _Hoof.load64(r + 136).u32() end)
    end
    _maybe_done(r)

  fun _finished_send(r: USize): Bool =>
    (_Hoof.load32(r + 148) != 0) or (_Hoof.load64(r + 136) >= _Hoof.load64(r + 128))

  fun _advance(r: USize, by: USize) =>
    """Drop `by` bytes from the front of the iovecs, and send the rest."""
    let n = _Hoof.load32(r + 152).usize()
    var first: USize = (_Hoof.load64(r + 56 + 16) - (r + 256)) / 16
    var left = by
    while (first < n) and (left >= _Hoof.load64(r + 264 + (first * 16))) do
      left = left - _Hoof.load64(r + 264 + (first * 16))
      first = first + 1
    end
    if first < n then
      let a = r + 256 + (first * 16)
      _Hoof.store64(a, _Hoof.load64(a) + left)
      _Hoof.store64(a + 8, _Hoof.load64(a + 8) - left)
    end
    _send_from(r, n, first)

  // ---- Completions ----

  fun completed(ud: USize, res: I32, cflags: U32) =>
    """A completion of one of this layer's operations (lock held)."""
    let r = ud and (not USize(15))
    match ud and 15
    | 5 => _received(r, res, cflags)
    | 6 => _sent(r, res, cflags)
    else None                                             // a cancel's own
    end

  fun _received(r: USize, res: I32, cflags: U32) =>
    let ev = _Hoof.load64(r)
    let closing = (_Hoof.load32(r + 24) and 4) != 0
    if (cflags and 1) != 0 then                           // F_BUFFER
      _Hoof.store32(r + 32, _Hoof.load32(r + 32) + 1)
      if (res > 0) and not closing then
        _Asio.notify(ev, 32, ((cflags >> 16) << 20) or res.u32())
      end
    end
    if (cflags and 2) == 0 then                           // no F_MORE: it ended
      _Hoof.store32(r + 24, _Hoof.load32(r + 24) and (not U32(1)))
      if closing then
        _maybe_done(r)
      elseif res == 0 then
        _Asio.notify(ev, 64, 0)
      elseif res == -105 then                             // ENOBUFS: no blocks
        if _Hoof.load32(r + 28) != _Hoof.load32(r + 32) then
          _arm(r)
          _submit()
        end
      elseif res < 0 then
        _Asio.notify(ev, 64, 1)
      else
        _arm(r)
        _submit()
      end
    end

  // ---- Closing ----

  fun close(ev: USize): Bool =>
    """
    Unsubscribing: stop the kernel using the blocks and buffers.  True if
    it's done already (the event layer says it's disposable now), false
    if that waits for the kernel (lock held).
    """
    let r = of(ev)
    if r == 0 then return true end
    let f = _Hoof.load32(r + 24)
    _Hoof.store32(r + 24, f or 4)
    if (f and 1) != 0 then
      let sqe = _Asio.sqe()
      _Hoof.store8(sqe, 14)                               // ASYNC_CANCEL
      _Hoof.store64(sqe + 8, r + 5)                       // addr: its user data
      _Hoof.store64(sqe + 32, r + 7)
      _submit()
    end
    _done_now(r)

  fun _maybe_done(r: USize) =>
    if ((_Hoof.load32(r + 24) and 4) != 0) and _done_now(r) then
      _Asio.notify(_Hoof.load64(r), 0, 0)
    end

  fun _done_now(r: USize): Bool =>
    let f = _Hoof.load32(r + 24)
    if (f and 8) != 0 then return false end               // told already
    if ((f and 3) != 0) or (_Hoof.load32(r + 144) != 0) then return false end
    _Hoof.store32(r + 24, f or 8)
    // The buffer ring, unregistered and unmapped.
    let reg = _Rt.alloc(64)
    let fd = _Hoof.load64(r + 8)
    _Hoof.store8(reg + 12, fd.u8())
    _Hoof.store8(reg + 13, (fd >> 8).u8())
    _Os.uring_register(_ring_fd(), 23, reg, 1)            // UNREGISTER_PBUF_RING
    _Rt.free(reg)
    _Os.munmap(_Hoof.load64(r + 40), 4096)
    true
