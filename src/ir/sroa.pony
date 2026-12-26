use "collections"
use "../syntax"

primitive ScalarObjects
  """
  An object allocated in a function (`call @pony_alloc(ctx, N)`) whose
  address goes nowhere (it is only loaded from and stored to at constant
  offsets, never stored, passed, returned or merged) becomes one stack
  slot per field, which mem2reg then turns into values: after inlining,
  a Range or a small iterator costs no allocation.

  Only objects whose fields hold no references (no `ptr` stored but the
  descriptor, at offset 0): a reference that lived only in a value
  would be no root for a collection in between.
  """
  fun apply(f: Func) =>
    let entry = try f.blocks(0)? else return end
    // Each allocation's uses.
    let allocs = SetKey[Instr]
    for b in f.blocks.values() do
      for i in b.instrs.values() do
        if (i.op == "call") and (i.aux == "pony_alloc") and (i.targets.size() == 0)
          and (try i.args(1)?.is_const() else false end)
        then
          allocs.set(i)
        end
      end
    end
    if allocs.size() == 0 then return end
    // (Each use's argument: a load's 0, a store's 1.)
    let uses = MapKey[Instr, Array[Instr]]
    for a in allocs.values() do uses(a) = Array[Instr] end
    let bad = SetKey[Instr]
    for b in f.blocks.values() do
      for i in b.instrs.values() do
        var k: USize = 0
        for o in i.args.values() do
          match o.reg
          | let r: Instr if allocs.contains(r) =>
            let ok = ((i.op == "load") and (k == 0))
              or ((i.op == "store") and (k == 1))
            if ok then try uses(r)?.push(i) end else bad.set(r) end
          end
          k = k + 1
        end
      end
    end
    for a in allocs.values() do
      if bad.contains(a) then continue end
      let us = try uses(a)? else continue end
      // Its fields: offset -> type, one type each; no reference stored
      // but at 0.
      let fields = Map[String, String]
      var ok = true
      for i in us.values() do
        let t = if i.op == "load" then i.ty else try i.args(0)?.ty else "" end end
        if (t == "") or ((t == "ptr") and (i.aux != "0")) then ok = false; break end
        if (i.op == "load") and (t == "ptr") then ok = false; break end
        match try fields(i.aux)? end
        | let t': String => if t' != t then ok = false; break end
        else fields(i.aux) = t
        end
      end
      if not ok then continue end
      // A slot for each field, in the entry block.
      let slots = Map[String, Instr]
      for off in Sorted.keys[String](fields).values() do
        let t = try fields(off)? else continue end
        let s = f.instr("slot", "ptr")
        s.aux = t
        entry.instrs.unshift(s)
        slots(off) = s
      end
      for i in us.values() do
        let k: USize = if i.op == "load" then 0 else 1 end
        try
          i.args(k)? = slots(i.aux)?.result()
          i.aux = "0"
        end
      end
      // The allocation goes (nothing uses it now).
      for b in f.blocks.values() do
        var j: USize = 0
        while j < b.instrs.size() do
          if (try b.instrs(j)? else break end) is a then
            try b.instrs.delete(j)? end
            break
          end
          j = j + 1
        end
      end
    end
