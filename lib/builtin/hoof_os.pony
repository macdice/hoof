"""
hoof's runtime: the operating system, through the C library.

Each function is the C library's, with its arguments as words; it
returns what the C function returns, or minus errno on failure (as the
kernel's system calls do), so callers test `_Os.failed(r)` and compare
`0 - r` with an error number.  The few calls the C library has no
function for (futex, io_uring) go through syscall(2), with the number
for the target.
"""

use @read[ISize](fd: I32, buf: USize, n: USize)
use @write[ISize](fd: I32, buf: USize, n: USize)
use @writev[ISize](fd: I32, iov: USize, n: I32)
use @open[I32](path: USize, flags: I32, mode: U32)
use @close[I32](fd: I32)
use @poll[I32](fds: USize, n: U64, timeout: I32)
use @mmap[USize](addr: USize, len: USize, prot: I32, flags: I32, fd: I32, off: I64)
use @munmap[I32](addr: USize, len: USize)
use @munmap[I32](addr: USize, len: USize)
use @sigprocmask[I32](how: I32, set: USize, old: USize)
use @kill[I32](pid: I32, sig: I32)
use @getpid[I32]()
use @_exit[None](code: I32)
use @syscall[I64](n: I64, ...)
use @socket[I32](domain: I32, kind: I32, proto: I32)
use @connect[I32](fd: I32, addr: USize, len: U32)
use @bind[I32](fd: I32, addr: USize, len: U32)
use @listen[I32](fd: I32, backlog: I32)
use @accept4[I32](fd: I32, addr: USize, len: USize, flags: I32)
use @recvfrom[ISize](fd: I32, buf: USize, n: USize, flags: I32, addr: USize, len: USize)
use @sendto[ISize](fd: I32, buf: USize, n: USize, flags: I32, addr: USize, len: U32)
use @shutdown[I32](fd: I32, how: I32)
use @setsockopt[I32](fd: I32, level: I32, opt: I32, value: USize, len: U32)
use @getsockopt[I32](fd: I32, level: I32, opt: I32, value: USize, len: USize)
use @getsockname[I32](fd: I32, addr: USize, len: USize)
use @getpeername[I32](fd: I32, addr: USize, len: USize)
use @epoll_create1[I32](flags: I32)
use @epoll_ctl[I32](epfd: I32, op: I32, fd: I32, event: USize)
use @epoll_wait[I32](epfd: I32, events: USize, n: I32, timeout: I32)
use @eventfd[I32](initval: U32, flags: I32)
use @timerfd_create[I32](clock: I32, flags: I32)
use @timerfd_settime[I32](fd: I32, flags: I32, value: USize, old: USize)
use @kqueue[I32]()
use @kevent[I32](kq: I32, changes: USize, nchanges: I32, events: USize,
  nevents: I32, timeout: USize)
use @aio_read[I32](cb: USize)
use @aio_write[I32](cb: USize)
use @aio_return[ISize](cb: USize)
use @aio_cancel[I32](fd: I32, cb: USize)
use @__errno_location[USize]() if linux
use @__error[USize]() if freebsd

