"""
hoof's runtime: the event layer (ponyc calls it ASIO).  Actors ask it to
watch a file descriptor; it tells them, with an `_event_notify`
message, when something happened: by readiness, as ponyc does (the
kernel says when a descriptor can be read or written, then the actor
reads or writes it), with epoll on Linux and kqueue on FreeBSD.

(Completion I/O, io_uring and FreeBSD's aio, was tried and dropped in
December 2026: under net it was no faster, and on lean programs straight
on the runtime slower, by wall time and CPU, for a 4 GB stream and for
200 ping-pong connections over loopback.  The kernel's copy dominates a
stream either way, zero-copy sends can't help on loopback, and a ring
watched through epoll under the one I/O lock adds a hop.  What it could
win, with per-worker rings, on real network cards and with kTLS, is in
doc/todo.md.)

Timers and signals are events too, as in ponyc: a timer fires once,
`nsec` after it is set (`pony_asio_event_setnsec` sets it again); a
signal event counts the signals since it last fired.  On Linux they
are a timerfd, and an eventfd the signal's handler writes to, watched
by epoll; on FreeBSD, kqueue's
EVFILT_TIMER and EVFILT_SIGNAL (with the signal ignored, which kqueue
still sees).

The scheduler calls `wait` when no actor has work: it blocks in the
kernel until an event comes, or returns false if no event can come.

Its state, in the runtime's block (see hoof_rt.pony):
    52  set up yet?
   128  events that keep the program alive
   136  epoll or kqueue descriptor
   232  the environment (envp)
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
    32  nsec, or the signal number
    44  readable? (u8)                 45  writeable? (u8)
    80  the next event told it's disposable after a wait's batch
"""

use @sigaction[I32](sig: I32, act: USize, old: USize)
use @fstat[I32](fd: I32, buf: USize)

primitive _AsioFlags
  fun read(): U32 => 1
  fun write(): U32 => 2
  fun timer(): U32 => 4
  fun signal(): U32 => 8

primitive _Asio
  // ---- Setup ----

  fun _failed(r: USize): Bool => _Os.failed(r)

  fun setup() =>
    let st = _Hoof.state()
    if _Hoof.load32(st + 52) != 0 then return end
    _Hoof.store32(st + 52, 1)
    ifdef freebsd then
      _Hoof.store64(st + 136, _Os.kqueue())
    else
      // epoll_create1(EPOLL_CLOEXEC)
      _Hoof.store64(st + 136, _Os.epoll_create1(0x80000))
      // An eventfd for waking the event loop, as libponyrt keeps one
      // (EFD_CLOEXEC | EFD_NONBLOCK).
      _Os.eventfd(0, 0x80800)
    end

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
    let rd = (flags and _AsioFlags.read()) != 0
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
    let rd = ((flags and _AsioFlags.read()) != 0) and not get_readable(ev)
    let wr = ((flags and _AsioFlags.write()) != 0) and not get_writeable(ev)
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
    // destroy it.
    _Hoof.store32(ev + 12, 0)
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

  // ---- Waiting ----

  fun live(): Bool =>
    """Can an event still come: are there live events?"""
    _Hoof.load64(_Hoof.state() + 128) != 0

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
    ifdef freebsd then
      _wait_kqueue(true)
    else
      _wait_epoll(if _Sched.many() then 100 else -1 end)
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
      ifdef freebsd then _wait_kqueue(false) else _wait_epoll(0) end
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
      if _Hoof.load32(ev + 24) == 0 then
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
