"""
hoof's runtime: an actor's heap, as libponyrt's mem/heap.c keeps one.

Objects up to 1 KiB are in small chunks: a 4 KiB page of slots of one
size class (16 bytes to 1 KiB, a power of two).  Bigger ones each have a
large chunk of their own pages.  A chunk's record (the page map gives it
for any address in the chunk; _Rt.alloc memory):
     0  its actor               8  where it starts
    16  size class (0 to 6; 7 for a large chunk)
    24  slot size (a large chunk: its size)
    32  allocated slots (4 words of bits)
    64  traced slots: marked, their fields traced (4 words)
    96  shallow marks: kept, but not traced through (4 words)
   128  slots whose objects have finalisers (4 words)
   160  the next chunk of the actor's (same class, or large); for a free
        chunk, the next free one
   168  the next chunk with room
   176  free slots (small chunks)   184  the word to look in first
A small chunk left empty by a sweep goes on the sweeping worker's list
of free chunks (its context's byte 536), page and record together (the
page map still gives the record), for any actor's next new chunk.
An actor's heap record (at the actor's byte 64):
     0  the chunks of each size class (7 lists)
    56  the chunks of each class with room (7 lists, through byte 168)
   112  large chunks         120  the next heap (every heap, a list)
   128  its actor
   136  per class, slots taken from a chunk for the next allocations:
        a word's free slots (bits), already marked allocated there
   192  per class, the address of that word's first slot
   248  the large chunks free (linked at their byte 168), rebuilt by a
        sweep
A sweep first forgets the taken slots: allocated and unmarked, they are
dead to it, and freed.
A collection marks (traced or shallow) what is reached, then sweeps:
what isn't marked is dead; its finaliser runs, then its slot is free.
"""

