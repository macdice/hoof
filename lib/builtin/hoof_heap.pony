"""
hoof's runtime: an actor's heap, as libponyrt's mem/heap.c keeps one.

Objects up to 1 KiB are in small chunks: a 4 KiB page of slots of one
size class (16 bytes to 1 KiB, a power of two).  Bigger ones each have a
large chunk of their own pages.  A chunk's record: _Chunk, below.
A small chunk left empty by a sweep goes on the sweeping worker's list
of free chunks (_Ctx.free_chunks), page and record together (the
page map still gives the record), for any actor's next new chunk.
An actor's heap record: _HeapRec, below.
A sweep first forgets the taken slots: allocated and unmarked, they are
dead to it, and freed.
A collection marks (traced or shallow) what is reached, then sweeps:
what isn't marked is dead; its finaliser runs, then its slot is free.
"""

primitive _Chunk
  """
  A heap chunk's record (_Rt.alloc memory; the page map gives it for
  any address in the chunk).  Small chunks are a 4 KiB page of slots of one
  size class (16 bytes to 1 KiB); a large chunk is one object's pages.
  """
  // 0: its actor
  fun owner(c: USize): USize => _Hoof.load64(c)
  fun set_owner(c: USize, v: USize) => _Hoof.store64(c, v)
  // 8: where it starts
  fun base(c: USize): USize => _Hoof.load64(c + 8)
  fun set_base(c: USize, v: USize) => _Hoof.store64(c + 8, v)
  // 16: size class (0 to 6; 7 for a large chunk; 8 inside an actor)
  fun cls(c: USize): USize => _Hoof.load64(c + 16)
  fun set_cls(c: USize, v: USize) => _Hoof.store64(c + 16, v)
  // 24: slot size (a large chunk: its size)
  fun slot_size(c: USize): USize => _Hoof.load64(c + 24)
  fun set_slot_size(c: USize, v: USize) => _Hoof.store64(c + 24, v)
  // 160: the next chunk of the actor's (same class, or large); a free chunk's
  //   next free one
  fun next(c: USize): USize => _Hoof.load64(c + 160)
  fun set_next(c: USize, v: USize) => _Hoof.store64(c + 160, v)
  // 168: the next chunk with room
  fun next_room(c: USize): USize => _Hoof.load64(c + 168)
  fun set_next_room(c: USize, v: USize) => _Hoof.store64(c + 168, v)
  // 176: free slots (small chunks)
  fun free_slots(c: USize): USize => _Hoof.load64(c + 176)
  fun set_free_slots(c: USize, v: USize) => _Hoof.store64(c + 176, v)
  // 184: the word to look in first
  fun look_first(c: USize): USize => _Hoof.load64(c + 184)
  fun set_look_first(c: USize, v: USize) => _Hoof.store64(c + 184, v)
  // 32: allocated slots (4 words of bits)
  fun allocated_at(c: USize): USize => c + 32
  // 64: traced slots: marked, their fields traced (4 words)
  fun traced_at(c: USize): USize => c + 64
  // 96: shallow marks: kept, not traced through (4 words)
  fun shallow_at(c: USize): USize => c + 96
  // 128: slots whose objects have finalisers (4 words)
  fun finals_at(c: USize): USize => c + 128

