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

The scheduler's block: _SchedBlock, below.
An actor's runtime header: _Actor, below.
A worker's context: _Ctx, below.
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

primitive _Msg
  """
  A message: a header, then its arguments (pony_msg_t).  In a free
  batch, the body's first word links batches.
  """
  // 0: its size class (32 << index bytes)
  fun index(m: USize): U32 => _Hoof.load32(m)
  fun set_index(m: USize, v: U32) => _Hoof.store32(m, v)
  // 4: its behaviour's id
  fun id(m: USize): U32 => _Hoof.load32(m + 4)
  fun set_id(m: USize, v: U32) => _Hoof.store32(m + 4, v)
  // 8: the next message (in a queue, a send, a free list)
  fun next(m: USize): USize => _Hoof.load64(m + 8)
  fun set_next(m: USize, v: USize) => _Hoof.store64(m + 8, v)
  // 16: the first word of its arguments
  fun body(m: USize): USize => _Hoof.load64(m + 16)
  fun set_body(m: USize, v: USize) => _Hoof.store64(m + 16, v)
  // 24: an _event_notify message's flags
  fun event_flags(m: USize): U32 => _Hoof.load32(m + 24)
  fun set_event_flags(m: USize, v: U32) => _Hoof.store32(m + 24, v)
  // 28: and its argument
  fun event_arg(m: USize): U32 => _Hoof.load32(m + 28)
  fun set_event_arg(m: USize, v: U32) => _Hoof.store32(m + 28, v)

primitive _Node
  """
  A node of one of the scheduler block's lists (finalisers, actors).
  """
  // 0: the next node
  fun next(node: USize): USize => _Hoof.load64(node)
  fun set_next(node: USize, v: USize) => _Hoof.store64(node, v)
  // 8: what it holds
  fun obj(node: USize): USize => _Hoof.load64(node + 8)
  fun set_obj(node: USize, v: USize) => _Hoof.store64(node + 8, v)

primitive _RunQueue
  """
  A run queue (after ponyc's mpmcq): its back, the address the next push
  writes (its front's when empty, else the last actor's link), and 64
  bytes on, its front.  An actor's link is _Actor.run_link_at.
  """
  // 0: the address the next push writes
  fun back(q: USize): USize => _Hoof.load64(q)
  fun set_back(q: USize, v: USize) => _Hoof.store64(q, v)
  fun back_at(q: USize): USize => q
  // 64: the first actor
  fun front(q: USize): USize => _Hoof.load64(q + 64)
  fun set_front(q: USize, v: USize) => _Hoof.store64(q + 64, v)
  // 64: where the front is (the back, when empty)
  fun front_at(q: USize): USize => q + 64

