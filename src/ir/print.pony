primitive Printer
  """The IR's text form (doc/ir.md)."""
  fun module(m: IrModule box): String =>
    let s = String
    s.append("; hoof IR\n\n")
    for e in m.extern_order.values() do
      s.append("extern " + sym(e.name) + "(")
      var first = true
      for p in e.params.values() do
        if not first then s.append(", ") end
        first = false
        s.append(p)
      end
      if e.variadic then s.append(if first then "..." else ", ..." end) end
      s.append(")")
      if e.ret != "" then s.append(" -> " + e.ret) end
      s.append("\n")
    end
    s.append("\n")
    for g in m.globals.values() do
      s.append("global " + sym(g.name) + (if g.constant then " const" else "" end)
        + " = { ")
      var first_item = true
      for (t, v) in g.items.values() do
        if not first_item then s.append(", ") end
        first_item = false
        if t == "bytes" then s.append("bytes \"" + escape(v) + "\"")
        else s.append(t + " " + v) end
      end
      s.append(" }\n")
    end
    s.append("\n")
    for f in m.funcs.values() do s.append(func(f)) end
    s.clone()

  fun sym(name: String): String =>
    """Symbols are quoted when they contain characters beyond [A-Za-z0-9_.]."""
    var plain = true
    for c in name.values() do
      if not (((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
        ((c >= '0') and (c <= '9')) or (c == '_') or (c == '.'))
      then plain = false end
    end
    if plain then "@" + name else "@\"" + name + "\"" end

  fun escape(s: String box): String =>
    let digits = "0123456789ABCDEF"
    let out = String
    for c in s.values() do
      if (c < 32) or (c >= 127) or (c == '"') or (c == '\\') then
        out.push('\\')
        try
          out.push(digits((c >> 4).usize())?)
          out.push(digits((c and 15).usize())?)
        end
      else
        out.push(c)
      end
    end
    out.clone()

  fun func(f: Func box): String =>
    let s = String
    s.append("func " + sym(f.name) + "(")
    var first = true
    for p in f.params.values() do
      if not first then s.append(", ") end
      first = false
      s.append(p.ty + " %" + p.id.string())
    end
    s.append(")")
    if f.ret != "" then s.append(" -> " + f.ret) end
    if f.partial then s.append(" partial") end
    if f.export then s.append(" export") end
    s.append(" {\n")
    for b in f.blocks.values() do
      s.append(b.name + ":\n")
      for i in b.instrs.values() do s.append("  " + instr(i) + "\n") end
    end
    s.append("}\n\n")
    s.clone()

  fun _ops(i: Instr box): String =>
    let s = String
    var first = true
    for a in i.args.values() do
      if not first then s.append(", ") end
      first = false
      s.append(a.name())
    end
    s.clone()

  fun instr(i: Instr box): String =>
    let lhs = if i.ty != "" then "%" + i.id.string() + " = " else "" end
    match i.op
    | "br" => "br " + _label(i, 0)
    | "cbr" => "cbr " + _ops(i) + ", " + _label(i, 0) + ", " + _label(i, 1)
    | "switch" =>
      let s = String
      s.append("switch " + _ops(i) + ", " + _label(i, 0) + " [")
      var k: USize = 0
      for key in i.keys.values() do
        s.append(" " + key + ": " + _label(i, k + 1))
        k = k + 1
      end
      s.append(" ]")
      s.clone()
    | "ret" =>
      try "ret " + i.args(0)?.ty + " " + i.args(0)?.name() else "ret" end
    | "raise" | "unreachable" => i.op
    | "call" =>
      let callee = if i.aux != "" then sym(i.aux) else
        try i.args(0)?.name() else "?" end end
      let start: USize = if i.aux != "" then 0 else 1 end
      let s = String
      s.append(lhs + "call " + (if i.ty != "" then i.ty + " " else "" end)
        + callee + "(")
      var n: USize = start
      while n < i.args.size() do
        try
          if n > start then s.append(", ") end
          s.append(i.args(n)?.ty + " " + i.args(n)?.name())
        end
        n = n + 1
      end
      s.append(")")
      if i.targets.size() == 2 then
        s.append(" to " + _label(i, 0) + " else " + _label(i, 1))
      end
      s.clone()
    | "phi" =>
      let s = String
      s.append(lhs + "phi " + i.ty)
      var k: USize = 0
      for a in i.args.values() do
        try s.append(" [" + a.name() + ", " + i.phi_from(k)?.name + "]") end
        k = k + 1
      end
      s.clone()
    | "slot" => lhs + "slot " + i.aux
    | "load" => lhs + "load " + i.ty + " " + _ops(i) + ", " + i.aux
    | "store" =>
      try "store " + i.args(0)?.ty + " " + _ops(i) + ", " + i.aux else "store" end
    | "icmp" | "fcmp" => lhs + i.op + " " + i.aux + " " + _optys(i)
    else
      lhs + i.op + " " + i.ty + " " + _ops(i)
        + (if i.aux != "" then ", " + i.aux else "" end)
    end

  fun _optys(i: Instr box): String =>
    try i.args(0)?.ty + " " + _ops(i) else _ops(i) end

  fun _label(i: Instr box, n: USize): String =>
    try i.targets(n)?.name else "?" end