primitive _Os
  fun failed(r: USize): Bool =>
    """Whether r is minus an errno (the last 4095 words)."""
    r > (USize.max_value() - 4095)

  fun errno(): I32 =>
    ifdef freebsd then _Hoof.load32(@__error()).i32()
    else _Hoof.load32(@__errno_location()).i32() end

  fun set_errno(e: I32) =>
    ifdef freebsd then _Hoof.store32(@__error(), e.u32())
    else _Hoof.store32(@__errno_location(), e.u32()) end

  fun _r(r: I64): USize =>
    """A C result: -1 is minus errno."""
    if r == -1 then USize(0) - errno().usize() else r.usize() end

  fun eagain(): USize => ifdef freebsd then 35 else 11 end
  fun eintr(): USize => 4

  // ---- Files ----

  fun read(fd: USize, buf: USize, n: USize): USize => _r(@read(fd.i32(), buf, n).i64())
  fun write(fd: USize, buf: USize, n: USize): USize => _r(@write(fd.i32(), buf, n).i64())
  fun writev(fd: USize, iov: USize, n: USize): USize =>
    _r(@writev(fd.i32(), iov, n.i32()).i64())
  fun open(path: USize, flags: USize, mode: USize): USize =>
    _r(@open(path, flags.i32(), mode.u32()).i64())
  fun close(fd: USize): USize => _r(@close(fd.i32()).i64())
  fun poll(fds: USize, n: USize, timeout: I32): USize =>
    _r(@poll(fds, n.u64(), timeout).i64())

  // ---- Memory ----

  fun mmap(len: USize): USize =>
    """Zeroed pages, readable and writeable (MAP_PRIVATE | MAP_ANON)."""
    let anon: I32 = ifdef freebsd then 0x1002 else 0x22 end
    let p = @mmap(0, len, 3, anon, -1, 0)
    if p == USize.max_value() then USize(0) - errno().usize() else p end

  fun mmap_fd(len: USize, fd: USize, off: USize): USize =>
    """A file's pages, shared (with MAP_POPULATE on Linux)."""
    let flags: I32 = ifdef freebsd then 1 else 0x8001 end
    let p = @mmap(0, len, 3, flags, fd.i32(), off.i64())
    if p == USize.max_value() then USize(0) - errno().usize() else p end

  // ---- Processes and signals ----

  fun sigprocmask(how: I32, set: USize, old: USize): USize =>
    _r(@sigprocmask(how, set, old).i64())
  fun raise(sig: USize) => @kill(@getpid(), sig.i32())
  fun kill(pid: USize, sig: USize): USize => _r(@kill(pid.i32(), sig.i32()).i64())
  fun getpid(): I32 => @getpid()
  fun exit(code: I32) => @_exit(code)

  // ---- Waiting on a word (futex, _umtx_op) ----

  fun wake(addr: USize, n: USize) =>
    ifdef freebsd then
      @syscall(454, addr, I32(16), n, USize(0), USize(0))   // _umtx_op WAKE_PRIVATE
    else
      @syscall(_futex(), addr, I32(129), n.i32())           // FUTEX_WAKE_PRIVATE
    end

  fun wait(addr: USize, expect: U32, ts: USize) =>
    """Sleep while the 32-bit word at addr is expect (ts: a timeout, or 0)."""
    ifdef freebsd then
      @syscall(454, addr, I32(15), expect.usize(), USize(0), ts)  // WAIT_UINT_PRIVATE
    else
      @syscall(_futex(), addr, I32(128), expect, ts)        // FUTEX_WAIT_PRIVATE
    end

  fun _futex(): I64 => ifdef arm then 98 else 202 end

  // ---- io_uring (the same numbers on every Linux architecture) ----

  fun uring_setup(entries: USize, params: USize): USize =>
    _r(@syscall(425, entries.u32(), params))
  fun uring_register(fd: USize, op: USize, arg: USize, n: USize): USize =>
    _r(@syscall(427, fd.i32(), op.u32(), arg, n.u32()))
  fun munmap(p: USize, len: USize): USize => _r(@munmap(p, len).i64())
  fun uring_enter(fd: USize, submit: USize, complete: USize, flags: USize): USize =>
    _r(@syscall(426, fd.i32(), submit.u32(), complete.u32(), flags.u32(), USize(0),
      USize(0)))

  // ---- Sockets ----

  fun socket(domain: USize, kind: USize, proto: USize): USize =>
    _r(@socket(domain.i32(), kind.i32(), proto.i32()).i64())
  fun connect(fd: USize, addr: USize, len: USize): USize =>
    _r(@connect(fd.i32(), addr, len.u32()).i64())
  fun bind(fd: USize, addr: USize, len: USize): USize =>
    _r(@bind(fd.i32(), addr, len.u32()).i64())
  fun listen(fd: USize, backlog: USize): USize => _r(@listen(fd.i32(), backlog.i32()).i64())
  fun accept4(fd: USize, addr: USize, len: USize, flags: USize): USize =>
    _r(@accept4(fd.i32(), addr, len, flags.i32()).i64())
  fun recvfrom(fd: USize, buf: USize, n: USize, flags: USize, addr: USize,
    len: USize): USize
  =>
    _r(@recvfrom(fd.i32(), buf, n, flags.i32(), addr, len).i64())
  fun sendto(fd: USize, buf: USize, n: USize, flags: USize, addr: USize,
    len: USize): USize
  =>
    _r(@sendto(fd.i32(), buf, n, flags.i32(), addr, len.u32()).i64())
  fun shutdown(fd: USize, how: USize): USize => _r(@shutdown(fd.i32(), how.i32()).i64())
  fun setsockopt(fd: USize, level: USize, opt: USize, value: USize, len: USize): USize =>
    _r(@setsockopt(fd.i32(), level.i32(), opt.i32(), value, len.u32()).i64())
  fun getsockopt(fd: USize, level: USize, opt: USize, value: USize, len: USize): USize =>
    _r(@getsockopt(fd.i32(), level.i32(), opt.i32(), value, len).i64())
  fun getsockname(fd: USize, addr: USize, len: USize): USize =>
    _r(@getsockname(fd.i32(), addr, len).i64())
  fun getpeername(fd: USize, addr: USize, len: USize): USize =>
    _r(@getpeername(fd.i32(), addr, len).i64())

  // ---- Events: epoll and its descriptors (Linux) ----

  fun epoll_create1(flags: USize): USize => _r(@epoll_create1(flags.i32()).i64())
  fun epoll_ctl(epfd: USize, op: USize, fd: USize, ev: USize): USize =>
    _r(@epoll_ctl(epfd.i32(), op.i32(), fd.i32(), ev).i64())
  fun epoll_wait(epfd: USize, evs: USize, n: USize, timeout: I32): USize =>
    _r(@epoll_wait(epfd.i32(), evs, n.i32(), timeout).i64())
  fun eventfd(initval: USize, flags: USize): USize =>
    _r(@eventfd(initval.u32(), flags.i32()).i64())
  fun timerfd_create(clock: USize, flags: USize): USize =>
    _r(@timerfd_create(clock.i32(), flags.i32()).i64())
  fun timerfd_settime(fd: USize, flags: USize, value: USize, old: USize): USize =>
    _r(@timerfd_settime(fd.i32(), flags.i32(), value, old).i64())

  // An epoll_event: packed on x86_64 (data at byte 4, 12 bytes), aligned
  // elsewhere (data at byte 8, 16 bytes).
  fun epoll_event_size(): USize => ifdef x86 then 12 else 16 end
  fun epoll_data(): USize => ifdef x86 then 4 else 8 end

  // ---- Events: kqueue and aio (FreeBSD) ----

  fun kqueue(): USize => _r(@kqueue().i64())
  fun kevent(kq: USize, changes: USize, nchanges: USize, evs: USize, nevs: USize,
    timeout: USize): USize
  =>
    _r(@kevent(kq.i32(), changes, nchanges.i32(), evs, nevs.i32(), timeout).i64())
  fun aio_read(cb: USize): USize => _r(@aio_read(cb).i64())
  fun aio_write(cb: USize): USize => _r(@aio_write(cb).i64())
  fun aio_return(cb: USize): USize => _r(@aio_return(cb).i64())