primitive _SchedBlock
  """
  The scheduler's block (malloc'd; its address at byte 400 of the
  runtime's state).
  """
  // 152: the number of workers
  fun workers(b: USize): USize => _Hoof.load64(b + 152)
  fun set_workers(b: USize, v: USize) => _Hoof.store64(b + 152, v)
  // 160: workers idle
  fun idle(b: USize): USize => _Hoof.load64(b + 160)
  fun set_idle(b: USize, v: USize) => _Hoof.store64(b + 160, v)
  fun idle_at(b: USize): USize => b + 160
  // 168: stop?
  fun stop(b: USize): USize => _Hoof.load64(b + 168)
  fun set_stop(b: USize, v: USize) => _Hoof.store64(b + 168, v)
  // 176: a worker waiting for events?
  fun waiter(b: USize): USize => _Hoof.load64(b + 176)
  fun set_waiter(b: USize, v: USize) => _Hoof.store64(b + 176, v)
  // 184: the thread key for contexts (pthread_key_t)
  fun ctx_key(b: USize): U32 => _Hoof.load32(b + 184)
  fun set_ctx_key(b: USize, v: U32) => _Hoof.store32(b + 184, v)
  // 192: the contexts (an array of pointers)
  fun contexts(b: USize): USize => _Hoof.load64(b + 192)
  fun set_contexts(b: USize, v: USize) => _Hoof.store64(b + 192, v)
  // 288: workers that may sleep (idle, not waiting for events)
  fun sleepy(b: USize): USize => _Hoof.load64(b + 288)
  fun set_sleepy(b: USize, v: USize) => _Hoof.store64(b + 288, v)
  fun sleepy_at(b: USize): USize => b + 288
  // 296: the wake word (a futex)
  fun wake(b: USize): USize => _Hoof.load64(b + 296)
  fun set_wake(b: USize, v: USize) => _Hoof.store64(b + 296, v)
  fun wake_at(b: USize): USize => b + 296
  // 376: the message batches' spin lock
  fun batch_lock(b: USize): USize => _Hoof.load64(b + 376)
  fun set_batch_lock(b: USize, v: USize) => _Hoof.store64(b + 376, v)
  fun batch_lock_at(b: USize): USize => b + 376
  // 16: the idle workers' mutex (64 bytes)
  fun idle_mutex_at(b: USize): USize => b + 16
  // 184: where pthread_key_create puts the key
  fun ctx_key_at(b: USize): USize => b + 184
  // 200: the event layer's mutex (64 bytes)
  fun io_mutex_at(b: USize): USize => b + 200
  // 264: objects with finalisers (a list)
  fun finalisers_at(b: USize): USize => b + 264
  // 272: actors with finalisers (a list)
  fun actors_final_at(b: USize): USize => b + 272
  // 280: every actor's heap (a list: hoof_heap.pony)
  fun heaps_at(b: USize): USize => b + 280
  // 304: the inject queue (actors scheduled outside the workers): back here,
  //   front 64 on
  fun inject_at(b: USize): USize => b + 304
  // 384: batches of free messages, a stack for each size (linked through the
  //   first message byte 16)
  fun batches_at(b: USize): USize => b + 384
  // 480: when the cycle detector last looked (ns)
  fun cycle_last_at(b: USize): USize => b + 480
  // 488: every actor (a list)
  fun every_actor_at(b: USize): USize => b + 488

primitive _Actor
  """
  An actor's runtime header, after its descriptor (bytes 8 to 320),
  laid out as libponyrt's pony_actor_t, which C code built against its
  headers looks into (heap_t's used and next_gc, gc_t).
  """
  // 8: its message queue: head
  fun q_head(a: USize): USize => _Hoof.load64(a + 8)
  fun set_q_head(a: USize, v: USize) => _Hoof.store64(a + 8, v)
  // 16: tail
  fun q_tail(a: USize): USize => _Hoof.load64(a + 16)
  fun set_q_tail(a: USize, v: USize) => _Hoof.store64(a + 16, v)
  fun q_tail_at(a: USize): USize => a + 16
  // 24: messages pending
  fun pending(a: USize): USize => _Hoof.load64(a + 24)
  fun set_pending(a: USize, v: USize) => _Hoof.store64(a + 24, v)
  fun pending_at(a: USize): USize => a + 24
  // 32: the next actor on a run queue
  fun next_run(a: USize): USize => _Hoof.load64(a + 32)
  fun set_next_run(a: USize, v: USize) => _Hoof.store64(a + 32, v)
  // 64: its heap (the record: hoof_heap.pony)
  fun heap(a: USize): USize => _Hoof.load64(a + 64)
  fun set_heap(a: USize, v: USize) => _Hoof.store64(a + 64, v)
  // 184: heap_t's used: bytes allocated since the last collection, and live
  fun heap_used(a: USize): USize => _Hoof.load64(a + 184)
  fun set_heap_used(a: USize, v: USize) => _Hoof.store64(a + 184, v)
  // 192: heap_t's next_gc: collect past this
  fun heap_next_gc(a: USize): USize => _Hoof.load64(a + 192)
  fun set_heap_next_gc(a: USize, v: USize) => _Hoof.store64(a + 192, v)
  // 224: gc_t's rc: the count others hold
  fun rc(a: USize): USize => _Hoof.load64(a + 224)
  fun set_rc(a: USize, v: USize) => _Hoof.store64(a + 224, v)
  // 304: pinned? (pony_actor_set_pinned)
  fun pinned(a: USize): USize => _Hoof.load64(a + 304)
  fun set_pinned(a: USize, v: USize) => _Hoof.store64(a + 304, v)
  // 312: collected? (its finaliser has run; nothing of it is used again)
  fun collected(a: USize): USize => _Hoof.load64(a + 312)
  fun set_collected(a: USize, v: USize) => _Hoof.store64(a + 312, v)
  // 32: where a run queue links it (next_run)
  fun run_link_at(a: USize): USize => a + 32
  // 40: its queue's stub (24 bytes)
  fun stub_at(a: USize): USize => a + 40
  // 216: its GC state (gc_t: 216 mark, 220 rc_mark, 224 rc, 232 local objects,
  //   264 foreign actors, 296 delta)
  fun gc_at(a: USize): USize => a + 216
  // 232: the objects it knows of (a map)
  fun local_at(a: USize): USize => a + 232
  // 264: the actors it knows of (a map)
  fun foreign_at(a: USize): USize => a + 264

