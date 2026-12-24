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

primitive _Cycle
  fun list(): USize => _Sched.block() + 488   // every actor (a list)
  fun _last(): USize => _Sched.block() + 480  // when it last looked (ns)

  fun note(a: USize) => _Sched.note(list(), a)

  fun _now(): USize =>
    let ts = _Rt.alloc(16)
    @clock_gettime(1, ts)
    let ns = (_Hoof.load64(ts) * 1_000_000_000) + _Hoof.load64(ts + 8)
    _Rt.free(ts)
    ns

  fun _due(): Bool =>
    let o = _Options.block()
    if (o != 0) and (_Hoof.load8(o + 41) != 0) then return false end
    let ms = if o == 0 then USize(100) else _Hoof.load32(o + 16).usize() end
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
    _Hoof.store64(actors, 0); _Hoof.store64(actors + 8, 0)
    _Hoof.store64(actors + 16, 0); _Hoof.store64(actors + 24, 0)
    var node = _Hoof.xchg64(list(), 0)
    var keep: USize = 0
    var n: USize = 0
    while node != 0 do
      let next = _Hoof.load64(node)
      let a = _Hoof.load64(node + 8)
      if _Hoof.load64(a + 312) == 0 then
        _Hoof.store64(node, keep)
        keep = node
        let e = _Rt.alloc(32)
        _Hoof.store64(e, a)
        _Hoof.store64(e + 8, 0)
        _Hoof.store64(e + 16, 0)
        _Hoof.store64(e + 24, 0)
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
      _each_ref(_Hoof.load64(e), actors, false, 0)
    end
    // The roots, then what they reach.
    var work: USize = 0
    _Hoof.store64(ip, USize.max_value())
    while true do
      let e = _GcMap.next(actors, ip)
      if e == 0 then break end
      let a = _Hoof.load64(e)
      if (_Hoof.load64(a + 224) != _Hoof.load64(e + 8))
        or (_Hoof.load64(a + 304) != 0)
      then
        _Hoof.store64(e + 16, 1)
        _Hoof.store64(e + 24, work)
        work = e
      end
    end
    while work != 0 do
      let e = work
      work = _Hoof.load64(e + 24)
      work = _each_ref(_Hoof.load64(e), actors, true, work)
    end
    // The garbage: marked collected first, so that messages between them
    // are dropped; then every finaliser; then what each holds goes back.
    var garbage: USize = 0
    _Hoof.store64(ip, USize.max_value())
    while true do
      let e = _GcMap.next(actors, ip)
      if e == 0 then break end
      if _Hoof.load64(e + 16) == 0 then
        _Hoof.store64(_Hoof.load64(e) + 312, 1)
        _Hoof.store64(e + 24, garbage)
        garbage = e
      end
    end
    let cur = _Hoof.load64(c + 8)
    var g = garbage
    while g != 0 do
      let a = _Hoof.load64(g)
      _Hoof.store64(c + 8, a)
      let fin = _Hoof.load64(_Hoof.load64(a) + 88)
      if fin != 0 then _Hoof.call2(fin, a, 0) end
      g = _Hoof.load64(g + 24)
    end
    g = garbage
    while g != 0 do
      let a = _Hoof.load64(g)
      _Hoof.store64(c + 8, a)
      _Gc.reap_rest(c, a)
      g = _Hoof.load64(g + 24)
    end
    _Hoof.store64(c + 8, cur)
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
      let e = _GcMap.get(actors, _Hoof.load64(r))
      if e == 0 then continue end
      if mark then
        if (_Hoof.load64(e + 16) == 0)
          and ((_Hoof.load64(r + 8) != 0) or (_GcMap.size(r + 24) != 0))
        then
          _Hoof.store64(e + 16, 1)
          _Hoof.store64(e + 24, work)
          work = e
        end
      else
        _Hoof.store64(e + 8, _Hoof.load64(e + 8) + _Hoof.load64(r + 8))
      end
    end
    _Rt.free(ip)
    work
