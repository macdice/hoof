"""
hoof's runtime: ORCA, the garbage collector's reference counting, as
libponyrt's gc/gc.c, gc/trace.c, gc/objectmap.c and gc/actormap.c do it
(laid out as hoof likes; what ponyc's tests look at is in hoof_hooks.pony):

Its records: _Desc (a type's descriptor), _Obj (object_t), _ARef (actorref_t), _MapHdr (hashmap_t)
and _GcState (gc_t), below; the actor's heap `used` is _Actor.heap_used.

A worker's context, the GC's part too: _Ctx (hoof_sched.pony).
"""

primitive _Desc
  """
  A type's descriptor (ponyc's pony_type_t, as src/gen/gen.pony writes
  it), then its vtable.
  """
  // 0: its type id
  fun id(t: USize): U32 => _Hoof.load32(t)
  fun set_id(t: USize, v: U32) => _Hoof.store32(t, v)
  // 4: an object's size (0: no size, embedded at another's end)
  fun size(t: USize): U32 => _Hoof.load32(t + 4)
  fun set_size(t: USize, v: U32) => _Hoof.store32(t + 4, v)
  // 20: where its fields start (8; an actor 320)
  fun field_offset(t: USize): U32 => _Hoof.load32(t + 20)
  fun set_field_offset(t: USize, v: U32) => _Hoof.store32(t + 20, v)
  // 24: its one instance (a primitive)
  fun instance(t: USize): USize => _Hoof.load64(t + 24)
  fun set_instance(t: USize, v: USize) => _Hoof.store64(t + 24, v)
  // 32: its trace function
  fun trace(t: USize): USize => _Hoof.load64(t + 32)
  fun set_trace(t: USize, v: USize) => _Hoof.store64(t + 32, v)
  // 80: its dispatch function (an actor; 0 otherwise)
  fun dispatch(t: USize): USize => _Hoof.load64(t + 80)
  fun set_dispatch(t: USize, v: USize) => _Hoof.store64(t + 80, v)
  // 88: its finaliser
  fun final(t: USize): USize => _Hoof.load64(t + 88)
  fun set_final(t: USize, v: USize) => _Hoof.store64(t + 88, v)
  // 96: its _event_notify behaviour's id (-1 for none)
  fun event_notify(t: USize): U32 => _Hoof.load32(t + 96)
  fun set_event_notify(t: USize, v: U32) => _Hoof.store32(t + 96, v)
  // 100: might it reference an actor (or route an embed through its holder)?
  fun might_ref_actor(t: USize): U8 => _Hoof.load8(t + 100)
  fun set_might_ref_actor(t: USize, v: U8) => _Hoof.store8(t + 100, v)
  // 101: has it embedded fields (their addresses inside it)?
  fun embeds(t: USize): U8 => _Hoof.load8(t + 101)
  fun set_embeds(t: USize, v: U8) => _Hoof.store8(t + 101, v)
  // 102: what kind of box it is: 1 a number's, 2 a tuple's, 0 none
  fun box_kind(t: USize): U8 => _Hoof.load8(t + 102)
  fun set_box_kind(t: USize, v: U8) => _Hoof.store8(t + 102, v)
  // 120: the vtable
  fun vtable_at(t: USize): USize => t + 120

primitive _Obj
  """
  An object an actor knows of (object_t, 32 bytes).
  """
  // 0: its address
  fun address(o: USize): USize => _Hoof.load64(o)
  fun set_address(o: USize, v: USize) => _Hoof.store64(o, v)
  // 8: its reference count
  fun rc(o: USize): USize => _Hoof.load64(o + 8)
  fun set_rc(o: USize, v: USize) => _Hoof.store64(o + 8, v)
  // 16: the mark of the trace that last saw it
  fun mark(o: USize): U32 => _Hoof.load32(o + 16)
  fun set_mark(o: USize, v: U32) => _Hoof.store32(o + 16, v)
  // 20: self-send pins (a u16, low byte)
  fun pins_lo(o: USize): U8 => _Hoof.load8(o + 20)
  fun set_pins_lo(o: USize, v: U8) => _Hoof.store8(o + 20, v)
  // 21: high byte
  fun pins_hi(o: USize): U8 => _Hoof.load8(o + 21)
  fun set_pins_hi(o: USize, v: U8) => _Hoof.store8(o + 21, v)
  // 22: immutable?
  fun imm(o: USize): U8 => _Hoof.load8(o + 22)
  fun set_imm(o: USize, v: U8) => _Hoof.store8(o + 22, v)
  // 24: its type (descriptor)
  fun desc(o: USize): USize => _Hoof.load64(o + 24)
  fun set_desc(o: USize, v: USize) => _Hoof.store64(o + 24, v)

