"""
hoof's runtime: ORCA, the garbage collector's reference counting, as
libponyrt's gc/gc.c, gc/trace.c, gc/objectmap.c and gc/actormap.c do it
(laid out as hoof likes; what ponyc's tests look at is in hoof_hooks.pony):

An object an actor knows of (object_t, 32 bytes):
     0  address      8  rc      16  mark (u32)
    20  self-send pins (u16)    22  immutable (bool)    24  its type
A reference to another actor (actorref_t, 56 bytes):
     0  actor        8  rc      16  mark (u32)    24  its objects (a map)
A map (hashmap_t, 32 bytes): 0 count, 8 size (slots), 16 unused,
24 slots (each an entry's address, 0 for none, 1 for one taken out);
an entry's key is its first word.  All zero is an empty map.

An actor's GC state is at byte 216 (mark, rc_mark, rc, local, foreign,
delta) and its heap's `used` at 184.

A worker's context, past what hoof_sched.pony keeps:
    40  what tracing does (1 send, 2 receive, 3 mark)
    48  the message's target      56  the stack (pairs of object and
    64  its count                     trace function)
    72  its capacity              80  actors to send acquires to (a map)
   112  visited (object, function) pairs: 112 slots, 120 count,
        128 capacity
"""

primitive _GcMap
  fun _hash(p: USize): USize =>
    var h = p
    h = (h xor (h >> 33)) * 0xff51afd7ed558ccd
    h = (h xor (h >> 33)) * 0xc4ceb9fe1a85ec53
    h xor (h >> 33)

  fun size(map: USize): USize => _Hoof.load64(map)

  fun get(map: USize, key: USize): USize =>
    """The entry with this key, or 0; its slot in the map's index word."""
    let n = _Hoof.load64(map + 8)
    if n == 0 then return 0 end
    let slots = _Hoof.load64(map + 24)
    var i = _hash(key) and (n - 1)
    var k: USize = 0
    while k < n do
      let e = _Hoof.load64(slots + (i * 8))
      if e == 0 then return 0 end
      if (e != 1) and (_Hoof.load64(e) == key) then
        _Hoof.store64(map + 16, i)
        return e
      end
      i = (i + 1) and (n - 1)
      k = k + 1
    end
    0

  fun put(map: USize, entry: USize) =>
    """Add an entry (its key not already there)."""
    let count = _Hoof.load64(map)
    var n = _Hoof.load64(map + 8)
    if ((count + 1) * 4) > (n * 3) then
      _grow(map)
      n = _Hoof.load64(map + 8)
    end
    let slots = _Hoof.load64(map + 24)
    var i = _hash(_Hoof.load64(entry)) and (n - 1)
    while true do
      let e = _Hoof.load64(slots + (i * 8))
      if (e == 0) or (e == 1) then break end
      i = (i + 1) and (n - 1)
    end
    _Hoof.store64(slots + (i * 8), entry)
    _Hoof.store64(map, count + 1)

  fun _grow(map: USize) =>
    let old_n = _Hoof.load64(map + 8)
    let old = _Hoof.load64(map + 24)
    let n = if old_n == 0 then USize(8) else old_n * 2 end
    let slots = _Rt.alloc(n * 8)
    _Hoof.store64(map + 24, slots)
    _Hoof.store64(map + 8, n)
    _Hoof.store64(map, 0)
    var i: USize = 0
    while i < old_n do
      let e = _Hoof.load64(old + (i * 8))
      if e > 1 then put(map, e) end
      i = i + 1
    end
    if old != 0 then _Rt.free(old) end

  fun next(map: USize, ip: USize): USize =>
    """
    The entry after slot *ip (from HASHMAP_BEGIN, all ones), or 0; *ip
    becomes its slot.
    """
    let n = _Hoof.load64(map + 8)
    let slots = _Hoof.load64(map + 24)
    var i = _Hoof.load64(ip) + 1
    while i < n do
      let e = _Hoof.load64(slots + (i * 8))
      if e > 1 then
        _Hoof.store64(ip, i)
        return e
      end
      i = i + 1
    end
    _Hoof.store64(ip, n)
    0

  fun clear_index(map: USize, i: USize) =>
    """Take the entry at slot i out (iteration goes on past it)."""
    let slots = _Hoof.load64(map + 24)
    if _Hoof.load64(slots + (i * 8)) > 1 then
      _Hoof.store64(slots + (i * 8), 1)
      _Hoof.store64(map, _Hoof.load64(map) - 1)
    end

  fun destroy(map: USize, actors: Bool) =>
    """Free the entries (an actor reference's objects too) and the slots."""
    let n = _Hoof.load64(map + 8)
    let slots = _Hoof.load64(map + 24)
    var i: USize = 0
    while i < n do
      let e = _Hoof.load64(slots + (i * 8))
      if e > 1 then
        if actors then destroy(e + 24, false) end
        _Rt.free(e)
      end
      i = i + 1
    end
    if slots != 0 then _Rt.free(slots) end
    _Hoof.store64(map, 0)
    _Hoof.store64(map + 8, 0)
    _Hoof.store64(map + 24, 0)

  // ---- Objects and actor references ----

  fun object_getorput(map: USize, p: USize, t: USize): USize =>
    let o = get(map, p)
    if o != 0 then return o end
    let n = _Rt.alloc(32)
    _Hoof.store64(n, p)
    _Hoof.store64(n + 24, t)
    put(map, n)
    n

  fun actor_getorput(map: USize, a: USize): USize =>
    let r = get(map, a)
    if r != 0 then return r end
    let n = _Rt.alloc(56)
    _Hoof.store64(n, a)
    put(map, n)
    n

