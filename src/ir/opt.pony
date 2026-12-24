use "collections"

primitive Uses
  """Replace registers by other operands throughout a function."""
  fun replace(f: Func, repl: MapKey[Instr, Operand]) =>
    if repl.size() == 0 then return end
    for b in f.blocks.values() do
      for i in b.instrs.values() do
        var k: USize = 0
        while k < i.args.size() do
          try i.args(k)? = resolve(i.args(k)?, repl) end
          k = k + 1
        end
      end
    end

  fun resolve(o: Operand, repl: MapKey[Instr, Operand]): Operand =>
    var x = o
    var n: USize = 0
    while n < 1000 do
      match x.reg
      | let i: Instr => try x = repl(i)? else break end
      else break
      end
      n = n + 1
    end
    x

primitive ConstFold
  """
  Fold integer operations on constants, phis whose incoming values are
  all the same, selects on constants, and branches on constants (the
  branch not taken is then removed by unreachable-blocks).
  """
  fun apply(f: Func) =>
    let folded = SetKey[Instr]   // left for dead-code removal
    var changed = true
    while changed do
      changed = false
      let repl = MapKey[Instr, Operand]
      for b in f.blocks.values() do
        for i in b.instrs.values() do
          if folded.contains(i) then continue end
          // Read operands through what has been folded so far.
          var k: USize = 0
          while k < i.args.size() do
            try i.args(k)? = Uses.resolve(i.args(k)?, repl) end
            k = k + 1
          end
          match _fold(i)
          | let o: Operand =>
            repl(i) = o
            folded.set(i)
            changed = true
          end
        end
        // A branch on a constant is a jump.
        try
          let t = b.instrs(b.instrs.size() - 1)?
          if t.op == "cbr" then
            let c = t.args(0)?
            if c.is_const() and (c.text != "undef") then
              let taken = if c.text == "0" then t.targets(1)? else t.targets(0)? end
              let other = if c.text == "0" then t.targets(0)? else t.targets(1)? end
              let br = f.instr("br", "")
              br.targets.push(taken)
              b.instrs(b.instrs.size() - 1)? = br
              if other isnt taken then _drop_phi_edges(other, b) end
              changed = true
            end
          end
        end
      end
      Uses.replace(f, repl)
    end

  fun _drop_phi_edges(succ: Block, from: Block) =>
    for p in succ.instrs.values() do
      if p.op != "phi" then break end
      var k = p.phi_from.size()
      while k > 0 do
        k = k - 1
        try
          if p.phi_from(k)? is from then
            p.phi_from.delete(k)?
            p.args.delete(k)?
          end
        end
      end
    end

  fun _fold(i: Instr): (Operand | None) =>
    match i.op
    | "phi" =>
      // All incoming values the same (ignoring the phi itself).
      var same: (Operand | None) = None
      for a in i.args.values() do
        match a.reg
        | let r: Instr if r is i => continue
        end
        match same
        | let s: Operand => if not _same(s, a) then return None end
        else same = a
        end
      end
      same
    | "call" =>
      // The bit-count shims (kept as calls for bsr and bsf) of a constant.
      try
        if (i.aux == "_LlvmShim.ctlz_i64") or (i.aux == "_LlvmShim.cttz_i64") then
          match _int(i.args(1)?)
          | let v: U128 =>
            let x = v.u64()
            let r = if i.aux == "_LlvmShim.ctlz_i64" then x.clz() else x.ctz() end
            return Operand.const("i64", r.string())
          end
        end
      end
      None
    | "select" =>
      try
        let c = i.args(0)?
        if c.is_const() and (c.text != "undef") then
          return if c.text == "0" then i.args(2)? else i.args(1)? end
        end
        if _same(i.args(1)?, i.args(2)?) then return i.args(1)? end
      end
      None
    else
      _arith(i)
    end

  fun _same(a: Operand box, b: Operand box): Bool =>
    match (a.reg, b.reg)
    | (let x: Instr box, let y: Instr box) => x is y
    | (None, None) => (a.text == b.text) and (a.ty == b.ty)
    else false
    end

  fun _int(o: Operand box): (U128 | None) =>
    if not o.is_const() then return None end
    let t = o.text
    if (t == "") or (t == "undef") or (t == "null") or t.at("@") or
      t.at("0x") or Layout.is_float(o.ty) or Layout.is_aggregate(o.ty)
    then
      return None
    end
    let neg = t.at("-")
    var v: U128 = 0
    for c in (if neg then t.substring(1) else t end).values() do
      if (c < '0') or (c > '9') then return None end
      v = (v * 10) + (c - '0').u128()
    end
    _mask(if neg then -v else v end, Layout.bits(o.ty))

  fun _mask(v: U128, bits: USize): U128 =>
    if bits >= 128 then v else v and ((U128(1) << bits.u128()) - 1) end

  fun _sext(v: U128, bits: USize): I128 =>
    if bits >= 128 then v.i128()
    else
      let sh = (128 - bits).u128()
      (v << sh).i128() >> sh
    end

  fun text(v: U128, t: String): String =>
    """A constant as lowering writes it: top-bit-set values negative."""
    let bits = Layout.bits(t)
    let m = _mask(v, bits)
    if bits == 1 then return m.string() end
    if bits >= 128 then
      return if m >= (U128(1) << 127) then "-" + ((not m) + 1).string()
        else m.string() end
    end
    if m >= (U128(1) << (bits - 1).u128()) then
      "-" + ((U128(1) << bits.u128()) - m).string()
    else
      m.string()
    end

  fun _identity(i: Instr): (Operand | None) =>
    """x + 0, x * 1, x * 0 and the like, with one operand constant."""
    try
      let x = i.args(0)?
      let y = i.args(1)?
      let bits = Layout.bits(i.ty)
      let ones = _mask(U128.max_value(), bits)
      let cx = _int(x)
      let cy = _int(y)
      // (x, constant): the variable one and the constant.
      (let v, let c, let c_first) =
        match (cx, cy)
        | (None, let k: U128) => (x, k, false)
        | (let k: U128, None) => (y, k, true)
        else return None
        end
      match i.op
      | "add" | "or" | "xor" => if c == 0 then v else None end
      | "sub" | "shl" | "lshr" | "ashr" =>
        if (c == 0) and not c_first then v else None end
      | "mul" =>
        if c == 1 then v
        elseif c == 0 then Operand.const(i.ty, "0")
        else None end
      | "and" =>
        if c == ones then v
        elseif c == 0 then Operand.const(i.ty, "0")
        else None end
      | "udiv" | "sdiv" => if (c == 1) and not c_first then v else None end
      else None
      end
    else
      None
    end

  fun _arith(i: Instr): (Operand | None) =>
    try
      match i.op
      | "add" | "sub" | "mul" | "and" | "or" | "xor" | "shl" | "lshr" | "ashr"
      | "udiv" | "urem" | "sdiv" | "srem" =>
        match _identity(i) | let o: Operand => return o end
        let a = match _int(i.args(0)?) | let x: U128 => x else return None end
        let b = match _int(i.args(1)?) | let x: U128 => x else return None end
        let bits = Layout.bits(i.ty)
        let r: U128 = match i.op
          | "add" => a + b
          | "sub" => a - b
          | "mul" => a * b
          | "and" => a and b
          | "or" => a or b
          | "xor" => a xor b
          | "shl" => if b >= bits.u128() then return None else a << b end
          | "lshr" => if b >= bits.u128() then return None else a >> b end
          | "ashr" =>
            if b >= bits.u128() then return None end
            (_sext(a, bits) >> b).u128()
          | "udiv" => if b == 0 then return None else a / b end
          | "urem" => if b == 0 then return None else a % b end
          | "sdiv" =>
            let y = _sext(b, bits)
            if y == 0 then return None end
            (_sext(a, bits) / y).u128()
          else
            let y = _sext(b, bits)
            if y == 0 then return None end
            (_sext(a, bits) % y).u128()
          end
        Operand.const(i.ty, text(r, i.ty))
      | "icmp" =>
        let a0 = i.args(0)?
        if a0.ty == "ptr" then
          // null against null (a poll IdlePolls took away); other
          // pointers aren't known.
          let a1 = i.args(1)?
          if a0.is_const() and a1.is_const() and (a0.text == "null")
            and (a1.text == "null")
          then
            match i.aux
            | "eq" => return Operand.const("i1", "1")
            | "ne" => return Operand.const("i1", "0")
            end
          end
          return None
        end
        let a = match _int(a0) | let x: U128 => x else return None end
        let b = match _int(i.args(1)?) | let x: U128 => x else return None end
        let bits = Layout.bits(a0.ty)
        let r = match i.aux
          | "eq" => a == b
          | "ne" => a != b
          | "ult" => a < b
          | "ule" => a <= b
          | "ugt" => a > b
          | "uge" => a >= b
          | "slt" => _sext(a, bits) < _sext(b, bits)
          | "sle" => _sext(a, bits) <= _sext(b, bits)
          | "sgt" => _sext(a, bits) > _sext(b, bits)
          else _sext(a, bits) >= _sext(b, bits)
          end
        Operand.const("i1", if r then "1" else "0" end)
      | "trunc" | "zext" | "sext" =>
        let a0 = i.args(0)?
        if Layout.is_float(i.ty) then return None end
        let a = match _int(a0) | let x: U128 => x else return None end
        let v = if i.op == "sext" then _sext(a, Layout.bits(a0.ty)).u128()
          else a end
        Operand.const(i.ty, text(v, i.ty))
      else
        None
      end
    else
      None
    end

