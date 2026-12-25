"""
hoof's runtime, in Pony: what every program hoof compiles runs on, in
place of ponyc's libponyrt.  It provides the functions hoof's lowering
calls (pony_alloc, pony_sendv, ...) and the rest of libponyrt's C
interface (pony.h, and what the standard library calls through FFI),
under the same names; hoof turns each into an exported function.  The
operating system is reached through the C library (hoof_os.pony).

The parts: the scheduler and actors (hoof_sched.pony), each actor's
heap (hoof_heap.pony) and its collection (hoof_gc.pony), the event
layer (hoof_asio.pony), sockets (hoof_net.pony),
processes, files and options.

The runtime's state lives in a block hoof reserves: _State, below.
"""

primitive _State
  """
  The runtime's state, in the block hoof reserves (`_Hoof.state()`).
  Most of it is the event layer's (48 to 4096), much of that scratch
  space for system calls made under the I/O lock.
  """
  // 0: the bump allocator: its next free byte
  fun bump_next(st: USize): USize => _Hoof.load64(st)
  fun set_bump_next(st: USize, v: USize) => _Hoof.store64(st, v)
  // 8: the end of its chunk
  fun bump_end(st: USize): USize => _Hoof.load64(st + 8)
  fun set_bump_end(st: USize, v: USize) => _Hoof.store64(st + 8, v)
  // 32: the exit code
  fun exit_code(st: USize): U32 => _Hoof.load32(st + 32)
  fun set_exit_code(st: USize, v: U32) => _Hoof.store32(st + 32, v)
  // 52: the event layer set up?
  fun asio_ready(st: USize): U32 => _Hoof.load32(st + 52)
  fun set_asio_ready(st: USize, v: U32) => _Hoof.store32(st + 52, v)
  // 128: events that keep the program alive
  fun live_events(st: USize): USize => _Hoof.load64(st + 128)
  fun set_live_events(st: USize, v: USize) => _Hoof.store64(st + 128, v)
  fun live_events_at(st: USize): USize => st + 128
  // 136: the epoll or kqueue descriptor
  fun poll_fd(st: USize): USize => _Hoof.load64(st + 136)
  fun set_poll_fd(st: USize, v: USize) => _Hoof.store64(st + 136, v)
  // 232: the environment
  fun envp(st: USize): USize => _Hoof.load64(st + 232)
  fun set_envp(st: USize, v: USize) => _Hoof.store64(st + 232, v)
  // 400: the scheduler's block (_SchedBlock)
  fun sched(st: USize): USize => _Hoof.load64(st + 400)
  fun set_sched(st: USize, v: USize) => _Hoof.store64(st + 400, v)
  // 416: the options' block (hoof_options.pony)
  fun options(st: USize): USize => _Hoof.load64(st + 416)
  fun set_options(st: USize, v: USize) => _Hoof.store64(st + 416, v)
  // 3920: events subscribed, live or not
  fun events(st: USize): USize => _Hoof.load64(st + 3920)
  fun set_events(st: USize, v: USize) => _Hoof.store64(st + 3920, v)
  fun events_at(st: USize): USize => st + 3920
  // 3928: the trace log's descriptor plus one (0: not open)
  fun trace_fd(st: USize): USize => _Hoof.load64(st + 3928)
  fun set_trace_fd(st: USize, v: USize) => _Hoof.store64(st + 3928, v)
  // 3952: a worker in epoll_wait or kevent without the lock?
  fun waiting(st: USize): U32 => _Hoof.load32(st + 3952)
  fun set_waiting(st: USize, v: U32) => _Hoof.store32(st + 3952, v)
  // 3960: events to tell they're disposable when its batch is done
  fun to_dispose(st: USize): USize => _Hoof.load64(st + 3960)
  fun set_to_dispose(st: USize, v: USize) => _Hoof.store64(st + 3960, v)
  // 4000: the page map's root (_PageMap)
  fun page_map(st: USize): USize => _Hoof.load64(st + 4000)
  fun set_page_map(st: USize, v: USize) => _Hoof.store64(st + 4000, v)
  // 4008: the terminal's settings before raw mode (hoof_term.pony)
  fun term_saved(st: USize): USize => _Hoof.load64(st + 4008)
  fun set_term_saved(st: USize, v: USize) => _Hoof.store64(st + 4008, v)
  // 4016: statistics for pony_actor_stats (256 bytes, made when first asked)
  fun stats(st: USize): USize => _Hoof.load64(st + 4016)
  fun set_stats(st: USize, v: USize) => _Hoof.store64(st + 4016, v)
  // 40: a newline, for printing
  fun newline_at(st: USize): USize => st + 40
  // 384: a timespec, for kevent's timeout
  fun kq_timeout_at(st: USize): USize => st + 384
  // 392: the word 1, written to a signal's eventfd
  fun one_at(st: USize): USize => st + 392
  // 512: the signals' eventfds (8 bytes each, by number)
  fun signal_fds_at(st: USize): USize => st + 512
  // 1024: fstat's buffer, or an eventfd's count (256 bytes)
  fun fstat_buf_at(st: USize): USize => st + 1024
  // 1536: events from epoll_wait or kevent (2048 bytes)
  fun events_buf_at(st: USize): USize => st + 1536
  // 3584: a kevent to submit (64 bytes)
  fun kevent_at(st: USize): USize => st + 3584
  // 3648: an epoll_event to submit
  fun epoll_event_at(st: USize): USize => st + 3648
  // 3664: a pollfd
  fun pollfd_at(st: USize): USize => st + 3664
  // 3680: an itimerspec, or a timer read into
  fun itimerspec_at(st: USize): USize => st + 3680
  // 3744: a struct sigaction (152 bytes)
  fun sigaction_at(st: USize): USize => st + 3744
  // 3792: a socklen_t, or a socket option word
  fun socklen_at(st: USize): USize => st + 3792
  // 3800: a multicast request, or an address parsed
  fun mcast_at(st: USize): USize => st + 3800
  // 3880: a socket option's value
  fun sockopt_at(st: USize): USize => st + 3880
  // 3888: its length
  fun sockopt_len_at(st: USize): USize => st + 3888
  // 3904: an address parsed (pony_os_host_ip4/6)
  fun ip_scratch_at(st: USize): USize => st + 3904
  // 3936: a timeval (hoof_term.pony)
  fun timeval_at(st: USize): USize => st + 3936
  // 4000: where the page map root is set, by compare-and-swap
  fun page_map_at(st: USize): USize => st + 4000

