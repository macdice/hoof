use "collections"

class Cfg
  """Predecessors, reverse postorder and dominators of a function."""
  let f: Func
  let order: Array[Block] = Array[Block]          // reverse postorder
  let index: MapKey[Block, USize] = MapKey[Block, USize]
  let preds: MapKey[Block, Array[Block]] = MapKey[Block, Array[Block]]
  let idom: Array[USize] = Array[USize]           // by index in order
  let children: Array[Array[USize]] = Array[Array[USize]]
  let frontier: Array[SetKey[Block]] = Array[SetKey[Block]]

  new create(f': Func) =>
    f = f'
    for b in f.blocks.values() do preds(b) = Array[Block] end
    for b in f.blocks.values() do
      for t in Succs(b).values() do
        try preds(t)?.push(b) end
      end
    end
    // Reverse postorder, iteratively.
    let post = Array[Block]
    let seen = SetKey[Block]
    let stack = Array[(Block, USize)]
    try
      stack.push((f.blocks(0)?, 0))
      seen.set(f.blocks(0)?)
    end
    while stack.size() > 0 do
      try
        (let b, let k) = stack.pop()?
        let ss = Succs(b)
        if k < ss.size() then
          stack.push((b, k + 1))
          let s = ss(k)?
          if not seen.contains(s) then
            seen.set(s)
            stack.push((s, 0))
          end
        else
          post.push(b)
        end
      end
    end
    var i = post.size()
    while i > 0 do
      i = i - 1
      try order.push(post(i)?) end
    end
    i = 0
    for b in order.values() do
      index(b) = i
      idom.push(USize.max_value())
      children.push(Array[USize])
      frontier.push(SetKey[Block])
      i = i + 1
    end
    _dominators()
    _frontiers()

  fun ref _dominators() =>
    """Cooper, Harvey and Kennedy's iterative algorithm."""
    try idom(0)? = 0 end
    var changed = true
    while changed do
      changed = false
      var i: USize = 1
      while i < order.size() do
        try
          let b = order(i)?
          var new_idom = USize.max_value()
          for p in preds(b)?.values() do
            let pi = try index(p)? else continue end
            if idom(pi)? == USize.max_value() then continue end
            new_idom = if new_idom == USize.max_value() then pi
              else _intersect(pi, new_idom)? end
          end
          if idom(i)? != new_idom then
            idom(i)? = new_idom
            changed = true
          end
        end
        i = i + 1
      end
    end
    var j: USize = 1
    while j < order.size() do
      try children(idom(j)?)?.push(j) end
      j = j + 1
    end

  fun _intersect(a: USize, b: USize): USize ? =>
    var x = a
    var y = b
    while x != y do
      while x > y do x = idom(x)? end
      while y > x do y = idom(y)? end
    end
    x

  fun ref _frontiers() =>
    for b in order.values() do
      try
        let ps = preds(b)?
        if ps.size() < 2 then continue end
        let bi = index(b)?
        for p in ps.values() do
          var runner = try index(p)? else continue end
          while runner != idom(bi)? do
            frontier(runner)?.set(b)
            runner = idom(runner)?
          end
        end
      end
    end

primitive Mem2Reg
  """
  Promote stack slots that are only loaded and stored whole to SSA
  registers, placing phis at the dominance frontiers (Cytron et al.).
  """
  fun apply(f: Func) =>
    let promote = _promotable(f)
    if promote.size() == 0 then return end
    let cfg = Cfg(f)
    let phi_of = MapKey[Instr, Instr]   // phi -> slot
    // Place phis (slots in program order and frontiers in block order,
    // so every compile numbers them the same).
    let slots = Array[Instr]
    for b0 in f.blocks.values() do
      for i0 in b0.instrs.values() do
        if promote.contains(i0) then slots.push(i0) end
      end
    end
    for slot in slots.values() do
      let defs = Array[Block]
      for b in cfg.order.values() do
        for i in b.instrs.values() do
          if (i.op == "store") and _is(i, 1, slot) then defs.push(b); break end
        end
      end
      let has = SetKey[Block]
      let work = defs.clone()
      while work.size() > 0 do
        try
          let d = work.pop()?
          let di = try cfg.index(d)? else continue end
          let ys = Array[Block]
          for y0 in cfg.frontier(di)?.values() do ys.push(y0) end
          // (Few: an insertion sort.)
          var a: USize = 1
          while a < ys.size() do
            var c = a
            while (c > 0) and (cfg.index(ys(c - 1)?)? > cfg.index(ys(c)?)?) do
              let t = ys(c)?
              ys(c)? = ys(c - 1)?
              ys(c - 1)? = t
              c = c - 1
            end
            a = a + 1
          end
          for y in ys.values() do
            if not has.contains(y) then
              has.set(y)
              let p = f.instr("phi", slot.aux)
              y.instrs.unshift(p)
              phi_of(p) = slot
              work.push(y)
            end
          end
        end
      end
    end
    // Rename, walking the dominator tree.
    let stacks = MapKey[Instr, Array[Operand]]
    for s in promote.values() do stacks(s) = Array[Operand] end
    let repl = MapKey[Instr, Operand]
    let dead = SetKey[Instr]
    _rename(cfg, 0, promote, phi_of, stacks, repl, dead)
    // A phi's operand from a block the walk reached after the phi's (a
    // back edge) may be a load replaced since: resolved now.
    for b0 in f.blocks.values() do
      for i0 in b0.instrs.values() do
        if i0.op != "phi" then continue end
        var k: USize = 0
        while k < i0.args.size() do
          try i0.args(k)? = _resolve(i0.args(k)?, repl) end
          k = k + 1
        end
      end
    end
    for s in promote.values() do dead.set(s) end
    for b in f.blocks.values() do
      let keep = Array[Instr]
      for i in b.instrs.values() do
        if not dead.contains(i) then keep.push(i) end
      end
      b.instrs.clear()
      for i in keep.values() do b.instrs.push(i) end
    end

  fun _is(i: Instr box, k: USize, slot: Instr box): Bool =>
    try i.args(k)?.reg is slot else false end

  fun _promotable(f: Func): SetKey[Instr] =>
    let cands = SetKey[Instr]
    for b in f.blocks.values() do
      for i in b.instrs.values() do
        if i.op == "slot" then cands.set(i) end
      end
    end
    for b in f.blocks.values() do
      for i in b.instrs.values() do
        var k: USize = 0
        for a in i.args.values() do
          match a.reg
          | let s: Instr if cands.contains(s) =>
            let ok =
              ((i.op == "load") and (k == 0) and (i.aux == "0") and
                (i.ty == s.aux)) or
              ((i.op == "store") and (k == 1) and (i.aux == "0") and
                (try i.args(0)?.ty == s.aux else false end) and
                not _is(i, 0, s))
            if not ok then cands.unset(s) end
          end
          k = k + 1
        end
      end
    end
    cands

  fun _resolve(o: Operand, repl: MapKey[Instr, Operand]): Operand =>
    var x = o
    while true do
      match x.reg
      | let i: Instr => try x = repl(i)? else break end
      else break
      end
    end
    x

  fun _top(stacks: MapKey[Instr, Array[Operand]], s: Instr): Operand =>
    try
      let st = stacks(s)?
      st(st.size() - 1)?
    else
      Operand.const(s.aux, "undef")
    end

  fun _rename(cfg: Cfg, bi: USize, promote: SetKey[Instr],
    phi_of: MapKey[Instr, Instr], stacks: MapKey[Instr, Array[Operand]],
    repl: MapKey[Instr, Operand], dead: SetKey[Instr])
  =>
    let b = try cfg.order(bi)? else return end
    let pushed = Array[Instr]
    for i in b.instrs.values() do
      // Operands first: loads already replaced resolve to their values.
      var k: USize = 0
      while k < i.args.size() do
        try i.args(k)? = _resolve(i.args(k)?, repl) end
        k = k + 1
      end
      match i.op
      | "phi" =>
        try
          let s = phi_of(i)?
          stacks(s)?.push(i.result())
          pushed.push(s)
        end
      | "load" =>
        match try i.args(0)?.reg end
        | let s: Instr if promote.contains(s) =>
          repl(i) = _top(stacks, s)
          dead.set(i)
        end
      | "store" =>
        match try i.args(1)?.reg end
        | let s: Instr if promote.contains(s) =>
          try stacks(s)?.push(i.args(0)?) end
          pushed.push(s)
          dead.set(i)
        end
      end
    end
    // Give the successors' phis their values from this block.
    for succ in Succs(b).values() do
      for p in succ.instrs.values() do
        if p.op != "phi" then break end
        try
          let s = phi_of(p)?
          p.args.push(_top(stacks, s))
          p.phi_from.push(b)
        end
      end
    end
    try
      for c in cfg.children(bi)?.values() do
        _rename(cfg, c, promote, phi_of, stacks, repl, dead)
      end
    end
    for s in pushed.values() do try stacks(s)?.pop()? end end

primitive Succs
  fun apply(b: Block): Array[Block] =>
    """A block's successors, each once."""
    let out = Array[Block]
    try
      let t = b.instrs(b.instrs.size() - 1)?
      for s in t.targets.values() do
        var dup = false
        for o in out.values() do if o is s then dup = true end end
        if not dup then out.push(s) end
      end
    end
    out