primitive DeadCode
  """Remove instructions whose results are unused and that do nothing else."""
  fun apply(f: Func) =>
    var changed = true
    while changed do
      changed = false
      let used = SetKey[Instr]
      for b in f.blocks.values() do
        for i in b.instrs.values() do
          for a in i.args.values() do
            match a.reg
            | let r: Instr => used.set(r)
            end
          end
        end
      end
      for b in f.blocks.values() do
        let keep = Array[Instr]
        for i in b.instrs.values() do
          if _pure(i) and not used.contains(i) then
            changed = true
          else
            keep.push(i)
          end
        end
        if keep.size() != b.instrs.size() then
          b.instrs.clear()
          for i in keep.values() do b.instrs.push(i) end
        end
      end
    end

  fun _pure(i: Instr box): Bool =>
    match i.op
    | "add" | "sub" | "mul" | "and" | "or" | "xor" | "shl" | "lshr" | "ashr"
    | "fadd" | "fsub" | "fmul" | "fdiv" | "frem" | "fneg" | "icmp" | "fcmp"
    | "trunc" | "zext" | "sext" | "fptosi" | "fptoui" | "sitofp" | "uitofp"
    | "fpext" | "fptrunc" | "ptrtoint" | "inttoptr" | "bitcast" | "select"
    | "slot" | "load"
    | "ptradd" | "extract" | "insert" | "phi" => true
    // Division is pure too, as lowering never divides by zero.
    | "udiv" | "urem" | "sdiv" | "srem" => true
    // The bit-count shims.
    | "call" => i.aux.at("_LlvmShim.ctlz_i") or i.aux.at("_LlvmShim.cttz_i")
    else false
    end

