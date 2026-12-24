"""
hoof's runtime: the scheduler (doc/runtime.md, section 4).

Each actor runs on one worker at a time, its behaviours each to
completion, up to 100 messages a turn.  There is one worker thread
for each CPU (or HOOF_THREADS), the main thread being worker 0, each
pinned to its CPU only with HOOF_PIN=1.

Each worker has its own run queue; an actor that a message makes
runnable goes on the queue of the worker that sent it (so a sender and
its receiver tend to share a CPU and its cache), and a worker with
nothing to do takes from the others'.  The run queues are lock-free
(after ponyc's mpmcq): a push is one exchange of the queue's back; a
pop claims the front by exchanging it with 0, which other consumers
wait out.  After a turn of 100 messages an actor with more goes to the
back of its worker's queue, or, if nothing else is waiting there, runs
again at once.  Idle workers spin a little, then sleep on a futex
(FreeBSD: _umtx_op), with a timeout that grows to 50 ms as a backstop:
a push wakes a sleeper only when the pusher's own queue already had
work, or the push came from outside the workers.

An actor's queue takes messages from any thread and gives them to one
(Vyukov's intrusive queue): a sender swaps itself in as the tail, then
links the old tail to it; the actor's worker takes from the head.  The
message taken stays the head (the queue's stub) until the next is
taken, and is freed then.  An actor's pending count decides who puts it
on the run queue: the sender that takes it from 0 to 1, or its worker,
after a turn, if messages are left.  So an actor is on the run queue or
running on one worker, never both, never two.

The program stops at quiescence: every worker idle with its run queue
empty (so no message anywhere), and no event that can bring one.

The scheduler's block (malloc'd; its address at byte 400 of the
runtime's state):
    16  the idle workers' mutex (64 bytes)
   152  workers
   160  workers idle              168  stop?
   176  a worker waiting for events?
   184  the thread key for contexts (pthread_key_t)
   192  the contexts (an array of pointers)
   200  the event layer's mutex (64 bytes)
   264  objects with finalisers (a list)   272  every actor (a list)
   280  every actor's heap (a list: hoof_heap.pony)
   288  workers that may sleep (idle, not waiting for events)
   296  the wake word (a futex)
   376  the message batches' spin lock   384  batches of free messages,
        one stack for each size (linked through each batch's first
        message's byte 16)
   304  the inject queue (actors scheduled outside the workers): back
        at 304, front at 368
   480  when the cycle detector last looked   488  every actor (a list)
An actor, after its descriptor (bytes 8 to 320 are the runtime's):
     8  queue head                16  queue tail
    24  pending messages          32  next actor on the run queue
    40  the queue's stub (24 bytes)
    64  the heap (its record: hoof_heap.pony), 184 used, 192 next_gc
   216  the GC (gc_t: 216 mark, 220 rc_mark, 224 rc, 232 local objects,
        264 foreign actors, 296 delta)
   304  pinned? (pony_actor_set_pinned)
   312  collected? (its finaliser has run; nothing of it is used again)
A worker's context (576 bytes, its address what pony_ctx gives):
     0  worker number             8  the actor it is running
    16  allocation: next byte    24  end of the chunk
    32  its thread (pthread_t)   (40-136: hoof_gc.pony)
   192  its run queue: back at 192, front at 256
   336  its sleep's timeout (ms)  344  where it last stole from
   352  a timespec, for the futex
   384  free messages of each size (8 lists)   448  their counts
   512  the slab new messages are carved from: next byte, 520 its end
   528  full turns run (every 16th, events are polled for)
   536  free heap chunks (hoof_heap.pony)
"""

use @pthread_create[I32](thread: USize, attr: USize, start: USize, arg: USize)
use @pthread_join[I32](thread: USize, result: USize)
use @pthread_mutex_init[I32](m: USize, attr: USize)
use @pthread_mutex_lock[I32](m: USize)
use @pthread_mutex_unlock[I32](m: USize)
use @pthread_key_create[I32](key: USize, destructor: USize)
use @pthread_setspecific[I32](key: U32, value: USize)
use @pthread_getspecific[USize](key: U32)
use @pthread_self[USize]()
use @pthread_setaffinity_np[I32](thread: USize, size: USize, set: USize)
use @sysconf[I64](name: I32)
use @malloc[USize](size: USize)
use @calloc[USize](n: USize, size: USize)
use @free[None](p: USize)
use @getenv[USize](name: Pointer[U8] tag)