primitive _PageMap
  """
  Which actor an object's memory belongs to: a two-level table of 4 KiB
  pages (bits 47 to 30 of an address, then 29 to 12), written with
  compare-and-swap, read without locks.
  """
  fun _root(): USize =>
    let at = _Hoof.state() + 4000
    var r = _Hoof.load64(at)
    if r == 0 then
      let n = _Rt.alloc(0x40000 * 8)
      r = _Hoof.cas64(at, 0, n)
      if r == 0 then r = n else _Rt.free(n) end
    end
    r

  fun set(p: USize, size: USize, owner: USize) =>
    """Pages p to p + size (4 KiB aligned) belong to owner."""
    let root = _root()
    var page = p
    while page < (p + size) do
      let hi = (page >> 30) and 0x3ffff
      let lo = (page >> 12) and 0x3ffff
      var l2 = _Hoof.load64(root + (hi * 8))
      if l2 == 0 then
        let n = _Rt.alloc(0x40000 * 8)
        l2 = _Hoof.cas64(root + (hi * 8), 0, n)
        if l2 == 0 then l2 = n else _Rt.free(n) end
      end
      _Hoof.store64(l2 + (lo * 8), owner)
      page = page + 0x1000
    end

  fun get(p: USize): USize =>
    """The actor whose heap p is in, or 0."""
    let r = _Hoof.load64(_Hoof.state() + 4000)
    if r == 0 then return 0 end
    let l2 = _Hoof.load64(r + (((p >> 30) and 0x3ffff) * 8))
    if l2 == 0 then return 0 end
    _Hoof.load64(l2 + (((p >> 12) and 0x3ffff) * 8))