primitive _Hoof
  """Intrinsics for the runtime: raw memory, atomics, calls."""
  fun call3(fp: USize, a: USize, b: USize, c: USize) => compile_intrinsic
  fun load8(p: USize): U8 => compile_intrinsic
  fun load32(p: USize): U32 => compile_intrinsic
  fun load64(p: USize): USize => compile_intrinsic
  fun store8(p: USize, v: U8) => compile_intrinsic
  fun store32(p: USize, v: U32) => compile_intrinsic
  fun store64(p: USize, v: USize) => compile_intrinsic
  fun state(): USize => compile_intrinsic
  // Atomics on a 64-bit word, each returning the word's old value, and a
  // full fence; pause, for spinning.
  fun cas64(p: USize, expect: USize, value: USize): USize => compile_intrinsic
  fun xchg64(p: USize, v: USize): USize => compile_intrinsic
  fun add64(p: USize, d: USize): USize => compile_intrinsic
  fun fence() => compile_intrinsic
  fun pause() => compile_intrinsic
  // A word of the thread's own (ELF thread-local storage, with the C
  // library; a plain word without, one thread): the worker's context.
  fun tls_get(): USize => compile_intrinsic
  fun tls_set(v: USize) => compile_intrinsic
  // A call through a pointer with two arguments (a trace function).
  fun call2(fp: USize, a: USize, b: USize) => compile_intrinsic
  // The address of hoof_worker_main, which a new thread starts in.
  fun worker_entry(): USize => compile_intrinsic
  // The address of hoof_signal_handler, for sigaction.
  fun signal_entry(): USize => compile_intrinsic

