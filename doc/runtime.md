# hoof's runtime: scheduler and garbage collector

**Now (December 2026):** the runtime reaches the operating system
through the C library (hoof_os.pony wraps it; futex, which it has no
function for, through syscall(2)), finds names with
getaddrinfo and getnameinfo, gives the runtime functions the standard
library calls (ponyc 0.78.2's and ponyc main's, net included), and a
small C interface under libponyrt's names (lib/include/pony.h:
allocation, sends with tracing, the exit code) for C code linked with a
program.  Its structures are its own, not laid out as libponyrt's; what
ponyc's tests read of the collector, hoof_hooks.pony answers.  Where the
sections below describe raw system calls, hoof's resolver or the
libc-free builds, they are history.

A design for the smallest runtime that runs hoof's code with real
concurrency and frees memory, written in Pony itself (in
`lib/builtin`, like `hoof_rt.pony` now).  It follows the Pony-ORCA
paper (Clebsch, Blessing, Franco, Drossopoulou, *Ownership and Reference
Counting based Garbage Collection in the Actor World*, 2015), which is
the protocol ponyc's runtime implements, cut down to what a first
version needs.

Programs are compiled to relocatable `.o` files and linked by the
system's `ld` against the C library, so the runtime uses pthreads,
`malloc` and the usual system calls through Pony FFI.  Linux and
FreeBSD, x86_64.

## 1. What it has to do, and what it leaves out

Has to:
- run each actor's behaviours one at a time, each to completion, on
  worker threads, one for each CPU;
- keep each actor's messages in order, and deliver causally (a message
  sent after another, along any chain of sends, arrives after it);
- give each actor its own heap and collect it with no stop-the-world:
  an actor collects only its own heap, only between behaviours;
- free objects shared between actors once nobody can reach them, by
  ORCA's reference counts, which change only when messages are sent;
- free actors that can never run again;
- stop the program at quiescence: no messages anywhere, no I/O waited
  for.

Leaves out (section 12): collecting cycles of actors (they live until
the program stops, which quiescence brings anyway), finalisers
(`_final`), work stealing, muting senders to overloaded actors, and
collection inside long behaviours (which ponyc main has just started to
do, with GC polls and stack roots).

## 2. What the paper gives us

- **Ownership.**  An actor owns every object it allocates.  Only the
  owner frees an object, deciding from its own state alone.
- **Counts tied to messages, not pointers.**  Writing a pointer into
  the heap changes no count.  For each object the owner keeps a local
  count (LRC); every other actor that can reach it keeps a foreign
  count (FRC).  The invariant (WF5) is
  `LRC + IDC = FRC + AMC`: the owner's count, with the INC/DEC messages
  on their way to it (IDC), equals the foreign counts plus the
  application messages that carry the object (AMC).
- **Sending** an object it owns, an actor adds 1 to its LRC; sending one
  it doesn't own, it takes 1 from its FRC, first sending the owner an
  INC of k+1 (and adding k) if that would reach 0.
- **Receiving** reverses it: the owner takes 1 off its LRC, anyone else
  adds 1 to its FRC.  No GC message is needed.
- **Local collection** (between behaviours, so no stack to scan, no
  barriers, no safe points):
  1. trace from the actor's fields, marking what it reaches, owned or
     not;
  2. treat owned objects with LRC > 0 as reachable;
  3. free owned objects that are unreachable with LRC = 0;
  4. for foreign objects no longer reachable, send their owners a DEC
     of the FRC, at most one message per owner, and forget them.
- **Causal delivery** makes the GC messages safe with no
  acknowledgements: an INC sent before an application message reaches
  the owner before it.
