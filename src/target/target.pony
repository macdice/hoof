"""
What both backends share: symbol names, the globals' assembly (GNU as
directives, the same for x86_64 and aarch64), and the passes that shape
a function before it is emitted.
"""
use "collections"
use "../ir"

primitive Asm
  fun mangle(name: String): String =>
    """Symbol names: characters other than [A-Za-z0-9_.] become ..XX."""
    let digits = "0123456789abcdef"
    let out = String
    for c in name.values() do
      if ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
        ((c >= '0') and (c <= '9')) or (c == '_') or (c == '.')
      then
        out.push(c)
      else
        out.append("..")
        try
          out.push(digits((c >> 4).usize())?)
          out.push(digits((c and 15).usize())?)
        end
      end
    end
    out.clone()

  fun data(m: IrModule box): String =>
    """After the functions: the globals, in their sections."""
    let s = String
    s.append("  .data\n")
    for g in m.globals.values() do
      if g.section == 0 then s.append(_global(g)) end
    end
    // Type descriptors, then constant objects, read only, each between
    // labels; with hoof's runtime, ponyc's section bounds point at them
    // (gc/sections.c's ponyint_desc_section_start and the rest).
    s.append("  .section .rodata\n")
    s.append("  .p2align 4\n__hoof_desc_start:\n")
    for g in m.globals.values() do
      if g.section == 1 then s.append(_global(g)) end
    end
    s.append("  .p2align 4\n__hoof_desc_end:\n__hoof_const_start:\n")
    for g in m.globals.values() do
      if g.section == 2 then s.append(_global(g)) end
    end
    s.append("__hoof_const_end:\n")
    // The thread's word (_Hoof.tls_get).
    s.append("  .section .tbss,\"awT\",%nobits\n  .p2align 3\nhoof_tls:\n  .zero 8\n")
    s.append("  .data\n  .p2align 3\n")
    for (sym, l) in [("ponyint_desc_section_start", "__hoof_desc_start")
      ("ponyint_desc_section_end", "__hoof_desc_end")
      ("ponyint_const_section_start", "__hoof_const_start")
      ("ponyint_const_section_end", "__hoof_const_end")].values()
    do
      s.append("  .globl " + sym + "\n" + sym + ":\n  .quad " + l + "\n")
    end
    s.append("  .section .note.GNU-stack,\"\",%progbits\n")
    s.clone()

  fun _global(g: Global box): String =>
    let s = String
    var al: USize = 1
    for (it, iv) in g.items.values() do al = al.max(Layout.item_align(it)) end
    s.append("  .p2align " + log2(al).string() + "\n")
    s.append(mangle(g.name) + ":\n")
    var off: USize = 0
    for (t, v) in g.items.values() do
      let a = Layout.item_align(t)
      let aligned = Layout.round(off, a)
      if aligned > off then s.append("  .zero " + (aligned - off).string() + "\n") end
      off = aligned
      match t
      | "bytes" =>
        s.append("  .byte ")
        var first = true
        for c in v.values() do
          if not first then s.append(",") end
          first = false
          s.append(c.string())
        end
        s.append("\n")
      | "i1" | "i8" => s.append("  .byte " + _int(v) + "\n")
      | "i16" => s.append("  .short " + _int(v) + "\n")
      | "i32" => s.append("  .long " + _int(v) + "\n")
      | "i64" => s.append("  .quad " + _int(v) + "\n")
      | "ptr" =>
        if v.at("@") then s.append("  .quad " + mangle(v.substring(1)) + "\n")
        else s.append("  .quad 0\n") end
      else
        s.append("  .zero " + Layout.size(t).string() + "\n")
      end
      off = off + Layout.item_size(t, v)
    end
    s.clone()

  fun _int(v: String): String =>
    if (v == "null") or (v == "undef") then "0" else v end

  fun log2(n: USize): USize =>
    var k: USize = 0
    var x = n
    while x > 1 do
      x = x >> 1
      k = k + 1
    end
    k

primitive SplitCriticalEdges
  """
  Give each edge into a block with phis, from a block with several
  successors, a block of its own, where the phi copies can go.
  """
  fun apply(f: Func) =>
    let has_phi = SetKey[Block]
    for pb in f.blocks.values() do
      try if pb.instrs(0)?.op == "phi" then has_phi.set(pb) end end
    end
    if has_phi.size() == 0 then return end
    let added = Array[Block]
    for b in f.blocks.values() do
      try
        let t = b.instrs(b.instrs.size() - 1)?
        if t.targets.size() < 2 then continue end
        var k: USize = 0
        while k < t.targets.size() do
          let succ = t.targets(k)?
          if has_phi.contains(succ) then
            let mid = Block(b.name + ".to." + succ.name + "." + k.string())
            let br = f.instr("br", "")
            br.targets.push(succ)
            mid.instrs.push(br)
            t.targets(k)? = mid
            added.push(mid)
            // The phis now come from the new block.
            for p in succ.instrs.values() do
              if p.op != "phi" then break end
              var j: USize = 0
              while j < p.phi_from.size() do
                if p.phi_from(j)? is b then p.phi_from(j)? = mid; break end
                j = j + 1
              end
            end
          end
          k = k + 1
        end
      end
    end
    for nb in added.values() do f.blocks.push(nb) end

primitive BlockLayout
  """
  Before emitting: jumps to a block that only jumps on (to a block
  without phis) go straight there, and the blocks are laid out in
  reverse postorder, so loops are mostly contiguous (which shortens
  live intervals) and many jumps fall through.
  """
  fun apply(f: Func) =>
    try
      let entry = f.blocks(0)?
      // Where each block that only jumps (to a block without phis) goes.
      let via = MapKey[Block, Block]
      for b in f.blocks.values() do
        if (b is entry) or (b.instrs.size() != 1) then continue end
        let t = b.instrs(0)?
        if (t.op == "br") and (t.targets.size() == 1) then
          let d = t.targets(0)?
          if (not (d is b)) and not (try d.instrs(0)?.op == "phi" else false end) then
            via(b) = d
          end
        end
      end
      if via.size() > 0 then
        for b in f.blocks.values() do
          try
            let t = b.instrs(b.instrs.size() - 1)?
            var k: USize = 0
            while k < t.targets.size() do
              var x = t.targets(k)?
              var steps: USize = 0
              while steps < 64 do
                try x = via(x)? else break end
                steps = steps + 1
              end
              t.targets(k)? = x
              k = k + 1
            end
          end
        end
      end
      // Reverse postorder from the entry (iteratively).
      let seen = SetKey[Block]
      let post = Array[Block]
      let stack = Array[(Block, USize)]
      stack.push((entry, 0))
      seen.set(entry)
      while stack.size() > 0 do
        (let b, let k) = stack.pop()?
        let ss = Succs(b)
        if k < ss.size() then
          stack.push((b, k + 1))
          // The last successor first, so that in reverse postorder the
          // first (a loop's body, a branch's then) comes straight after.
          let s' = ss((ss.size() - 1) - k)?
          if not seen.contains(s') then
            seen.set(s')
            stack.push((s', 0))
          end
        else
          post.push(b)
        end
      end
      let order = Array[Block]
      var j = post.size()
      while j > 0 do j = j - 1; order.push(post(j)?) end
      f.blocks.clear()
      for b in order.values() do f.blocks.push(b) end
    end