primitive _Rt
  // ---- Memory ----

  fun alloc(size: USize): USize =>
    """The runtime's own memory, zeroed (any thread may ask)."""
    @calloc(1, size)

  fun free(p: USize) =>
    """Memory alloc gave back."""
    @free(p)

  fun bump(size: USize): USize =>
    let st = _Hoof.state()
    let n = (size + 15) and (not USize(15))
    var p = _State.bump_next(st)
    if (p == 0) or ((p + n) > _State.bump_end(st)) then
      let chunk = if n > 0x400_0000 then n else 0x400_0000 end
      p = _Os.mmap(chunk)
      _State.set_bump_end(st, p + chunk)
    end
    _State.set_bump_next(st, p + n)
    p

  fun pony_ctx(): USize => _Sched.ctx()

  fun _new_actor(ctx: USize, size: USize): USize =>
    """An actor's memory: not in any actor's heap."""
    if ctx == 0 then return bump(size) end
    _worker_alloc(ctx, size)

  fun pony_alloc(ctx: USize, size: USize): USize =>
    """
    An object's memory: from the running actor's heap, 4 KiB pages (more
    as it grows) the page map says are its; else (no actor running) the worker's chunk, or
    before the workers start, the shared one.
    """
    // The fast path, small enough to be inlined where the size is
    // usually a constant (the class, then, too): the next of the slots
    // taken for the class (_Heap.alloc's).
    if ctx != 0 then
      let a = _Ctx.running(ctx)
      let n = (size + 15) and (not USize(15))
      if (a != 0) and (size != 0) and (n <= 1024) then
        let h = _Actor.heap(a)
        if h != 0 then
          let k = USize(64) - (n - 1).shr_unsafe(4).clz()
          let at = _HeapRec.taken_at(h) + k.shl_unsafe(3)
          let m = _Hoof.load64(at)
          if m != 0 then
            _Hoof.store64(at, m and (m - 1))
            _Actor.set_heap_used(a, _Actor.heap_used(a) + n)
            let p = _Hoof.load64(at + _HeapRec.taken_to_first()) + m.ctz().shl_unsafe(k + 4)
            _Heap._zero(p, n)
            return p
          end
        end
      end
    end
    _alloc_slow(ctx, size)

  fun _alloc_slow(ctx: USize, size: USize): USize =>
    if ctx == 0 then return bump(size) end
    let a = _Ctx.running(ctx)
    if a == 0 then return _worker_alloc(ctx, size) end
    let n = (size + 15) and (not USize(15))
    _Actor.set_heap_used(a, _Actor.heap_used(a) + n)
    _Heap.alloc(ctx, a, size, false)

  fun _worker_pages(ctx: USize, size: USize): USize =>
    """4 KiB aligned pages from the worker's chunk."""
    var p = (_Ctx.alloc_next(ctx) + 0xfff) and (not USize(0xfff))
    if (_Ctx.alloc_next(ctx) == 0) or ((p + size) > _Ctx.alloc_end(ctx)) then
      let chunk = if size > 0xff_0000 then size + 0x10000 else 0x100_0000 end
      let m = _Os.mmap(chunk)
      _Ctx.set_alloc_end(ctx, m + chunk)
      p = (m + 0xfff) and (not USize(0xfff))
    end
    _Ctx.set_alloc_next(ctx, p + size)
    p

  fun _worker_alloc(ctx: USize, size: USize): USize =>
    let n = (size + 15) and (not USize(15))
    var p = _Ctx.alloc_next(ctx)
    if (p == 0) or ((p + n) > _Ctx.alloc_end(ctx)) then
      let chunk = if n > 0x100_0000 then n else 0x100_0000 end
      p = _Os.mmap(chunk)
      _Ctx.set_alloc_end(ctx, p + chunk)
    end
    _Ctx.set_alloc_next(ctx, p + n)
    p

  fun pony_realloc(ctx: USize, p: USize, size: USize, copy: USize): USize =>
    let q = pony_alloc(ctx, size)
    if p != 0 then memmove(q, p, copy) end
    q

  fun memmove(dst: USize, src: USize, n: USize): USize =>
    """Eight bytes at a time, then the rest, in the safe direction."""
    if (dst < src) or (dst >= (src + n)) then
      var i: USize = 0
      while (i + 8) <= n do
        _Hoof.store64(dst + i, _Hoof.load64(src + i))
        i = i + 8
      end
      while i < n do
        _Hoof.store8(dst + i, _Hoof.load8(src + i))
        i = i + 1
      end
    else
      var i = n
      while i >= 8 do
        i = i - 8
        _Hoof.store64(dst + i, _Hoof.load64(src + i))
      end
      while i > 0 do
        i = i - 1
        _Hoof.store8(dst + i, _Hoof.load8(src + i))
      end
    end
    dst



  fun ponyint_hash_block(p: USize, n: USize): USize =>
    """FNV-1a (libponyrt uses SipHash; any hash will do)."""
    var h: USize = 0xcbf29ce484222325
    var i: USize = 0
    while i < n do
      h = (h xor _Hoof.load8(p + i).usize()) * 0x100000001b3
      i = i + 1
    end
    h

  fun ponyint_hash_block64(p: USize, n: USize): U64 =>
    ponyint_hash_block(p, n).u64()

  fun pony_os_errno(): I32 => _Os.errno()
  fun pony_os_clear_errno() => None

  fun strlen(p: USize): USize =>
    var n: USize = 0
    while _Hoof.load8(p + n) != 0 do n = n + 1 end
    n

  // ---- Actors ----

  fun pony_create(ctx: USize, desc: USize, orphaned: Bool): USize =>
    let size = _Desc.size(desc).usize()
    let a = if (ctx != 0) and (_Desc.embeds(desc) != 0) then
        // An actor with embedded fields: pages of its own, which the page
        // map says are its (an embedded field's address finds it).
        let pages = (size + 0xfff) and (not USize(0xfff))
        let p = _worker_pages(ctx, pages)
        let r = _Rt.alloc(176)
        _Chunk.set_owner(r, p)
        _Chunk.set_base(r, p)
        _Chunk.set_cls(r, 8)                   // inside an actor
        _Chunk.set_slot_size(r, pages)
        _PageMap.set(p, pages, r)
        p
      else _new_actor(ctx, size) end
    _Hoof.store64(a, desc)
    _Actor.set_heap_next_gc(a, 0x4000)    // heap.next_gc: libponyrt's initial
    _Sched.init_actor(a)
    // Its GC: the first epoch, and a reference its creator holds.
    _Gc.done(_Gc.gc(a))
    // (Before the workers start, as Main making Env, it is the program's.)
    let cur = if (ctx == 0) or (_SchedBlock.contexts(_Sched.block()) == 0) then
        USize(0)
      else _Ctx.running(ctx) end
    if (cur != 0) and not orphaned then
      _Hoof.store64(_Gc.gc(a) + 8, _Gc.inc_more())
      _Gc.create_actor(cur, a)
    elseif (cur == 0) and not orphaned then
      // Made before any actor runs (Env's streams): held by the program,
      // never collected.
      _Hoof.store64(_Gc.gc(a) + 8, 1)
    end
    if _Desc.final(desc) != 0 then _Sched.note(_SchedBlock.actors_final_at(_Sched.block()), a) end
    _Cycle.note(a)
    a

  fun hoof_finalise_rest() =>
    """After primitives' finalisers: what they made."""
    _Sched.finalise(_SchedBlock.finalisers_at(_Sched.block()))

  fun pony_alloc_final(ctx: USize, size: USize): USize =>
    """An object with a finaliser: noted, to be finalised."""
    // In an actor's heap, the heap runs it when the object is collected
    // (or at the end); else it is noted for the end.
    if ctx != 0 then
      let a = _Ctx.running(ctx)
      if a != 0 then
        _Actor.set_heap_used(a, _Actor.heap_used(a) + ((size + 15) and (not USize(15))))
        return _Heap.alloc(ctx, a, size, true)
      end
    end
    let p = pony_alloc(ctx, size)
    _Sched.note(_SchedBlock.finalisers_at(_Sched.block()), p)
    p

  // The rest of pony.h's allocation: by size class (32 << class bytes, as
  // libponyrt's), large, and shared, all as pony_alloc.
  fun pony_alloc_msg(index: U32, id: U32): USize =>
    let m = _Sched.alloc_msg(USize(32) << index.usize())
    _Msg.set_index(m, index)
    _Msg.set_id(m, id)
    m

  fun pony_sendv(ctx: USize, to: USize, first: USize, last: USize,
    has_app_msg: Bool)
  =>
    var n: USize = 1
    var m = first
    while m != last do
      m = _Msg.next(m)
      n = n + 1
    end
    _Sched.send(to, first, last, n)

  fun pony_sendv_single(ctx: USize, to: USize, first: USize, last: USize,
    has_app_msg: Bool)
  =>
    pony_sendv(ctx, to, first, last, has_app_msg)

  fun pony_start(library: Bool, language: USize, options: USize): Bool =>
    """Run the actors on the workers until the program is quiescent."""
    _Sched.start()

  fun hoof_worker_main(arg: USize): USize => _Sched.worker_main(arg)

  // ---- The scheduler, as libponyrt reports it ----

  fun ponyint_gc_poll(ctx: USize, frame: USize): USize =>
    """
    A loop's poll in a behaviour (ponyc 0.78's): when the running actor's
    heap has grown past its threshold, a collection begins, and the context
    to trace the behaviour's live locals (its stack roots) into is returned
    (then ponyint_gc_finish); else 0.
    """
    if ctx == 0 then return 0 end
    let a = _Ctx.running(ctx)
    if (a == 0) or (_Actor.heap_used(a) <= _Actor.heap_next_gc(a)) then return 0 end
    _Gc.collect_begin(ctx, a)
    ctx

  fun ponyint_gc_finish(ctx: USize): Bool =>
    """A poll's collection, its roots traced, finished."""
    _Gc.collect_end(ctx, _Ctx.running(ctx))
    true

  fun pony_triggergc(ctx: USize) =>
    """The running actor collects after this behaviour."""
    if ctx == 0 then return end
    let a = _Ctx.running(ctx)
    if a != 0 then _Actor.set_heap_next_gc(a, 0) end
  fun pony_schedulers(): U32 => _SchedBlock.workers(_Sched.block()).u32()
  fun pony_min_schedulers(): U32 => _Options.min_threads()
  fun pony_active_schedulers(): U32 => pony_schedulers()
  fun pony_scheduler_index(): I32 =>
    let c = _Sched.ctx()
    if c == 0 then return -1 end
    // A pinned actor reports libponyrt's pinned actor thread (-999),
    // though hoof's workers all may run it.
    let a = _Ctx.running(c)
    if (a != 0) and (_Actor.pinned(a) != 0) then return -999 end
    _Ctx.worker(c).i32()
  fun pony_scheduler_yield() => None
  fun ponyint_assert_disable_popups() => None   // a Windows matter
  fun ponyint_wnohang(): I32 => _Process.wnohang()
  fun ponyint_child_fd_limit(): I32 => _Process.fd_limit()
  fun ponyint_child_fork(): I32 => _Process.fork()
  fun ponyint_child_dup_std_fds(i: U32, o: U32, e: U32, p: U32): I32 =>
    _Process.dup_std_fds(i, o, e, p)
  fun ponyint_child_close_fds(err_fd: U32, limit: I32): I32 =>
    _Process.close_fds(err_fd, limit)
  fun ponyint_pidfd_open(pid: I32): I32 => _Process.pidfd_open(pid)
  fun ponyint_child_pidfd_open(pid: I32): I32 => _Process.child_pidfd_open(pid)
  fun ponyint_pidfd_wait(pidfd: I32, pid: I32, wstatus: USize): I32 =>
    _Process.pidfd_wait(pidfd, pid, wstatus)
  fun ponyint_pidfd_send_signal(pidfd: I32, sig: U32): I32 =>
    _Process.pidfd_send_signal(pidfd, sig)
  fun pony_actor_set_pinned() => _pin(1)
  fun pony_actor_unset_pinned() => _pin(0)
  fun _pin(v: USize) =>
    """An actor's pinned flag (byte 304 of the runtime's part of it)."""
    let c = _Sched.ctx()
    if c == 0 then return end
    let a = _Ctx.running(c)
    if a != 0 then _Actor.set_pinned(a, v) end
  fun pony_apply_backpressure() => None
  fun pony_release_backpressure() => None
  fun pony_tracing_set_categories(c: U64): I32 =>
    if c != 0 then _trace_file() else 0 end
  fun pony_tracing_enable_categories(c: U64): I32 =>
    if c != 0 then _trace_file() else 0 end
  fun _trace_file(): I32 =>
    """
    The trace's log, ponytrace.json, opened (made) the first time a
    category is turned on, as libponyrt's; hoof records nothing in it yet.
    1 (TracingLogFileError) if it can't be made.
    """
    let st = _Hoof.state()
    if _State.trace_fd(st) != 0 then return 0 end
    let path = "ponytrace.json\x00"
    // O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644
    let fd = _Os.open(path.cpointer().usize(),
      ifdef freebsd then 0x100601 else 0x80241 end, 0x1A4)
    if (fd.isize() < 0) then return 2 end
    _State.set_trace_fd(st, fd + 1)
    0
  fun pony_tracing_disable_categories(c: U64): I32 => 0
  fun ponyint_pool_adjust_size(size: USize): USize =>
    """The size the allocator would give: a power of 2, at least 32."""
    var n: USize = 32
    while n < size do n = n << 1 end
    n
  fun ponyint_pool_alloc_size(size: USize): USize =>
    """Memory of the pool allocator's (the runtime's own, not an actor's)."""
    alloc(ponyint_pool_adjust_size(size))

  // ---- Files (hoof_files.pony) ----

  fun pony_os_stat(path: USize, info: USize): Bool => _Files.stat(path, info)
  fun pony_os_fstat(fd: I32, path: USize, info: USize): Bool =>
    _Files.fstat(fd, path, info)
  fun pony_os_fstatat(fd: I32, path: USize, info: USize): Bool =>
    _Files.fstatat(fd, path, info)
  fun pony_os_lseek(fd: I32, offset: I64, base: I32): I64 => @lseek(fd, offset, base)
  fun pony_os_cwd(): USize => _Files.cwd()
  fun pony_os_ftruncate(fd: I32, len: I64): I32 => _Files.ftruncate(fd, len)
  fun ponyint_unix_readdir(dir: USize): USize => _Files.readdir(dir)
  fun pony_os_eexist(): I32 => 17
  fun ponyint_clock_gettime(clock: U32, sec: USize, nsec: USize): Bool =>
    _Files.clock(clock, sec, nsec)
  fun ponyint_o_rdonly(): I32 => _Files.o_rdonly()
  fun ponyint_o_rdwr(): I32 => _Files.o_rdwr()
  fun ponyint_o_creat(): I32 => _Files.o_creat()
  fun ponyint_o_trunc(): I32 => _Files.o_trunc()
  fun ponyint_o_directory(): I32 => _Files.o_directory()
  fun ponyint_o_nofollow(): I32 => _Files.o_nofollow()
  fun ponyint_o_nonblock(): I32 => _Files.o_nonblock()
  fun ponyint_o_cloexec(): I32 => _Files.o_cloexec()
  fun ponyint_at_fdcwd(): I32 => -100
  fun ponyint_at_removedir(): I32 => ifdef freebsd then 0x800 else 0x200 end
  fun hoof_signal_handler(sig: I32) => _Asio.signalled(sig.usize())
  fun hoof_io_lock() => _Sched.io_lock()
  fun hoof_io_unlock() => _Sched.io_unlock()

  fun pony_init(argc: I32, argv: USize): I32 =>
    _Sched.block()
    // Worker 0's context, from now: main's work before the actors run
    // (Env and its message) is done as Main, as libponyrt does, so Env is
    // in Main's heap and marked as its other objects are.
    _Sched.early_context()
    // The environment follows argv and its null.
    _State.set_envp(_Hoof.state(), argv + ((argc.usize() + 1) * 8))
    _Options.init(argc, argv)

  fun ponyint_become(ctx: USize, a: USize) =>
    if ctx != 0 then _Ctx.set_running(ctx, a) end

  // The GC is not there yet: tracing does nothing.
  // ---- Tracing (hoof_gc.pony) ----
  fun pony_gc_send(ctx: USize, to: USize) => if ctx != 0 then _Gc.start(ctx, 1, to) end
  fun pony_gc_recv(ctx: USize) => if ctx != 0 then _Gc.start(ctx, 2, 0) end
  fun pony_send_done(ctx: USize) => if ctx != 0 then _Gc.send_done(ctx) end
  fun pony_recv_done(ctx: USize) => if ctx != 0 then _Gc.recv_done(ctx) end
  fun pony_trace(ctx: USize, p: USize) =>
    if (ctx == 0) or (p == 0) or ((p >> 63) != 0) then return end
    _Gc.trace_object(ctx, p, 0, _Gc.opaque())
  fun hoof_unfinal(p: USize) =>
    """An object whose constructor raised: no finaliser for it."""
    let ch = _PageMap.get(p)
    if (ch == 0) or (_Chunk.cls(ch) == 8) then return end
    _Heap.unfinal(ch, p)

  fun ponyint_trace_tuple(ctx: USize, p: USize, walk: USize) =>
    """
    A boxed tuple: the box itself is traced as opaque, and its elements by
    the walk, once per box and walk in a trace (libponyrt's); no walk
    (null) when its elements hold nothing to trace.
    """
    if (ctx == 0) or (p == 0) or ((p >> 63) != 0) then return end
    _Gc.trace_object(ctx, p, 0, _Gc.opaque())
    if (walk != 0) and _Gc.first_visit(ctx, p, walk) then _Gc.recurse(ctx, p, walk) end
  fun pony_traceknown(ctx: USize, p: USize, desc: USize, mode: I32) =>
    if (ctx == 0) or (p == 0) or ((p >> 63) != 0) then return end
    if _Gc.is_actor_type(desc) then _Gc.trace_actor(ctx, p)
    else _Gc.trace_object(ctx, p, desc, mode) end
  fun pony_traceunknown(ctx: USize, p: USize, mode: I32) =>
    if (ctx == 0) or (p == 0) or ((p >> 63) != 0) then return end
    let desc = _Hoof.load64(p)
    if _Gc.is_actor_type(desc) then _Gc.trace_actor(ctx, p)
    else _Gc.trace_object(ctx, p, desc, mode) end

  // ---- What ponyc's full-program tests ask of the collector (hoof_hooks.pony) ----
  fun raw_cast(p: USize): USize => p
  fun gc_local(a: USize): USize => _GcHooks.gc_local(a)
  fun gc_foreign(a: USize): USize => _GcHooks.gc_foreign(a)
  fun gc_heap_next_gc(a: USize): USize => _GcHooks.gc_heap_next_gc(a)
  fun objectmap_size(m: USize): USize => _GcHooks.objectmap_size(m)
  fun objectmap_has_object(m: USize, p: USize): Bool => _GcHooks.objectmap_has_object(m, p)
  fun objectmap_has_object_rc(m: USize, p: USize, rc: USize): Bool =>
    _GcHooks.objectmap_has_object_rc(m, p, rc)
  fun objectmap_is_immutable(m: USize, p: USize): Bool => _GcHooks.objectmap_is_immutable(m, p)
  fun gc_local_snapshot(a: USize): USize => _GcHooks.gc_local_snapshot(a)
  fun gc_local_snapshot_destroy(m: USize) => _GcHooks.gc_local_snapshot_destroy(m)
  fun gc_foreign_has_object(a: USize, p: USize): Bool => _GcHooks.gc_foreign_has_object(a, p)
  fun actormap_has_actor(m: USize, a: USize): Bool => _GcHooks.actormap_has_actor(m, a)
  fun actormap_actor_rc(m: USize, a: USize): USize => _GcHooks.actormap_actor_rc(m, a)

  fun pony_get_exitcode(): I32 => _State.exit_code(_Hoof.state()).i32()

  fun pony_exitcode(code: I32) => _State.set_exit_code(_Hoof.state(), code.u32())

  // ---- I/O events (hoof_asio.pony) ----

  fun pony_asio_event_create_4(fd: U32, flags: U32, nsec: U64, noisy: Bool)
    : USize
  =>
    """ponyc 0.78's: the owner is the actor running."""
    let c = _Sched.ctx()
    let owner = if c == 0 then 0 else _Ctx.running(c) end
    if owner == 0 then return 0 end
    _Asio.create(owner, fd.usize(), flags, nsec, noisy)

  fun pony_asio_event_create(owner: USize, fd: U32, flags: U32, nsec: U64,
    noisy: Bool): USize
  =>
    _Asio.create(owner, fd.usize(), flags, nsec, noisy)

  fun pony_asio_event_unsubscribe(ev: USize) => if _Asio.owned(ev) then _Asio.unsubscribe(ev) end
  fun pony_asio_event_resubscribe_read(ev: USize) => if _Asio.owned(ev) then _Asio.resubscribe_read(ev) end
  fun pony_asio_event_destroy(ev: USize) => if _Asio.owned(ev) then _Asio.destroy(ev) end
  fun pony_asio_event_setnsec(ev: USize, nsec: U64) => if _Asio.owned(ev) then _Asio.setnsec(ev, nsec) end
  fun pony_asio_event_fd(ev: USize): I32 => if _Asio.owned(ev) then _Asio.fd(ev) else -1 end
  fun pony_asio_event_get_disposable(ev: USize): Bool => _Asio.owned(ev) and _Asio.get_disposable(ev)
  fun pony_asio_event_set_readable(ev: USize, v: Bool) => if _Asio.owned(ev) then _Asio.set_readable(ev, v) end
  fun pony_asio_event_set_writeable(ev: USize, v: Bool) => if _Asio.owned(ev) then _Asio.set_writeable(ev, v) end
  fun pony_asio_event_resubscribe_write(ev: USize) => if _Asio.owned(ev) then _Asio.resubscribe_write(ev) end
  fun pony_asio_event_get_readable(ev: USize): Bool => _Asio.owned(ev) and _Asio.get_readable(ev)
  fun pony_asio_event_get_writeable(ev: USize): Bool => _Asio.owned(ev) and _Asio.get_writeable(ev)
  fun pony_asio_event_resubscribe_1(ev: USize) =>
    """ponyc 0.78's: the event's own read and write interest."""
    if _Asio.owned(ev) then pony_asio_event_resubscribe(ev, _Event.flags(ev)) end
  fun pony_asio_event_resubscribe(ev: USize, flags: U32) =>
    if not _Asio.owned(ev) then return end
    if (flags and _AsioFlags.read()) != 0 then _Asio.resubscribe_read(ev) end
    if (flags and _AsioFlags.write()) != 0 then _Asio.resubscribe_write(ev) end
  fun pony_asio_event_nsec(ev: USize): U64 => if _Asio.owned(ev) then _Event.nsec(ev).u64() else 0 end

  // ---- Sockets (hoof_net.pony) ----

  fun pony_os_listen_tcp(owner: USize, host: USize, service: USize): USize =>
    _Net.listen_tcp(owner, host, service)
  fun pony_os_listen_tcp4(owner: USize, host: USize, service: USize): USize =>
    _Net.listen_tcp(owner, host, service, 4)
  fun pony_os_listen_tcp6(owner: USize, host: USize, service: USize): USize =>
    _Net.listen_tcp(owner, host, service, 6)
  fun pony_os_listen_udp(owner: USize, host: USize, service: USize): USize =>
    _Net.listen_udp(owner, host, service)
  fun pony_os_listen_udp4(owner: USize, host: USize, service: USize): USize =>
    _Net.listen_udp(owner, host, service, 4)
  fun pony_os_listen_udp6(owner: USize, host: USize, service: USize): USize =>
    _Net.listen_udp(owner, host, service, 6)
  fun pony_os_connect_tcp(owner: USize, host: USize, service: USize,
    from: USize, flags: U32): U32
  =>
    _Net.connect_tcp(owner, host, service, from, flags)
  fun pony_os_connect_tcp4(owner: USize, host: USize, service: USize,
    from: USize, flags: U32): U32
  =>
    _Net.connect_tcp(owner, host, service, from, flags, 4)
  fun pony_os_connect_tcp6(owner: USize, host: USize, service: USize,
    from: USize, flags: U32): U32
  =>
    _Net.connect_tcp(owner, host, service, from, flags, 6)
  fun pony_os_recvfrom(ev: USize, buf: USize, len: USize, ipaddr: USize)
    : USize ?
  =>
    _Net.recvfrom(ev, buf, len, ipaddr)?
  fun pony_os_sendto(fd: U32, buf: USize, len: USize, ipaddr: USize): USize ? =>
    _Net.sendto(fd.usize(), buf, len, ipaddr)?
  fun pony_os_addrinfo(family: U32, host: USize, service: USize): USize =>
    // ponyc's numbering: 0 any, 1 IPv4, 2 IPv6.
    // (freeaddrinfo, the C library's, frees it.)
    match family
    | 0 => _Net.addrinfo(0, 0, host, service, true)
    | 1 => _Net.addrinfo(4, 0, host, service, true)
    | 2 => _Net.addrinfo(6, 0, host, service, true)
    else 0
    end
  fun pony_os_getaddr(node: USize, ipaddr: USize) => _Net.getaddr(node, ipaddr)
  fun pony_os_nextaddr(node: USize): USize => _Net.next(node)
  fun pony_os_host_ip4(host: USize): Bool => _Net.parse(2, host, _State.ip_scratch_at(_Hoof.state()))
  fun pony_os_host_ip6(host: USize): Bool =>
    _Net.parse(_Net.af6(), host, _State.ip_scratch_at(_Hoof.state()))
  fun ponyint_address_length(ipaddr: USize): U32 => _Net.address_length(ipaddr)
  fun pony_os_ipv4(ipaddr: USize): Bool => _Net._family(ipaddr + 8) == 2
  fun pony_os_ipv6(ipaddr: USize): Bool => _Net._family(ipaddr + 8) == _Net.af6()
  fun pony_os_multicast_join(fd: U32, group: USize, to: USize) =>
    _Net.multicast(fd.usize(), group, to, true)
  fun pony_os_multicast_leave(fd: U32, group: USize, to: USize) =>
    _Net.multicast(fd.usize(), group, to, false)
  fun pony_os_multicast_interface(fd: U32, from: USize) =>
    _Net.multicast_interface(fd.usize(), from)
  fun pony_os_accept(ev: USize): I32 => _Net.accept(ev)
  fun pony_os_recv(ev: USize, buf: USize, len: USize): USize ? =>
    _Net.recv(ev, buf, len)?
  fun pony_os_writev(ev: USize, iov: USize, count: I32): USize ? =>
    _Net.writev(ev, iov, count.usize())?
  fun pony_os_writev_max(): I32 => 1024

  // ---- Terminal, time, files, statistics ----

  fun pony_os_tty_set_raw(): Bool => _Term.set_raw()
  fun pony_os_tty_restore() => _Term.restore()
  fun ponyint_cpu_time(): I64 => @time(0)
  fun ponyint_timegm(date: USize): I64 => _Time.timegm(date)
  fun ponyint_gmtime(date: USize, sec: I64, nsec: I64) => _Time.gmtime(date, sec, nsec)
  fun ponyint_utimes(path: USize, asec: I64, ausec: I64, msec: I64, musec: I64): I32 =>
    @utimes(path, _Time.timevals(asec, ausec, msec, musec))
  fun ponyint_futimes(fd: I32, asec: I64, ausec: I64, msec: I64, musec: I64): I32 =>
    @futimes(fd, _Time.timevals(asec, ausec, msec, musec))
  fun ponyint_utimensat(fd: I32, path: USize, asec: I64, ausec: I64, msec: I64,
    musec: I64): I32
  =>
    @utimensat(fd, path, _Time.timespecs(asec, ausec, msec, musec), 0)
  fun pony_actor_stats(): USize => _stats()
  fun pony_scheduler_stats(): USize => _stats()
  fun _stats(): USize =>
    """
    Statistics, which hoof doesn't keep (runtime_info reads them only in
    programs built with runtimestats): zeroes.
    """
    let st = _Hoof.state()
    if _State.stats(st) == 0 then _State.set_stats(st, alloc(256)) end
    _State.stats(st)

  // ponyc after 0.78.2 (net's runtime_backend): the events belong to the
  // running actor; reads and writes give a result (0 OK, 1 retry, 2
  // error) and write the byte count through a pointer.
  fun pony_os_listen_tcp_2(host: USize, service: USize): USize =>
    _Net.listen_tcp(_Net.owner(), host, service)
  fun pony_os_listen_tcp4_2(host: USize, service: USize): USize =>
    _Net.listen_tcp(_Net.owner(), host, service, 4)
  fun pony_os_listen_tcp6_2(host: USize, service: USize): USize =>
    _Net.listen_tcp(_Net.owner(), host, service, 6)
  fun pony_os_listen_udp_2(host: USize, service: USize): USize =>
    _Net.listen_udp(_Net.owner(), host, service)
  fun pony_os_listen_udp4_2(host: USize, service: USize): USize =>
    _Net.listen_udp(_Net.owner(), host, service, 4)
  fun pony_os_listen_udp6_2(host: USize, service: USize): USize =>
    _Net.listen_udp(_Net.owner(), host, service, 6)
  fun pony_os_connect_tcp_6(host: USize, service: USize, from: USize,
    flags: U32, events: USize, max: I32): U32
  =>
    _Net.connect_tcp(_Net.owner(), host, service, from, flags, 0, events, max)
  fun pony_os_connect_tcp4_6(host: USize, service: USize, from: USize,
    flags: U32, events: USize, max: I32): U32
  =>
    _Net.connect_tcp(_Net.owner(), host, service, from, flags, 4, events, max)
  fun pony_os_connect_tcp6_6(host: USize, service: USize, from: USize,
    flags: U32, events: USize, max: I32): U32
  =>
    _Net.connect_tcp(_Net.owner(), host, service, from, flags, 6, events, max)
  // ponyc 0.78.2's: the owner, and the events made, in an array it gives.
  fun pony_os_connect_tcp_7(owner: USize, host: USize, service: USize, from: USize,
    flags: U32, events: USize, max: I32): U32
  =>
    _Net.connect_tcp(owner, host, service, from, flags, 0, events, max)
  fun pony_os_connect_tcp4_7(owner: USize, host: USize, service: USize, from: USize,
    flags: U32, events: USize, max: I32): U32
  =>
    _Net.connect_tcp(owner, host, service, from, flags, 4, events, max)
  fun pony_os_connect_tcp6_7(owner: USize, host: USize, service: USize, from: USize,
    flags: U32, events: USize, max: I32): U32
  =>
    _Net.connect_tcp(owner, host, service, from, flags, 6, events, max)
  fun pony_os_recv_4(ev: USize, buf: USize, len: USize, count: USize): U8 =>
    _Net.result(try _Net.recv(ev, buf, len)? else USize.max_value() end, count)
  fun pony_os_writev_4(ev: USize, iov: USize, n: I32, count: USize): U8 =>
    _Net.result(try _Net.writev(ev, iov, n.usize())? else USize.max_value() end, count)
  fun pony_os_sendv_4(ev: USize, iov: USize, n: I32, count: USize): U8 =>
    pony_os_writev_4(ev, iov, n, count)
  fun pony_os_recvfrom_5(ev: USize, buf: USize, len: USize, ipaddr: USize,
    count: USize): U8
  =>
    if not _Asio.owned(ev) then return _Net.result(USize.max_value(), count) end
    let lenp = _State.socklen_at(_Hoof.state())
    _Hoof.store32(lenp, 28)
    _Net.sent(_Os.recvfrom(_Event.fd(ev), buf, len, _Net.dontwait(),
      ipaddr + 8, lenp), count)
  fun pony_os_sendto_5(fd: U32, buf: USize, len: USize, ipaddr: USize,
    count: USize): U8
  =>
    let alen = _Net.sockaddr_len(ipaddr + 8)
    if alen == 0 then return _Net.result(USize.max_value(), count) end
    _Net.sent(_Os.sendto(fd.usize(), buf, len, _Net.dontwait(), ipaddr + 8, alen),
      count)
  fun pony_os_udp_send(fd: U32, buf: USize, len: USize, count: USize): U8 =>
    _Net.sent(_Os.sendto(fd.usize(), buf, len, _Net.dontwait(), 0, 0), count)
  fun pony_os_udp_connect(fd: U32, host: USize, service: USize): I32 =>
    _Net.udp_connect(fd.usize(), host, service, 0)
  fun pony_os_udp_connect4(fd: U32, host: USize, service: USize): I32 =>
    _Net.udp_connect(fd.usize(), host, service, 4)
  fun pony_os_udp_connect6(fd: U32, host: USize, service: USize): I32 =>
    _Net.udp_connect(fd.usize(), host, service, 6)
  fun pony_os_socket_errno(): I32 => _Os.errno()
  fun pony_os_keepalive(fd: U32, secs: I32) => _Net.keepalive(fd.usize(), secs)
  fun pony_os_ip_string(src: USize, len: I32): USize => _Net.ip_string(src, len)
  fun pony_os_pack_ip_mreq(group: USize, iface: USize, out: USize): I32 =>
    if _Net.parse(2, group, out) and _Net.parse(2, iface, out + 4) then 0 else 22 end
  fun pony_os_pack_ipv6_mreq(group: USize, iface: U32, out: USize): I32 =>
    if not _Net.parse(_Net.af6(), group, out) then return 22 end
    _Hoof.store32(out + 16, iface)
    0
  fun pony_os_pack_in_addr(a: USize, out: USize): I32 =>
    if _Net.parse(2, a, out) then 0 else 22 end
  fun pony_os_pack_multicast_ttl(ttl: U8, out: USize): I32 =>
    ifdef freebsd then _Hoof.store8(out, ttl); 1
    else _Hoof.store32(out, ttl.u32()); 4 end
  fun pony_os_pack_multicast_loop(loop: Bool, out: USize): I32 =>
    let v: U8 = if loop then 1 else 0 end
    ifdef freebsd then _Hoof.store8(out, v); 1
    else _Hoof.store32(out, v.u32()); 4 end
  fun pony_os_socket_close(fd: U32) => _Net.close_socket(fd.usize())
  fun pony_os_socket_shutdown(fd: U32) => _Net.shutdown(fd.usize())
  fun pony_os_sockname(fd: U32, ipaddr: USize): Bool =>
    _Net.sockname(fd.usize(), ipaddr)
  fun pony_os_peername(fd: U32, ipaddr: USize): Bool =>
    _Net.peername(fd.usize(), ipaddr)
  fun pony_os_nameinfo(ipaddr: USize, rhost: USize, rserv: USize,
    reverse: Bool, service: Bool): Bool
  =>
    _Net.nameinfo(ipaddr, rhost, rserv, reverse, service)
  fun pony_os_sockopt_level(option: I32): I32 => _Net.level(option)
  fun pony_os_sockopt_option(option: I32): I32 => _Net.option(option)

  fun pony_os_stdin_setup(): Bool => _Asio.stdin_setup()
  fun pony_os_stdin_read(buf: USize, len: USize): USize =>
    _Asio.stdin_read(buf, len)

  // ---- Standard streams ----

  fun pony_os_stdout_setup() => None
  fun pony_os_stdout(): USize => 1
  fun pony_os_stderr(): USize => 2
  fun pony_os_std_flush(fp: USize) => None

  fun pony_os_std_write(fp: USize, buf: USize, len: USize) =>
    _Os.write(fp, buf, len)

  fun pony_os_std_print(fp: USize, buf: USize, len: USize) =>
    _Os.write(fp, buf, len)
    _newline(fp)

  fun _newline(fd: USize) =>
    let st = _Hoof.state()
    _Hoof.store8(_State.newline_at(st), 10)
    _Os.write(fd, _State.newline_at(st), 1)


  // ---- Numbers ----






  fun fmod(x: F64, y: F64): F64 =>
    x - ((x / y).i64().f64() * y)

  fun fmodf(x: F32, y: F32): F32 =>
    x - ((x / y).i64().f32() * y)

