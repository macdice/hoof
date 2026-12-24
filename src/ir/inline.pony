use "collections"

primitive Inline
  """
  Inline direct calls to small functions of the module, as ponyc (LLVM)
  does: Pony is mostly method calls (arithmetic, comparisons, field
  access, most of builtin), so this is the largest single win.

  A call `%r = call T @g(args)` in block B is replaced by a copy of g's
  blocks: B ends with a jump to the copy's entry, g's parameters are the
  arguments, each `ret v` jumps to a block that continues after the call
  (a phi joins the values when there are several), and each `raise` jumps
  to the call's error edge.  g's stack slots go to the caller's entry
  block (mem2reg promotes them afterwards).  Inlined code is inlined into
  in turn, to a depth and a size.
  """
  fun small(): USize => 40          // instructions, to always inline
    // (12 to 40 cut strings' instructions by 14%, nbody's by 3%; 60 was worse)
  fun depth(): USize => 2           // rounds over newly inlined code
  fun growth(): USize => 2000       // a caller grows to no more than this
  // (HOOF_INLINE=SMALL,DEPTH,GROWTH sets them, to experiment.)

  fun size(f: Func box): USize =>
    var n: USize = 0
    for b in f.blocks.values() do
      for i in b.instrs.values() do
        match i.op
        | "slot" | "phi" => None
        else n = n + 1
        end
      end
    end
    n

  fun apply(m: IrModule) =>
    let st = InlineState(m)
    for f in m.funcs.values() do func(st, f) end

  fun func(st: InlineState, f: Func) =>
    """Inline into one function (the module's sizes taken beforehand)."""
    let funcs = st.funcs
    let sizes = st.sizes
    let small' = st.small
    let depth' = st.depth
    let growth' = st.growth
    if true then
      var round: USize = 0
      var fsize = size(f)
      // Past the depth, a few more rounds for tiny functions only (the
      // calls inlined bodies bring, of USize.create and the like).
      while round < (depth' + 4) do
        let calls = Array[(Block, Instr)]
        let limit = if round < depth' then small' else 4 end
        for b in f.blocks.values() do
          for i in b.instrs.values() do
            if (i.op == "call") and (i.aux != "") and (i.aux != f.name) then
              // A constructor of an object allocated here, up to 120
              // instructions: inlined, the object may go to the stack
              // (ScalarObjects).
              let fresh = (round < depth') and
                (try
                  match i.args(0)?.reg
                  | let r: Instr box => (r.op == "call") and (r.aux == "pony_alloc")
                  else false end
                else false end)
              // A method whose name ends in _slow is a slow path, kept out of line
              // so that its caller's fast path keeps no callee-saved
              // registers (the heap's allocation).
              // (And the bit-count shims the x86 backend makes bsf or bsr,
              // and a loop's GC poll, which IdlePolls must still see as a
              // call after inlining to take out of loops that can't
              // allocate.)
              // A call with a constant argument, up to 72 instructions:
              // folding can take much of the body away (an allocation of
              // a known size).
              var konst = false
              if round < depth' then
                var ai: USize = 1
                while ai < i.args.size() do
                  try
                    let o = i.args(ai)?
                    if o.is_const() and (o.ty == "i64") and (o.text != "undef")
                      and (not o.text.at("@"))
                    then konst = true end
                  end
                  ai = ai + 1
                end
              end
              let is_small = (not i.aux.at("_slow", -5))
                and (i.aux != "ponyint_gc_poll")
                and (not i.aux.at("_LlvmShim.ctlz_i"))
                and (not i.aux.at("_LlvmShim.cttz_i")) and
                try (sizes(i.aux)? <= limit)
                  or (fresh and (sizes(i.aux)? <= 120))
                  or (konst and (sizes(i.aux)? <= 72))
                else false end
              if is_small then calls.push((b, i)) end
            end
          end
        end
        if calls.size() == 0 then break end
        let repl = MapKey[Instr, Operand]
        var any = false
        for (b, c) in calls.values() do
          let g = try funcs(c.aux)? else continue end
          if (g.blocks.size() == 0) or (g is f) then continue end
          let gs = size(g)
          // (A body of a few instructions costs no more than the call:
          // inlined whatever the growth.)
          if ((fsize + gs) > growth') and (gs > 4) then continue end
          if _inline(f, b, c, g, repl) then
            fsize = fsize + gs
            any = true
          end
        end
        Uses.replace(f, repl)
        if not any then break end
        round = round + 1
      end
    end

  fun _inline(f: Func, b0: Block, c: Instr, g: Func, repl: MapKey[Instr, Operand])
    : Bool
  =>
    // Where the call is (it may have moved to a continuation block).
    var at: USize = USize.max_value()
    var k: USize = 0
    for i in b0.instrs.values() do
      if i is c then at = k; break end
      k = k + 1
    end
    var b' = b0
    if at == USize.max_value() then
      // An earlier call's inlining moved it to a continuation block.
      for ob in f.blocks.values() do
        k = 0
        for i in ob.instrs.values() do
          if i is c then at = k; b' = ob; break end
          k = k + 1
        end
        if at != USize.max_value() then break end
      end
    end
    if at == USize.max_value() then return false end
    let b = b'
    if c.args.size() != g.params.size() then return false end
    let entry = try f.blocks(0)? else return false end
    // The continuation, and where an error goes.
    if (c.targets.size() > 0) and (c.targets.size() < 2) then return false end
    var err: (Block | None) = None
    let normal = f.new_block(if c.targets.size() > 0 then "inl.ret" else "inl.cont" end)
    if c.targets.size() > 0 then
      // `call ... to normal else err` ends b.
      let n0 = try c.targets(0)? else normal end
      err = try c.targets(1)? end
      normal.instrs.push(_br(f, n0))
      _repoint(n0, b, normal)
      try b.instrs.pop()? end
    else
      // (Slots stay in the entry block.)
      let keep = Array[Instr]
      var j = at + 1
      while j < b.instrs.size() do
        try
          let x = b.instrs(j)?
          if x.op == "slot" then keep.push(x) else normal.instrs.push(x) end
        end
        j = j + 1
      end
      while b.instrs.size() > at do try b.instrs.pop()? end end
      for x in keep.values() do b.instrs.unshift(x) end
      // The successors now come from the continuation.
      match normal.terminator()
      | let t: Instr => for s in t.targets.values() do _repoint(s, b, normal) end
      end
    end
    let raise_to: (Block | None) = match err
      | let e: Block =>
        let eb = f.new_block("inl.err")
        eb.instrs.push(_br(f, e))
        _repoint(e, b, eb)
        eb
      else None
      end
    // Copy g's blocks.
    let bmap = MapKey[Block box, Block]
    for gb in g.blocks.values() do bmap(gb) = f.new_block("inl") end
    let imap = MapKey[Instr box, Operand]
    var pi: USize = 0
    for p in g.params.values() do
      try imap(p) = c.args(pi)? end
      pi = pi + 1
    end
    // Results first, so that a use before its definition (a phi) maps.
    let made = MapKey[Instr box, Instr]
    for gb in g.blocks.values() do
      for gi in gb.instrs.values() do
        let ni = f.instr(gi.op, gi.ty)
        made(gi) = ni
        imap(gi) = Operand.of(ni)
      end
    end
    let rets = Array[(Block, Operand)]
    for gb in g.blocks.values() do
      let nb = try bmap(gb)? else continue end
      for gi in gb.instrs.values() do
        let ni = try made(gi)? else continue end
        match gi.op
        | "ret" =>
          try rets.push((nb, _map(gi.args(0)?, imap))) end
          nb.instrs.push(_br(f, normal))
          continue
        | "raise" =>
          match raise_to
          | let rb: Block => nb.instrs.push(_br(f, rb))
          else nb.instrs.push(f.instr("unreachable", ""))
          end
          continue
        end
        ni.aux = gi.aux
        for kk in gi.keys.values() do ni.keys.push(kk) end
        for a in gi.args.values() do ni.args.push(_map(a, imap)) end
        for t in gi.targets.values() do ni.targets.push(try bmap(t)? else t end) end
        for pf in gi.phi_from.values() do ni.phi_from.push(try bmap(pf)? else pf end) end
        if gi.op == "slot" then entry.instrs.unshift(ni)
        else nb.instrs.push(ni)
        end
      end
    end
    try b.instrs.push(_br(f, bmap(g.blocks(0)?)?)) end
    // The call's value: the one return's, or a phi of them.
    if c.ty != "" then
      if rets.size() == 1 then
        try repl(c) = rets(0)?._2 end
      elseif rets.size() > 1 then
        let phi = f.instr("phi", c.ty)
        for (rb, v) in rets.values() do
          phi.args.push(v)
          phi.phi_from.push(rb)
        end
        normal.instrs.unshift(phi)
        repl(c) = Operand.of(phi)
      else
        repl(c) = Operand.const(c.ty, "undef")
      end
    end
    true

  fun _map(o: Operand, imap: MapKey[Instr box, Operand]): Operand =>
    match o.reg
    | let r: Instr => try imap(r)? else o end
    else o
    end

  fun _br(f: Func, to: Block): Instr =>
    let i = f.instr("br", "")
    i.targets.push(to)
    i

  fun _repoint(s: Block, from: Block, to: Block) =>
    """s's phis that name `from` as a predecessor name `to` instead."""
    for i in s.instrs.values() do
      if i.op != "phi" then break end
      var k: USize = 0
      while k < i.phi_from.size() do
        try if i.phi_from(k)? is from then i.phi_from(k)? = to end end
        k = k + 1
      end
    end

class InlineState
  """The module's functions by name, and their sizes before any inlining."""
  let funcs: Map[String, Func] = Map[String, Func]
  let sizes: Map[String, USize] = Map[String, USize]
  var small: USize = Inline.small()
  var depth: USize = Inline.depth()
  var growth: USize = Inline.growth()

  new create(m: IrModule) =>
    let e = @getenv("HOOF_INLINE".cstring())
    if not e.is_null() then
      let parts = String.copy_cstring(e).split(",")
      try small = parts(0)?.usize()? end
      try depth = parts(1)?.usize()? end
      try growth = parts(2)?.usize()? end
    end
    for f in m.funcs.values() do
      funcs(f.name) = f
      sizes(f.name) = Inline.size(f)
    end
