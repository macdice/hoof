use "collections"

primitive Verifier
  """
  Checks that a module is well formed: every block ends in exactly one
  terminator, branch targets belong to the function, registers are
  defined in the function, calls to partial functions have error
  edges, and `raise` is only in partial functions.
  """
  fun apply(m: IrModule): Array[String] =>
    let errs = Array[String]
    let partial = Set[String]
    let known = Set[String]
    for f in m.funcs.values() do
      known.set(f.name)
      if f.partial then partial.set(f.name) end
    end
    for e in m.extern_order.values() do known.set(e.name) end
    for g in m.globals.values() do known.set(g.name) end
    for f in m.funcs.values() do _func(f, partial, known, errs) end
    errs

  fun _func(f: Func, partial: Set[String], known: Set[String],
    errs: Array[String])
  =>
    let blocks = SetKey[Block]
    for b in f.blocks.values() do blocks.set(b) end
    let defined = SetKey[Instr]
    for p in f.params.values() do defined.set(p) end
    for b in f.blocks.values() do
      for i in b.instrs.values() do defined.set(i) end
    end
    let at = f.name + ": "
    if f.blocks.size() == 0 then
      errs.push(at + "no blocks")
      return
    end
    for b in f.blocks.values() do
      if not b.terminated() then
        errs.push(at + b.name + " has no terminator")
      end
      var n: USize = 0
      for i in b.instrs.values() do
        n = n + 1
        if i.is_terminator() and (n < b.instrs.size()) then
          errs.push(at + b.name + ": terminator before the end")
        end
        for t in i.targets.values() do
          if not blocks.contains(t) then
            errs.push(at + b.name + ": branch to a block of another function")
          end
        end
        for a in i.args.values() do
          match a.reg
          | let r: Instr =>
            if not defined.contains(r) then
              errs.push(at + b.name + ": %" + r.id.string()
                + " is not defined in this function (" + r.op + " " + r.aux
                + ", used by " + i.op + ")")
            end
          else
            if a.text.at("@") then
              let s' = a.text.substring(1)
              if not known.contains(consume s') then
                errs.push(at + "unknown symbol " + a.text)
              end
            end
          end
        end
        match i.op
        | "raise" =>
          if not f.partial then
            errs.push(at + "raise in a function that isn't partial")
          end
        | "call" =>
          if partial.contains(i.aux) and (i.targets.size() != 2) then
            errs.push(at + b.name + ": call to partial " + i.aux
              + " has no error edge")
          end
          if (i.aux != "") and not known.contains(i.aux) then
            errs.push(at + "call to unknown function " + i.aux)
          end
        | "slot" =>
          try
            if b isnt f.blocks(0)? then
              errs.push(at + "slot outside the entry block")
            end
          end
        end
      end
    end
