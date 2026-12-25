"""
hoof's runtime: collecting actors that hold each other but that nothing
else can reach (what libponyrt's cycle detector, gc/cycle.c, finds).

libponyrt's detector is an actor that blocked actors tell of the actors
they hold, and that confirms a cycle with each member before collecting
it, since the others keep running.  hoof looks when nothing runs: when
no message is anywhere (the count of messages in flight is 0) but events
may still bring some (a timer, a socket), so the program goes on.  Then,
with the event layer's lock held (the worker waiting for events sends
their messages under it) and every queue empty, the actors' references
are a still picture:

- An actor's reference count (gc_t's rc) is the sum of the counts that
  the actors holding it keep for it (ORCA, with no message in flight to
  change them).  An actor whose count is more than that is held by
  something else: an event, the program (Main, and actors made before
  any actor ran), and is a root, as is a pinned actor.
- Every actor that the roots reach through the actors they hold (a
  reference with a count, or with objects of the actor's) is live; the
  rest are garbage.  Their finalisers all run first (so a finaliser
  still sees the others' objects), then each releases what it holds and
  its heap goes.  Messages to a collected actor are dropped.

The detector looks at most once a cd interval (--ponycdinterval, in
milliseconds), and not with --ponynoblock.
"""

primitive _CycleEntry
  """
  An actor in the cycle detector's still picture (32 bytes; the map
  of them is keyed by the actor).
  """
  // 0: the actor
  fun actor_of(e: USize): USize => _Hoof.load64(e)
  fun set_actor_of(e: USize, v: USize) => _Hoof.store64(e, v)
  // 8: the counts its holders hold, added up
  fun held(e: USize): USize => _Hoof.load64(e + 8)
  fun set_held(e: USize, v: USize) => _Hoof.store64(e + 8, v)
  // 16: reached from a root?
  fun reached(e: USize): USize => _Hoof.load64(e + 16)
  fun set_reached(e: USize, v: USize) => _Hoof.store64(e + 16, v)
  // 24: the next on the work list, or the garbage list
  fun link(e: USize): USize => _Hoof.load64(e + 24)
  fun set_link(e: USize, v: USize) => _Hoof.store64(e + 24, v)

primitive _Cycle
  fun list(): USize => _SchedBlock.every_actor_at(_Sched.block())
  fun _last(): USize => _SchedBlock.cycle_last_at(_Sched.block())

  fun note(a: USize) => _Sched.note(list(), a)

  fun _now(): USize =>
    let ts = _Rt.alloc(16)
    @clock_gettime(1, ts)
    let ns = (_Hoof.load64(ts) * 1_000_000_000) + _Hoof.load64(ts + 8)
    _Rt.free(ts)
    ns

  fun _due(): Bool =>
    let o = _Options.block()
    if (o != 0) and (_Opts.noblock(o) != 0) then return false end
    let ms = if o == 0 then USize(100) else _Opts.cd_interval(o).usize() end
    let now = _now()
    if (now - _Hoof.load64(_last())) < (ms * 1_000_000) then return false end
    _Hoof.store64(_last(), now)
    true

  fun detect(c: USize) =>
    """
    Collect the garbage actors.  Called with nothing running and nothing
    in flight, the event layer's lock held (not the run queue's).
    """
    if not _due() then return end
    // The live actors, pruning the collected ones from the list.
    let actors = _Rt.alloc(32)       // a map: actor -> (actor, sum, mark, next)
    _MapHdr.set_count(actors, 0); _MapHdr.set_size(actors, 0)
    _MapHdr.set_unused(actors, 0); _MapHdr.set_slots(actors, 0)
    var node = _Hoof.xchg64(list(), 0)
    var keep: USize = 0
    var n: USize = 0
    while node != 0 do
      let next = _Node.next(node)
      let a = _Node.obj(node)
      if _Actor.collected(a) == 0 then
        _Node.set_next(node, keep)
        keep = node
        let e = _Rt.alloc(32)
        _CycleEntry.set_actor_of(e, a)
        _CycleEntry.set_held(e, 0)
        _CycleEntry.set_reached(e, 0)
        _CycleEntry.set_link(e, 0)
        _GcMap.put(actors, e)
        n = n + 1
      else
        @free(node)
      end
      node = next
    end
    // (Actors made meanwhile: none, nothing runs; but keep any.)
    while keep != 0 do
      let next = _Hoof.load64(keep)
      var head = _Hoof.load64(list())
      while true do
        _Hoof.store64(keep, head)
        let was = _Hoof.cas64(list(), head, keep)
        if was == head then break end
        head = was
      end
      keep = next
    end
    if n == 0 then _GcMap.destroy(actors, false); _Rt.free(actors); return end
    // What the holders' counts add up to.
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let e = _GcMap.next(actors, ip)
      if e == 0 then break end
      _each_ref(_CycleEntry.actor_of(e), actors, false, 0)
    end
    // The roots, then what they reach.
    var work: USize = 0
    _Hoof.store64(ip, USize.max_value())
    while true do
      let e = _GcMap.next(actors, ip)
      if e == 0 then break end
      let a = _CycleEntry.actor_of(e)
      if (_Actor.rc(a) != _CycleEntry.held(e))
        or (_Actor.pinned(a) != 0)
      then
        _CycleEntry.set_reached(e, 1)
        _CycleEntry.set_link(e, work)
        work = e
      end
    end
    while work != 0 do
      let e = work
      work = _CycleEntry.link(e)
      work = _each_ref(_CycleEntry.actor_of(e), actors, true, work)
    end
    // The garbage: marked collected first, so that messages between them
    // are dropped; then every finaliser; then what each holds goes back.
    var garbage: USize = 0
    _Hoof.store64(ip, USize.max_value())
    while true do
      let e = _GcMap.next(actors, ip)
      if e == 0 then break end
      if _CycleEntry.reached(e) == 0 then
        _Hoof.store64(_CycleEntry.actor_of(e) + 312, 1)
        _CycleEntry.set_link(e, garbage)
        garbage = e
      end
    end
    let cur = _Ctx.running(c)
    var g = garbage
    while g != 0 do
      let a = _CycleEntry.actor_of(g)
      _Ctx.set_running(c, a)
      let fin = _Desc.final(_Hoof.load64(a))
      if fin != 0 then _Hoof.call2(fin, a, 0) end
      g = _CycleEntry.link(g)
    end
    g = garbage
    while g != 0 do
      let a = _CycleEntry.actor_of(g)
      _Ctx.set_running(c, a)
      _Gc.reap_rest(c, a)
      g = _CycleEntry.link(g)
    end
    _Ctx.set_running(c, cur)
    _Rt.free(ip)
    _GcMap.destroy(actors, false)
    _Rt.free(actors)

  fun _each_ref(h: USize, actors: USize, mark: Bool, work': USize): USize =>
    """
    For each actor h holds: add its count to the actor's sum, or (mark)
    mark the actor and put it on the work list, if h really holds it.
    """
    var work = work'
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let r = _GcMap.next(_Gc.foreign(h), ip)
      if r == 0 then break end
      let e = _GcMap.get(actors, _ARef.target(r))
      if e == 0 then continue end
      if mark then
        if (_CycleEntry.reached(e) == 0)
          and ((_ARef.rc(r) != 0) or (_GcMap.size(_ARef.objects_at(r)) != 0))
        then
          _CycleEntry.set_reached(e, 1)
          _CycleEntry.set_link(e, work)
          work = e
        end
      else
        _CycleEntry.set_held(e, _CycleEntry.held(e) + _ARef.rc(r))
      end
    end
    _Rt.free(ip)
    work