primitive _Heap
  fun max_small(): USize => 1024

  fun heap(ctx: USize, a: USize): USize =>
    let h = _Hoof.load64(a + 64)
    if h != 0 then h else _new_heap(a) end

  fun _new_heap(a: USize): USize =>
    var h = _Hoof.load64(a + 64)
    if h == 0 then
      h = _Rt.alloc(256)
      _Hoof.store64(h + 128, a)
      _Hoof.store64(a + 64, h)
      // On the list of every heap, for the finalisers at the end.
      let list = _Sched.block() + 280
      var head = _Hoof.load64(list)
      while true do
        _Hoof.store64(h + 120, head)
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
    let h = _Hoof.load64(a + 64)
    let n = (size + 15) and (not USize(15))
    if (h != 0) and (size != 0) and (n <= 1024) and (not final) then
      let k = USize(64) - (n - 1).shr_unsafe(4).clz()   // _class(n)
      let at = h + 136 + k.shl_unsafe(3)
      let m = _Hoof.load64(at)
      if m != 0 then
        _Hoof.store64(at, m and (m - 1))
        let p = _Hoof.load64(at + 56) + m.ctz().shl_unsafe(k + 4)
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
      let bits = _Hoof.load64(c + 32 + wo)
      let free = (not bits) and room
      if free != 0 then
        _Hoof.store64(c + 32 + wo, bits or free)
        let left = _Hoof.load64(c + 176) - _popcount(free)
        _Hoof.store64(c + 176, left)
        if (left == 0) and (_Hoof.load64(h + 56 + (k * 8)) == c) then
          _Hoof.store64(h + 56 + (k * 8), _Hoof.load64(c + 168))
        end
        _Hoof.store64(h + 136 + (k * 8), free)
        _Hoof.store64(h + 192 + (k * 8), _Hoof.load64(c + 8) + ((wo * 8) << (k + 4)))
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
      _Hoof.store64(ch + 32 + w, _Hoof.load64(ch + 32 + w) and (not b))
      _Hoof.store64(ch + 176, _Hoof.load64(ch + 176) + 1)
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
    let c = _Hoof.load64(h + 56 + (k * 8))
    if c != 0 then
      // From the word that last had room, round.
      let words = (nslots + 63).shr_unsafe(6)
      let room = if nslots >= 64 then USize.max_value()
        else USize(1).shl_unsafe(nslots) - 1 end
      var w = _Hoof.load64(c + 184)
      var tries: USize = 0
      while tries < words do
        let bits = _Hoof.load64(c + 32 + (w * 8))
        let free = (not bits) and room
        if free != 0 then
          _Hoof.store64(c + 184, w)
          let b = _ctz(free)
          _Hoof.store64(c + 32 + (w * 8), bits or USize(1).shl_unsafe(b))
          if final then
            _Hoof.store64(c + 128 + (w * 8),
              _Hoof.load64(c + 128 + (w * 8)) or USize(1).shl_unsafe(b))
          end
          let left = _Hoof.load64(c + 176) - 1
          _Hoof.store64(c + 176, left)
          if left == 0 then
            _Hoof.store64(h + 56 + (k * 8), _Hoof.load64(c + 168))
          end
          return _Hoof.load64(c + 8) + (w.shl_unsafe(6) + b).shl_unsafe(k + 4)
        end
        w = w + 1
        if w == words then w = 0 end
        tries = tries + 1
      end
      // (Full: off the list.)
      _Hoof.store64(h + 56 + (k * 8), _Hoof.load64(c + 168))
      return _small(ctx, a, h, k, final)
    end
    // A new chunk (a free one, if the worker has one), on the class's lists.
    var r = _Hoof.load64(ctx + 536)
    let page = if r != 0 then
        _Hoof.store64(ctx + 536, _Hoof.load64(r + 160))
        var i: USize = 32
        while i < 192 do _Hoof.store64(r + i, 0); i = i + 8 end
        _Hoof.load64(r + 8)
      else
        let p = _Rt._worker_pages(ctx, 4096)
        r = _Rt.alloc(192)
        _Hoof.store64(r + 8, p)
        _PageMap.set(p, 4096, r)
        p
      end
    _Hoof.store64(r, a)
    _Hoof.store64(r + 16, k)
    _Hoof.store64(r + 24, slot)
    _Hoof.store64(r + 32, 1)
    _Hoof.store64(r + 176, nslots - 1)
    if final then _Hoof.store64(r + 128, 1) end
    _Hoof.store64(r + 160, _Hoof.load64(h + (k * 8)))
    _Hoof.store64(h + (k * 8), r)
    if nslots > 1 then
      _Hoof.store64(r + 168, 0)
      _Hoof.store64(h + 56 + (k * 8), r)
    end
    page

  fun _room(nslots: USize, w: USize): USize =>
    """The bits of word w that are slots."""
    if (nslots - (w * 64)) >= 64 then USize.max_value()
    else (USize(1) << (nslots - (w * 64))) - 1 end

  fun _has_room(c: USize, nslots: USize): Bool =>
    var w: USize = 0
    while (w * 64) < nslots do
      if ((not _Hoof.load64(c + 32 + (w * 8))) and _room(nslots, w)) != 0 then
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
    var c = _Hoof.load64(h + 248)
    while c != 0 do
      let cs = _Hoof.load64(c + 24)
      if (cs >= size) and ((best == 0) or (cs < _Hoof.load64(best + 24))) then
        best = c
        best_prev = prev
        if cs == size then break end
      end
      prev = c
      c = _Hoof.load64(c + 168)
    end
    if best != 0 then
      let after = _Hoof.load64(best + 168)
      if best_prev == 0 then _Hoof.store64(h + 248, after)
      else _Hoof.store64(best_prev + 168, after) end
      _Hoof.store64(best + 32, 1)
      _Hoof.store64(best + 128, if final then 1 else 0 end)
      return _Hoof.load64(best + 8)
    end
    let page = _Rt._worker_pages(ctx, size)
    let r = _Rt.alloc(192)
    _Hoof.store64(r, a)
    _Hoof.store64(r + 8, page)
    _Hoof.store64(r + 16, 7)
    _Hoof.store64(r + 24, size)
    _Hoof.store64(r + 32, 1)
    if final then _Hoof.store64(r + 128, 1) end
    _Hoof.store64(r + 160, _Hoof.load64(h + 112))
    _Hoof.store64(h + 112, r)
    _PageMap.set(page, size, r)
    page

  // ---- Marks ----

  fun _bit(c: USize, p: USize): (USize, USize, Bool) =>
    """The word offset and bit of p's slot; whether p is its start."""
    let base = _Hoof.load64(c + 8)
    if _Hoof.load64(c + 16) == 7 then return (0, 1, p == base) end
    let sh = _Hoof.load64(c + 16) + 4   // slot size 16 << class
    let i = (p - base).shr_unsafe(sh)
    (i.shr_unsafe(6).shl_unsafe(3), USize(1).shl_unsafe(i and 63),
      (base + i.shl_unsafe(sh)) == p)

  fun allocated(c: USize, p: USize): Bool =>
    (let w, let b, _) = _bit(c, p)
    (_Hoof.load64(c + 32 + w) and b) != 0

  fun unfinal(c: USize, p: USize) =>
    (let w, let b, _) = _bit(c, p)
    _Hoof.store64(c + 128 + w, _Hoof.load64(c + 128 + w) and (not b))

  fun mark_shallow(c: USize, p: USize) =>
    (let w, let b, _) = _bit(c, p)
    _Hoof.store64(c + 96 + w, _Hoof.load64(c + 96 + w) or b)

  fun mark_traced(c: USize, p: USize): U8 =>
    """
    0: already traced; 1: traced now (trace its fields); 2: inside an
    object (an embedded field's address): kept, the caller visits it.
    """
    (let w, let b, let start) = _bit(c, p)
    if not start then
      _Hoof.store64(c + 96 + w, _Hoof.load64(c + 96 + w) or b)
      return 2
    end
    let t = _Hoof.load64(c + 64 + w)
    if (t and b) != 0 then return 0 end
    _Hoof.store64(c + 64 + w, t or b)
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
    while k < 7 do _Hoof.store64(h + 136 + (k * 8), 0); k = k + 1 end
    // The dead, kept in the traced words for now.
    k = 0
    while k <= 7 do
      var c = if k == 7 then _Hoof.load64(h + 112) else _Hoof.load64(h + (k * 8)) end
      while c != 0 do
        var w: USize = 0
        while w < 32 do
          let live = _Hoof.load64(c + 64 + w) or _Hoof.load64(c + 96 + w)
          _Hoof.store64(c + 64 + w, _Hoof.load64(c + 32 + w) and (not live))
          _Hoof.store64(c + 96 + w, 0)
          w = w + 8
        end
        c = _Hoof.load64(c + 160)
      end
      k = k + 1
    end
    // The finalisers of the dead.
    k = 0
    while k <= 7 do
      var c = if k == 7 then _Hoof.load64(h + 112) else _Hoof.load64(h + (k * 8)) end
      while c != 0 do
        let slot = _Hoof.load64(c + 24)
        var w: USize = 0
        while w < 4 do
          var fin = _Hoof.load64(c + 64 + (w * 8)) and _Hoof.load64(c + 128 + (w * 8))
          while fin != 0 do
            let b = _ctz(fin)
            fin = fin and (not (USize(1) << b))
            let obj = _Hoof.load64(c + 8) + (((w * 64) + b) * slot)
            let f = _Hoof.load64(_Hoof.load64(obj) + 88)
            if f != 0 then _Hoof.call2(f, obj, 0) end
          end
          w = w + 1
        end
        c = _Hoof.load64(c + 160)
      end
      k = k + 1
    end
    // Then their slots are free; empty small chunks go to the worker's
    // free list.
    var used: USize = 0
    _Hoof.store64(h + 248, 0)
    k = 0
    while k <= 7 do
      var prev: USize = 0
      var c = if k == 7 then _Hoof.load64(h + 112) else _Hoof.load64(h + (k * 8)) end
      let slot = if k == 7 then USize(0) else USize(16) << k end
      while c != 0 do
        let next = _Hoof.load64(c + 160)
        var count: USize = 0
        var w: USize = 0
        while w < 32 do
          let dead = _Hoof.load64(c + 64 + w)
          let alive = _Hoof.load64(c + 32 + w) and (not dead)
          _Hoof.store64(c + 32 + w, alive)
          _Hoof.store64(c + 128 + w, _Hoof.load64(c + 128 + w) and (not dead))
          _Hoof.store64(c + 64 + w, 0)
          if k == 7 then
            if alive != 0 then used = used + _Hoof.load64(c + 24) end
          else
            count = count + _popcount(alive)
          end
          w = w + 8
        end
        if (k == 7) and (_Hoof.load64(c + 32) == 0) then
          _Hoof.store64(c + 168, _Hoof.load64(h + 248))
          _Hoof.store64(h + 248, c)
        end
        if (k < 7) and (count == 0) then
          if prev == 0 then _Hoof.store64(h + (k * 8), next)
          else _Hoof.store64(prev + 160, next) end
          _Hoof.store64(c + 160, _Hoof.load64(ctx + 536))
          _Hoof.store64(ctx + 536, c)
        else
          if k < 7 then
            used = used + (count * slot)
            _Hoof.store64(c + 176, USize(256).shr_unsafe(k) - count)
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
        if _Hoof.load64(c + 176) != 0 then
          _Hoof.store64(c + 168, avail)
          avail = c
        end
        c = _Hoof.load64(c + 160)
      end
      _Hoof.store64(h + 56 + (k * 8), avail)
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
    _Hoof.store64(h + 248, 0)

  fun _finalise_heap(h: USize): Bool =>
    var ran = false
    var k: USize = 0
    while k <= 7 do
      var c = if k == 7 then _Hoof.load64(h + 112) else _Hoof.load64(h + (k * 8)) end
      while c != 0 do
        let slot = _Hoof.load64(c + 24)
        var w: USize = 0
        while w < 4 do
          var fin = _Hoof.load64(c + 32 + (w * 8)) and _Hoof.load64(c + 128 + (w * 8))
          _Hoof.store64(c + 128 + (w * 8), 0)
          while fin != 0 do
            let b = _ctz(fin)
            fin = fin and (not (USize(1) << b))
            let obj = _Hoof.load64(c + 8) + (((w * 64) + b) * slot)
            let f = _Hoof.load64(_Hoof.load64(obj) + 88)
            if f != 0 then _Hoof.call2(f, obj, 0) end
            ran = true
          end
          w = w + 1
        end
        c = _Hoof.load64(c + 160)
      end
      k = k + 1
    end
    ran

  fun finalise_all(list: USize) =>
    """At the end: the finalisers of every heap's objects that have them."""
    var h = _Hoof.xchg64(list, 0)
    while h != 0 do
      while _finalise_heap(h) do None end
      h = _Hoof.load64(h + 120)
    end