primitive _ARef
  """
  A reference to another actor (actorref_t, 56 bytes): its first
  three fields as an object's (_Obj).
  """
  // 0: the actor
  fun target(r: USize): USize => _Hoof.load64(r)
  fun set_target(r: USize, v: USize) => _Hoof.store64(r, v)
  // 8: its reference count
  fun rc(r: USize): USize => _Hoof.load64(r + 8)
  fun set_rc(r: USize, v: USize) => _Hoof.store64(r + 8, v)
  // 16: the mark of the trace that last saw it
  fun mark(r: USize): U32 => _Hoof.load32(r + 16)
  fun set_mark(r: USize, v: U32) => _Hoof.store32(r + 16, v)
  // 24: its objects this actor knows of (a map)
  fun objects_at(r: USize): USize => r + 24

primitive _GcState
  """
  An actor's GC state (gc_t, at _Actor.gc_at).
  """
  // 0: this trace's mark
  fun mark(g: USize): U32 => _Hoof.load32(g)
  fun set_mark(g: USize, v: U32) => _Hoof.store32(g, v)
  // 4: the mark its rc was last counted under
  fun rc_mark(g: USize): U32 => _Hoof.load32(g + 4)
  fun set_rc_mark(g: USize, v: U32) => _Hoof.store32(g + 4, v)
  // 8: the count of references others hold
  fun rc(g: USize): USize => _Hoof.load64(g + 8)
  fun set_rc(g: USize, v: USize) => _Hoof.store64(g + 8, v)
  // 16: the objects it knows of (a map)
  fun local_at(g: USize): USize => g + 16
  // 48: the actors it knows of (a map)
  fun foreign_at(g: USize): USize => g + 48

primitive _MapHdr
  """
  A map (hashmap_t, 32 bytes): its slots each an entry's address, 0
  for none, 1 for one taken out; an entry's key is its first word.  All
  zero is an empty map.
  """
  // 0: entries
  fun count(map: USize): USize => _Hoof.load64(map)
  fun set_count(map: USize, v: USize) => _Hoof.store64(map, v)
  // 8: slots
  fun size(map: USize): USize => _Hoof.load64(map + 8)
  fun set_size(map: USize, v: USize) => _Hoof.store64(map + 8, v)
  // 16: (libponyrt keeps a bitmap here)
  fun unused(map: USize): USize => _Hoof.load64(map + 16)
  fun set_unused(map: USize, v: USize) => _Hoof.store64(map + 16, v)
  // 24: the slots
  fun slots(map: USize): USize => _Hoof.load64(map + 24)
  fun set_slots(map: USize, v: USize) => _Hoof.store64(map + 24, v)