primitive _Gc
  fun inc_more(): USize => 256
  fun stride(): U32 => 4      // GC_EPOCH_STRIDE: MARK_COUNT
  fun mutable(): I32 => 0
  fun immutable(): I32 => 1
  fun opaque(): I32 => 2

  // ---- Types ----

  fun traced_by_holders(t: USize): Bool =>
    """might_reference_actor (or an embed routed through its holder)."""
    (t != 0) and (_Hoof.load8(t + 100) != 0)

  fun trace_fn(t: USize): USize => _Hoof.load64(t + 32)

  fun is_actor_type(t: USize): Bool => _Hoof.load64(t + 80) != 0

  // ---- Objects' fields ----

  fun _imm(o: USize): Bool => _Hoof.load8(o + 22) != 0
  fun _set_imm(o: USize) => _Hoof.store8(o + 22, 1)
  fun _rc(o: USize): USize => _Hoof.load64(o + 8)
  fun _set_rc(o: USize, v: USize) => _Hoof.store64(o + 8, v)
  fun _mark(o: USize): U32 => _Hoof.load32(o + 16)
  fun _set_mark(o: USize, v: U32) => _Hoof.store32(o + 16, v)
  fun _pins(o: USize): USize =>
    _Hoof.load8(o + 20).usize() or (_Hoof.load8(o + 21).usize() << 8)
  fun _set_pins(o: USize, v: USize) =>
    _Hoof.store8(o + 20, v.u8())
    _Hoof.store8(o + 21, (v >> 8).u8())

  // ---- The actor's gc_t ----

  fun gc(a: USize): USize => a + 216
  fun _gmark(g: USize): U32 => _Hoof.load32(g)
  fun local(a: USize): USize => a + 232
  fun foreign(a: USize): USize => a + 264

  fun heap_used(a: USize, n: USize) =>
    _Hoof.store64(a + 184, _Hoof.load64(a + 184) + n)

  // ---- Visits and the stack ----

  fun _push(c: USize, p: USize, f: USize) =>
    let count = _Hoof.load64(c + 64)
    if (count + 2) <= _Hoof.load64(c + 72) then
      let s = _Hoof.load64(c + 56) + (count * 8)
      _Hoof.store64(s, p)
      _Hoof.store64(s + 8, f)
      _Hoof.store64(c + 64, count + 2)
      return
    end
    _push_slow(c, p, f)

  fun _push_slow(c: USize, p: USize, f: USize) =>
    let count = _Hoof.load64(c + 64)
    var cap = _Hoof.load64(c + 72)
    if (count + 2) > cap then
      let ncap = if cap == 0 then USize(64) else cap * 2 end
      let ns = _Rt.alloc(ncap * 8)
      let old = _Hoof.load64(c + 56)
      var i: USize = 0
      while i < count do
        _Hoof.store64(ns + (i * 8), _Hoof.load64(old + (i * 8)))
        i = i + 1
      end
      if old != 0 then _Rt.free(old) end
      _Hoof.store64(c + 56, ns)
      _Hoof.store64(c + 72, ncap)
      cap = ncap
    end
    let s = _Hoof.load64(c + 56)
    _Hoof.store64(s + (count * 8), p)
    _Hoof.store64(s + ((count + 1) * 8), f)
    _Hoof.store64(c + 64, count + 2)

  fun recurse(c: USize, p: USize, f: USize) =>
    if f != 0 then _push(c, p, f) end

  fun handlestack(c: USize) =>
    while _Hoof.load64(c + 64) > 0 do
      let count = _Hoof.load64(c + 64) - 2
      _Hoof.store64(c + 64, count)
      let s = _Hoof.load64(c + 56)
      let p = _Hoof.load64(s + (count * 8))
      let f = _Hoof.load64(s + ((count + 1) * 8))
      _Hoof.call2(f, c, p)
    end

  fun first_visit(c: USize, p: USize, t: USize): Bool =>
    var cap = _Hoof.load64(c + 128)
    let count = _Hoof.load64(c + 120)
    if ((count + 1) * 2) > cap then
      let ncap = if cap == 0 then USize(64) else cap * 2 end
      let old = _Hoof.load64(c + 112)
      let ns = _Rt.alloc(ncap * 16)
      _Hoof.store64(c + 112, ns)
      _Hoof.store64(c + 128, ncap)
      var i: USize = 0
      while i < cap do
        let op = _Hoof.load64(old + (i * 16))
        if op != 0 then
          let ot = _Hoof.load64(old + (i * 16) + 8)
          let j = _visit_slot(c, op, ot)
          _Hoof.store64(ns + (j * 16), op)
          _Hoof.store64(ns + (j * 16) + 8, ot)
        end
        i = i + 1
      end
      if old != 0 then _Rt.free(old) end
      cap = ncap
    end
    let i = _visit_slot(c, p, t)
    let s = _Hoof.load64(c + 112)
    if _Hoof.load64(s + (i * 16)) != 0 then return false end
    _Hoof.store64(s + (i * 16), p)
    _Hoof.store64(s + (i * 16) + 8, t)
    _Hoof.store64(c + 120, count + 1)
    true

  fun _visit_slot(c: USize, p: USize, t: USize): USize =>
    let mask = _Hoof.load64(c + 128) - 1
    let s = _Hoof.load64(c + 112)
    var i = (_GcMap._hash(p) xor _GcMap._hash(t)) and mask
    while true do
      let a = _Hoof.load64(s + (i * 16))
      if (a == 0) or ((a == p) and (_Hoof.load64(s + (i * 16) + 8) == t)) then
        break
      end
      i = (i + 1) and mask
    end
    i

  fun end_visits(c: USize) =>
    let cap = _Hoof.load64(c + 128)
    if _Hoof.load64(c + 120) == 0 then return end
    let s = _Hoof.load64(c + 112)
    var i: USize = 0
    while i < (cap * 2) do
      _Hoof.store64(s + (i * 8), 0)
      i = i + 1
    end
    _Hoof.store64(c + 120, 0)

  fun visit_once(c: USize, p: USize, t: USize) =>
    let f = trace_fn(t)
    if (f != 0) and first_visit(c, p, t) then recurse(c, p, f) end

  // ---- Marks: once per message (an epoch) ----

  fun _begin_visit(g: USize, o: USize, m: I32): U32 =>
    """
    VISIT_FIRST (4) the first time in this epoch, else what the earlier
    visit left (0 handled: skip; 1 opaque; 2, 3 borrowed).
    """
    let gm = _gmark(g)
    if _mark(o) < gm then
      _set_mark(o, gm + (if m == opaque() then 1 else 0 end))
      return 4
    end
    if (m == opaque()) or (_mark(o) == gm) then return 0 end
    let v = _mark(o) - gm
    _set_mark(o, gm)
    v

  fun _retrace(c: USize, o: USize, p: USize, t: USize, m: I32) =>
    """
    A second visit this epoch, as another type at the same address (an
    embedded object, or one with no size beside one): traced as that type
    too, once (libponyrt's retrace of routed types).
    """
    if (m == opaque()) or (t == 0) then return end
    let t0 = _Hoof.load64(o + 24)
    if (t0 == t) or (t0 == 0) then return end
    if (m == mutable()) or traced_by_holders(t) or _imm(o) then
      _Hoof.store64(o + 24, t)
      if first_visit(c, p, t) then recurse(c, p, trace_fn(t)) end
    end

  fun _record_opaque_borrow(g: USize, o: USize) =>
    _set_mark(o, _gmark(g) + (if _rc(o) == 0 then 2 else 3 end))

  fun _acquire_actor(c: USize, a: USize) =>
    let r = _GcMap.actor_getorput(c + 80, a)
    _set_rc(r, _rc(r) + inc_more())

  fun _acquire_object(c: USize, a: USize, src: USize) =>
    let r = _GcMap.actor_getorput(c + 80, a)
    let o = _GcMap.object_getorput(r + 24, _Hoof.load64(src), _Hoof.load64(src + 24))
    _set_rc(o, _rc(o) + inc_more())
    _Hoof.store8(o + 22, _Hoof.load8(src + 22))

  fun _acquire_immutable(c: USize, a: USize, o: USize, visit: U32): Bool =>
    _set_imm(o)
    if (visit == 2) or (visit == 3) then
      let r = _GcMap.get(c + 80, a)
      if r != 0 then
        let pending = _GcMap.get(r + 24, _Hoof.load64(o))
        if pending != 0 then
          _Hoof.store64(pending + 24, _Hoof.load64(o + 24))
          _set_imm(pending)
        end
      end
      return visit == 3
    end
    _set_rc(o, _rc(o) + inc_more())
    _acquire_object(c, a, o)
    true

  // ---- Actors ----

  fun _send_local_actor(g: USize) =>
    if _Hoof.load32(g + 4) != _gmark(g) then
      _Hoof.store32(g + 4, _gmark(g))
      _Hoof.store64(g + 8, _Hoof.load64(g + 8) + 1)
    end

  fun _recv_local_actor(g: USize) =>
    if _Hoof.load32(g + 4) != _gmark(g) then
      _Hoof.store32(g + 4, _gmark(g))
      _Hoof.store64(g + 8, _Hoof.load64(g + 8) - 1)
    end

  fun _send_remote_actor(c: USize, g: USize, r: USize) =>
    if _mark(r) == _gmark(g) then return end
    _set_mark(r, _gmark(g))
    if _rc(r) <= 1 then
      _set_rc(r, _rc(r) + (inc_more() - 1))
      _acquire_actor(c, _Hoof.load64(r))
    else
      _set_rc(r, _rc(r) - 1)
    end

  fun _recv_remote_actor(c: USize, g: USize, r: USize) =>
    if _mark(r) == _gmark(g) then return end
    if _rc(r) == 0 then heap_used(_Hoof.load64(c + 8), 1024) end
    _set_mark(r, _gmark(g))
    _set_rc(r, _rc(r) + 1)

  fun trace_actor(c: USize, a: USize) =>
    let cur = _Hoof.load64(c + 8)
    if cur == 0 then return end
    let g = gc(cur)
    match _Hoof.load64(c + 40)
    | 1 =>
      if a == cur then _send_local_actor(g)
      else _send_remote_actor(c, g, _GcMap.actor_getorput(foreign(cur), a)) end
    | 2 =>
      if a == cur then _recv_local_actor(g)
      else _recv_remote_actor(c, g, _GcMap.actor_getorput(foreign(cur), a)) end
    | 3 =>
      if a != cur then _mark_remote_actor(c, g, _GcMap.actor_getorput(foreign(cur), a)) end
    end

  fun create_actor(current: USize, a: USize) =>
    """ponyint_gc_createactor: the creator holds GC_INC_MORE of it."""
    let r = _GcMap.actor_getorput(foreign(current), a)
    _set_rc(r, inc_more())
    heap_used(current, 1024)

  // ---- Objects ----

  fun trace_object(c: USize, p: USize, t: USize, m: I32) =>
    // Marking's usual case, at once: the actor's own object, of its own
    // type, at a slot's start in a small chunk: its traced bit, and its
    // fields the first time (_mark_local's last case).
    if (_Hoof.load64(c + 40) == 3) and (m != opaque()) and (t != 0) then
      let chunk = _PageMap.get(p)
      if chunk != 0 then
        let cur = _Hoof.load64(c + 8)
        let cls = _Hoof.load64(chunk + 16)
        if (cur != 0) and (_Hoof.load64(chunk) == cur) and (cls < 7)
          and (_Hoof.load64(p) == t) and (_Hoof.load32(t + 4) != 0)
        then
          let base = _Hoof.load64(chunk + 8)
          let sh = cls + 4
          let i = (p - base).shr_unsafe(sh)
          if (base + i.shl_unsafe(sh)) == p then
            let at = chunk + 64 + i.shr_unsafe(6).shl_unsafe(3)
            let b = USize(1).shl_unsafe(i and 63)
            let tw = _Hoof.load64(at)
            if (tw and b) == 0 then
              _Hoof.store64(at, tw or b)
              let f = trace_fn(t)
              if f != 0 then _push(c, p, f) end
            end
            return
          end
        end
      end
    end
    let cur = _Hoof.load64(c + 8)
    if cur == 0 then return end
    // An object with no size can be at the end of the one it is embedded
    // in: the address of the next slot.  It belongs to the one before.
    let q = if (t != 0) and (_Hoof.load32(t + 4) == 0) and (p != 0) then p - 1 else p end
    let chunk = _PageMap.get(q)
    let owner = if chunk == 0 then USize(0) else _Hoof.load64(chunk) end
    if owner == 0 then
      // Not in an actor's heap (made before the actors ran, or static):
      // only what it refers to counts.
      if (t != 0) and (m != opaque()) then visit_once(c, p, t) end
      return
    end
    match _Hoof.load64(c + 40)
    | 1 =>
      if owner == cur then _send_local(c, cur, p, t, m)
      else _send_remote(c, cur, owner, p, t, m) end
    | 2 =>
      if owner == cur then _recv_local(c, cur, p, t, m)
      else _recv_remote(c, cur, owner, p, t, m) end
    | 3 =>
      if owner == cur then _mark_local(c, q, t, m)
      else _mark_remote(c, cur, owner, p, t, m) end
    end

  fun _send_local(c: USize, cur: USize, p: USize, t: USize, m: I32) =>
    let g = gc(cur)
    let o = _GcMap.object_getorput(local(cur), p, t)
    let visit = _begin_visit(g, o, m)
    if visit == 0 then _retrace(c, o, p, t, m); return end
    // The type this epoch traces it as (another can share its address).
    if (m != opaque()) and (t != 0) then _Hoof.store64(o + 24, t) end
    if visit == 4 then
      _send_local_actor(g)
      _set_rc(o, _rc(o) + 1)
    end
    if m == opaque() then return end
    if m == immutable() then _set_imm(o) end
    if (not _imm(o)) or traced_by_holders(t) then recurse(c, p, trace_fn(t)) end

  fun _recv_local(c: USize, cur: USize, p: USize, t: USize, m: I32) =>
    let g = gc(cur)
    let o = _GcMap.get(local(cur), p)
    if o == 0 then return end
    if _Hoof.load64(o + 24) == 0 then _Hoof.store64(o + 24, t) end
    let visit = _begin_visit(g, o, m)
    if visit == 0 then _retrace(c, o, p, t, m); return end
    // The type this epoch traces it as (another can share its address).
    if (m != opaque()) and (t != 0) then _Hoof.store64(o + 24, t) end
    if visit == 4 then
      _recv_local_actor(g)
      _set_rc(o, _rc(o) - 1)
    end
    if m == opaque() then return end
    if m == immutable() then _set_imm(o) end
    if (not _imm(o)) or traced_by_holders(t) then recurse(c, p, trace_fn(t)) end

  fun _send_remote(c: USize, cur: USize, owner: USize, p: USize, t: USize,
    m': I32)
  =>
    var m = m'
    let g = gc(cur)
    let r = _GcMap.actor_getorput(foreign(cur), owner)
    let o = _GcMap.object_getorput(r + 24, p, t)
    let visit = _begin_visit(g, o, m)
    if visit == 0 then _retrace(c, o, p, t, m); return end
    // The type this epoch traces it as (another can share its address).
    if (m != opaque()) and (t != 0) then _Hoof.store64(o + 24, t) end
    if visit == 4 then
      _send_remote_actor(c, g, r)
      if _Hoof.load64(c + 48) == cur then _set_pins(o, _pins(o) + 1) end
      if (m == immutable()) and (not _imm(o)) and (_rc(o) > 0) then
        _set_rc(o, _rc(o) + (inc_more() - 1))
        _set_imm(o)
        _acquire_object(c, owner, o)
        m = mutable()
      elseif _rc(o) <= 1 then
        if m == immutable() then _set_imm(o) end
        if m == opaque() then _record_opaque_borrow(g, o) end
        _set_rc(o, _rc(o) + (inc_more() - 1))
        _acquire_object(c, owner, o)
      else
        _set_rc(o, _rc(o) - 1)
      end
    elseif (m == immutable()) and (not _imm(o)) then
      if _acquire_immutable(c, owner, o, visit) then m = mutable() end
    end
    if m == opaque() then return end
    if (m == mutable()) or traced_by_holders(t) then recurse(c, p, trace_fn(t)) end

  fun _recv_remote(c: USize, cur: USize, owner: USize, p: USize, t: USize,
    m: I32)
  =>
    let g = gc(cur)
    let r = _GcMap.actor_getorput(foreign(cur), owner)
    let o = _GcMap.object_getorput(r + 24, p, t)
    if _pins(o) > 0 then _set_pins(o, _pins(o) - 1) end
    let visit = _begin_visit(g, o, m)
    if visit == 0 then _retrace(c, o, p, t, m); return end
    // The type this epoch traces it as (another can share its address).
    if (m != opaque()) and (t != 0) then _Hoof.store64(o + 24, t) end
    if visit == 4 then
      _recv_remote_actor(c, g, r)
      if _rc(o) == 0 then
        heap_used(cur, if t != 0 then _Hoof.load32(t + 4).usize() else 0 end)
        if (m == immutable()) and not traced_by_holders(t) then heap_used(cur, 1024) end
      end
      _set_rc(o, _rc(o) + 1)
    elseif (_rc(o) == 1) and (m == immutable()) and not traced_by_holders(t) then
      heap_used(cur, 1024)
    end
    if m == opaque() then return end
    if m == immutable() then _set_imm(o) end
    if (not _imm(o)) or traced_by_holders(t) then recurse(c, p, trace_fn(t)) end

  // ---- Marking: a local collection ----

  fun _mark_local(c: USize, p: USize, t: USize, m: I32) =>
    """
    The actor's own object: marked in its heap chunk; its fields traced
    the first time it is marked other than opaquely.
    """
    let chunk = _PageMap.get(p)
    if chunk == 0 then return end
    // Inside the actor itself: its own trace traces it.
    if _Hoof.load64(chunk + 16) == 8 then return end
    if (m == opaque()) or (t == 0) or (_Hoof.load32(t + 4) == 0) then
      _Heap.mark_shallow(chunk, p)
      return
    end
    // Traced as other than its own type (its first word, the descriptor):
    // a struct (no descriptor), alone or embedded at an object's start
    // (the same address): kept, and traced once per type by the visited
    // set, as an embedded field inside an object is.
    if _Hoof.load64(p) != t then
      _Heap.mark_shallow(chunk, p)
      if first_visit(c, p, t) then recurse(c, p, trace_fn(t)) end
      return
    end
    // As its own type: traced the first time it is marked.
    match _Heap.mark_traced(chunk, p)
    | 1 => recurse(c, p, trace_fn(t))
    | 2 => if first_visit(c, p, t) then recurse(c, p, trace_fn(t)) end
    end

  fun _mark_remote_actor(c: USize, g: USize, r: USize) =>
    if _mark(r) == _gmark(g) then return end
    heap_used(_Hoof.load64(c + 8), 1024)
    _set_mark(r, _gmark(g))
    if _rc(r) == 0 then
      _set_rc(r, inc_more())
      _acquire_actor(c, _Hoof.load64(r))
    end

  fun _mark_remote(c: USize, cur: USize, owner: USize, p: USize, t: USize,
    m': I32)
  =>
    var m = m'
    let g = gc(cur)
    let r = _GcMap.actor_getorput(foreign(cur), owner)
    let o = _GcMap.object_getorput(r + 24, p, t)
    if (t != 0) and (_Hoof.load64(o + 24) == 0) then _Hoof.store64(o + 24, t) end
    let visit = _begin_visit(g, o, m)
    if visit == 0 then _retrace(c, o, p, t, m); return end
    // The type this epoch traces it as (another can share its address).
    if (m != opaque()) and (t != 0) then _Hoof.store64(o + 24, t) end
    if visit == 4 then
      heap_used(cur, if t != 0 then _Hoof.load32(t + 4).usize() else 0 end)
      _mark_remote_actor(c, g, r)
    end
    if (m == immutable()) and (not _imm(o)) and (_rc(o) > 0) then
      if _acquire_immutable(c, owner, o, visit) then m = mutable() end
    elseif _rc(o) == 0 then
      if m == immutable() then _set_imm(o) end
      if m == opaque() then _record_opaque_borrow(g, o) end
      _set_rc(o, _rc(o) + inc_more())
      _acquire_object(c, owner, o)
    end
    if (m == opaque()) or (t == 0) then return end
    if (m == mutable()) or traced_by_holders(t) then recurse(c, p, trace_fn(t)) end

  fun collect(c: USize, a: USize) =>
    """
    libponyrt's collect_at_boundary, after a behaviour: mark from the
    actor's fields and the immutable objects other actors hold, then
    release what it no longer references.  Its own memory isn't freed
    yet; the heap's size counts as live.
    """
    collect_begin(c, a)
    collect_end(c, a)

  fun collect_begin(c: USize, a: USize) =>
    """
    A collection begun: marking, from the actor's fields.  The stack's roots
    (a poll's, in a behaviour) are traced into it before collect_end.
    """
    _Hoof.store64(a + 184, 0)
    _Hoof.store64(c + 40, 3)
    let f = trace_fn(_Hoof.load64(a))
    if f != 0 then _Hoof.call2(f, c, a) end

  fun collect_end(c: USize, a: USize) =>
    """The rest of a collection: what is marked kept, the rest released."""
    let before = _GcMap.size(foreign(a))
    let g = gc(a)
    // ponyint_gc_markimmutable
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let o = _GcMap.next(local(a), ip)
      if o == 0 then break end
      let t = _Hoof.load64(o + 24)
      if _imm(o) and (_rc(o) > 0) and (t != 0) and not traced_by_holders(t) then
        _mark_local(c, _Hoof.load64(o), t, immutable())
      end
    end
    handlestack(c)
    end_visits(c)
    send_acquire(c)
    _sweep(c, a, g)
    done(g)
    _Hoof.store64(c + 40, 0)
    // ponyint_heap_endgc: the heap swept, what is live counted.
    let prev = _Hoof.load64(a + 192)
    let h = _Hoof.load64(a + 64)
    let live = if h == 0 then USize(0) else _Heap.sweep(c, h) end
    _Hoof.store64(a + 184, _Hoof.load64(a + 184) + live)
    var next = _Hoof.load64(a + 184) * 2
    if next < 0x4000 then next = 0x4000 end
    let deleted = before - _GcMap.size(foreign(a)).min(before)
    if (deleted > 128) and (prev != 0) and (next > prev) then next = prev end
    _Hoof.store64(a + 192, next)
    _Rt.free(ip)

  fun _sweep(c: USize, a: USize, g: USize) =>
    // ponyint_objectmap_sweep: the actor's objects no one else holds.
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let o = _GcMap.next(local(a), ip)
      if o == 0 then break end
      if _rc(o) == 0 then
        _GcMap.clear_index(local(a), _Hoof.load64(ip))
        _Rt.free(o)
      else
        // Another actor holds it: kept (an object with no size, the one
        // it ends).
        let ot = _Hoof.load64(o + 24)
        var op = _Hoof.load64(o)
        if (ot != 0) and (_Hoof.load32(ot + 4) == 0) then op = op - 1 end
        let ch = _PageMap.get(op)
        if (ch != 0) and (_Hoof.load64(ch) == a) and (_Hoof.load64(ch + 16) != 8) then
          _Heap.mark_shallow(ch, op)
        end
      end
    end
    // ponyint_actormap_sweep: references not marked go back to their owners.
    _Hoof.store64(ip, USize.max_value())
    let gm = _gmark(g)
    while true do
      let r = _GcMap.next(foreign(a), ip)
      if r == 0 then break end
      if _mark(r) == gm then
        _send_release(c, _move_unmarked(r, gm))
      else
        _GcMap.clear_index(foreign(a), _Hoof.load64(ip))
        _send_release(c, r)
      end
    end
    _Rt.free(ip)

  fun reap(c: USize, a: USize) =>
    """
    Collect an actor no one can reach and that has nothing to do: its
    finaliser, its references released, its heap's finalisers.
    """
    _Hoof.store64(a + 312, 1)
    let fin = _Hoof.load64(_Hoof.load64(a) + 88)
    if fin != 0 then _Hoof.call2(fin, a, 0) end
    reap_rest(c, a)

  fun reap_rest(c: USize, a: USize) =>
    """A collected actor's references released, its heap gone."""
    // Every actor and object it holds goes back.
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let r = _GcMap.next(foreign(a), ip)
      if r == 0 then break end
      _GcMap.clear_index(foreign(a), _Hoof.load64(ip))
      _send_release(c, r)
    end
    _Rt.free(ip)
    let h = _Hoof.load64(a + 64)
    if h != 0 then _Heap.destroy(h) end
    _GcMap.destroy(local(a), false)

  fun _move_unmarked(from: USize, gm: U32): USize =>
    if _GcMap.size(from + 24) == 0 then return 0 end
    var to: USize = 0
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let o = _GcMap.next(from + 24, ip)
      if o == 0 then break end
      if (_mark(o) >= gm) or (_pins(o) > 0) then continue end
      _GcMap.clear_index(from + 24, _Hoof.load64(ip))
      if to == 0 then
        to = _Rt.alloc(56)
        _Hoof.store64(to, _Hoof.load64(from))
      end
      _GcMap.put(to + 24, o)
    end
    _Rt.free(ip)
    to

  fun _send_release(c: USize, r: USize) =>
    if r == 0 then return end
    if (_rc(r) == 0) and (_GcMap.size(r + 24) == 0) then
      _GcMap.destroy(r + 24, false)
      _Rt.free(r)
      return
    end
    let msg = _Rt.pony_alloc_msg(0, release_id())
    _Hoof.store64(msg + 16, r)
    _Rt.pony_sendv(c, _Hoof.load64(r), msg, msg, false)

  // ---- A message's tracing ----

  fun start(c: USize, mode: USize, target: USize) =>
    _Hoof.store64(c + 40, mode)
    _Hoof.store64(c + 48, target)

  fun send_done(c: USize) =>
    if _Hoof.load64(c + 8) == 0 then return end
    handlestack(c)
    end_visits(c)
    send_acquire(c)
    done(gc(_Hoof.load64(c + 8)))
    _Hoof.store64(c + 40, 0)
    _Hoof.store64(c + 48, 0)

  fun recv_done(c: USize) =>
    if _Hoof.load64(c + 8) == 0 then return end
    handlestack(c)
    end_visits(c)
    done(gc(_Hoof.load64(c + 8)))
    _Hoof.store64(c + 40, 0)

  fun done(g: USize) =>
    """ponyint_gc_done: the next epoch."""
    let m = _gmark(g) + stride()
    _Hoof.store32(g, m)
    if m == 0 then _reset_marks(g) end

  fun _reset_marks(g: USize) =>
    _Hoof.store32(g, stride())
    _Hoof.store32(g + 4, 0)
    _clear_marks(g + 16)
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let r = _GcMap.next(g + 48, ip)
      if r == 0 then break end
      _set_mark(r, 0)
      _clear_marks(r + 24)
    end
    _Rt.free(ip)

  fun _clear_marks(map: USize) =>
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let o = _GcMap.next(map, ip)
      if o == 0 then break end
      _set_mark(o, 0)
    end
    _Rt.free(ip)

  fun send_acquire(c: USize) =>
    """An ACQUIRE message to each actor this message gave references to."""
    let map = c + 80
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let r = _GcMap.next(map, ip)
      if r == 0 then break end
      _GcMap.clear_index(map, _Hoof.load64(ip))
      let msg = _Rt.pony_alloc_msg(0, acquire_id())
      _Hoof.store64(msg + 16, r)
      _Rt.pony_sendv(c, _Hoof.load64(r), msg, msg, false)
    end
    _Rt.free(ip)
    // The emptied map's slots are kept for the next message.
    _Hoof.store64(map, 0)
    let n = _Hoof.load64(map + 8)
    let s = _Hoof.load64(map + 24)
    var i: USize = 0
    while i < n do _Hoof.store64(s + (i * 8), 0); i = i + 1 end

  fun acquire_id(): U32 => U32.max_value() - 4
  fun release_id(): U32 => U32.max_value() - 3

  fun acquire(a: USize, r: USize) =>
    """An ACQUIRE message: the references another actor now holds."""
    let g = gc(a)
    _Hoof.store64(g + 8, _Hoof.load64(g + 8) + _rc(r))
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let o = _GcMap.next(r + 24, ip)
      if o == 0 then break end
      let lo = _GcMap.object_getorput(local(a), _Hoof.load64(o), _Hoof.load64(o + 24))
      _set_rc(lo, _rc(lo) + _rc(o))
      if _imm(o) then _set_imm(lo) end
    end
    _Rt.free(ip)
    _GcMap.destroy(r + 24, false)
    _Rt.free(r)

  fun release(a: USize, r: USize) =>
    """A RELEASE message: references another actor no longer holds."""
    let g = gc(a)
    _Hoof.store64(g + 8, _Hoof.load64(g + 8) - _rc(r))
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let o = _GcMap.next(r + 24, ip)
      if o == 0 then break end
      let lo = _GcMap.get(local(a), _Hoof.load64(o))
      if lo != 0 then _set_rc(lo, _rc(lo) - _rc(o)) end
    end
    _Rt.free(ip)
    _GcMap.destroy(r + 24, false)
    _Rt.free(r)