primitive _Sched
  // ---- The block ----

  fun block(): USize =>
    """The scheduler's block, made on first use (before any thread)."""
    let b = _Hoof.load64(_Hoof.state() + 400)
    if b != 0 then b else _make_block() end

  fun _make_block(): USize =>
    let st = _Hoof.state()
    var b = _Hoof.load64(st + 400)
    if b == 0 then
      b = @calloc(1, 512)
      @pthread_mutex_init(b + 16, 0)
      @pthread_mutex_init(b + 200, 0)
      @pthread_key_create(b + 184, 0)
      _Hoof.store64(b + 152, 1)
      q_init(b + 304)
      _Hoof.store64(st + 400, b)
    end
    b

  fun lock(b: USize) =>
    @pthread_mutex_lock(b + 16)

  fun unlock(b: USize) =>
    @pthread_mutex_unlock(b + 16)

  fun io_lock() =>
    @pthread_mutex_lock(block() + 200)

  fun io_unlock() =>
    @pthread_mutex_unlock(block() + 200)

  // ---- Contexts ----

  fun new_context(n: USize): USize =>
    let c = @calloc(1, 576)
    _Hoof.store64(c, n)
    q_init(c + 192)
    _Hoof.store64(c + 336, 1)
    _Hoof.store64(c + 344, n)
    c

  fun ctx(): USize =>
    """
    The current worker's context (0 before the workers start): the
    thread's own word (thread-local storage, so one load).
    """
    _Hoof.tls_get()

  // ---- Messages ----

  // Messages come from per-worker free lists, one for each size (32 <<
  // the index at the message's byte 0, for indices 0 to 7).  A worker
  // that has freed 256 of a size hands them, as a batch, to a stack
  // shared by all (under a spin lock: one take or give per 256
  // messages); a worker with none takes a batch, else mallocs.  (A
  // sender and its receiver on different workers move messages one way.)

  fun alloc_msg(size: USize): USize =>
    let c = ctx()
    var k: USize = 0
    while (USize(32) << k) < size do k = k + 1 end
    if (c == 0) or (k >= 8) then return @malloc(size) end
    let head = c + 384 + (k * 8)
    var m = _Hoof.load64(head)
    if m == 0 then
      let b = block()
      _spin_lock(b + 376)
      m = _Hoof.load64(b + 384 + (k * 8))
      if m != 0 then _Hoof.store64(b + 384 + (k * 8), _Hoof.load64(m + 16)) end
      _Hoof.store64(b + 376, 0)
      if m == 0 then return _carve(c, USize(32) << k) end
      _Hoof.store64(c + 448 + (k * 8), 256)
    end
    _Hoof.store64(head, _Hoof.load64(m + 8))
    _Hoof.store64(c + 448 + (k * 8), _Hoof.load64(c + 448 + (k * 8)) - 1)
    m

  fun free_msg(c: USize, m: USize) =>
    let k = _Hoof.load32(m).usize()
    if (c == 0) or (k >= 8) then @free(m); return end
    let head = c + 384 + (k * 8)
    let count = c + 448 + (k * 8)
    _Hoof.store64(m + 8, _Hoof.load64(head))
    _Hoof.store64(head, m)
    let n = _Hoof.load64(count) + 1
    if n < 256 then
      _Hoof.store64(count, n)
    else
      let b = block()
      _spin_lock(b + 376)
      _Hoof.store64(m + 16, _Hoof.load64(b + 384 + (k * 8)))
      _Hoof.store64(b + 384 + (k * 8), m)
      _Hoof.store64(b + 376, 0)
      _Hoof.store64(head, 0)
      _Hoof.store64(count, 0)
    end

  fun _carve(c: USize, size: USize): USize =>
    """A new message from the worker's 64 KiB slab (a new one when full)."""
    var p = _Hoof.load64(c + 512)
    if (p + size) > _Hoof.load64(c + 520) then
      p = @malloc(65536)
      _Hoof.store64(c + 520, p + 65536)
    end
    _Hoof.store64(c + 512, p + size)
    p

  fun _spin_lock(w: USize) =>
    while _Hoof.cas64(w, 0, 1) != 0 do _Hoof.pause() end

  // ---- Actors ----

  fun init_actor(a: USize) =>
    """An actor's queue: empty, its stub both head and tail."""
    let stub = a + 40
    _Hoof.store64(stub + 8, 0)
    _Hoof.store64(a + 8, stub)
    _Hoof.store64(a + 16, stub)
    _Hoof.store64(a + 24, 0)
    _Hoof.store64(a + 32, 0)

  fun note(list: USize, obj: USize) =>
    """Put obj on a list of the block's (a lock-free stack of pairs)."""
    let node = @malloc(16)
    _Hoof.store64(node + 8, obj)
    var head = _Hoof.load64(list)
    while true do
      _Hoof.store64(node, head)
      let was = _Hoof.cas64(list, head, node)
      if was == head then break end
      head = was
    end

  fun finalise(list: USize) =>
    """
    Run the finaliser of each object on a list (descriptor byte 88),
    taking the list each time, until finalisers make no more such
    objects.
    """
    var node = _Hoof.xchg64(list, 0)
    while node != 0 do
      while node != 0 do
        let obj = _Hoof.load64(node + 8)
        let fin = _Hoof.load64(_Hoof.load64(obj) + 88)
        if fin != 0 then _Hoof.call2(fin, obj, 0) end
        node = _Hoof.load64(node)
      end
      node = _Hoof.xchg64(list, 0)
    end

  fun finalise_actors(list: USize) =>
    """The finalisers of the actors not collected already."""
    var node = _Hoof.xchg64(list, 0)
    while node != 0 do
      let a = _Hoof.load64(node + 8)
      if _Hoof.load64(a + 312) == 0 then
        _Hoof.store64(a + 312, 1)
        let fin = _Hoof.load64(_Hoof.load64(a) + 88)
        if fin != 0 then _Hoof.call2(fin, a, 0) end
      end
      node = _Hoof.load64(node)
    end

  fun send(to: USize, first: USize, last: USize, count: USize) =>
    """
    Put the messages first..last (count of them, linked through byte 8)
    on to's queue; schedule it if it had none.
    """
    let b = block()
    if _Hoof.load64(to + 312) != 0 then
      // A collected actor (the cycle detector's): the messages go.
      var m = first
      while true do
        let next = _Hoof.load64(m + 8)
        free_msg(ctx(), m)
        if m == last then break end
        m = next
      end
      return
    end
    _Hoof.store64(last + 8, 0)
    let prev = _Hoof.xchg64(to + 16, last)
    _Hoof.store64(prev + 8, first)
    if _Hoof.add64(to + 24, count) == 0 then schedule(to) end

  fun schedule(a: USize) =>
    """
    A runnable actor: onto this worker's queue (the inject queue outside
    the workers).  A sleeping worker is woken if this one has more than
    it will do next.
    """
    let b = block()
    let c = ctx()
    let was_empty = if c != 0 then q_push(c + 192, a) else q_push(b + 304, a) end
    if ((c == 0) or not was_empty) and (_Hoof.load64(b + 288) > 0) then
      wake(b, 1)
    end

  // ---- Run queues ----
  // A queue: its back (the address the next push writes: its front's,
  // when empty, else the last actor's link) and, 64 bytes on, its front.
  // An actor's link is its byte 32.

  fun q_init(q: USize) =>
    _Hoof.store64(q, q + 64)
    _Hoof.store64(q + 64, 0)

  fun q_empty(q: USize): Bool => _Hoof.load64(q) == (q + 64)

  fun q_push(q: USize, a: USize): Bool =>
    """Put an actor at the back; whether the queue was empty."""
    _Hoof.store64(a + 32, 0)
    let prev = _Hoof.xchg64(q, a + 32)
    _Hoof.store64(prev, a)
    prev == (q + 64)

  fun q_pop(q: USize): USize =>
    """
    The actor at the front, or 0 if the queue is empty.  Claim the front
    by taking it (exchanging it with 0); hand on its successor, or, if
    it is the last, empty the queue by moving the back to the front
    (which fails if a push has just put another after it: then give it
    back and try again).  Spins while another consumer holds the claim,
    or a push to the empty queue has not yet written the front.
    """
    while true do
      if q_empty(q) then return 0 end
      var first: USize = 0
      if _Hoof.load64(q + 64) != 0 then first = _Hoof.xchg64(q + 64, 0) end
      if first != 0 then
        let next = _Hoof.load64(first + 32)
        if next != 0 then
          _Hoof.store64(q + 64, next)
          return first
        end
        if _Hoof.cas64(q, first + 32, q + 64) == (first + 32) then return first end
        _Hoof.store64(q + 64, first)
      end
      _Hoof.pause()
    end
    0

  // ---- Sleeping ----

  fun wake(b: USize, k: USize) =>
    """Wake up to k sleeping workers (the wake word changes)."""
    _Hoof.add64(b + 296, 1)
    _Os.wake(b + 296, k)

  fun sleep(b: USize, c: USize, seen: USize) =>
    """
    Sleep until woken, unless the wake word has changed since it read
    `seen`; at most the context's timeout, which doubles each time (to
    50 ms) until the worker finds work.
    """
    let ms = _Hoof.load64(c + 336)
    let ts = c + 352
    _Hoof.store64(ts, ms / 1000)
    _Hoof.store64(ts + 8, (ms % 1000) * 1_000_000)
    _Os.wait(b + 296, (seen and 0xFFFF_FFFF).u32(), ts)
    _Hoof.store64(c + 336, (ms * 2).min(50))

  fun take(c: USize, a: USize): USize =>
    """
    The next message of an actor whose pending count says it has one:
    it becomes the head, and the old head is freed.  A sender may have
    swapped in the tail but not yet linked it: wait for the link.
    """
    let head = _Hoof.load64(a + 8)
    var next = _Hoof.load64(head + 8)
    while next == 0 do
      _Hoof.pause()
      next = _Hoof.load64(head + 8)
    end
    _Hoof.store64(a + 8, next)
    if head != (a + 40) then free_msg(c, head) end
    next

  fun run(c: USize, a: USize): Bool =>
    """
    A turn of an actor: up to 100 messages.  After the last message of
    the turn, the actor is no longer ours once its count is lowered (a
    sender may schedule it at once), so nothing touches it after that.
    True if messages are left (the actor is still this worker's).
    """
    _Hoof.store64(c + 8, a)
    let b = block()
    let dispatch = _Hoof.load64(_Hoof.load64(a) + 80)
    var n: USize = 0
    while true do
      let m = take(c, a)
      // The GC's messages are the runtime's; the rest, the actor's.
      let id = _Hoof.load32(m + 4)
      if id == _Gc.acquire_id() then _Gc.acquire(a, _Hoof.load64(m + 16))
      elseif id == _Gc.release_id() then _Gc.release(a, _Hoof.load64(m + 16))
      else
        _Hoof.call3(dispatch, c, a, m)
        // libponyrt's try_gc: a collection at the behaviour's end.
        if _Hoof.load64(a + 184) > _Hoof.load64(a + 192) then _Gc.collect(c, a) end
      end
      n = n + 1
      let left = _Hoof.add64(a + 24, USize.max_value()) - 1
      if left == 0 then
        // Nothing to do, and no one holds a reference to it (no actor, no
        // event): it can never run again, so it is collected
        // (libponyrt's reaping with the cycle detector off).
        if (_Hoof.load64(a + 224) == 0) and (_Hoof.load64(a + 304) == 0) then
          _Gc.reap(c, a)
        end
      end
      if left == 0 then break end
      if n == 100 then
        _Hoof.store64(c + 8, 0)
        return true
      end
    end
    _Hoof.store64(c + 8, 0)
    false

  // ---- Workers ----

  fun worker(c: USize) =>
    """
    Run actors: this worker's own first, then the inject queue's, then
    others' (stealing).  With none, spin a little, then go idle.
    """
    let b = block()
    let own = c + 192
    while true do
      var a = find(b, c)
      var spins: USize = 0
      while (a == 0) and (spins < 100) do
        _Hoof.pause()
        a = find(b, c)
        spins = spins + 1
      end
      if a == 0 then
        if idle(b, c) then continue else return end
      end
      _Hoof.store64(c + 336, 1)
      // More here than this worker will do next: wake a sleeper to steal.
      if (not q_empty(own)) and (_Hoof.load64(b + 288) > 0) then wake(b, 1) end
      while run(c, a) do
        // Now and then, with no worker waiting for events, look for them.
        let turns = _Hoof.load64(c + 528) + 1
        _Hoof.store64(c + 528, turns)
        if ((turns and 15) == 0) and (_Hoof.load64(b + 176) == 0) then poll(b) end
        // Its turn is over: the next actor's, if there is one.
        var next = q_pop(own)
        if next == 0 then next = q_pop(b + 304) end
        if next != 0 then
          q_push(own, a)
          a = next
        end
      end
    end

  fun poll(b: USize) =>
    """Events, without blocking, if no worker is waiting for them."""
    if not _Asio.any() then return end
    lock(b)
    if _Hoof.load64(b + 176) != 0 then unlock(b); return end
    _Hoof.store64(b + 176, 1)
    unlock(b)
    _Asio.poll()
    lock(b)
    _Hoof.store64(b + 176, 0)
    unlock(b)

  fun find(b: USize, c: USize): USize =>
    """An actor to run: this worker's, injected, or another worker's."""
    var a = q_pop(c + 192)
    if a != 0 then return a end
    a = q_pop(b + 304)
    if a != 0 then return a end
    let n = _Hoof.load64(b + 152)
    if n < 2 then return 0 end
    let cs = _Hoof.load64(b + 192)
    var k: USize = 1
    var from = _Hoof.load64(c + 344)
    while k < n do
      from = from + 1
      if from >= n then from = 0 end
      if from != _Hoof.load64(c) then
        a = q_pop(_Hoof.load64(cs + (from * 8)) + 192)
        if a != 0 then
          _Hoof.store64(c + 344, from)
          return a
        end
      end
      k = k + 1
    end
    0

  fun any_work(b: USize, c: USize): Bool =>
    if not (q_empty(b + 304) and q_empty(c + 192)) then return true end
    let n = _Hoof.load64(b + 152)
    if n < 2 then return false end
    let cs = _Hoof.load64(b + 192)
    var i: USize = 0
    while i < n do
      if not q_empty(_Hoof.load64(cs + (i * 8)) + 192) then return true end
      i = i + 1
    end
    false

  fun idle(b: USize, c: USize): Bool =>
    """
    Nothing to run.  Decided under the idle workers' mutex, the wake word
    read first (so a wake after it is not missed), and counting this
    worker idle:
    - if no other worker is waiting for events and events can come (or
      some are watched and a worker is still busy), wait for them;
    - if every worker is idle, every run queue empty and no event can
      come, nothing can ever run again: stop (false);
    - first, if every worker is idle and events can come: a still
      picture, for the cycle detector;
    - else sleep until woken.
    No message is counted in flight: a message is in an actor's queue,
    and an actor with messages is on a run queue or running, so with
    every worker idle and every run queue empty there is none (the
    worker waiting for events sends with the I/O lock held).
    """
    _Hoof.add64(b + 288, 1)   // (before the wake word is read)
    let seen = _Hoof.load64(b + 296)
    _Hoof.add64(b + 160, 1)
    let n = _Hoof.load64(b + 152)
    lock(b)
    if _Hoof.load64(b + 168) != 0 then
      unlock(b)
      _Hoof.add64(b + 160, USize.max_value())
      _Hoof.add64(b + 288, USize.max_value())
      return false
    end
    if any_work(b, c) then
      unlock(b)
      _Hoof.add64(b + 160, USize.max_value())
      _Hoof.add64(b + 288, USize.max_value())
      return true
    end
    var all = _Hoof.load64(b + 160) == n
    if all and _Asio.live() then
      // A still picture for the cycle detector (its messages go to this
      // worker's queue).  The worker waiting for events, if any, sends
      // with the I/O lock held.
      unlock(b)
      io_lock()
      lock(b)
      let still = (_Hoof.load64(b + 160) == n) and not any_work(b, c)
      unlock(b)
      if still then _Cycle.detect(c) end
      io_unlock()
      if not q_empty(c + 192) then
        _Hoof.add64(b + 160, USize.max_value())
        _Hoof.add64(b + 288, USize.max_value())
        return true
      end
      lock(b)
      if (_Hoof.load64(b + 168) != 0) or any_work(b, c) then
        unlock(b)
        _Hoof.add64(b + 160, USize.max_value())
        _Hoof.add64(b + 288, USize.max_value())
        return true
      end
      all = _Hoof.load64(b + 160) == n
    end
    if (_Hoof.load64(b + 176) == 0) and (_Asio.live() or (_Asio.watched() and not all))
    then
      // This worker waits for events, the mutex released.
      _Hoof.store64(b + 176, 1)
      unlock(b)
      _Hoof.add64(b + 288, USize.max_value())
      let more = _Asio.wait()
      lock(b)
      _Hoof.store64(b + 176, 0)
      if (_Hoof.load64(b + 160) == n) and ((not more) or not _Asio.live())
        and not any_work(b, c)
      then
        _Hoof.store64(b + 168, 1)
        wake(b, USize.max_value() >> 33)
      end
      unlock(b)
      _Hoof.add64(b + 160, USize.max_value())
      return true
    end
    if all and (_Hoof.load64(b + 176) == 0) and not _Asio.live() then
      _Hoof.store64(b + 168, 1)
      wake(b, USize.max_value() >> 33)
      unlock(b)
      _Hoof.add64(b + 160, USize.max_value())
      _Hoof.add64(b + 288, USize.max_value())
      return false
    end
    unlock(b)
    sleep(b, c, seen)
    _Hoof.add64(b + 160, USize.max_value())
    _Hoof.add64(b + 288, USize.max_value())
    true

  fun many(): Bool => _Hoof.load64(block() + 152) > 1

  fun threads(): USize =>
    """The workers: --ponymaxthreads, else default_threads()."""
    let opt = _Options.threads()
    if opt > 0 then opt else default_threads() end

  fun default_threads(): USize =>
    """HOOF_THREADS, else the number of CPUs online."""
    let e = @getenv("HOOF_THREADS".cpointer())
    if e != 0 then
      var n: USize = 0
      var p = e
      while (_Hoof.load8(p) >= '0') and (_Hoof.load8(p) <= '9') do
        n = (n * 10) + (_Hoof.load8(p) - '0').usize()
        p = p + 1
      end
      if n > 0 then return n end
    end
    cpus()

  fun cpus(): USize =>
    """The number of CPUs online."""
    let n = ifdef freebsd then @sysconf(58) else @sysconf(84) end
    if n > 0 then n.usize() else 1 end

  fun pinning(): Bool =>
    """
    HOOF_PIN=1: pin each worker to its CPU.  Not by default: on a shared
    host, a pinned thread can't move away from a busy neighbour.
    """
    let e = @getenv("HOOF_PIN".cpointer())
    (e != 0) and (_Hoof.load8(e) == '1')

  fun pin(thread: USize, cpu: USize) =>
    """Pin a thread to a CPU (the first 256 only), if asked to."""
    if (cpu >= 256) or not pinning() then return end
    let set = @calloc(1, 32)
    _Hoof.store8(set + (cpu / 8), U8(1) << (cpu % 8).u8())
    @pthread_setaffinity_np(thread, 32, set)
    @free(set)

  fun early_context() =>
    """Worker 0's context, before the workers start (pony_init)."""
    if _Hoof.tls_get() == 0 then _Hoof.tls_set(new_context(0)) end

  fun start(): Bool =>
    """Make the workers, be worker 0, and wait for the others."""
    let b = block()
    let n = threads()
    _Hoof.store64(b + 152, n)
    let cs = @calloc(n, 8)
    _Hoof.store64(b + 192, cs)
    var i: USize = 0
    while i < n do
      // (Worker 0's made early.)
      let c = if (i == 0) and (_Hoof.tls_get() != 0) then _Hoof.tls_get()
        else new_context(i) end
      _Hoof.store64(cs + (i * 8), c)
      i = i + 1
    end
    let c0 = _Hoof.load64(cs)
    @pthread_setspecific(_Hoof.load32(b + 184), c0)
    _Hoof.tls_set(c0)
    _Hoof.store64(c0 + 32, @pthread_self())
    if n > 1 then pin(@pthread_self(), 0) end
    i = 1
    while i < n do
      let c = _Hoof.load64(cs + (i * 8))
      @pthread_create(c + 32, 0, _Hoof.worker_entry(), c)
      pin(_Hoof.load64(c + 32), i)
      i = i + 1
    end
    worker(c0)
    i = 1
    while i < n do
      @pthread_join(_Hoof.load64(_Hoof.load64(cs + (i * 8)) + 32), 0)
      i = i + 1
    end
    // With no collector yet, finalisers run when the program ends: the
    // actors', then the other objects'.
    // Signals still registered go back to their default handling before
    // the finalisers run (as libponyrt's dispatch-exit sweep).
    _Asio.reset_signals()
    finalise_actors(b + 272)
    _Heap.finalise_all(b + 280)
    finalise(b + 264)
    true

  fun worker_main(c: USize): USize =>
    """A worker thread's start: its context, then work."""
    @pthread_setspecific(_Hoof.load32(block() + 184), c)
    _Hoof.tls_set(c)
    worker(c)
    0