primitive ThreadBranches
  """
  Jump threading of short-circuit conditions.  A block that is only a phi
  of i1 and a branch on it (where `a and b` or `a or b` meets before an
  `if` or `while`) is jumped over: a predecessor that knows the phi's
  value on its edge (a constant, or its own branch condition: false on
  its false edge, true on its true one) goes straight to that target,
  and one that just jumps there branches on its incoming value instead.
  The block, left with no predecessors, goes (unreachable-blocks).
  """
  fun apply(f: Func) =>
    var changed = true
    while changed do
      changed = false
      let uses = MapKey[Instr, USize]
      for b in f.blocks.values() do
        for i in b.instrs.values() do
          for a in i.args.values() do
            match a.reg | let r: Instr => uses(r) = uses.get_or_else(r, 0) + 1 end
          end
        end
      end
      for j in f.blocks.values() do
        if j.instrs.size() != 2 then continue end
        try
          let ph = j.instrs(0)?
          let t = j.instrs(1)?
          if (ph.op != "phi") or (t.op != "cbr") or (ph.ty != "i1") then continue end
          if not _is(t.args(0)?, ph) then continue end
          if uses.get_or_else(ph, 0) != 1 then continue end
          let tt = t.targets(0)?
          let ff = t.targets(1)?
          if (tt is j) or (ff is j) or (tt is ff) then continue end
          var k = ph.phi_from.size()
          while k > 0 do
            k = k - 1
            let p = ph.phi_from(k)?
            let v = ph.args(k)?
            let pt = p.instrs(p.instrs.size() - 1)?
            if (pt.op != "br") and (pt.op != "cbr") then continue end
            if p is j then continue end
            var dest: (Block | None) = None
            if v.is_const() then
              if v.text == "undef" then continue end
              dest = if v.text == "0" then ff else tt end
            elseif (pt.op == "cbr") and (pt.targets(0)? isnt pt.targets(1)?) then
              match (pt.args(0)?.reg, v.reg)
              | (let x: Instr, let y: Instr) if x is y =>
                dest = if pt.targets(0)? is j then tt else ff end
              end
            end
            match dest
            | let d: Block =>
              // (Not where p already goes to d: its phis couldn't tell
              // the two edges apart.)
              var already = false
              for x in pt.targets.values() do if x is d then already = true end end
              if already then continue end
              var n: USize = 0
              while n < pt.targets.size() do
                if pt.targets(n)? is j then pt.targets(n)? = d end
                n = n + 1
              end
              _add_edges(d, j, p)
              ph.phi_from.delete(k)?
              ph.args.delete(k)?
              changed = true
            else
              if pt.op == "br" then
                let c = f.instr("cbr", "")
                c.args.push(v)
                c.targets.push(tt)
                c.targets.push(ff)
                p.instrs(p.instrs.size() - 1)? = c
                _add_edges(tt, j, p)
                _add_edges(ff, j, p)
                ph.phi_from.delete(k)?
                ph.args.delete(k)?
                changed = true
              end
            end
          end
          if ph.phi_from.size() == 0 then
            ConstFold._drop_phi_edges(tt, j)
            ConstFold._drop_phi_edges(ff, j)
          end
        end
      end
      if changed then UnreachableBlocks(f) end
    end

  fun _is(o: Operand box, i: Instr box): Bool =>
    match o.reg | let r: Instr box => r is i else false end

  fun _add_edges(d: Block, j: Block, p: Block) =>
    """d's phis: from p, what they had from j."""
    for x in d.instrs.values() do
      if x.op != "phi" then break end
      var k: USize = 0
      while k < x.phi_from.size() do
        try
          if x.phi_from(k)? is j then
            let w = x.args(k)?
            x.phi_from.push(p)
            x.args.push(w)
            break
          end
        end
        k = k + 1
      end
    end