- **Actors** are objects too, each its own owner: one with a count of 0
  for itself and an empty queue can be collected (the paper leaves
  cycles of actors to a further protocol, ponyc's cycle detector).

The runtime FAQ adds the rule for actors and stopping: an actor is
quiescent when its queue is empty, nothing refers to it and it isn't
registered for I/O events.  The program stops when every actor is
quiescent.

## 3. Where hoof is now

- Code generation already follows ponyc's runtime ABI:
  - descriptors (`pony_type_t`, with a trace function per type);
  - a dispatch function per actor;
  - sends bracketed by `pony_gc_send` … `pony_send_done` around a
    `pony_traceknown` / `pony_traceunknown` / `pony_trace` call for each
    traced argument, and receives by `pony_gc_recv` … `pony_recv_done`;
  - trace modes 0 (mutable), 1 (immutable) and 2 (opaque: tag, and
    actors).
- `lib/builtin/hoof_rt.pony` is single-threaded:
  - a bump allocator over `mmap` that never frees;
  - one run queue, with actors run message by message;
  - the GC calls do nothing.

So the compiler needs no change for the collector beyond a few
intrinsics (section 10). Everything else is runtime code.

The same `.o` can also be linked against ponyc's `libponyrt`, which
makes ponyc's runtime a reference to test hoof's against.

## 4. Threads and scheduling

**Workers.**
- `pony_start` makes N − 1 pthreads, N being the number of online CPUs
  (`sysconf(_SC_NPROCESSORS_ONLN)`, or `--ponymaxthreads`).
- The main thread is worker 0.
- With `HOOF_PIN=1`, each worker pins itself to its CPU with
  `pthread_setaffinity_np` (Linux, and FreeBSD's `pthread_np.h`). Not
  by default: on a shared host a pinned thread is trapped on a core a
  noisy neighbour may be using.
- Each worker has a context (`ctx`, the pointer hoof's code already
  passes to every runtime call), allocated with `malloc`. It holds:
  - the worker's number;
  - the actor it is running;
  - the trace phase (none, send, receive, mark);
  - the trace stack;
  - the per-owner GC message buffers (section 6).

  `pony_ctx()` gives it from a pthread key (`pthread_getspecific`). It
  is only needed where code starts without one.

**Run queues.**
- Each worker has its own run queue, lock-free after ponyc's mpmcq: a
  push is one atomic exchange of the queue's back; a pop claims the
  front by exchanging it with 0 (other consumers wait out the claim),
  hands on its successor, or, for the last actor, moves the back to the
  front with a compare-and-swap.
- An actor that a send makes runnable goes on the sending worker's queue
  (an inject queue outside the workers), so a sender and its receiver
  tend to share a CPU and its cache, as in ponyc.  A worker looks in its
  own queue, then the inject queue, then steals from the others'.
- A worker runs up to 100 of an actor's messages (ponyc's batch), doing
  its local collection after a behaviour if due (section 7).  If the
  actor still has messages it goes to the back of the worker's queue, or
  runs again at once if nothing else is waiting there.  (ponyc also
  shrinks the batch of an actor that sends to an overloaded one, and
  mutes it; hoof doesn't yet.)
- An idle worker spins briefly, then sleeps on a futex (FreeBSD:
  `_umtx_op`) with a timeout growing to 50 ms as a backstop.  A push
  wakes a sleeper only when the pusher's queue already had work (or it
  came from outside the workers); a worker starting an actor with more
  waiting on its queue wakes one too.

**Actor queues.**
- Each actor has a multi-producer, single-consumer list:
  - senders push with an atomic exchange of the tail;
  - only the actor's worker pops.
- An atomic count of the actor's pending messages decides who schedules
  it:
  - a sender whose increment takes the count from 0 to 1 puts the actor
    on the run queue;
  - the worker takes 1 off for each message it handles, and puts the
    actor back after the batch only if the count is still above 0.

  So an actor is on the queue or running on exactly one worker, never
  two.
- A message is pushed before its sender goes on, so sends along any
  chain are causal (as in ponyc).

**Behaviours.**
- A behaviour is the dispatch function's case for its message id. It is
  called and runs to completion.
- System messages (INC/DEC, section 6) have ids no behaviour uses
  (from 0xFFFF0000). The worker handles those itself and never passes
  them to dispatch.

**Quiescence.**
- No message is counted in flight: a message is in an actor's queue, and
  an actor with messages is on a run queue or running.  So when every
  worker is idle and every run queue is empty there is none (the worker
  waiting for events sends with the I/O lock held, and the idle workers
  decide under one mutex).  An earlier global count of messages in
  flight, an atomic every send and every message touched, cost fanout
  four times its time on two workers.
- Then, if no event can come, the last worker to go idle wakes the
  others to stop; if events can come, it takes a still picture for the
  cycle detector.
- Worker 0 joins the rest and `pony_start` returns the exit code.

**I/O.**
- The event layer (`hoof_asio.pony`, epoll/kqueue) has no
  thread of its own: an idle worker waits for events (one at a time),
  and busy workers poll without blocking every 16 full turns, so that
  events aren't held up while every worker runs actors.
- Its notifications are ordinary sends to the owning actor's
  `_event_notify` behaviour.
- Each actor counts its live event subscriptions (atomically). An actor
  with any isn't collected, and while any actor has one the program
  doesn't stop.
- The runtime functions the standard library calls (`pony_asio_*`,
  `pony_os_*`) run under the event layer's lock, except a socket's
  reads and writes, which only its owner makes.
- A one-shot event watches both directions with one epoll
  registration, and firing for one disarms the other: the waiting
  worker re-arms a direction still wanted and not yet reported at once
  (libponyrt waits for the owner to ask, and an owner told only
  "writeable" may never ask for reads; with two workers, bulk traffic
  both ways stalled).

## 5. Memory

**The runtime's own structures** are not on any actor's heap. They use
`malloc` and `free`:
- messages;
- worker contexts;
- reference maps;
- trace stacks;
- the page map.

Messages are freed by the worker after their behaviour returns.

**The GC heap** is for Pony objects and the buffers behind `Pointer`
(String and Array data):
- **Region:** one region reserved at start-up (`mmap` of 64 GiB,
  `PROT_READ|PROT_WRITE`, `MAP_NORESERVE`), cut into 4 KiB pages.
  Whether an address is in the GC heap is a range check.
- **Page map:** one entry per page, its index `(p − base) >> 12`, in a
  side table kept in the same reservation. An entry holds:
  - the owner (an actor, or the runtime for objects made before any
    actor runs, such as `Env`, which are never freed);
  - the slot size;
  - the next page in the owner's list;
  - for a large object, the first page;
  - two bitmaps, `used` and `mark`, 256 bits each.

  Objects stay untouched by the collector, as in the paper: marking and
  freeing only write bits in the page map.
- **Size classes:** 16, 32, 64, … 2048 bytes. A page holds slots of one
  size.
  - An address maps to its slot by a shift, so a pointer into an object
    (`Pointer._offset`, used by String and Array `trim`) finds the
    object it is in.
  - An object over 2048 bytes takes a run of whole pages. Every page of
    the run names the first page.
- **Allocation (`pony_alloc`):**
  - the current actor's page list for the size class, then the first
    clear bit of a page's `used` bitmap (a bit scan);
  - with no free slot, a page from the global free-page list, under a
    mutex, which is touched only when an actor's heap grows;
  - large runs come from the same list, or the end of the region.
- **Ownership of pages:**
  - Only the owner reads or writes its pages' bitmaps.
  - Other actors read a page's owner field, to find whom to count with,
    and that can't change while they hold an object on the page.
  - So the heap needs no locks beyond the free-page list.
- **When an actor collects:** after a batch in which its allocations
  since the last collection pass a threshold:
  - the threshold starts at 64 KiB;
  - after each collection it is twice what survived (as ponyc's).

## 6. The protocol

Each actor has, in `malloc`ed hash tables (open addressing, rebuilt
compactly at each collection, so no tombstones):
- **owned:** `object → (LRC, epoch, immutable)` for the objects it owns
  that have ever left it. Its own entry, keyed by itself, is the
  actor's count for itself.
- **foreign:** `owner → (object → (FRC, epoch))`, grouped by owner so
  that each owner gets at most one message. Actors held are entries
  whose object is the actor.

`pony_gc_send` sets the context's phase to *send* and starts a new
epoch. `pony_traceknown(ctx, p, desc, mode)` then does, for an address
p in the GC heap, with owner O from the page map:

| | O is the current actor | O is another actor |
|---|---|---|
| send | LRC += 1 | if FRC ≤ 1: add INC(p, 256) to O's buffer, FRC += 256; then FRC −= 1 |
| receive | LRC −= 1 | FRC += 1 (making the entry) |
| mark | set the mark bit; trace inside | stamp the entry's epoch (making it with FRC 0) |

And for the different modes:
- **Recursion:** mode 0 (mutable) recurses into the object through its
  descriptor's trace function, the same way on both sides, since sender
  and receiver trace the message by its parameter types.
- **Once per message:** each object is counted once per message, so the
  epoch in its entry stops a cycle or a shared part from being counted
  twice.
- **Immutable and opaque:** mode 1 (immutable) and mode 2 (opaque)
  count the object itself only. The owner keeps everything reachable
  from a counted immutable root alive, because roots with LRC > 0 are
  traced in full at its collection.
- **Mark phase:** owned objects are always traced inside. A foreign
  object is traced inside only in mode 0: an actor may have written its
  own objects into a mutable object it holds.

`pony_trace(ctx, p)`, which hoof emits for `Pointer` buffers, is
`pony_traceknown` with no descriptor in mode 2. Buffers are counted
like objects, since a buffer an actor allocated can end up in a
mutable object it sends away. `pony_traceunknown` reads the descriptor
from the object.

Addresses outside the GC heap, or owned by the runtime, are ignored.

`pony_send_done` sends the INC buffers (one system message per owner,
pushed before the application message) and clears the phase.
`pony_gc_recv` and `pony_recv_done` bracket the receiving side.

**System messages** carry a list of `(object, delta)` pairs. The owner
adds each delta to the entry's LRC (or to its count for itself).
Because they travel in the owner's own queue, an actor's counts only
ever change while it runs, on its own worker: no counts are shared
between threads.

**Creating an actor** (`pony_create`) gives the new actor a count of 256
for itself and the creator a foreign entry for it of 256, both written
before the new actor can run, so no message is needed.

## 7. Local collection

On the actor's worker, after a batch, when its threshold is passed:
1. New epoch; clear the `mark` bits of the actor's pages.
2. Push the actor itself (traced by its descriptor) and every owned
   entry with LRC > 0 onto the context's trace stack. The stack is
   explicit, so a long list doesn't overflow the thread's stack.
3. Pop and trace until empty, in the mark phase (section 6).
4. Foreign entries:
   - reached with FRC 0: these are objects reached through another
     object, such as one inside an immutable graph or a mutable object
     the actor holds. Add INC(p, 256) to the owner's buffer and set FRC
     to 256.
   - not reached: add DEC(p, FRC) to the owner's buffer and drop the
     entry.

   Send each owner's buffer as one message, INCs first. An INC for an
   object always reaches its owner before the DEC that releases the
   root it was reached through, so the owner never frees it early.
5. Sweep:
   - each page's `used` becomes its `mark`;
   - a page with nothing left goes back to the free-page list;
   - an unmarked large run is freed;
   - owned entries with LRC 0 that weren't marked are dropped;
   - live bytes, counted from the bits, set the next threshold.
6. Rebuild the two tables without the dropped entries.

Nothing reads or writes another actor's memory, and nothing waits.

## 8. Collecting actors

When an actor finishes a batch:
- its count for itself is 0;
- its queue is empty;
- it has no event subscriptions;
- it isn't Main before `create` has run.

Then it is collected: it sends a DEC to each owner of everything it
holds, frees its tables, and returns its pages, including the one
holding the actor itself, to the free-page list.

It can't be wrong:
- A count of 0 means no actor holds it, since every holder's FRC is
  counted in its LRC.
- No message is on its way to it, since that message's weight would be
  counted too, and would be in the queue.
- Its counts only change while it runs, so nothing can change them
  between the check and the collection.

Two actors that refer to each other and are both idle are never
collected. They stay until the program stops.

## 9. The ABI entry points

| Function | Now | In this design |
|---|---|---|
| `pony_ctx` | 0 | the worker's context (pthread key) |
| `pony_alloc`, `pony_realloc` | bump, never freed | size class or large run in the current actor's heap (realloc: allocate, copy; the old block is the collector's) |
| `pony_create` | bump | page from the free list, owned by the new actor; counts of 256 each way |
| `pony_alloc_msg` | bump | `malloc` (freed after dispatch) |
| `pony_sendv`, `pony_sendv_single` | single list | MPSC push, pending count, schedule on 0→1, global message count |
| `pony_gc_send` / `pony_send_done` | nothing | send phase; flush INC buffers before the message |
| `pony_gc_recv` / `pony_recv_done` | nothing | receive phase |
| `pony_traceknown`, `pony_traceunknown`, `pony_trace` | nothing | section 6 |
| `pony_start` | run loop | workers, I/O thread, quiescence, exit code |

## 10. Written in Pony: the runtime subset and bootstrapping

The runtime is Pony code compiled into every program. The catch is
that runtime code mustn't itself allocate on the GC heap it manages:
- the collector would be allocating while it collects;
- an allocation outside any actor has no owner.

So runtime code is written in a subset, and hoof checks it.

- **Primitives over addresses.** Like `hoof_rt.pony` now:
  - primitives (`_Rt`, `_Gc`, `_Sched`, `_Heap`) whose values are
    `USize` addresses;
  - fields at offsets (documented as each file's header does now);
  - no classes, actors, closures, object literals, Strings or Arrays;
  - no unions of machine words, which box;
  - no `error` across the runtime's FFI boundary.
- **A `\runtime\` annotation**, which hoof checks at the IR level, as
  ponyc main checks `\noalloc\` (`src/libponylto/noalloc_check.cc`).
  - A `\runtime\` function may not call `pony_alloc`, `pony_realloc`,
    `pony_create` or `pony_alloc_msg`, nor any Pony function that isn't
    `\runtime\`.
  - It may call FFI (unlike `\noalloc\`, which forbids it) and the
    `_Hoof` intrinsics. Since hoof lowers every allocation to one of
    those four calls, the check is a walk of the call graph.
- **A new intrinsic for function pointers.** The runtime calls
  generated code only through pointers: dispatch and trace functions
  from descriptors. That needs `_Hoof.call2(fp, a, b)` beside the
  existing `call3`.
- **Atomic intrinsics:** `cas64`, `xchg64`, `add64`, `fence`. They are
  the only compiler work needed, and they are small:
  - x86_64: `lock cmpxchg`, `xchg`, `lock xadd`, `mfence`;
  - LLVM text: `cmpxchg`, `atomicrmw`, `fence`.
- **Thread entry points** are bare functions (`fun @worker(arg:
  Pointer[None]): Pointer[None]`), passed to `pthread_create` by
  `addressof`, so a new thread's first frame needs no Pony context.
- **Order of start-up.** `main` runs before any actor and allocates
  `Env` and the Main actor:
  - the heap and page map are set up lazily by the first allocation;
  - allocation with no current actor is owned by the runtime and never
    freed;
  - `Main` is created by `pony_create` like any actor.
- **The interpreter** keeps emulating the runtime, single-threaded with
  no GC. It is still useful for checking what the protocol relies on:
  it could run the trace functions in a counting mode and check WF5
  after every message.

## 11. Why it is safe

- An owned object is freed only when unmarked with LRC 0.
- LRC counts every other actor's FRC and every message carrying it
  (WF5).
- Every foreign object an actor can reach at the end of its collection
  has an FRC > 0, by step 4.
- Between collections an actor gets new references only:
  - from messages, which are counted;
  - or by reading through an object it holds, whose owner keeps
    everything reachable from it alive while its count is above 0.
- Counts change only in their owner's context, and GC messages are
  causal, so no count goes below zero (WF1, WF6).

The paper's section 5 sketches the proof. Section 5.4 shows why
causality matters.

## 12. Later

- **Actor cycles:** ponyc's cycle detector, an actor that is told of
  blocked actors and confirms cycles.
- **Finalisers:**
  - the descriptor's `final` slot (null in hoof's descriptors now);
  - a "has final" bit per slot;
  - calls at sweep time, before the memory is reused;
  - `_final`'s restrictions, which Shanks already checks.
- **Scheduling:**
  - per-worker queues with work stealing;
  - muting senders to overloaded actors;
  - a distributed quiescence protocol in place of the global count.
- **Collecting inside a long behaviour**, at loop polls with liveness
  roots, as ponyc main now does (`gengc.c`).
- **Returning memory:** `madvise(MADV_DONTNEED)` on long runs of free
  pages.

## 13. Testing

- **Programs in `tests/`, run with a memory ceiling (`ulimit -v`):**
  - one actor building and dropping Strings over many behaviours;
  - two actors passing an `iso` Array back and forth a million times;
  - a `val` tree shared by many actors;
  - a million short-lived actors;
  - cycles within one actor's heap;
  - a reader that keeps a piece of an immutable graph after dropping
    its root.
- **`HOOF_GC=always`:** collect after every batch, so each program
  exercises the collector at every step.
- **`HOOF_GC=verify`:**
  - poison freed slots with a pattern;
  - check that no object reached in marking is on a free slot;
  - at quiescence, check that every table is empty or balanced.
- **Agreement with libponyrt:** the same `.o` files linked against it
  must behave the same.
- **Thread sanitiser builds:** linking with libc makes them possible.

## 14. Order of work

Each step leaves every test passing:
1. **Link with `ld` and libc**, with the runtime's system calls moved to
   FFI. Add the intrinsics and the `\runtime\` check.
2. **The page heap and page map; messages through `malloc`.** Nothing
   is freed yet.
3. **Workers, the run queue, MPSC queues and quiescence; the I/O
   thread.** Still no collection.
4. **Counting on send and receive, with INC messages.** Check WF5 in
   `verify` mode.
5. **Local collection of owned objects.** It is safe on its own, since
   foreign counts are never released yet.
6. **Releases (DEC) and acquires at collection.**
7. **Collecting actors.**

About 1,000 lines of Pony, about as much as `hoof_rt.pony` and
`hoof_asio.pony` together.

## Status: following libponyrt (December 2026)

The decision since this design: the runtime follows libponyrt's own GC
(gc/gc.c, trace.c, objectmap.c, actormap.c) closely, with libponyrt's
layouts wherever C code built against its headers looks, so that ponyc
0.78's full-program tests that inspect the GC through a C helper pass
unchanged.  Done so far (lib/builtin/hoof_gc.pony):

- the actor's runtime header is libponyrt's 320 bytes, with gc_t at 216
  and heap_t's used/next_gc at 184/192;
- object_t, actorref_t and hashmap_t layouts, and the ponyint_objectmap_*,
  ponyint_actormap_next, ponyint_actorref_getobject and ponyint_pool_*
  entry points (exported, the program linked with -rdynamic);
- per-actor heap pages (4 KiB, chunks growing to 64 KiB) and a two-level
  page map from address to owning actor;
- ORCA counting on send and receive: local and remote objects, epochs and
  visit marks, opaque borrows, immutability upgrades, ACQUIRE/RELEASE
  messages, actor references created with GC_INC_MORE;
- codegen tracing classified as ponyc's gentrace (known/unknown,
  val/mutable/tag, NullablePointer targets, mixed unions tested member by
  member), structs traced through descriptors.

Since then (lib/builtin/hoof_heap.pony, hoof_gc.pony, src/gen/gen.pony):

- each actor's heap is libponyrt's shape: 4 KiB chunks of one size class
  (16 bytes to 1 KiB) and large chunks of their own pages, each with a
  record the page map gives (allocated, traced, shallow and finaliser
  bits); allocation from a list of the chunks with room;
- local collection after a behaviour when the heap passes next_gc
  (pony_triggergc sets it to 0): mark from the actor's fields and the
  immutable objects others hold, sweep the object map, release unmarked
  foreign references (RELEASE), sweep the heap (the dead's finalisers
  first, the dead worked out before any runs), next_gc from what is live;
- actors are collected when no one holds them and they have nothing to
  do (libponyrt's reaping with the cycle detector off); an asio event
  holds its owner;
- embedded fields in place, constructed where they are, traced by their
  own type's trace and finalised with their holder; an object with no
  size at the end of another belongs to it; actors with embedded fields
  have pages of their own in the page map;
- gentrace's boxed tuple walks (each element with the mode the holder
  lets code extract it with, unions without subsumed members, unique
  members deciding, tag holders opaque), visited once per box
  (ponyint_trace_tuple), and mixed unions traced by run-time type.

Then (lib/builtin/hoof_cycle.pony, hoof_gc.pony, src/gen/fn.pony):

- a cycle detector, not libponyrt's (an actor told of blocked actors'
  references, confirming each cycle while others run): hoof looks when
  nothing runs and no message is in flight but events may still come.
  Then references are a still picture: an actor whose count is more than
  its holders' counts add up to, or that is pinned, is a root; actors no
  root reaches through what actors hold are garbage, their finalisers run
  first.  Cycles in a program that is never idle aren't collected;
- boxed tuple walks check at run time which of a holder's tuple members
  hold a box whose elements are abstract (an Any val that is a Foo, a
  boxed tuple of the member's element type), each combination a walk of
  its own, and members' modes combine as ponyc's probes come out (a tag
  member makes it opaque, else the strongest);
- collection in the middle of a behaviour (ponyc 0.78's polls): a
  behaviour's loops in statement position (no enclosing expression's
  value pending in a register) poll at each iteration
  (ponyint_gc_poll).  A poll that begins a collection traces the
  behaviour's locals into it, then finishes (ponyint_gc_finish).  The
  poll site knows the roots, a stack map as code, so neither back end
  keeps tables: the locals' slots start null, a consume nulls one, and a
  for loop's iterator is traced too.  Only behaviours poll (no caller's
  locals beneath them; their actor's fields all set), and only those
  whose locals can all be traced from their slots (no raw pointers,
  structs or tuples of references).

Then (December 2026, for speed):

- the scheduler of section 4: per-worker lock-free run queues, sends
  scheduling on the sender's worker, stealing, futex sleep, no global
  count of messages in flight, events polled by busy workers;
- messages from per-worker free lists carved from 64 KiB slabs, batches
  of 256 moving between workers through a shared stack, instead of
  malloc and free for each;
- a sweep gives each empty small chunk (page and record) to the sweeping
  worker's free list, for any actor's next chunk.  Before, chunks were
  never released, so after a big structure died every later collection
  swept all its chunks (binarytrees' time grew faster than its work);
  chunks count their free slots and remember the word last found with
  room.

Then (December 2026, the allocator and marking):

- allocation's fast path takes the next of the slots already taken for
  its size class: a word's free slots (bits, set allocated in their
  chunk) and the address of its first, kept in the heap record (bytes
  136 and 192).  The slow path (`_Heap._alloc_slow`, which the inliner
  never inlines, by its name) takes a slot as before and the rest of
  its word.  A sweep first forgets the taken slots: allocated and
  unmarked, they are dead to it and freed.  An object with a finaliser,
  of no size, or over 1 KiB takes the slow path;
- marking an object as its own type (its first word is its descriptor)
  sets its traced bit and traces it, with no visited set; a struct, or a
  struct embedded at an object's start (the same address), still goes
  through the visited set, by type;
- Env, its streams and its message are made as Main (ponyint_become, as
  libponyrt does), so Env is in Main's heap and marked like its other
  objects, rather than outside any heap and visited through the visited
  set at each collection.  Actors made then are still the program's.

Later the same month:

- pony_alloc itself holds the fast path, and is inlined where the size
  is a constant (the inliner takes a call with a constant argument up to
  72 instructions), so an allocation of a known size is a few loads, a
  bit cleared, the zeroing unrolled;
- trace_object marks the usual case (the actor's own object, of its
  own type, at a slot's start in a small chunk) itself: its traced bit,
  and its trace function pushed the first time;
- the free large chunks have a list of their own (heap record byte 248,
  rebuilt by each sweep): a large allocation looked through every large
  chunk, used ones too, which made a big heap's growing arrays slow;
- 128-bit division takes 64 or 32 bits at a time for a divisor under
  2^32 (U128.string's 10), and starts from the dividend's top bit.

Hoof compiling itself (stage 2) took 2m12s; now 1m23s (ponyc's build of
hoof: 59s).  Marking is still about a third of it, held up by cache
misses on a large live heap; a generational scheme is what would help.

Still to do: polls in functions a behaviour calls (ponyc's collecting
copies, which reach their callers' roots through frames), so that a
program doing all its work in calls below one behaviour (hoof itself)
frees as it goes.

Then (December 2026, sockets): a socket's reads and writes
(`pony_os_recv`, `pony_os_writev`, `pony_os_sendv`) no longer take the
event layer's lock.  Only the event's owner reads and writes its socket
and errno is per thread; the lock is for the event layer's own records.  With a client and
server on two workers, every read had waited on the other side's
write: 215,000 futex calls in `bench/tcpstream`, now 167.  Against
ponyc 0.78.2 on two workers (best of three):

| bench | ponyc | hoof | ratio |
|---|---|---|---|
| tcpstream (2 GB, one connection) | 1.28 s | 0.82 s | 0.64 |
| tcpmany (200 ping-pong connections) | 7.0 s (17.9 s scaling) | 4.1 s | 0.58 |

ponyc's tcpmany time is with `--ponyminthreads 2`; by default its
scheduler suspends a worker and takes 17.9 s.  hoof on one worker does
tcpmany in 3.2 s, so passing work between its two workers still costs.

Completion I/O dropped.  hoof had it two ways: `HOOF_ASIO=completion`
(io_uring on Linux, aio on FreeBSD; one worker only, sockets copied
through runtime buffers, hoof_sockio.pony) and hoof_cio.pony (io_uring
with the kernel receiving into blocks the owner gives and sending from
its arrays, zero copy from 16 KB, safe with many workers).  Measured on
programs straight on the runtime, each side as lean as the other, two
workers, loopback:

| | readiness | io_uring | io_uring, no zero copy |
|---|---|---|---|
| 4 GB stream, wall | 1.22 s | 2.05 s | 1.50 s |
| 4 GB stream, CPU | 1.49 s | 2.12 s | 1.82 s |
| 200 ping-pong connections, 10^6 round trips | 7.6 s | 10.3 s | |

io_uring made 14 times fewer system calls on the stream (5,778
io_uring_enter against 77,649 recvfrom and 5,761 writev) but gave it
back: its ring was watched through epoll (a hop more, not one less),
and every submission and reaping took the one I/O lock (22,000 futex
calls).  Zero copy can't help on loopback (the kernel copies for local
delivery and still sends the notification), and receiving costs the
kernel's one copy either way.  Under net, with sends and receives as
net makes them, it was no faster either.  So it went: 1,000 lines and a
second mode to test.  What it would take to win is in doc/todo.md.

Then (December 2026, readability): the runtime's records have names.
Every structure it reads and writes through raw memory is a primitive
of accessors, one per field, its offset and width written once beside
what the field is: an event `_Event`, a worker's context `_Ctx`, an
actor's header `_Actor`, the scheduler's block `_SchedBlock`, a run
queue `_RunQueue`, a message `_Msg`, the runtime's state `_State`, a
heap chunk `_Chunk` and an actor's heap `_HeapRec`, the GC's `_Obj`,
`_ARef`, `_GcState` and `_MapHdr`, a type's descriptor `_Desc`, the
options `_Opts`, the cycle detector's `_CycleEntry`, and the C library's
`_Stat`, `_Termios`, `_Tm`, `_Kevent` and `_SigInfo` (with their
offsets by OS and architecture).  So `_Hoof.load64(ev + 16)` is
`_Event.fd(ev)`; a field used atomically or passed by address has an
`_at` accessor (`_Actor.pending_at(a)`).  The accessors are inlined to
the same single load or store, and the copies nothing calls any more are
dropped (doc/backend.md).  `struct stat`'s mode, links, owner and group
were read at x86_64's offsets on aarch64 Linux too: FileInfo said a
regular file wasn't one there; `_Stat` has aarch64's.
