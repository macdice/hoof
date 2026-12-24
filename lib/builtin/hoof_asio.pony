"""
hoof's runtime: the event layer (ponyc calls it ASIO).  Actors ask it to
watch a file descriptor; it tells them, with an `_event_notify`
message, when something happened.  It works in one of two modes, chosen
when the program starts, from `HOOF_ASIO` in the environment:

- readiness (the default, and ponyc's way): the kernel says when a
  descriptor can be read, then the actor reads it.  epoll on Linux,
  kqueue on FreeBSD.
- completion: the actor hands the runtime a buffer, the kernel reads
  into it, and the runtime says when it's done and how much came.
  io_uring on Linux; aio(4) with completions delivered through kqueue
  (SIGEV_KEVENT) on FreeBSD.  Readiness still works in this mode: on
  Linux the epoll descriptor is itself watched through io_uring.
- auto: completion if the kernel allows it, else readiness.

Timers and signals are events too, as in ponyc: a timer fires once,
`nsec` after it is set (`pony_asio_event_setnsec` sets it again); a
signal event counts the signals since it last fired.  On Linux they
are a timerfd, and an eventfd the signal's handler writes to, watched
by epoll; on FreeBSD, kqueue's
EVFILT_TIMER and EVFILT_SIGNAL (with the signal ignored, which kqueue
still sees).

`HOOF_ASIO=completion` falls back to readiness, too, when the kernel
says no (io_uring can be turned off, or forbidden in a container).  On
FreeBSD, aio is used only for sockets (which it handles natively; other
kinds go through its daemons' kernel threads): for anything else
`pony_asio_read` returns false without trying, and the caller reads the
ordinary way.

The scheduler calls `wait` when no actor has work: it blocks in the
kernel until an event comes, or returns false if no event can come.

Its state, in the runtime's block (see hoof_rt.pony):
    48  mode: 0 readiness, 1 completion    52  set up yet?
   128  events that keep the program alive
   136  epoll or kqueue descriptor          144  io_uring descriptor
   152  io_uring: SQ head, tail, mask, array, SQEs (to 192)
   192  io_uring: CQ head, tail, mask, CQEs (to 224)
   224  epoll descriptor being watched by io_uring?
   240  managed sockets by descriptor (hoof_sockio.pony)
   248  sends in flight
   228  io_uring: entries queued but not submitted
   232  the environment (envp)
   256  io_uring_setup's parameters (120 bytes)
  1024  fstat's buffer (256 bytes)
  1536  events from epoll_wait or kevent (2048 bytes)
  3584  a kevent to submit (64 bytes)      3648  an epoll_event
  3664  a pollfd                           3680  an itimerspec
  3952  a worker in epoll_wait or kevent without the lock?
  3960  events to tell they're disposable when its batch is done
  3712  a sigset                           3744  a struct sigaction
An event (128 bytes):
     0  owner actor         8  message id (u32)   12  flags (u32)
    16  file descriptor    24  subscribed?        28  noisy?
    32  nsec, or the signal number     40  FreeBSD: aio safe? (1 yes, 2 no)
    44  readable? (u8)                 45  writeable? (u8)
    48  file offset (FreeBSD aio)                 56  its aiocb
    80  the next event told it's disposable after a wait's batch
"""

use @sigaction[I32](sig: I32, act: USize, old: USize)
use @fstat[I32](fd: I32, buf: USize)

primitive _AsioFlags
  fun read(): U32 => 1
  fun write(): U32 => 2
  fun timer(): U32 => 4
  fun signal(): U32 => 8
  fun complete(): U32 => 16