primitive IdlePolls
  """
  Remove a GC poll from a loop that can't allocate.  A behaviour's loops
  poll (ponyint_gc_poll) so that a long behaviour can collect; a loop
  whose every cycle through the poll makes no call (every allocation is
  a call, pony_alloc and the rest) and passes no other poll has nothing
  new to collect.  The cycles are the poll's strongly connected region,
  without the other polls' blocks (a cycle through one of them is polled
  there) and without the poll's own path for tracing.  Polls go one at a
  time, so that each removal relies only on polls still there.  The
  poll's result becomes null; folding and dead code take its branch and
  tracing blocks away.
  """
  fun apply(f: Func) =>
    let polls = Array[(Block, Instr)]
    for b in f.blocks.values() do
      for i in b.instrs.values() do
        if (i.op == "call") and (i.aux == "ponyint_gc_poll") then polls.push((b, i)) end
      end
    end
    if polls.size() == 0 then return end
    // Predecessors, for walking backwards.
    let preds = MapKey[Block, Array[Block]]
    for b in f.blocks.values() do
      for i in b.instrs.values() do
        for t in i.targets.values() do
          try preds(t)?.push(b) else preds(t) = [b] end
        end
      end
    end
    let live = SetKey[Block]
    for (pb, _) in polls.values() do live.set(pb) end
    for (pb, pi) in polls.values() do
      if _idle(f, pb, pi, live, preds) then
        live.unset(pb)
        _remove(f, pb, pi)
      end
    end

  fun _idle(f: Func, pb: Block, pi: Instr, live: SetKey[Block],
    preds: MapKey[Block, Array[Block]]): Bool
  =>
    // Forward from the poll's resume edge (its block ends `cbr tc != 0,
    // trace, resume`), then backward to the poll; other polls cut both.
    let resume = try _resume(pb, pi)? else return false end
    let fwd = SetKey[Block]
    let work = Array[Block]
    work.push(resume)
    while work.size() > 0 do
      try
        let b = work.pop()?
        if fwd.contains(b) or (live.contains(b) and (b isnt pb)) then continue end
        fwd.set(b)
        if b is pb then continue end
        for i in b.instrs.values() do
          for t in i.targets.values() do work.push(t) end
        end
      end
    end
    if not fwd.contains(pb) then return true end          // not in a loop
    let back = SetKey[Block]
    work.push(pb)
    while work.size() > 0 do
      try
        let b = work.pop()?
        if back.contains(b) then continue end
        back.set(b)
        if live.contains(b) and (b isnt pb) then continue end
        try for p in preds(b)?.values() do work.push(p) end end
      end
    end
    for b in fwd.values() do
      if not back.contains(b) then continue end
      for i in b.instrs.values() do
        if (i.op == "call") and (i isnt pi) then return false end
      end
    end
    true

  fun _resume(pb: Block, pi: Instr): Block ? =>
    """The block a poll goes on to when it doesn't collect."""
    let t = pb.instrs(pb.instrs.size() - 1)?
    if (t.op != "cbr") or (t.targets.size() != 2) then error end
    // `cbr (icmp ne tc, null), trace, resume`
    let cmp = t.args(0)?.reg as Instr box
    if (cmp.op != "icmp") or (cmp.aux != "ne") then error end
    if not (cmp.args(0)?.reg is pi) then error end
    t.targets(1)?

  fun _remove(f: Func, pb: Block, pi: Instr) =>
    """The poll's result null, wherever it's used: never collecting."""
    for b in f.blocks.values() do
      for i in b.instrs.values() do
        var k: USize = 0
        while k < i.args.size() do
          try if i.args(k)?.reg is pi then i.args(k)? = Operand.const("ptr", "null") end end
          k = k + 1
        end
      end
    end
    let keep = Array[Instr]
    for i in pb.instrs.values() do if i isnt pi then keep.push(i) end end
    pb.instrs.clear()
    for i in keep.values() do pb.instrs.push(i) end