primitive _Ctx
  """
  A worker's context (576 bytes; its address is what pony_ctx gives).
  Offsets 40 to 136 are the GC's.
  """
  // 0: worker number
  fun worker(c: USize): USize => _Hoof.load64(c)
  fun set_worker(c: USize, v: USize) => _Hoof.store64(c, v)
  // 8: the actor it is running
  fun running(c: USize): USize => _Hoof.load64(c + 8)
  fun set_running(c: USize, v: USize) => _Hoof.store64(c + 8, v)
  // 16: allocation: the chunk's next byte
  fun alloc_next(c: USize): USize => _Hoof.load64(c + 16)
  fun set_alloc_next(c: USize, v: USize) => _Hoof.store64(c + 16, v)
  // 24: the chunk's end
  fun alloc_end(c: USize): USize => _Hoof.load64(c + 24)
  fun set_alloc_end(c: USize, v: USize) => _Hoof.store64(c + 24, v)
  // 32: its thread (pthread_t)
  fun thread(c: USize): USize => _Hoof.load64(c + 32)
  fun set_thread(c: USize, v: USize) => _Hoof.store64(c + 32, v)
  // 40: what tracing does: 1 send, 2 receive, 3 mark
  fun trace_mode(c: USize): USize => _Hoof.load64(c + 40)
  fun set_trace_mode(c: USize, v: USize) => _Hoof.store64(c + 40, v)
  // 48: the message's target
  fun trace_target(c: USize): USize => _Hoof.load64(c + 48)
  fun set_trace_target(c: USize, v: USize) => _Hoof.store64(c + 48, v)
  // 56: the trace stack: pairs of object and trace function
  fun stack(c: USize): USize => _Hoof.load64(c + 56)
  fun set_stack(c: USize, v: USize) => _Hoof.store64(c + 56, v)
  // 64: the trace stack's count
  fun stack_count(c: USize): USize => _Hoof.load64(c + 64)
  fun set_stack_count(c: USize, v: USize) => _Hoof.store64(c + 64, v)
  // 72: its capacity
  fun stack_cap(c: USize): USize => _Hoof.load64(c + 72)
  fun set_stack_cap(c: USize, v: USize) => _Hoof.store64(c + 72, v)
  // 112: visited (object, function) pairs: the slots
  fun visited(c: USize): USize => _Hoof.load64(c + 112)
  fun set_visited(c: USize, v: USize) => _Hoof.store64(c + 112, v)
  // 120: their count
  fun visited_count(c: USize): USize => _Hoof.load64(c + 120)
  fun set_visited_count(c: USize, v: USize) => _Hoof.store64(c + 120, v)
  // 128: their capacity
  fun visited_cap(c: USize): USize => _Hoof.load64(c + 128)
  fun set_visited_cap(c: USize, v: USize) => _Hoof.store64(c + 128, v)
  // 336: its sleep's timeout (ms)
  fun sleep_ms(c: USize): USize => _Hoof.load64(c + 336)
  fun set_sleep_ms(c: USize, v: USize) => _Hoof.store64(c + 336, v)
  // 344: where it last stole from
  fun stole_from(c: USize): USize => _Hoof.load64(c + 344)
  fun set_stole_from(c: USize, v: USize) => _Hoof.store64(c + 344, v)
  // 512: the slab new messages are carved from: next byte
  fun slab_next(c: USize): USize => _Hoof.load64(c + 512)
  fun set_slab_next(c: USize, v: USize) => _Hoof.store64(c + 512, v)
  // 520: the slab's end
  fun slab_end(c: USize): USize => _Hoof.load64(c + 520)
  fun set_slab_end(c: USize, v: USize) => _Hoof.store64(c + 520, v)
  // 528: full turns run (every 16th, events are polled for)
  fun turns(c: USize): USize => _Hoof.load64(c + 528)
  fun set_turns(c: USize, v: USize) => _Hoof.store64(c + 528, v)
  // 536: free heap chunks (hoof_heap.pony)
  fun free_chunks(c: USize): USize => _Hoof.load64(c + 536)
  fun set_free_chunks(c: USize, v: USize) => _Hoof.store64(c + 536, v)
  // 32: where pthread_create puts its thread
  fun thread_at(c: USize): USize => c + 32
  // 80: the acquires map
  fun acquires_at(c: USize): USize => c + 80
  // 192: its run queue: back here, front 64 bytes on
  fun run_queue_at(c: USize): USize => c + 192
  // 352: a timespec, for the futex
  fun timespec_at(c: USize): USize => c + 352
  // 384: free messages of each size (8 lists)
  fun free_msgs_at(c: USize): USize => c + 384
  // 448: their counts
  fun free_counts_at(c: USize): USize => c + 448