primitive _GcMap
  fun _hash(p: USize): USize =>
    var h = p
    h = (h xor (h >> 33)) * 0xff51afd7ed558ccd
    h = (h xor (h >> 33)) * 0xc4ceb9fe1a85ec53
    h xor (h >> 33)

  fun size(map: USize): USize => _MapHdr.count(map)

  fun get(map: USize, key: USize): USize =>
    """The entry with this key, or 0; its slot in the map's index word."""
    let n = _MapHdr.size(map)
    if n == 0 then return 0 end
    let slots = _MapHdr.slots(map)
    var i = _hash(key) and (n - 1)
    var k: USize = 0
    while k < n do
      let e = _Hoof.load64(slots + (i * 8))
      if e == 0 then return 0 end
      if (e != 1) and (_Hoof.load64(e) == key) then
        _MapHdr.set_unused(map, i)
        return e
      end
      i = (i + 1) and (n - 1)
      k = k + 1
    end
    0

  fun put(map: USize, entry: USize) =>
    """Add an entry (its key not already there)."""
    let count = _MapHdr.count(map)
    var n = _MapHdr.size(map)
    if ((count + 1) * 4) > (n * 3) then
      _grow(map)
      n = _MapHdr.size(map)
    end
    let slots = _MapHdr.slots(map)
    var i = _hash(_Hoof.load64(entry)) and (n - 1)
    while true do
      let e = _Hoof.load64(slots + (i * 8))
      if (e == 0) or (e == 1) then break end
      i = (i + 1) and (n - 1)
    end
    _Hoof.store64(slots + (i * 8), entry)
    _MapHdr.set_count(map, count + 1)

  fun _grow(map: USize) =>
    let old_n = _MapHdr.size(map)
    let old = _MapHdr.slots(map)
    let n = if old_n == 0 then USize(8) else old_n * 2 end
    let slots = _Rt.alloc(n * 8)
    _MapHdr.set_slots(map, slots)
    _MapHdr.set_size(map, n)
    _MapHdr.set_count(map, 0)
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
    let n = _MapHdr.size(map)
    let slots = _MapHdr.slots(map)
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
    let slots = _MapHdr.slots(map)
    if _Hoof.load64(slots + (i * 8)) > 1 then
      _Hoof.store64(slots + (i * 8), 1)
      _MapHdr.set_count(map, _MapHdr.count(map) - 1)
    end

  fun destroy(map: USize, actors: Bool) =>
    """Free the entries (an actor reference's objects too) and the slots."""
    let n = _MapHdr.size(map)
    let slots = _MapHdr.slots(map)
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
    _MapHdr.set_count(map, 0)
    _MapHdr.set_size(map, 0)
    _MapHdr.set_slots(map, 0)

  // ---- Objects and actor references ----

  fun object_getorput(map: USize, p: USize, t: USize): USize =>
    let o = get(map, p)
    if o != 0 then return o end
    let n = _Rt.alloc(32)
    _Obj.set_address(n, p)
    _Obj.set_desc(n, t)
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
    let at = _State.page_map_at(_Hoof.state())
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
    let r = _State.page_map(_Hoof.state())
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
    (t != 0) and (_Desc.might_ref_actor(t) != 0)

  fun trace_fn(t: USize): USize => _Desc.trace(t)

  fun is_actor_type(t: USize): Bool => _Desc.dispatch(t) != 0

  // ---- Objects' fields ----

  fun _imm(o: USize): Bool => _Obj.imm(o) != 0
  fun _set_imm(o: USize) => _Obj.set_imm(o, 1)
  fun _rc(o: USize): USize => _Obj.rc(o)
  fun _set_rc(o: USize, v: USize) => _Obj.set_rc(o, v)
  fun _mark(o: USize): U32 => _Obj.mark(o)
  fun _set_mark(o: USize, v: U32) => _Obj.set_mark(o, v)
  fun _pins(o: USize): USize =>
    _Obj.pins_lo(o).usize() or (_Obj.pins_hi(o).usize() << 8)
  fun _set_pins(o: USize, v: USize) =>
    _Obj.set_pins_lo(o, v.u8())
    _Obj.set_pins_hi(o, (v >> 8).u8())

  // ---- The actor's gc_t ----

  fun gc(a: USize): USize => _Actor.gc_at(a)
  fun _gmark(g: USize): U32 => _GcState.mark(g)
  fun local(a: USize): USize => _Actor.local_at(a)
  fun foreign(a: USize): USize => _Actor.foreign_at(a)

  fun heap_used(a: USize, n: USize) =>
    _Actor.set_heap_used(a, _Actor.heap_used(a) + n)

  // ---- Visits and the stack ----

  fun _push(c: USize, p: USize, f: USize) =>
    let count = _Ctx.stack_count(c)
    if (count + 2) <= _Ctx.stack_cap(c) then
      let s = _Ctx.stack(c) + (count * 8)
      _Hoof.store64(s, p)             // a pair: the object,
      _Hoof.store64(s + 8, f)         // and its trace function
      _Ctx.set_stack_count(c, count + 2)
      return
    end
    _push_slow(c, p, f)

  fun _push_slow(c: USize, p: USize, f: USize) =>
    let count = _Ctx.stack_count(c)
    var cap = _Ctx.stack_cap(c)
    if (count + 2) > cap then
      let ncap = if cap == 0 then USize(64) else cap * 2 end
      let ns = _Rt.alloc(ncap * 8)
      let old = _Ctx.stack(c)
      var i: USize = 0
      while i < count do
        _Hoof.store64(ns + (i * 8), _Hoof.load64(old + (i * 8)))
        i = i + 1
      end
      if old != 0 then _Rt.free(old) end
      _Ctx.set_stack(c, ns)
      _Ctx.set_stack_cap(c, ncap)
      cap = ncap
    end
    let s = _Ctx.stack(c)
    _Hoof.store64(s + (count * 8), p)
    _Hoof.store64(s + ((count + 1) * 8), f)
    _Ctx.set_stack_count(c, count + 2)

  fun recurse(c: USize, p: USize, f: USize) =>
    if f != 0 then _push(c, p, f) end

  fun handlestack(c: USize) =>
    while _Ctx.stack_count(c) > 0 do
      let count = _Ctx.stack_count(c) - 2
      _Ctx.set_stack_count(c, count)
      let s = _Ctx.stack(c)
      let p = _Hoof.load64(s + (count * 8))
      let f = _Hoof.load64(s + ((count + 1) * 8))
      _Hoof.call2(f, c, p)
    end

  fun first_visit(c: USize, p: USize, t: USize): Bool =>
    var cap = _Ctx.visited_cap(c)
    let count = _Ctx.visited_count(c)
    if ((count + 1) * 2) > cap then
      let ncap = if cap == 0 then USize(64) else cap * 2 end
      let old = _Ctx.visited(c)
      let ns = _Rt.alloc(ncap * 16)
      _Ctx.set_visited(c, ns)
      _Ctx.set_visited_cap(c, ncap)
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
    let s = _Ctx.visited(c)
    if _Hoof.load64(s + (i * 16)) != 0 then return false end
    _Hoof.store64(s + (i * 16), p)
    _Hoof.store64(s + (i * 16) + 8, t)
    _Ctx.set_visited_count(c, count + 1)
    true

  fun _visit_slot(c: USize, p: USize, t: USize): USize =>
    let mask = _Ctx.visited_cap(c) - 1
    let s = _Ctx.visited(c)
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
    let cap = _Ctx.visited_cap(c)
    if _Ctx.visited_count(c) == 0 then return end
    let s = _Ctx.visited(c)
    var i: USize = 0
    while i < (cap * 2) do
      _Hoof.store64(s + (i * 8), 0)
      i = i + 1
    end
    _Ctx.set_visited_count(c, 0)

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
    let t0 = _Obj.desc(o)
    if (t0 == t) or (t0 == 0) then return end
    if (m == mutable()) or traced_by_holders(t) or _imm(o) then
      _Obj.set_desc(o, t)
      if first_visit(c, p, t) then recurse(c, p, trace_fn(t)) end
    end

  fun _record_opaque_borrow(g: USize, o: USize) =>
    _set_mark(o, _gmark(g) + (if _rc(o) == 0 then 2 else 3 end))

  fun _acquire_actor(c: USize, a: USize) =>
    let r = _GcMap.actor_getorput(_Ctx.acquires_at(c), a)
    _set_rc(r, _rc(r) + inc_more())

  fun _acquire_object(c: USize, a: USize, src: USize) =>
    let r = _GcMap.actor_getorput(_Ctx.acquires_at(c), a)
    let o = _GcMap.object_getorput(_ARef.objects_at(r), _Obj.address(src), _Obj.desc(src))
    _set_rc(o, _rc(o) + inc_more())
    _Obj.set_imm(o, _Obj.imm(src))

  fun _acquire_immutable(c: USize, a: USize, o: USize, visit: U32): Bool =>
    _set_imm(o)
    if (visit == 2) or (visit == 3) then
      let r = _GcMap.get(_Ctx.acquires_at(c), a)
      if r != 0 then
        let pending = _GcMap.get(_ARef.objects_at(r), _Obj.address(o))
        if pending != 0 then
          _Obj.set_desc(pending, _Obj.desc(o))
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
    if _GcState.rc_mark(g) != _gmark(g) then
      _GcState.set_rc_mark(g, _gmark(g))
      _GcState.set_rc(g, _GcState.rc(g) + 1)
    end

  fun _recv_local_actor(g: USize) =>
    if _GcState.rc_mark(g) != _gmark(g) then
      _GcState.set_rc_mark(g, _gmark(g))
      _GcState.set_rc(g, _GcState.rc(g) - 1)
    end

  fun _send_remote_actor(c: USize, g: USize, r: USize) =>
    if _mark(r) == _gmark(g) then return end
    _set_mark(r, _gmark(g))
    if _rc(r) <= 1 then
      _set_rc(r, _rc(r) + (inc_more() - 1))
      _acquire_actor(c, _ARef.target(r))
    else
      _set_rc(r, _rc(r) - 1)
    end

  fun _recv_remote_actor(c: USize, g: USize, r: USize) =>
    if _mark(r) == _gmark(g) then return end
    if _rc(r) == 0 then heap_used(_Ctx.running(c), 1024) end
    _set_mark(r, _gmark(g))
    _set_rc(r, _rc(r) + 1)

  fun trace_actor(c: USize, a: USize) =>
    let cur = _Ctx.running(c)
    if cur == 0 then return end
    let g = gc(cur)
    match _Ctx.trace_mode(c)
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
    let cur = _Ctx.running(c)
    if cur == 0 then return end
    // An object with no size can be at the end of the one it is embedded
    // in: the address of the next slot.  It belongs to the one before.
    let q = if (t != 0) and (_Desc.size(t) == 0) and (p != 0) then p - 1 else p end
    let chunk = _PageMap.get(q)
    let owner = if chunk == 0 then USize(0) else _Chunk.owner(chunk) end
    if owner == 0 then
      // Not in an actor's heap (made before the actors ran, or static: a
      // primitive): only what it refers to counts.
      if (t != 0) and (m != opaque()) then visit_once(c, p, t) end
      return
    end
    let mode = _Ctx.trace_mode(c)
    if (mode == 3) and (owner == cur) then
      // Marking the actor's own object: its usual cases at once.
      if m == opaque() then
        // Kept, its fields not traced (a boxed tuple's box).
        if _Chunk.cls(chunk) != 8 then _Heap.mark_shallow(chunk, q) end
        return
      end
      // Of its own type, at a slot's start in a small chunk: its traced
      // bit, and its fields the first time.
      let cls = _Chunk.cls(chunk)
      if (t != 0) and (q == p) and (cls < 7) and (_Hoof.load64(p) == t) then
        let base = _Chunk.base(chunk)
        let sh = cls + 4
        let i = (p - base).shr_unsafe(sh)
        if (base + i.shl_unsafe(sh)) == p then
          let at = _Chunk.traced_at(chunk) + i.shr_unsafe(6).shl_unsafe(3)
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
      _mark_local(c, q, t, m)
      return
    end
    match mode
    | 1 =>
      if owner == cur then _send_local(c, cur, p, t, m)
      else _send_remote(c, cur, owner, p, t, m) end
    | 2 =>
      if owner == cur then _recv_local(c, cur, p, t, m)
      else _recv_remote(c, cur, owner, p, t, m) end
    | 3 => _mark_remote(c, cur, owner, p, t, m)
    end

  fun _send_local(c: USize, cur: USize, p: USize, t: USize, m: I32) =>
    let g = gc(cur)
    let o = _GcMap.object_getorput(local(cur), p, t)
    let visit = _begin_visit(g, o, m)
    if visit == 0 then _retrace(c, o, p, t, m); return end
    // The type this epoch traces it as (another can share its address).
    if (m != opaque()) and (t != 0) then _Obj.set_desc(o, t) end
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
    if _Obj.desc(o) == 0 then _Obj.set_desc(o, t) end
    let visit = _begin_visit(g, o, m)
    if visit == 0 then _retrace(c, o, p, t, m); return end
    // The type this epoch traces it as (another can share its address).
    if (m != opaque()) and (t != 0) then _Obj.set_desc(o, t) end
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
    let o = _GcMap.object_getorput(_ARef.objects_at(r), p, t)
    let visit = _begin_visit(g, o, m)
    if visit == 0 then _retrace(c, o, p, t, m); return end
    // The type this epoch traces it as (another can share its address).
    if (m != opaque()) and (t != 0) then _Obj.set_desc(o, t) end
    if visit == 4 then
      _send_remote_actor(c, g, r)
      if _Ctx.trace_target(c) == cur then _set_pins(o, _pins(o) + 1) end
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
    let o = _GcMap.object_getorput(_ARef.objects_at(r), p, t)
    if _pins(o) > 0 then _set_pins(o, _pins(o) - 1) end
    let visit = _begin_visit(g, o, m)
    if visit == 0 then _retrace(c, o, p, t, m); return end
    // The type this epoch traces it as (another can share its address).
    if (m != opaque()) and (t != 0) then _Obj.set_desc(o, t) end
    if visit == 4 then
      _recv_remote_actor(c, g, r)
      if _rc(o) == 0 then
        heap_used(cur, if t != 0 then _Desc.size(t).usize() else 0 end)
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
    if _Chunk.cls(chunk) == 8 then return end
    if (m == opaque()) or (t == 0) or (_Desc.size(t) == 0) then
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
    heap_used(_Ctx.running(c), 1024)
    _set_mark(r, _gmark(g))
    if _rc(r) == 0 then
      _set_rc(r, inc_more())
      _acquire_actor(c, _ARef.target(r))
    end

  fun _mark_remote(c: USize, cur: USize, owner: USize, p: USize, t: USize,
    m': I32)
  =>
    var m = m'
    let g = gc(cur)
    let r = _GcMap.actor_getorput(foreign(cur), owner)
    let o = _GcMap.object_getorput(_ARef.objects_at(r), p, t)
    if (t != 0) and (_Obj.desc(o) == 0) then _Obj.set_desc(o, t) end
    let visit = _begin_visit(g, o, m)
    if visit == 0 then _retrace(c, o, p, t, m); return end
    // The type this epoch traces it as (another can share its address).
    if (m != opaque()) and (t != 0) then _Obj.set_desc(o, t) end
    if visit == 4 then
      heap_used(cur, if t != 0 then _Desc.size(t).usize() else 0 end)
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
    _Actor.set_heap_used(a, 0)
    _Ctx.set_trace_mode(c, 3)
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
      let t = _Obj.desc(o)
      if _imm(o) and (_rc(o) > 0) and (t != 0) and not traced_by_holders(t) then
        _mark_local(c, _Obj.address(o), t, immutable())
      end
    end
    handlestack(c)
    end_visits(c)
    send_acquire(c)
    _sweep(c, a, g)
    done(g)
    _Ctx.set_trace_mode(c, 0)
    // ponyint_heap_endgc: the heap swept, what is live counted.
    let prev = _Actor.heap_next_gc(a)
    let h = _Actor.heap(a)
    let live = if h == 0 then USize(0) else _Heap.sweep(c, h) end
    _Actor.set_heap_used(a, _Actor.heap_used(a) + live)
    var next = _Actor.heap_used(a) * 2
    if next < 0x4000 then next = 0x4000 end
    let deleted = before - _GcMap.size(foreign(a)).min(before)
    if (deleted > 128) and (prev != 0) and (next > prev) then next = prev end
    _Actor.set_heap_next_gc(a, next)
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
        let ot = _Obj.desc(o)
        var op = _Obj.address(o)
        if (ot != 0) and (_Desc.size(ot) == 0) then op = op - 1 end
        let ch = _PageMap.get(op)
        if (ch != 0) and (_Chunk.owner(ch) == a) and (_Chunk.cls(ch) != 8) then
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
    _Actor.set_collected(a, 1)
    let fin = _Desc.final(_Hoof.load64(a))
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
    let h = _Actor.heap(a)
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
    if (_rc(r) == 0) and (_GcMap.size(_ARef.objects_at(r)) == 0) then
      _GcMap.destroy(_ARef.objects_at(r), false)
      _Rt.free(r)
      return
    end
    let msg = _Rt.pony_alloc_msg(0, release_id())
    _Msg.set_body(msg, r)
    _Rt.pony_sendv(c, _ARef.target(r), msg, msg, false)

  // ---- A message's tracing ----

  fun start(c: USize, mode: USize, target: USize) =>
    _Ctx.set_trace_mode(c, mode)
    _Ctx.set_trace_target(c, target)

  fun send_done(c: USize) =>
    if _Ctx.running(c) == 0 then return end
    handlestack(c)
    end_visits(c)
    send_acquire(c)
    done(gc(_Ctx.running(c)))
    _Ctx.set_trace_mode(c, 0)
    _Ctx.set_trace_target(c, 0)

  fun recv_done(c: USize) =>
    if _Ctx.running(c) == 0 then return end
    handlestack(c)
    end_visits(c)
    done(gc(_Ctx.running(c)))
    _Ctx.set_trace_mode(c, 0)

  fun done(g: USize) =>
    """ponyint_gc_done: the next epoch."""
    let m = _gmark(g) + stride()
    _GcState.set_mark(g, m)
    if m == 0 then _reset_marks(g) end

  fun _reset_marks(g: USize) =>
    _GcState.set_mark(g, stride())
    _GcState.set_rc_mark(g, 0)
    _clear_marks(_GcState.local_at(g))
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let r = _GcMap.next(_GcState.foreign_at(g), ip)
      if r == 0 then break end
      _set_mark(r, 0)
      _clear_marks(_ARef.objects_at(r))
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
    let map = _Ctx.acquires_at(c)
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let r = _GcMap.next(map, ip)
      if r == 0 then break end
      _GcMap.clear_index(map, _Hoof.load64(ip))
      let msg = _Rt.pony_alloc_msg(0, acquire_id())
      _Msg.set_body(msg, r)
      _Rt.pony_sendv(c, _ARef.target(r), msg, msg, false)
    end
    _Rt.free(ip)
    // The emptied map's slots are kept for the next message.
    _MapHdr.set_count(map, 0)
    let n = _MapHdr.size(map)
    let s = _MapHdr.slots(map)
    var i: USize = 0
    while i < n do _Hoof.store64(s + (i * 8), 0); i = i + 1 end

  fun acquire_id(): U32 => U32.max_value() - 4
  fun release_id(): U32 => U32.max_value() - 3

  fun acquire(a: USize, r: USize) =>
    """An ACQUIRE message: the references another actor now holds."""
    let g = gc(a)
    _GcState.set_rc(g, _GcState.rc(g) + _rc(r))
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let o = _GcMap.next(_ARef.objects_at(r), ip)
      if o == 0 then break end
      let lo = _GcMap.object_getorput(local(a), _Obj.address(o), _Obj.desc(o))
      _set_rc(lo, _rc(lo) + _rc(o))
      if _imm(o) then _set_imm(lo) end
    end
    _Rt.free(ip)
    _GcMap.destroy(_ARef.objects_at(r), false)
    _Rt.free(r)

  fun release(a: USize, r: USize) =>
    """A RELEASE message: references another actor no longer holds."""
    let g = gc(a)
    _GcState.set_rc(g, _GcState.rc(g) - _rc(r))
    let ip = _Rt.alloc(8)
    _Hoof.store64(ip, USize.max_value())
    while true do
      let o = _GcMap.next(_ARef.objects_at(r), ip)
      if o == 0 then break end
      let lo = _GcMap.get(local(a), _Obj.address(o))
      if lo != 0 then _set_rc(lo, _rc(lo) - _rc(o)) end
    end
    _Rt.free(ip)
    _GcMap.destroy(_ARef.objects_at(r), false)
    _Rt.free(r)
