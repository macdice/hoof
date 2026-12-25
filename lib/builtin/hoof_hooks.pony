"""
hoof's runtime: what ponyc's full-program tests look at in the garbage
collector.  Their C helpers (codegen-trace's and regression-1118's
c-src) read libponyrt's own structures; hoof gives the same functions
from its own instead, so that its structures needn't be laid out as
libponyrt's (the test build makes those helpers empty for hoof).

An object map is hoof's (hoof_gc.pony): an actor's local objects at its
byte 232, the actors it knows of at 264, its heap's next collection at
192.
"""

primitive _GcHooks
  fun raw_cast(p: USize): USize => p

  fun gc_local(a: USize): USize => _Actor.local_at(a)
  fun gc_foreign(a: USize): USize => _Actor.foreign_at(a)
  fun gc_heap_next_gc(a: USize): USize => _Actor.heap_next_gc(a)

  fun objectmap_size(map: USize): USize => _GcMap.size(map)

  fun objectmap_has_object(map: USize, p: USize): Bool => _GcMap.get(map, p) != 0

  fun objectmap_has_object_rc(map: USize, p: USize, rc: USize): Bool =>
    let o = _GcMap.get(map, p)
    (o != 0) and (_Obj.rc(o) == rc)

  fun objectmap_is_immutable(map: USize, p: USize): Bool =>
    let o = _GcMap.get(map, p)
    (o != 0) and (_Obj.imm(o) != 0)

  fun gc_local_snapshot(a: USize): USize =>
    """A copy of the a's local object map, entries and all."""
    let copy = _Rt.alloc(32)
    let i = _Rt.alloc(8)
    _Hoof.store64(i, USize.max_value())
    var o = _GcMap.next(_Actor.local_at(a), i)
    while o != 0 do
      let c = _Rt.alloc(32)
      var k: USize = 0
      while k < 32 do
        _Hoof.store64(c + k, _Hoof.load64(o + k))
        k = k + 8
      end
      _GcMap.put(copy, c)
      o = _GcMap.next(_Actor.local_at(a), i)
    end
    _Rt.free(i)
    copy

  fun gc_local_snapshot_destroy(map: USize) =>
    _GcMap.destroy(map, false)
    _Rt.free(map)

  fun gc_foreign_has_object(a: USize, p: USize): Bool =>
    """Does any a this one knows of have p among its objects?"""
    let i = _Rt.alloc(8)
    _Hoof.store64(i, USize.max_value())
    var r = _GcMap.next(_Actor.foreign_at(a), i)
    var found = false
    while (r != 0) and not found do
      found = _GcMap.get(r + 24, p) != 0
      r = _GcMap.next(_Actor.foreign_at(a), i)
    end
    _Rt.free(i)
    found

  fun actormap_has_actor(map: USize, target: USize): Bool =>
    _GcMap.get(map, target) != 0

  fun actormap_actor_rc(map: USize, target: USize): USize =>
    let r = _GcMap.get(map, target)
    if r == 0 then USize.max_value() else _ARef.rc(r) end