primitive _Sched
  // ---- The block ----

  fun block(): USize =>
    """The scheduler's block, made on first use (before any thread)."""
    let b = _State.sched(_Hoof.state())
    if b != 0 then b else _make_block() end

  fun _make_block(): USize =>
    let st = _Hoof.state()
    var b = _State.sched(st)
    if b == 0 then
      b = @calloc(1, 512)
      @pthread_mutex_init(_SchedBlock.idle_mutex_at(b), 0)
      @pthread_mutex_init(_SchedBlock.io_mutex_at(b), 0)
      @pthread_key_create(_SchedBlock.ctx_key_at(b), 0)
      _SchedBlock.set_workers(b, 1)
      q_init(_SchedBlock.inject_at(b))
      _State.set_sched(st, b)
    end
    b

  fun lock(b: USize) =>
    @pthread_mutex_lock(_SchedBlock.idle_mutex_at(b))

  fun unlock(b: USize) =>
    @pthread_mutex_unlock(_SchedBlock.idle_mutex_at(b))

  fun io_lock() =>
    @pthread_mutex_lock(_SchedBlock.io_mutex_at(block()))

  fun io_unlock() =>
    @pthread_mutex_unlock(_SchedBlock.io_mutex_at(block()))

  // ---- Contexts ----

  fun new_context(n: USize): USize =>
    let c = @calloc(1, 576)
    _Ctx.set_worker(c, n)
    q_init(_Ctx.run_queue_at(c))
    _Ctx.set_sleep_ms(c, 1)
    _Ctx.set_stole_from(c, n)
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
    let head = _Ctx.free_msgs_at(c) + (k * 8)
    var m = _Hoof.load64(head)
    if m == 0 then
      let b = block()
      _spin_lock(_SchedBlock.batch_lock_at(b))
      m = _Hoof.load64(_SchedBlock.batches_at(b) + (k * 8))
      if m != 0 then
        _Hoof.store64(_SchedBlock.batches_at(b) + (k * 8), _Msg.body(m))
      end
      _SchedBlock.set_batch_lock(b, 0)
      if m == 0 then return _carve(c, USize(32) << k) end
      _Hoof.store64(_Ctx.free_counts_at(c) + (k * 8), 256)
    end
    _Hoof.store64(head, _Msg.next(m))
    let fc = _Ctx.free_counts_at(c) + (k * 8)
    _Hoof.store64(fc, _Hoof.load64(fc) - 1)
    m

  fun free_msg(c: USize, m: USize) =>
    let k = _Msg.index(m).usize()
    if (c == 0) or (k >= 8) then @free(m); return end
    let head = _Ctx.free_msgs_at(c) + (k * 8)
    let count = _Ctx.free_counts_at(c) + (k * 8)
    _Msg.set_next(m, _Hoof.load64(head))
    _Hoof.store64(head, m)
    let n = _Hoof.load64(count) + 1
    if n < 256 then
      _Hoof.store64(count, n)
    else
      let b = block()
      _spin_lock(_SchedBlock.batch_lock_at(b))
      _Msg.set_body(m, _Hoof.load64(_SchedBlock.batches_at(b) + (k * 8)))
      _Hoof.store64(_SchedBlock.batches_at(b) + (k * 8), m)
      _SchedBlock.set_batch_lock(b, 0)
      _Hoof.store64(head, 0)
      _Hoof.store64(count, 0)
    end

  fun _carve(c: USize, size: USize): USize =>
    """A new message from the worker's 64 KiB slab (a new one when full)."""
    var p = _Ctx.slab_next(c)
    if (p + size) > _Ctx.slab_end(c) then
      p = @malloc(65536)
      _Ctx.set_slab_end(c, p + 65536)
    end
    _Ctx.set_slab_next(c, p + size)
    p

  fun _spin_lock(w: USize) =>
    while _Hoof.cas64(w, 0, 1) != 0 do _Hoof.pause() end

  // ---- Actors ----

  fun init_actor(a: USize) =>
    """An actor's queue: empty, its stub both head and tail."""
    let stub = _Actor.stub_at(a)
    _Msg.set_next(stub, 0)
    _Actor.set_q_head(a, stub)
    _Actor.set_q_tail(a, stub)
    _Actor.set_pending(a, 0)
    _Actor.set_next_run(a, 0)

  fun note(list: USize, obj: USize) =>
    """Put obj on a list of the block's (a lock-free stack of pairs)."""
    let node = @malloc(16)
    _Node.set_obj(node, obj)
    var head = _Hoof.load64(list)
    while true do
      _Node.set_next(node, head)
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
        let obj = _Node.obj(node)
        let fin = _Desc.final(_Hoof.load64(obj))
        if fin != 0 then _Hoof.call2(fin, obj, 0) end
        node = _Node.next(node)
      end
      node = _Hoof.xchg64(list, 0)
    end

  fun finalise_actors(list: USize) =>
    """The finalisers of the actors not collected already."""
    var node = _Hoof.xchg64(list, 0)
    while node != 0 do
      let a = _Node.obj(node)
      if _Actor.collected(a) == 0 then
        _Actor.set_collected(a, 1)
        let fin = _Desc.final(_Hoof.load64(a))
        if fin != 0 then _Hoof.call2(fin, a, 0) end
      end
      node = _Node.next(node)
    end

  fun send(to: USize, first: USize, last: USize, count: USize) =>
    """
    Put the messages first..last (count of them, linked through byte 8)
    on to's queue; schedule it if it had none.
    """
    let b = block()
    if _Actor.collected(to) != 0 then
      // A collected actor (the cycle detector's): the messages go.
      var m = first
      while true do
        let next = _Msg.next(m)
        free_msg(ctx(), m)
        if m == last then break end
        m = next
      end
      return
    end
    _Msg.set_next(last, 0)
    let prev = _Hoof.xchg64(_Actor.q_tail_at(to), last)
    _Msg.set_next(prev, first)
    if _Hoof.add64(_Actor.pending_at(to), count) == 0 then schedule(to) end

  fun schedule(a: USize) =>
    """
    A runnable actor: onto this worker's queue (the inject queue outside
    the workers).  A sleeping worker is woken if this one has more than
    it will do next.
    """
    let b = block()
    let c = ctx()
    let was_empty = if c != 0 then q_push(_Ctx.run_queue_at(c), a)
      else q_push(_SchedBlock.inject_at(b), a) end
    if ((c == 0) or not was_empty) and (_SchedBlock.sleepy(b) > 0) then
      wake(b, 1)
    end

  // ---- Run queues (_RunQueue) ----

  fun q_init(q: USize) =>
    _RunQueue.set_back(q, _RunQueue.front_at(q))
    _RunQueue.set_front(q, 0)

  fun q_empty(q: USize): Bool => _RunQueue.back(q) == _RunQueue.front_at(q)

  fun q_push(q: USize, a: USize): Bool =>
    """Put an actor at the back; whether the queue was empty."""
    _Actor.set_next_run(a, 0)
    let prev = _Hoof.xchg64(_RunQueue.back_at(q), _Actor.run_link_at(a))
    _Hoof.store64(prev, a)
    prev == _RunQueue.front_at(q)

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
      if _RunQueue.front(q) != 0 then
        first = _Hoof.xchg64(_RunQueue.front_at(q), 0)
      end
      if first != 0 then
        let next = _Actor.next_run(first)
        if next != 0 then
          _RunQueue.set_front(q, next)
          return first
        end
        let link = _Actor.run_link_at(first)
        if _Hoof.cas64(_RunQueue.back_at(q), link, _RunQueue.front_at(q)) == link then
          return first
        end
        _RunQueue.set_front(q, first)
      end
      _Hoof.pause()
    end
    0

  // ---- Sleeping ----

  fun wake(b: USize, k: USize) =>
    """Wake up to k sleeping workers (the wake word changes)."""
    _Hoof.add64(_SchedBlock.wake_at(b), 1)
    _Os.wake(_SchedBlock.wake_at(b), k)

  fun sleep(b: USize, c: USize, seen: USize) =>
    """
    Sleep until woken, unless the wake word has changed since it read
    `seen`; at most the context's timeout, which doubles each time (to
    50 ms) until the worker finds work.
    """
    let ms = _Ctx.sleep_ms(c)
    let ts = _Ctx.timespec_at(c)
    _Hoof.store64(ts, ms / 1000)
    _Hoof.store64(ts + 8, (ms % 1000) * 1_000_000)
    _Os.wait(_SchedBlock.wake_at(b), (seen and 0xFFFF_FFFF).u32(), ts)
    _Ctx.set_sleep_ms(c, (ms * 2).min(50))

  fun take(c: USize, a: USize): USize =>
    """
    The next message of an actor whose pending count says it has one:
    it becomes the head, and the old head is freed.  A sender may have
    swapped in the tail but not yet linked it: wait for the link.
    """
    let head = _Actor.q_head(a)
    var next = _Msg.next(head)
    while next == 0 do
      _Hoof.pause()
      next = _Msg.next(head)
    end
    _Actor.set_q_head(a, next)
    if head != (_Actor.stub_at(a)) then free_msg(c, head) end
    next

  fun run(c: USize, a: USize): Bool =>
    """
    A turn of an actor: up to 100 messages.  After the last message of
    the turn, the actor is no longer ours once its count is lowered (a
    sender may schedule it at once), so nothing touches it after that.
    True if messages are left (the actor is still this worker's).
    """
    _Ctx.set_running(c, a)
    let b = block()
    let dispatch = _Desc.dispatch(_Hoof.load64(a))
    var n: USize = 0
    while true do
      let m = take(c, a)
      // The GC's messages are the runtime's; the rest, the actor's.
      let id = _Msg.id(m)
      if id == _Gc.acquire_id() then _Gc.acquire(a, _Msg.body(m))
      elseif id == _Gc.release_id() then _Gc.release(a, _Msg.body(m))
      else
        _Hoof.call3(dispatch, c, a, m)
        // libponyrt's try_gc: a collection at the behaviour's end.
        if _Actor.heap_used(a) > _Actor.heap_next_gc(a) then
          _Gc.collect(c, a)
        end
      end
      n = n + 1
      let left = _Hoof.add64(_Actor.pending_at(a), USize.max_value()) - 1
      if left == 0 then
        // Nothing to do, and no one holds a reference to it (no actor, no
        // event): it can never run again, so it is collected
        // (libponyrt's reaping with the cycle detector off).
        if (_Actor.rc(a) == 0) and (_Actor.pinned(a) == 0) then
          _Gc.reap(c, a)
        end
      end
      if left == 0 then break end
      if n == 100 then
        _Ctx.set_running(c, 0)
        return true
      end
    end
    _Ctx.set_running(c, 0)
    false

  // ---- Workers ----

  fun worker(c: USize) =>
    """
    Run actors: this worker's own first, then the inject queue's, then
    others' (stealing).  With none, spin a little, then go idle.
    """
    let b = block()
    let own = _Ctx.run_queue_at(c)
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
      _Ctx.set_sleep_ms(c, 1)
      // More here than this worker will do next: wake a sleeper to steal.
      if (not q_empty(own)) and (_SchedBlock.sleepy(b) > 0) then wake(b, 1) end
      while run(c, a) do
        // Now and then, with no worker waiting for events, look for them.
        let turns = _Ctx.turns(c) + 1
        _Ctx.set_turns(c, turns)
        if ((turns and 15) == 0) and (_SchedBlock.waiter(b) == 0) then poll(b) end
        // Its turn is over: the next actor's, if there is one.
        var next = q_pop(own)
        if next == 0 then next = q_pop(_SchedBlock.inject_at(b)) end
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
    if _SchedBlock.waiter(b) != 0 then unlock(b); return end
    _SchedBlock.set_waiter(b, 1)
    unlock(b)
    _Asio.poll()
    lock(b)
    _SchedBlock.set_waiter(b, 0)
    unlock(b)

  fun find(b: USize, c: USize): USize =>
    """An actor to run: this worker's, injected, or another worker's."""
    var a = q_pop(_Ctx.run_queue_at(c))
    if a != 0 then return a end
    a = q_pop(_SchedBlock.inject_at(b))
    if a != 0 then return a end
    let n = _SchedBlock.workers(b)
    if n < 2 then return 0 end
    let cs = _SchedBlock.contexts(b)
    var k: USize = 1
    var from = _Ctx.stole_from(c)
    while k < n do
      from = from + 1
      if from >= n then from = 0 end
      if from != _Ctx.worker(c) then
        a = q_pop(_Hoof.load64(cs + (from * 8)) + 192)
        if a != 0 then
          _Ctx.set_stole_from(c, from)
          return a
        end
      end
      k = k + 1
    end
    0

  fun any_work(b: USize, c: USize): Bool =>
    if not (q_empty(_SchedBlock.inject_at(b)) and q_empty(_Ctx.run_queue_at(c))) then
      return true
    end
    let n = _SchedBlock.workers(b)
    if n < 2 then return false end
    let cs = _SchedBlock.contexts(b)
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
    _Hoof.add64(_SchedBlock.sleepy_at(b), 1)   // (before the wake word is read)
    let seen = _SchedBlock.wake(b)
    _Hoof.add64(_SchedBlock.idle_at(b), 1)
    let n = _SchedBlock.workers(b)
    lock(b)
    if _SchedBlock.stop(b) != 0 then
      unlock(b)
      _Hoof.add64(_SchedBlock.idle_at(b), USize.max_value())
      _Hoof.add64(_SchedBlock.sleepy_at(b), USize.max_value())
      return false
    end
    if any_work(b, c) then
      unlock(b)
      _Hoof.add64(_SchedBlock.idle_at(b), USize.max_value())
      _Hoof.add64(_SchedBlock.sleepy_at(b), USize.max_value())
      return true
    end
    var all = _SchedBlock.idle(b) == n
    if all and _Asio.live() then
      // A still picture for the cycle detector (its messages go to this
      // worker's queue).  The worker waiting for events, if any, sends
      // with the I/O lock held.
      unlock(b)
      io_lock()
      lock(b)
      let still = (_SchedBlock.idle(b) == n) and not any_work(b, c)
      unlock(b)
      if still then _Cycle.detect(c) end
      io_unlock()
      if not q_empty(_Ctx.run_queue_at(c)) then
        _Hoof.add64(_SchedBlock.idle_at(b), USize.max_value())
        _Hoof.add64(_SchedBlock.sleepy_at(b), USize.max_value())
        return true
      end
      lock(b)
      if (_SchedBlock.stop(b) != 0) or any_work(b, c) then
        unlock(b)
        _Hoof.add64(_SchedBlock.idle_at(b), USize.max_value())
        _Hoof.add64(_SchedBlock.sleepy_at(b), USize.max_value())
        return true
      end
      all = _SchedBlock.idle(b) == n
    end
    if (_SchedBlock.waiter(b) == 0) and (_Asio.live() or (_Asio.watched() and not all))
    then
      // This worker waits for events, the mutex released.
      _SchedBlock.set_waiter(b, 1)
      unlock(b)
      _Hoof.add64(_SchedBlock.sleepy_at(b), USize.max_value())
      let more = _Asio.wait()
      lock(b)
      _SchedBlock.set_waiter(b, 0)
      if (_SchedBlock.idle(b) == n) and ((not more) or not _Asio.live())
        and not any_work(b, c)
      then
        _SchedBlock.set_stop(b, 1)
        wake(b, USize.max_value() >> 33)
      end
      unlock(b)
      _Hoof.add64(_SchedBlock.idle_at(b), USize.max_value())
      return true
    end
    if all and (_SchedBlock.waiter(b) == 0) and not _Asio.live() then
      _SchedBlock.set_stop(b, 1)
      wake(b, USize.max_value() >> 33)
      unlock(b)
      _Hoof.add64(_SchedBlock.idle_at(b), USize.max_value())
      _Hoof.add64(_SchedBlock.sleepy_at(b), USize.max_value())
      return false
    end
    unlock(b)
    sleep(b, c, seen)
    _Hoof.add64(_SchedBlock.idle_at(b), USize.max_value())
    _Hoof.add64(_SchedBlock.sleepy_at(b), USize.max_value())
    true

  fun many(): Bool => _SchedBlock.workers(block()) > 1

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
    _SchedBlock.set_workers(b, n)
    let cs = @calloc(n, 8)
    _SchedBlock.set_contexts(b, cs)
    var i: USize = 0
    while i < n do
      // (Worker 0's made early.)
      let c = if (i == 0) and (_Hoof.tls_get() != 0) then _Hoof.tls_get()
        else new_context(i) end
      _Hoof.store64(cs + (i * 8), c)
      i = i + 1
    end
    let c0 = _Hoof.load64(cs)
    @pthread_setspecific(_SchedBlock.ctx_key(b), c0)
    _Hoof.tls_set(c0)
    _Hoof.store64(c0 + 32, @pthread_self())
    if n > 1 then pin(@pthread_self(), 0) end
    i = 1
    while i < n do
      let c = _Hoof.load64(cs + (i * 8))
      @pthread_create(_Ctx.thread_at(c), 0, _Hoof.worker_entry(), c)
      pin(_Ctx.thread(c), i)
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
    finalise_actors(_SchedBlock.actors_final_at(b))
    _Heap.finalise_all(_SchedBlock.heaps_at(b))
    finalise(_SchedBlock.finalisers_at(b))
    true

  fun worker_main(c: USize): USize =>
    """A worker thread's start: its context, then work."""
    @pthread_setspecific(_SchedBlock.ctx_key(block()), c)
    _Hoof.tls_set(c)
    worker(c)
    0