primitive _Asio
  // ---- Setup ----

  fun _failed(r: USize): Bool => _Os.failed(r)

  fun mode(): U32 =>
    setup()
    _Hoof.load32(_Hoof.state() + 48)

  fun setup() =>
    let st = _Hoof.state()
    if _Hoof.load32(st + 52) != 0 then return end
    _Hoof.store32(st + 52, 1)
    // Completion mode with one worker only: its submissions and waits
    // aren't made safe for threads yet.
    let want = if _Sched.many() then U32(0) else _wanted() end
    ifdef freebsd then
      _Hoof.store64(st + 136, _Os.kqueue())
      // Whether aio takes a file is only known when reading it.
      if want != 0 then _Hoof.store32(st + 48, 1) end
    else
      // epoll_create1(EPOLL_CLOEXEC)
      _Hoof.store64(st + 136, _Os.epoll_create1(0x80000))
      // An eventfd for waking the event loop, as libponyrt keeps one
      // (EFD_CLOEXEC | EFD_NONBLOCK).
      _Os.eventfd(0, 0x80800)
      if (want != 0) and _uring_setup() then _Hoof.store32(st + 48, 1) end
    end

  fun _wanted(): U32 =>
    """What HOOF_ASIO asks for: 0 readiness, 1 completion or auto."""
    var envp = _Hoof.load64(_Hoof.state() + 232)
    if envp == 0 then return 0 end
    while true do
      let s = _Hoof.load64(envp)
      if s == 0 then break end
      if _starts(s, "HOOF_ASIO=") then
        let v = s + 10
        if _starts(v, "completion") or _starts(v, "auto") then return 1 end
        return 0
      end
      envp = envp + 8
    end
    0

  fun _starts(s: USize, prefix: String): Bool =>
    let p = prefix.cpointer().usize()
    var i: USize = 0
    while i < prefix.size() do
      if _Hoof.load8(s + i) != _Hoof.load8(p + i) then return false end
      i = i + 1
    end
    true

  fun _mmap(len: USize, fd: USize, off: USize): USize => _Os.mmap_fd(len, fd, off)

  fun uring_setup(): Bool => _uring_setup()

  fun _uring_setup(): Bool =>
    let st = _Hoof.state()
    let p = st + 256
    var i: USize = 0
    while i < 120 do
      _Hoof.store8(p + i, 0)
      i = i + 1
    end
    let fd = _Os.uring_setup(256, p)
    if _failed(fd) then return false end
    let sq_entries = _Hoof.load32(p).usize()
    let cq_entries = _Hoof.load32(p + 4).usize()
    let features = _Hoof.load32(p + 20)
    let sq_size = _Hoof.load32(p + 40 + 24).usize() + (sq_entries * 4)
    let cq_size = _Hoof.load32(p + 80 + 20).usize() + (cq_entries * 16)
    var sq: USize = 0
    var cq: USize = 0
    if (features and 1) != 0 then           // IORING_FEAT_SINGLE_MMAP
      sq = _mmap(if sq_size > cq_size then sq_size else cq_size end, fd, 0)
      cq = sq
    else
      sq = _mmap(sq_size, fd, 0)
      cq = _mmap(cq_size, fd, 0x8000000)
    end
    let sqes = _mmap(sq_entries * 64, fd, 0x10000000)
    if _failed(sq) or _failed(cq) or _failed(sqes) then return false end
    _Hoof.store64(st + 144, fd)
    _Hoof.store64(st + 152, sq + _Hoof.load32(p + 40).usize())
    _Hoof.store64(st + 160, sq + _Hoof.load32(p + 44).usize())
    _Hoof.store64(st + 168, _Hoof.load32(sq + _Hoof.load32(p + 48).usize()).usize())
    _Hoof.store64(st + 176, sq + _Hoof.load32(p + 64).usize())
    _Hoof.store64(st + 184, sqes)
    _Hoof.store64(st + 192, cq + _Hoof.load32(p + 80).usize())
    _Hoof.store64(st + 200, cq + _Hoof.load32(p + 84).usize())
    _Hoof.store64(st + 208, _Hoof.load32(cq + _Hoof.load32(p + 88).usize()).usize())
    _Hoof.store64(st + 216, cq + _Hoof.load32(p + 100).usize())
    true

  // ---- Events ----

  fun create(owner: USize, fd: USize, flags: U32, nsec: U64, noisy: Bool)
    : USize
  =>
    setup()
    let id = _Hoof.load32(_Hoof.load64(owner) + 96)
    if id == U32.max_value() then return 0 end      // no _event_notify
    // An actor being destroyed can't have an event: nothing could reach it.
    if _Hoof.load64(owner + 312) != 0 then return 0 end
    // The event holds a reference to its owner (as libponyrt's, which
    // traces the owner as sent), so the owner isn't collected while it
    // can get notifications.
    _Hoof.store64(owner + 224, _Hoof.load64(owner + 224) + 1)
    // Every event, noisy or not: while one is subscribed and work goes
    // on, a waiting worker watches for it.
    _Hoof.add64(_Hoof.state() + 3920, 1)
    let ev = _Rt.alloc(128)
    _Hoof.store64(ev, owner)
    _Hoof.store32(ev + 8, id)
    _Hoof.store32(ev + 12, flags)
    _Hoof.store64(ev + 16, fd)
    _Hoof.store32(ev + 24, 1)
    if noisy then
      _Hoof.store32(ev + 28, 1)
      _live(1)
    end
    _Hoof.store64(ev + 32, nsec.usize())
    _Hoof.store64(ev + 120, ev xor _magic())
    if (flags and (_AsioFlags.read() or _AsioFlags.write())) != 0 then
      // In completion mode, a stream socket's reads and writes are done
      // by completion underneath (hoof_sockio.pony).
      if (mode() == 1) and _SockIO.eligible(fd) then _SockIO.attach(ev) end
      _subscribe(ev)
    elseif (flags and _AsioFlags.timer()) != 0 then _timer_start(ev)
    elseif (flags and _AsioFlags.signal()) != 0 then _signal_start(ev)
    end
    ev

  // ---- Timers and signals ----

  fun _timer_start(ev: USize) =>
    ifdef freebsd then
      _timer_set(ev, _Hoof.load64(ev + 32))
    else
      // timerfd_create(CLOCK_MONOTONIC, TFD_NONBLOCK | TFD_CLOEXEC)
      let fd = _Os.timerfd_create(1, 0x80800)
      _Hoof.store64(ev + 16, fd)
      _timer_set(ev, _Hoof.load64(ev + 32))
      _epoll_add(ev, fd)
    end

  fun _timer_set(ev: USize, nsec: USize) =>
    """Fire once, nsec from now (0: never, as in ponyc)."""
    _Hoof.store64(ev + 32, nsec)
    let st = _Hoof.state()
    ifdef freebsd then
      let k = st + 3584
      if nsec == 0 then
        _kevent(k, ev, -7, 2, ev)                          // EV_DELETE
      else
        _kevent(k, ev, -7, 0x11, ev)                       // EV_ADD|EV_ONESHOT
        _Hoof.store32(k + 12, 8)                           // NOTE_NSECONDS
        _Hoof.store64(k + 16, nsec)
      end
      _Os.kevent(_Hoof.load64(st + 136), k, 1, 0, 0, 0)
    else
      let ts = st + 3680          // itimerspec: no interval, then the value
      _Hoof.store64(ts, 0)
      _Hoof.store64(ts + 8, 0)
      _Hoof.store64(ts + 16, nsec / 1_000_000_000)
      _Hoof.store64(ts + 24, nsec % 1_000_000_000)
      _Os.timerfd_settime(_Hoof.load64(ev + 16), 0, ts, 0)
    end

  fun setnsec(ev: USize, nsec: U64) =>
    if (ev == 0) or (_Hoof.load32(ev + 24) == 0) then return end
    if (_Hoof.load32(ev + 12) and _AsioFlags.timer()) != 0 then
      _timer_set(ev, nsec.usize())
    end

  fun _signal_start(ev: USize) =>
    let sig = _Hoof.load64(ev + 32)
    let st = _Hoof.state()
    ifdef freebsd then
      _sigaction(sig, 1)                                   // SIG_IGN
      let k = st + 3584
      _kevent(k, sig, -6, 0x21, ev)                        // EV_ADD|EV_CLEAR
      _Os.kevent(_Hoof.load64(st + 136), k, 1, 0, 0, 0)
    else
      // A handler (the runtime's hoof_signal_handler) that writes to an
      // eventfd, whatever thread takes the signal.  Signals 1 to 63; the
      // eventfds at 512.
      let fd = _Os.eventfd(0, 0x80800)
      _Hoof.store64(ev + 16, fd)
      _Hoof.store64(st + 512 + (sig * 8), fd)
      _Hoof.store64(st + 392, 1)
      _handler(sig, _Hoof.signal_entry())
      _epoll_add(ev, fd)
    end

  fun reset_signals() =>
    """Every signal with the runtime's handler back to SIG_DFL."""
    ifdef freebsd then return end
    let st = _Hoof.state()
    var sig: USize = 1
    while sig < 64 do
      if _Hoof.load64(st + 512 + (sig * 8)) != 0 then
        _handler(sig, 0)
        _Hoof.store64(st + 512 + (sig * 8), 0)
      end
      sig = sig + 1
    end

  fun _handler(sig: USize, handler: USize) =>
    """Linux: the signal's handler, by sigaction."""
    let sa = _Hoof.state() + 3744    // glibc's struct sigaction: 152 bytes
    var i: USize = 0
    while i < 152 do
      _Hoof.store8(sa + i, 0)
      i = i + 1
    end
    _Hoof.store64(sa, handler)
    _Hoof.store32(sa + 136, 0x10000000)                   // SA_RESTART
    @sigaction(sig.i32(), sa, 0)

  fun signalled(sig: USize) =>
    """The handler's work: count the signal on its eventfd."""
    let st = _Hoof.state()
    if sig >= 64 then return end
    let fd = _Hoof.load64(st + 512 + (sig * 8))
    if fd != 0 then _Os.write(fd, st + 392, 8) end

  fun _sigaction(sig: USize, handler: USize) =>
    """FreeBSD: set the signal's handler to SIG_DFL (0) or SIG_IGN (1)."""
    let sa = _Hoof.state() + 3744
    var i: USize = 0
    while i < 32 do
      _Hoof.store8(sa + i, 0)
      i = i + 1
    end
    _Hoof.store64(sa, handler)
    @sigaction(sig.i32(), sa, 0)

  fun _stop(ev: USize) =>
    """Stop the kernel watching for a timer or signal."""
    let flags = _Hoof.load32(ev + 12)
    let st = _Hoof.state()
    ifdef freebsd then
      if (flags and _AsioFlags.timer()) != 0 then _timer_set(ev, 0)
      else
        let sig = _Hoof.load64(ev + 32)
        let k = st + 3584
        _kevent(k, sig, -6, 2, 0)                          // EV_DELETE
        _Os.kevent(_Hoof.load64(st + 136), k, 1, 0, 0, 0)
        _sigaction(sig, 0)
      end
    else
      let fd = _Hoof.load64(ev + 16)
      _Os.epoll_ctl(_Hoof.load64(st + 136), 2, fd, st + 3648)
      _Os.close(fd)
      if (flags and _AsioFlags.signal()) != 0 then
        let sig = _Hoof.load64(ev + 32)
        _Hoof.store64(st + 512 + (sig * 8), 0)
        _handler(sig, 0)                                   // SIG_DFL
      end
    end

  fun raise(sig: USize): I32 =>
    """Send a signal to this process."""
    if _failed(_Os.kill(_Os.getpid().usize(), sig)) then -1 else 0 end

  fun _live(delta: I64) =>
    // Atomically: actors on any worker subscribe and unsubscribe.
    _Hoof.add64(_Hoof.state() + 128, delta.usize())

  fun _oneshot(ev: USize): Bool => (_Hoof.load32(ev + 12) and 0x100) != 0

  fun _subscribe(ev: USize) =>
    """
    Ask the kernel to say when the event's descriptor can be read or
    written, as its flags ask.  As in libponyrt: one-shot events must be
    resubscribed after each notification; others are edge-triggered.
    """
    let st = _Hoof.state()
    let fd = _Hoof.load64(ev + 16)
    let flags = _Hoof.load32(ev + 12)
    // A managed socket's reads come from completions, not the kernel's
    // readiness.
    let rd = ((flags and _AsioFlags.read()) != 0) and (_SockIO.managed(ev) == 0)
      and (_Cio.of(ev) == 0)
    let wr = (flags and _AsioFlags.write()) != 0
    var r: USize = 0
    ifdef freebsd then
      // EV_ADD with EV_ONESHOT or EV_CLEAR
      let kf: U16 = if _oneshot(ev) then 0x11 else 0x21 end
      let k = st + 3584
      if rd then
        _kevent(k, fd, -1, kf, ev)                         // EVFILT_READ
        r = _Os.kevent(_Hoof.load64(st + 136), k, 1, 0, 0, 0)
      end
      if wr then
        _kevent(k, fd, -2, kf, ev)                         // EVFILT_WRITE
        _Os.kevent(_Hoof.load64(st + 136), k, 1, 0, 0, 0)
      end
    else
      var mask: U32 = 0x2000                               // EPOLLRDHUP
      if rd then mask = mask or 1 end                      // EPOLLIN
      if wr then mask = mask or 4 end                      // EPOLLOUT
      mask = mask or (if _oneshot(ev) then 0x40000000 else 0x80000000 end)
      r = _epoll_ctl(ev, fd, mask)
    end
    // A descriptor the kernel won't watch (a regular file, /dev/null)
    // is always readable.
    if _failed(r) and rd then _notify(ev, _AsioFlags.read(), 0) end

  fun _epoll_ctl(ev: USize, fd: USize, mask: U32): USize =>
    """Add the descriptor to epoll, or change it if it's there."""
    let st = _Hoof.state()
    let e = st + 3648
    _Hoof.store32(e, mask)
    _Hoof.store64(e + _Os.epoll_data(), ev)
    var r = _Os.epoll_ctl(_Hoof.load64(st + 136), 1, fd, e)
    if _failed(r) and (r == (USize.max_value() - 16)) then   // EEXIST
      r = _Os.epoll_ctl(_Hoof.load64(st + 136), 3, fd, e)
    end
    r

  fun _epoll_add(ev: USize, fd: USize): USize =>
    """For timers and signals: readable, edge-triggered."""
    _epoll_ctl(ev, fd, 0x80002001)

  // libponyrt's accessors.
  fun fd(ev: USize): I32 => if ev == 0 then -1 else _Hoof.load64(ev + 16).i32() end
  fun get_disposable(ev: USize): Bool =>
    (ev != 0) and (_Hoof.load32(ev + 12) == 0)
  fun set_readable(ev: USize, v: Bool) =>
    if ev != 0 then _Hoof.store8(ev + 44, if v then 1 else 0 end) end
  fun set_writeable(ev: USize, v: Bool) =>
    if ev != 0 then _Hoof.store8(ev + 45, if v then 1 else 0 end) end
  fun get_readable(ev: USize): Bool => (ev != 0) and (_Hoof.load8(ev + 44) != 0)
  fun get_writeable(ev: USize): Bool => (ev != 0) and (_Hoof.load8(ev + 45) != 0)

  fun resubscribe_write(ev: USize) =>
    if (ev == 0) or (_Hoof.load32(ev + 24) == 0) then return end
    _resubscribe(ev, false, true)

  fun _kevent(k: USize, ident: USize, filter: I16, flags: U16, udata: USize) =>
    var i: USize = 0
    while i < 64 do
      _Hoof.store8(k + i, 0)
      i = i + 1
    end
    _Hoof.store64(k, ident)
    _Hoof.store8(k + 8, filter.u8())
    _Hoof.store8(k + 9, (filter.u16() >> 8).u8())
    _Hoof.store8(k + 10, flags.u8())
    _Hoof.store8(k + 11, (flags >> 8).u8())
    _Hoof.store64(k + 24, udata)

  fun resubscribe_read(ev: USize) =>
    if (ev == 0) or (_Hoof.load32(ev + 24) == 0) then return end
    if not _oneshot(ev) then
      // hoof's use (Stdin falling back from completion): start watching
      // for reads.
      _Hoof.store32(ev + 12, _Hoof.load32(ev + 12) or _AsioFlags.read())
      _subscribe(ev)
    else
      _resubscribe(ev, true, false)
    end

  fun _resubscribe(ev: USize, rd_asked: Bool, wr_asked: Bool) =>
    """
    Re-arm a one-shot event, as libponyrt does: on Linux both directions
    that aren't currently readable/writeable; on FreeBSD the one asked.
    """
    _rearm(ev, rd_asked, wr_asked)

  fun _rearm(ev: USize, rd_asked: Bool, wr_asked: Bool) =>
    let st = _Hoof.state()
    let flags = _Hoof.load32(ev + 12)
    var rd = ((flags and _AsioFlags.read()) != 0) and not get_readable(ev)
    var wr = ((flags and _AsioFlags.write()) != 0) and not get_writeable(ev)
    if _Cio.of(ev) != 0 then rd = false end
    let s = _SockIO.managed(ev)
    if s != 0 then
      // Completions say when it can be read, and written once connected;
      // until then the kernel says when it's writable (connected).
      _SockIO.resubscribe(s, ev)
      rd = false
      if _SockIO.connected(s) then wr = false end
    end
    let fd' = _Hoof.load64(ev + 16)
    ifdef freebsd then
      let kf: U16 = if _oneshot(ev) then 0x11 else 0x21 end
      let k = st + 3584
      if rd_asked and rd then
        _kevent(k, fd', -1, kf, ev)
        _Os.kevent(_Hoof.load64(st + 136), k, 1, 0, 0, 0)
      elseif wr_asked and wr then
        _kevent(k, fd', -2, kf, ev)
        _Os.kevent(_Hoof.load64(st + 136), k, 1, 0, 0, 0)
      end
    else
      var mask: U32 = 0x40000000                           // EPOLLONESHOT
      if wr then mask = mask or 4 end
      if rd then mask = mask or 0x2001 end
      if rd or wr then
        let e = st + 3648
        _Hoof.store32(e, mask)
        _Hoof.store64(e + _Os.epoll_data(), ev)
        _Os.epoll_ctl(_Hoof.load64(st + 136), 3, fd', e)  // MOD
      end
    end

  fun unsubscribe(ev: USize) =>
    if (ev == 0) or (_Hoof.load32(ev + 24) == 0) then return end
    _Hoof.store32(ev + 24, 0)
    if _Hoof.load32(ev + 28) != 0 then _live(-1) end
    let st = _Hoof.state()
    if (_Hoof.load32(ev + 12) and (_AsioFlags.timer() or _AsioFlags.signal()))
      != 0
    then
      _stop(ev)
    elseif (_Hoof.load32(ev + 12) and (_AsioFlags.read() or _AsioFlags.write()))
      != 0
    then
      ifdef freebsd then
        let k = st + 3584
        _kevent(k, _Hoof.load64(ev + 16), -1, 2, 0)        // EV_DELETE
        _Os.kevent(_Hoof.load64(st + 136), k, 1, 0, 0, 0)
        _kevent(k, _Hoof.load64(ev + 16), -2, 2, 0)
        _Os.kevent(_Hoof.load64(st + 136), k, 1, 0, 0, 0)
      else
        _Os.epoll_ctl(_Hoof.load64(st + 136), 2, _Hoof.load64(ev + 16), st + 3648)
      end
    end
    // As in ponyc: the event is disposable, and the owner is told it may
    // destroy it; a completion socket's once the kernel lets go of its
    // blocks and buffers.
    _Hoof.store32(ev + 12, 0)
    if (_Cio.of(ev) != 0) and not _Cio.close(ev) then return end
    disposable(ev)

  fun disposable(ev: USize) =>
    """
    Tell the owner it may destroy the event: now, unless a worker is in
    epoll_wait or kevent without the lock, whose batch could still hold
    the event (libponyrt's asio thread tells it after its batch); then
    once that batch is done (lock held).
    """
    let st = _Hoof.state()
    if _Hoof.load32(st + 3952) != 0 then
      _Hoof.store64(ev + 80, _Hoof.load64(st + 3960))
      _Hoof.store64(st + 3960, ev)
    else
      _notify(ev, 0, 0)
    end

  fun _waiting(on: Bool) =>
    """A wait without the lock begins, or its batch is done (lock held)."""
    let st = _Hoof.state()
    _Hoof.store32(st + 3952, if on then 1 else 0 end)
    if not on then
      var ev = _Hoof.load64(st + 3960)
      _Hoof.store64(st + 3960, 0)
      while ev != 0 do
        let next = _Hoof.load64(ev + 80)
        _notify(ev, 0, 0)
        ev = next
      end
    end

  fun _magic(): USize => 0x484F4F465F455654   // HOOF_EVT

  fun owned(ev: USize): Bool =>
    """
    An event the running actor owns (as ponyc 0.78 checks): anything
    else, a forged pointer or another actor's event, is left alone.
    """
    if ev == 0 then return false end
    if _Hoof.load64(ev + 120) != (ev xor _magic()) then return false end
    let c = _Sched.ctx()
    if c == 0 then return true end
    let cur = _Hoof.load64(c + 8)
    (cur == 0) or (cur == _Hoof.load64(ev))

  fun destroy(ev: USize) =>
    if (ev != 0) and (_Hoof.load32(ev + 12) != U32.max_value()) then
      _Hoof.store32(ev + 12, U32.max_value())
      // The owner's reference goes back (libponyrt traces it as received).
      let owner = _Hoof.load64(ev)
      _Hoof.store64(owner + 224, _Hoof.load64(owner + 224) - 1)
      _Hoof.add64(_Hoof.state() + 3920, USize.max_value())
    end

  fun _notify(ev: USize, flags: U32, arg: U32) =>
    """Send `_event_notify(ev, flags, arg)` to the event's owner."""
    let msg = _Rt.pony_alloc_msg(0, _Hoof.load32(ev + 8))
    _Hoof.store64(msg + 16, ev)
    _Hoof.store32(msg + 24, flags)
    _Hoof.store32(msg + 28, arg)
    _Rt.pony_sendv(0, _Hoof.load64(ev), msg, msg, true)

  // ---- Completion ----

  fun read(ev: USize, buf: USize, len: USize): Bool =>
    """
    Start reading into `buf`; the owner is told `complete` with the
    byte count (0 at the end or on an error).  False if this can't be
    done this way.
    """
    if (ev == 0) or (mode() != 1) or (_Hoof.load32(ev + 24) == 0) then
      return false
    end
    ifdef freebsd then
      if not _aio_safe(ev) then return false end
      var cb = _Hoof.load64(ev + 56)
      if cb == 0 then
        cb = _Rt.alloc(160)
        _Hoof.store64(ev + 56, cb)
      end
      _Hoof.store32(cb, _Hoof.load64(ev + 16).u32())       // aio_fildes
      _Hoof.store64(cb + 8, _Hoof.load64(ev + 48))         // aio_offset
      _Hoof.store64(cb + 16, buf)                          // aio_buf
      _Hoof.store64(cb + 24, len)                          // aio_nbytes
      _Hoof.store32(cb + 80, 3)                            // SIGEV_KEVENT
      _Hoof.store32(cb + 84, _Hoof.load64(_Hoof.state() + 136).u32())
      _Hoof.store64(cb + 88, ev)                           // sigev_value
      not _failed(_Os.aio_read(cb))
    else
      let sqe = _sqe()
      _Hoof.store8(sqe, 22)                                // IORING_OP_READ
      _Hoof.store32(sqe + 4, _Hoof.load64(ev + 16).u32())
      _Hoof.store64(sqe + 8, USize.max_value())            // current position
      _Hoof.store64(sqe + 16, buf)
      _Hoof.store32(sqe + 24, len.u32())
      _Hoof.store64(sqe + 32, ev)
      true      // submitted with the next wait, in the same system call
    end

  fun _aio_safe(ev: USize): Bool =>
    """
    FreeBSD: whether aio should read this descriptor.  Only sockets, which
    FreeBSD's aio handles natively.  Everything else goes through the aio
    daemons' kernel threads: pipes, FIFOs and terminals are "unsafe"
    (refused unless vfs.aio.enable_unsafe=1, and then each waiting read
    holds a thread), and regular files tie up a thread per read too.
    Those are read the ordinary way.  Decided once per event, from fstat.
    """
    var kind = _Hoof.load32(ev + 40)
    if kind == 0 then
      let buf = _Hoof.state() + 1024
      let fmt = _mode(_Hoof.load64(ev + 16)) and 0xF000
      kind = if fmt == 0xC000 then 1 else 2 end
      _Hoof.store32(ev + 40, kind)
    end
    kind == 1

  fun sqe(): USize => _sqe()

  fun notify(ev: USize, flags: U32, arg: U32) => _notify(ev, flags, arg)

  fun epoll_level(ev: USize, fd: USize) =>
    """Watch a descriptor for reading, level-triggered (the io_uring's)."""
    _epoll_ctl(ev, fd, 1)

  fun resubscribe_write_only(ev: USize) =>
    """A socket whose reads are completions now: epoll for writes only."""
    if (_Hoof.load32(ev + 12) and _AsioFlags.write()) == 0 then
      _Os.epoll_ctl(_Hoof.load64(_Hoof.state() + 136), 2, _Hoof.load64(ev + 16),
        _Hoof.state() + 3648)
    else
      _subscribe(ev)
    end

  fun _sqe(): USize =>
    """The next submission queue entry, cleared and queued."""
    let st = _Hoof.state()
    let tail_p = _Hoof.load64(st + 160)
    let tail = _Hoof.load32(tail_p).usize()
    let idx = tail and _Hoof.load64(st + 168)
    let sqe = _Hoof.load64(st + 184) + (idx * 64)
    var i: USize = 0
    while i < 64 do
      _Hoof.store8(sqe + i, 0)
      i = i + 1
    end
    _Hoof.store32(_Hoof.load64(st + 176) + (idx * 4), idx.u32())
    _Hoof.store32(tail_p, (tail + 1).u32())
    _Hoof.store32(st + 228, _Hoof.load32(st + 228) + 1)
    sqe

  // ---- Waiting ----

  fun live(): Bool =>
    """Can an event still come: live events, or sends still flushing?"""
    let st = _Hoof.state()
    (_Hoof.load64(st + 128) != 0) or (_Hoof.load64(st + 248) != 0)

  fun watched(): Bool =>
    """Events subscribed that don't keep the program alive (and with
    more than one worker, so that a wait gives up in time)."""
    (_Hoof.load64(_Hoof.state() + 3920) != 0) and _Sched.many()

  fun wait(): Bool =>
    """
    Block until the kernel reports something, and send the messages.
    False if nothing could come: no event keeps the program alive.  The
    I/O lock is held but around the blocking system call; with more than
    one worker, that call gives up after 100ms, so that the waiting
    worker sees the program become quiescent.
    """
    _Sched.io_lock()
    if not (live() or watched()) then
      _Sched.io_unlock()
      return false
    end
    let st = _Hoof.state()
    ifdef freebsd then
      _wait_kqueue(true)
    else
      if _Hoof.load32(st + 48) == 1 then _wait_uring(true)
      else _wait_epoll(if _Sched.many() then 100 else -1 end) end
    end
    _Sched.io_unlock()
    true

  fun any(): Bool =>
    """Events live, or subscribed."""
    live() or (_Hoof.load64(_Hoof.state() + 3920) != 0)

  fun poll() =>
    """
    Without blocking: what the kernel has to report, as messages.  For a
    busy worker, now and then, so that events aren't held up while every
    worker runs actors (libponyrt has a thread of its own for them).
    """
    _Sched.io_lock()
    let st = _Hoof.state()
    if live() or (_Hoof.load64(st + 3920) != 0) then
      ifdef freebsd then
        _wait_kqueue(false)
      else
        if _Hoof.load32(st + 48) == 1 then _wait_uring(false)
        else _wait_epoll(0) end
      end
    end
    _Sched.io_unlock()

  fun _wait_epoll(timeout: I64) =>
    let st = _Hoof.state()
    let buf = st + 1536
    if timeout != 0 then _waiting(true); _Sched.io_unlock() end
    let n = _Os.epoll_wait(_Hoof.load64(st + 136), buf, 64, timeout.i32())
    if timeout != 0 then _Sched.io_lock() end
    if not _failed(n) then _epoll_batch(st, buf, n) end
    if timeout != 0 then _waiting(false) end

  fun _epoll_batch(st: USize, buf: USize, n: USize) =>
    var i: USize = 0
    while i < n do
      let e = buf + (i * _Os.epoll_event_size())
      let ev = _Hoof.load64(e + _Os.epoll_data())
      if ev == _Cio.ring_event() then                     // the io_uring
        _reap()
        i = i + 1
        continue
      end
      // Readable, or closed, or failed: the read will tell which.
      if ((_Hoof.load32(e) and 0x201D) != 0) and (_Hoof.load32(ev + 24) != 0)
      then
        let flags = _Hoof.load32(ev + 12)
        let fd = _Hoof.load64(ev + 16)
        if (flags and _AsioFlags.timer()) != 0 then
          _Os.read(fd, st + 3680, 8)                       // expirations
          _notify(ev, _AsioFlags.timer(), 0)
        elseif (flags and _AsioFlags.signal()) != 0 then
          // The eventfd counts them.
          var count: U32 = 0
          if not _failed(_Os.read(fd, st + 1024, 8)) then
            count = _Hoof.load64(st + 1024).u32()
          end
          if count > 0 then _notify(ev, _AsioFlags.signal(), count) end
        else
          // Reads and writes, as libponyrt: a one-shot event is notified
          // again only once its owner has said it isn't readable or
          // writeable any more.
          let got = _Hoof.load32(e)
          var out: U32 = 0
          if ((flags and _AsioFlags.read()) != 0) and ((got and 0x2019) != 0)
            and (not _oneshot(ev) or not get_readable(ev))
          then
            set_readable(ev, true)
            out = out or _AsioFlags.read()
          end
          if ((flags and _AsioFlags.write()) != 0) and ((got and 4) != 0)
            and (not _oneshot(ev) or not get_writeable(ev))
          then
            set_writeable(ev, true)
            out = out or _AsioFlags.write()
          end
          if out != 0 then _notify(ev, out, 0) end
          // One registration watches both directions, and firing for one
          // disarms the other: still wanted and not yet seen, it is armed
          // again now (libponyrt leaves it unarmed until the owner asks,
          // and an owner told only "writeable" may never ask).
          if _oneshot(ev) then _rearm(ev, false, false) end
        end
      end
      i = i + 1
    end

  fun _wait_uring(block: Bool) =>
    let st = _Hoof.state()
    let fd = _Hoof.load64(st + 144)
    if _Hoof.load32(st + 224) == 0 then
      // Watch the epoll descriptor too, for readiness events.
      let sqe = _sqe()
      _Hoof.store8(sqe, 6)                                 // IORING_OP_POLL_ADD
      _Hoof.store32(sqe + 4, _Hoof.load64(st + 136).u32())
      _Hoof.store32(sqe + 28, 1)                           // POLLIN
      _Hoof.store32(st + 224, 1)
    end
    // Submit what's queued and wait for a completion, in one call.
    let r = _Os.uring_enter(fd, _Hoof.load32(st + 228).usize(),
      if block then 1 else 0 end, 1)
    if not _failed(r) then
      _Hoof.store32(st + 228, _Hoof.load32(st + 228) - r.u32())
    end
    let head_p = _Hoof.load64(st + 192)
    let tail = _Hoof.load32(_Hoof.load64(st + 200))
    var head = _Hoof.load32(head_p)
    while head != tail do
      let cqe = _Hoof.load64(st + 216)
        + ((head.usize() and _Hoof.load64(st + 208)) * 16)
      let ev = _Hoof.load64(cqe)
      let res = _Hoof.load32(cqe + 8).i32()
      if (ev and 15) >= 5 then
        _Cio.completed(ev, res, _Hoof.load32(cqe + 12))
      elseif ev == 0 then
        _Hoof.store32(st + 224, 0)
        _wait_epoll(0)
      elseif (ev and 15) != 0 then
        _SockIO.completed(ev, res.i64())                 // a socket's I/O
      elseif _Hoof.load32(ev + 24) != 0 then
        _notify(ev, _AsioFlags.complete(), if res < 0 then 0 else res.u32() end)
      end
      head = head + 1
    end
    _Hoof.store32(head_p, head)

  fun _reap() =>
    """The io_uring's completions, read without waiting (lock held)."""
    let st = _Hoof.state()
    let head_p = _Hoof.load64(st + 192)
    var tail = _Hoof.load32(_Hoof.load64(st + 200))
    var head = _Hoof.load32(head_p)
    while head != tail do
      let cqe = _Hoof.load64(st + 216)
        + ((head.usize() and _Hoof.load64(st + 208)) * 16)
      let ud = _Hoof.load64(cqe)
      let res = _Hoof.load32(cqe + 8).i32()
      let cf = _Hoof.load32(cqe + 12)
      head = head + 1
      _Hoof.store32(head_p, head)
      if (ud and 15) >= 5 then _Cio.completed(ud, res, cf) end
      if head == tail then tail = _Hoof.load32(_Hoof.load64(st + 200)) end
    end

  fun _wait_kqueue(block: Bool) =>
    let st = _Hoof.state()
    let buf = st + 1536
    // With more than one worker, a 100ms timeout (a timespec at 384); not
    // blocking, a zero one.
    var ts = USize(0)
    if (not block) or _Sched.many() then
      ts = st + 384
      _Hoof.store64(ts, 0)
      _Hoof.store64(ts + 8, if block then 100_000_000 else 0 end)
    end
    if block then _waiting(true); _Sched.io_unlock() end
    let n = _Os.kevent(_Hoof.load64(st + 136), 0, 0, buf, 32, ts)
    if block then _Sched.io_lock() end
    if _failed(n) then
      if block then _waiting(false) end
      return
    end
    var i: USize = 0
    while i < n do
      let k = buf + (i * 64)
      let ev = _Hoof.load64(k + 24)
      let filter = _Hoof.load8(k + 8).u16() or (_Hoof.load8(k + 9).u16() << 8)
      if (filter == 0xFFFD) and ((ev and 15) != 0) then    // a socket's aio
        let got = _Os.aio_return(_Hoof.load64(k))
        _SockIO.completed(ev, if _failed(got) then -1 else got.i64() end)
      elseif filter == 0xFFFD then                         // EVFILT_AIO
        var got = _Os.aio_return(_Hoof.load64(k))
        if _failed(got) then got = 0 end
        _Hoof.store64(ev + 48, _Hoof.load64(ev + 48) + got)
        if _Hoof.load32(ev + 24) != 0 then
          _notify(ev, _AsioFlags.complete(), got.u32())
        end
      elseif _Hoof.load32(ev + 24) == 0 then
        None
      elseif filter == 0xFFFF then                         // EVFILT_READ
        if (_Hoof.load32(ev + 12) and _AsioFlags.read()) != 0 then
          set_readable(ev, true)
          _notify(ev, _AsioFlags.read(), 0)
        end
      elseif filter == 0xFFFE then                         // EVFILT_WRITE
        let kflags = _Hoof.load8(k + 10).u16() or (_Hoof.load8(k + 11).u16() << 8)
        let evf = _Hoof.load32(ev + 12)
        if (kflags and 0x8000) != 0 then                   // EV_EOF
          if (evf and (_AsioFlags.read() or _AsioFlags.write())) != 0 then
            set_readable(ev, true)
            set_writeable(ev, true)
            _notify(ev, _AsioFlags.read() or _AsioFlags.write(), 0)
          end
        elseif (evf and _AsioFlags.write()) != 0 then
          set_writeable(ev, true)
          _notify(ev, _AsioFlags.write(), 0)
        end
      elseif filter == 0xFFF9 then                         // EVFILT_TIMER
        _notify(ev, _AsioFlags.timer(), 0)
      elseif filter == 0xFFFA then                         // EVFILT_SIGNAL
        _notify(ev, _AsioFlags.signal(), _Hoof.load64(k + 16).u32())
      end
      i = i + 1
    end
    if block then _waiting(false) end

  // ---- Standard input ----

  fun stdin_setup(): Bool =>
    """Use events for stdin unless it's a regular file, as ponyc does."""
    (_mode(0) and 0xF000) != 0x8000

  fun _mode(fd: USize): U32 =>
    """A descriptor's st_mode by fstat (0 if that fails)."""
    let buf = _Hoof.state() + 1024
    if @fstat(fd.i32(), buf) != 0 then return 0 end
    // At byte 16 in aarch64 Linux's struct stat; 24 on x86_64 Linux and
    // FreeBSD (u16 there: the high bytes are st_padding0, zero).
    let m = _Hoof.load32(buf + (ifdef linux and arm then 16 else 24 end))
    ifdef freebsd then m and 0xFFFF else m end

  fun stdin_read(buf: USize, len: USize): USize =>
    """Read what's there without blocking; -1 if nothing is yet."""
    let pfd = _Hoof.state() + 3664
    _Hoof.store32(pfd, 0)
    _Hoof.store32(pfd + 4, 1)                              // POLLIN
    if _Os.poll(pfd, 1, 0) != 1 then return USize.max_value() end
    let r = _Os.read(0, buf, len)
    if _failed(r) then USize.max_value() else r end