primitive _HeapRec
  """
  An actor's heap record (at the actor's byte 64: _Actor.heap).
  """
  // 112: large chunks
  fun large(h: USize): USize => _Hoof.load64(h + 112)
  fun set_large(h: USize, v: USize) => _Hoof.store64(h + 112, v)
  // 120: the next heap (every heap, a list)
  fun next_heap(h: USize): USize => _Hoof.load64(h + 120)
  fun set_next_heap(h: USize, v: USize) => _Hoof.store64(h + 120, v)
  // 128: its actor
  fun owner(h: USize): USize => _Hoof.load64(h + 128)
  fun set_owner(h: USize, v: USize) => _Hoof.store64(h + 128, v)
  // 248: the large chunks free (linked at their byte 168), rebuilt by a sweep
  fun large_free(h: USize): USize => _Hoof.load64(h + 248)
  fun set_large_free(h: USize, v: USize) => _Hoof.store64(h + 248, v)
  // 0: the chunks of each size class (7 lists)
  fun chunks_at(h: USize): USize => h
  // 56: the chunks of each class with room (7 lists, through byte 168)
  fun room_at(h: USize): USize => h + 56
  // 136: per class, slots taken from a chunk for the next allocations: a
  //   word's free slots (bits), already marked allocated there
  fun taken_at(h: USize): USize => h + 136
  // 192: per class, the address of that word's first slot
  fun taken_first_at(h: USize): USize => h + 192
  // Class k's entry in each per-class table.
  fun chunks(h: USize, k: USize): USize => _Hoof.load64(h + (k * 8))
  fun set_chunks(h: USize, k: USize, v: USize) => _Hoof.store64(h + (k * 8), v)
  fun room(h: USize, k: USize): USize => _Hoof.load64(h + 56 + (k * 8))
  fun set_room(h: USize, k: USize, v: USize) =>
    _Hoof.store64(h + 56 + (k * 8), v)
  fun taken(h: USize, k: USize): USize => _Hoof.load64(h + 136 + (k * 8))
  fun set_taken(h: USize, k: USize, v: USize) =>
    _Hoof.store64(h + 136 + (k * 8), v)
  fun taken_first(h: USize, k: USize): USize => _Hoof.load64(h + 192 + (k * 8))
  fun set_taken_first(h: USize, k: USize, v: USize) =>
    _Hoof.store64(h + 192 + (k * 8), v)
  // From a class's taken word to its first slot's address (192 - 136).
  fun taken_to_first(): USize => 56

primitive _Bits
  """Bits set and cleared in a word of a bitmap (a chunk's)."""
  fun set(at: USize, b: USize) => _Hoof.store64(at, _Hoof.load64(at) or b)
  fun clear(at: USize, b: USize) =>
    _Hoof.store64(at, _Hoof.load64(at) and (not b))

primitive _Heap
  fun max_small(): USize => 1024

  fun heap(ctx: USize, a: USize): USize =>
    let h = _Actor.heap(a)
    if h != 0 then h else _new_heap(a) end

  fun _new_heap(a: USize): USize =>
    var h = _Actor.heap(a)
    if h == 0 then
      h = _Rt.alloc(256)
      _HeapRec.set_owner(h, a)
      _Actor.set_heap(a, h)
      // On the list of every heap, for the finalisers at the end.
      let list = _SchedBlock.heaps_at(_Sched.block())
      var head = _Hoof.load64(list)
      while true do
        _HeapRec.set_next_heap(h, head)
        let was = _Hoof.cas64(list, head, h)
        if was == head then break end
        head = was
      end
    end
    h

  fun _ctz(x: USize): USize =>
    """Trailing zero bits of a word that isn't 0 (bsf)."""
    x.ctz()

  fun _popcount(x: USize): USize =>
    var v = x - ((x >> 1) and 0x5555_5555_5555_5555)
    v = (v and 0x3333_3333_3333_3333) + ((v >> 2) and 0x3333_3333_3333_3333)
    v = (v + (v >> 4)) and 0x0f0f_0f0f_0f0f_0f0f
    (v * 0x0101_0101_0101_0101) >> 56

  fun _class(n: USize): USize =>
    """The size class of n (16 to 1024, a multiple of 16)."""
    if n <= 16 then 0 elseif n <= 32 then 1 elseif n <= 64 then 2
    elseif n <= 128 then 3 elseif n <= 256 then 4 elseif n <= 512 then 5
    else 6 end

  fun alloc(ctx: USize, a: USize, size: USize, final: Bool): USize =>
    """
    The fast path: the next of the slots taken for the class (bits, and
    the address of their first); else _alloc_slow.
    """
    let h = _Actor.heap(a)
    let n = (size + 15) and (not USize(15))
    if (h != 0) and (size != 0) and (n <= 1024) and (not final) then
      let k = USize(64) - (n - 1).shr_unsafe(4).clz()   // _class(n)
      let at = _HeapRec.taken_at(h) + k.shl_unsafe(3)
      let m = _Hoof.load64(at)
      if m != 0 then
        _Hoof.store64(at, m and (m - 1))
        let p = _Hoof.load64(at + _HeapRec.taken_to_first())
          + m.ctz().shl_unsafe(k + 4)
        _zero(p, n)
        return p
      end
    end
    _alloc_slow(ctx, a, size, final)

  fun _alloc_slow(ctx: USize, a: USize, size: USize, final: Bool): USize =>
    let h = heap(ctx, a)
    let n' = (size + 15) and (not USize(15))
    if (size != 0) and (n' <= max_small()) and (not final) then
      // A slot as below, and the rest of its word's free slots taken for
      // the next allocations of the class.
      let k = _class(n')
      let p = _small(ctx, a, h, k, false)
      let c = _PageMap.get(p)
      (let wo, _, _) = _bit(c, p)
      let nslots = USize(256) >> k
      let room = if nslots >= 64 then USize.max_value() else (USize(1) << nslots) - 1 end
      let bits = _Hoof.load64(_Chunk.allocated_at(c) + wo)
      let free = (not bits) and room
      if free != 0 then
        _Hoof.store64(_Chunk.allocated_at(c) + wo, bits or free)
        let left = _Chunk.free_slots(c) - _popcount(free)
        _Chunk.set_free_slots(c, left)
        if (left == 0) and (_HeapRec.room(h, k) == c) then
          _HeapRec.set_room(h, k, _Chunk.next_room(c))
        end
        _HeapRec.set_taken(h, k, free)
        _HeapRec.set_taken_first(h, k, _Chunk.base(c) + ((wo * 8) << (k + 4)))
      end
      _zero(p, n')
      return p
    end
    if size == 0 then
      // An object with no size (an empty struct) takes no slot: it has
      // the address of the next 16-byte object, as an embedded one has
      // that of the field after it.
      let q = _small(ctx, a, h, 0, false)
      let ch = _PageMap.get(q)
      (let w, let b, _) = _bit(ch, q)
      _Bits.clear(_Chunk.allocated_at(ch) + w, b)
      _Chunk.set_free_slots(ch, _Chunk.free_slots(ch) + 1)
      return q
    end
    let n = (size + 15) and (not USize(15))
    let p = if n <= max_small() then _small(ctx, a, h, _class(n), final)
      else _large(ctx, a, h, n, final) end
    // A slot used before holds what was there: cleared.
    _zero(p, n)
    p

  fun _zero(p: USize, n: USize) =>
    // (n is a multiple of 16.  The usual small sizes, constant where
    // inlined, unrolled.)
    if n <= 32 then
      _Hoof.store64(p, 0)
      _Hoof.store64(p + 8, 0)
      if n == 32 then
        _Hoof.store64(p + 16, 0)
        _Hoof.store64(p + 24, 0)
      end
      return
    end
    var i: USize = 0
    while i < n do
      _Hoof.store64(p + i, 0)
      _Hoof.store64(p + i + 8, 0)
      i = i + 16
    end

  fun _small(ctx: USize, a: USize, h: USize, k: USize, final: Bool): USize =>
    // (Unsafe shifts, without Pony's checks: this is every allocation.)
    let slot = USize(16).shl_unsafe(k)
    let nslots = USize(256).shr_unsafe(k)
    // The first chunk with room (the class's list of those, through 168).
    let c = _HeapRec.room(h, k)
    if c != 0 then
      // From the word that last had room, round.
      let words = (nslots + 63).shr_unsafe(6)
      let room = if nslots >= 64 then USize.max_value()
        else USize(1).shl_unsafe(nslots) - 1 end
      var w = _Chunk.look_first(c)
      var tries: USize = 0
      while tries < words do
        let bits = _Hoof.load64(_Chunk.allocated_at(c) + (w * 8))
        let free = (not bits) and room
        if free != 0 then
          _Chunk.set_look_first(c, w)
          let b = _ctz(free)
          _Hoof.store64(_Chunk.allocated_at(c) + (w * 8),
            bits or USize(1).shl_unsafe(b))
          if final then
            _Hoof.store64(_Chunk.finals_at(c) + (w * 8),
              _Hoof.load64(_Chunk.finals_at(c) + (w * 8)) or USize(1).shl_unsafe(b))
          end
          let left = _Chunk.free_slots(c) - 1
          _Chunk.set_free_slots(c, left)
          if left == 0 then
            _HeapRec.set_room(h, k, _Chunk.next_room(c))
          end
          return _Chunk.base(c) + (w.shl_unsafe(6) + b).shl_unsafe(k + 4)
        end
        w = w + 1
        if w == words then w = 0 end
        tries = tries + 1
      end
      // (Full: off the list.)
      _HeapRec.set_room(h, k, _Chunk.next_room(c))
      return _small(ctx, a, h, k, final)
    end
    // A new chunk (a free one, if the worker has one), on the class's lists.
    var r = _Ctx.free_chunks(ctx)
    let page = if r != 0 then
        _Ctx.set_free_chunks(ctx, _Chunk.next(r))
        var i: USize = 32
        while i < 192 do _Hoof.store64(r + i, 0); i = i + 8 end
        _Chunk.base(r)
      else
        let p = _Rt._worker_pages(ctx, 4096)
        r = _Rt.alloc(192)
        _Chunk.set_base(r, p)
        _PageMap.set(p, 4096, r)
        p
      end
    _Chunk.set_owner(r, a)
    _Chunk.set_cls(r, k)
    _Chunk.set_slot_size(r, slot)
    _Hoof.store64(_Chunk.allocated_at(r), 1)
    _Chunk.set_free_slots(r, nslots - 1)
    if final then _Hoof.store64(_Chunk.finals_at(r), 1) end
    _Chunk.set_next(r, _Hoof.load64(h + (k * 8)))
    _Hoof.store64(h + (k * 8), r)
    if nslots > 1 then
      _Chunk.set_next_room(r, 0)
      _HeapRec.set_room(h, k, r)
    end
    page

  fun _room(nslots: USize, w: USize): USize =>
    """The bits of word w that are slots."""
    if (nslots - (w * 64)) >= 64 then USize.max_value()
    else (USize(1) << (nslots - (w * 64))) - 1 end

  fun _has_room(c: USize, nslots: USize): Bool =>
    var w: USize = 0
    while (w * 64) < nslots do
      let used = _Hoof.load64(_Chunk.allocated_at(c) + (w * 8))
      if ((not used) and _room(nslots, w)) != 0 then
        return true
      end
      w = w + 1
    end
    false

  fun _large(ctx: USize, a: USize, h: USize, n: USize, final: Bool): USize =>
    let size = (n + 0xfff) and (not USize(0xfff))
    // The smallest free large chunk big enough (a growing buffer's
    // sizes come back each time), else a new one.
    // (Of the free ones only.)
    var best: USize = 0
    var best_prev: USize = 0
    var prev: USize = 0
    var c = _HeapRec.large_free(h)
    while c != 0 do
      let cs = _Chunk.slot_size(c)
      if (cs >= size) and ((best == 0) or (cs < _Chunk.slot_size(best))) then
        best = c
        best_prev = prev
        if cs == size then break end
      end
      prev = c
      c = _Chunk.next_room(c)
    end
    if best != 0 then
      let after = _Chunk.next_room(best)
      if best_prev == 0 then _HeapRec.set_large_free(h, after)
      else _Chunk.set_next_room(best_prev, after) end
      _Hoof.store64(_Chunk.allocated_at(best), 1)
      _Hoof.store64(_Chunk.finals_at(best), if final then 1 else 0 end)
      return _Chunk.base(best)
    end
    let page = _Rt._worker_pages(ctx, size)
    let r = _Rt.alloc(192)
    _Chunk.set_owner(r, a)
    _Chunk.set_base(r, page)
    _Chunk.set_cls(r, 7)
    _Chunk.set_slot_size(r, size)
    _Hoof.store64(_Chunk.allocated_at(r), 1)
    if final then _Hoof.store64(_Chunk.finals_at(r), 1) end
    _Chunk.set_next(r, _HeapRec.large(h))
    _HeapRec.set_large(h, r)
    _PageMap.set(page, size, r)
    page

  // ---- Marks ----

  fun _bit(c: USize, p: USize): (USize, USize, Bool) =>
    """The word offset and bit of p's slot; whether p is its start."""
    let base = _Chunk.base(c)
    if _Chunk.cls(c) == 7 then return (0, 1, p == base) end
    let sh = _Chunk.cls(c) + 4   // slot size 16 << class
    let i = (p - base).shr_unsafe(sh)
    (i.shr_unsafe(6).shl_unsafe(3), USize(1).shl_unsafe(i and 63),
      (base + i.shl_unsafe(sh)) == p)

  fun allocated(c: USize, p: USize): Bool =>
    (let w, let b, _) = _bit(c, p)
    (_Hoof.load64(_Chunk.allocated_at(c) + w) and b) != 0

  fun unfinal(c: USize, p: USize) =>
    (let w, let b, _) = _bit(c, p)
    _Bits.clear(_Chunk.finals_at(c) + w, b)

  fun mark_shallow(c: USize, p: USize) =>
    (let w, let b, _) = _bit(c, p)
    _Bits.set(_Chunk.shallow_at(c) + w, b)

  fun mark_traced(c: USize, p: USize): U8 =>
    """
    0: already traced; 1: traced now (trace its fields); 2: inside an
    object (an embedded field's address): kept, the caller visits it.
    """
    (let w, let b, let start) = _bit(c, p)
    if not start then
      _Bits.set(_Chunk.shallow_at(c) + w, b)
      return 2
    end
    let t = _Hoof.load64(_Chunk.traced_at(c) + w)
    if (t and b) != 0 then return 0 end
    _Hoof.store64(_Chunk.traced_at(c) + w, t or b)
    1

  // ---- Sweeping ----

  fun sweep(ctx: USize, h: USize): USize =>
    """
    Free what wasn't marked, after running its finaliser; the bytes of
    what is live.  Finalisers may allocate: what they make is kept, as
    the dead are worked out before any finaliser runs.
    """
    // The slots taken for allocations: forgotten, so dead (unmarked).
    var k: USize = 0
    while k < 7 do _HeapRec.set_taken(h, k, 0); k = k + 1 end
    // The dead, kept in the traced words for now.
    k = 0
    while k <= 7 do
      var c = if k == 7 then _HeapRec.large(h) else _HeapRec.chunks(h, k) end
      while c != 0 do
        var w: USize = 0
        while w < 32 do
          let live = _Hoof.load64(_Chunk.traced_at(c) + w)
            or _Hoof.load64(_Chunk.shallow_at(c) + w)
          _Hoof.store64(_Chunk.traced_at(c) + w,
            _Hoof.load64(_Chunk.allocated_at(c) + w) and (not live))
          _Hoof.store64(_Chunk.shallow_at(c) + w, 0)
          w = w + 8
        end
        c = _Chunk.next(c)
      end
      k = k + 1
    end
    // The finalisers of the dead.
    k = 0
    while k <= 7 do
      var c = if k == 7 then _HeapRec.large(h) else _HeapRec.chunks(h, k) end
      while c != 0 do
        let slot = _Chunk.slot_size(c)
        var w: USize = 0
        while w < 4 do
          var fin = _Hoof.load64(_Chunk.traced_at(c) + (w * 8))
            and _Hoof.load64(_Chunk.finals_at(c) + (w * 8))
          while fin != 0 do
            let b = _ctz(fin)
            fin = fin and (not (USize(1) << b))
            let obj = _Chunk.base(c) + (((w * 64) + b) * slot)
            let f = _Desc.final(_Hoof.load64(obj))
            if f != 0 then _Hoof.call2(f, obj, 0) end
          end
          w = w + 1
        end
        c = _Chunk.next(c)
      end
      k = k + 1
    end
    // Then their slots are free; empty small chunks go to the worker's
    // free list.
    var used: USize = 0
    _HeapRec.set_large_free(h, 0)
    k = 0
    while k <= 7 do
      var prev: USize = 0
      var c = if k == 7 then _HeapRec.large(h) else _HeapRec.chunks(h, k) end
      let slot = if k == 7 then USize(0) else USize(16) << k end
      while c != 0 do
        let next = _Chunk.next(c)
        var count: USize = 0
        var w: USize = 0
        while w < 32 do
          let dead = _Hoof.load64(_Chunk.traced_at(c) + w)
          let alive = _Hoof.load64(_Chunk.allocated_at(c) + w) and (not dead)
          _Hoof.store64(_Chunk.allocated_at(c) + w, alive)
          _Bits.clear(_Chunk.finals_at(c) + w, dead)
          _Hoof.store64(_Chunk.traced_at(c) + w, 0)
          if k == 7 then
            if alive != 0 then used = used + _Chunk.slot_size(c) end
          else
            count = count + _popcount(alive)
          end
          w = w + 8
        end
        if (k == 7) and (_Hoof.load64(_Chunk.allocated_at(c)) == 0) then
          _Chunk.set_next_room(c, _HeapRec.large_free(h))
          _HeapRec.set_large_free(h, c)
        end
        if (k < 7) and (count == 0) then
          if prev == 0 then _Hoof.store64(h + (k * 8), next)
          else _Chunk.set_next(prev, next) end
          _Chunk.set_next(c, _Ctx.free_chunks(ctx))
          _Ctx.set_free_chunks(ctx, c)
        else
          if k < 7 then
            used = used + (count * slot)
            _Chunk.set_free_slots(c, USize(256).shr_unsafe(k) - count)
          end
          prev = c
        end
        c = next
      end
      k = k + 1
    end
    // The chunks with room, again.
    k = 0
    while k < 7 do
      var avail: USize = 0
      var c = _Hoof.load64(h + (k * 8))
      while c != 0 do
        if _Chunk.free_slots(c) != 0 then
          _Chunk.set_next_room(c, avail)
          avail = c
        end
        c = _Chunk.next(c)
      end
      _HeapRec.set_room(h, k, avail)
      k = k + 1
    end
    used

  fun destroy(h: USize) =>
    """An actor collected: its objects' finalisers; the heap forgotten."""
    // Finalisers can allocate objects with finalisers: until none are left.
    while _finalise_heap(h) do None end
    // (Its chunks stay out of use: nothing points into them any more.)
    var i: USize = 0
    while i < 120 do _Hoof.store64(h + i, 0); i = i + 8 end
    _HeapRec.set_large_free(h, 0)

  fun _finalise_heap(h: USize): Bool =>
    var ran = false
    var k: USize = 0
    while k <= 7 do
      var c = if k == 7 then _HeapRec.large(h) else _HeapRec.chunks(h, k) end
      while c != 0 do
        let slot = _Chunk.slot_size(c)
        var w: USize = 0
        while w < 4 do
          var fin = _Hoof.load64(_Chunk.allocated_at(c) + (w * 8))
            and _Hoof.load64(_Chunk.finals_at(c) + (w * 8))
          _Hoof.store64(_Chunk.finals_at(c) + (w * 8), 0)
          while fin != 0 do
            let b = _ctz(fin)
            fin = fin and (not (USize(1) << b))
            let obj = _Chunk.base(c) + (((w * 64) + b) * slot)
            let f = _Desc.final(_Hoof.load64(obj))
            if f != 0 then _Hoof.call2(f, obj, 0) end
            ran = true
          end
          w = w + 1
        end
        c = _Chunk.next(c)
      end
      k = k + 1
    end
    ran

  fun finalise_all(list: USize) =>
    """At the end: the finalisers of every heap's objects that have them."""
    var h = _Hoof.xchg64(list, 0)
    while h != 0 do
      while _finalise_heap(h) do None end
      h = _HeapRec.next_heap(h)
    end
