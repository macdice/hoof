use @getenv[Pointer[U8]](name: Pointer[U8] tag)
use "collections"

primitive Passes
  """
  The optimisation pipeline.  Each pass rewrites the IR in place; the
  verifier runs after each when checking is on.
  """
  fun pipeline(): Array[String] val =>
    ["unreachable-blocks"; "mem2reg"; "fold"; "unreachable-blocks"; "dce"
     "inline"; "unreachable-blocks"; "sroa"; "mem2reg"; "idle-polls"; "fold"; "thread"
     "unreachable-blocks"; "dce"]

  fun run(m: IrModule, verify: Bool = false, optimise: Bool = true)
    : Array[String]
  =>
    let errs = Array[String]
    let passes: Array[String] val =
      if optimise then pipeline() else ["unreachable-blocks"] end
    for p in passes.values() do
      if p == "inline" then
        if not no_inline() then Inline(m) end
        if verify then
          for e in Verifier(m).values() do errs.push("after " + p + ": " + e) end
        end
        continue
      end
      for f in m.funcs.values() do
        match p
        | "unreachable-blocks" => UnreachableBlocks(f)
        | "sroa" => ScalarObjects(f)
        | "mem2reg" => Mem2Reg(f)
        | "idle-polls" => IdlePolls(f)
        | "fold" => ConstFold(f)
        | "thread" => ThreadBranches(f)
        | "dce" => DeadCode(f)
        end
      end
      if verify then
        for e in Verifier(m).values() do errs.push("after " + p + ": " + e) end
      end
    end
    if optimise then UnusedFuncs(m) end
    errs

  fun per_function(f: Func) =>
    """The passes on one function, before and after inlining."""
    UnreachableBlocks(f)
    ScalarObjects(f)
    Mem2Reg(f)
    IdlePolls(f)
    ConstFold(f)
    ThreadBranches(f)
    UnreachableBlocks(f)
    DeadCode(f)

  fun no_inline(): Bool =>
    """HOOF_NO_INLINE set: no inlining (to compare, or to look for a bug)."""
    not @getenv("HOOF_NO_INLINE".cstring()).is_null()

primitive UnreachableBlocks
  """Remove blocks that can't be reached from the entry block."""
  fun apply(f: Func) =>
    let seen = SetKey[Block]
    let work = Array[Block]
    try work.push(f.blocks(0)?) end
    while work.size() > 0 do
      try
        let b = work.pop()?
        if seen.contains(b) then continue end
        seen.set(b)
        for i in b.instrs.values() do
          for t in i.targets.values() do
            if not seen.contains(t) then work.push(t) end
          end
        end
      end
    end
    let keep = Array[Block]
    for b in f.blocks.values() do if seen.contains(b) then keep.push(b) end end
    f.blocks.clear()
    for b in keep.values() do f.blocks.push(b) end
    // Phis may name blocks that are gone.
    for b in f.blocks.values() do
      for i in b.instrs.values() do
        if i.op == "phi" then
          var k: USize = i.phi_from.size()
          while k > 0 do
            k = k - 1
            try
              if not seen.contains(i.phi_from(k)?) then
                i.phi_from.delete(k)?
                i.args.delete(k)?
              end
            end
          end
        end
      end
    end

primitive UnusedFuncs
  """
  Remove functions nothing refers to any more: once inlining has put a
  function's body everywhere it was called (the runtime's accessors of
  its records), its own copy is dead.  Kept: what is exported, and what
  a kept function calls or names, or a global names (descriptors and
  vtables).
  """
  fun apply(m: IrModule) =>
    let byname = Map[String, Func]
    for f in m.funcs.values() do byname(f.name) = f end
    let keep = Set[String]
    let work = Array[String]
    for f in m.funcs.values() do if f.export then _named(f.name, byname, keep, work) end end
    for g in m.globals.values() do
      for (_, v) in g.items.values() do _named(v, byname, keep, work) end
    end
    while work.size() > 0 do
      try
        let f = byname(work.pop()?)?
        for b in f.blocks.values() do
          for i in b.instrs.values() do
            if i.op == "call" then _named(i.aux, byname, keep, work) end
            for a in i.args.values() do
              if a.is_const() and a.text.at("@") then _named(a.text, byname, keep, work) end
            end
          end
        end
      end
    end
    if keep.size() == m.funcs.size() then return end
    let fs = Array[Func]
    for f in m.funcs.values() do if keep.contains(f.name) then fs.push(f) end end
    m.funcs.clear()
    for f in fs.values() do m.funcs.push(f) end

  fun _named(n: String, byname: Map[String, Func] box, keep: Set[String],
    work: Array[String])
  =>
    // `@name` names a function; a name can begin with @ itself (a bare
    // lambda's type, @{...}).
    let k: String = if byname.contains(n) or not n.at("@") then n else n.substring(1) end
    if byname.contains(k) and not keep.contains(k) then
      keep.set(k)
      work.push(k)
    end

class PassSteps
  """
  The pipeline a few functions at a time (Passes.run's, then the x86
  assembly if asked), so that a compiler running in one actor can let its
  garbage be collected between steps: hoof compiling itself made gigabytes
  of it in one behaviour.
  """
  let m: IrModule
  let optimise: Bool
  var _phase: USize = 0     // 0 first passes, 1 inline, 2 passes again, 3 done
  var _at: USize = 0
  var _inline: (InlineState | None) = None

  new create(m': IrModule, optimise': Bool) =>
    m = m'
    optimise = optimise'

  fun ref step(budget: USize): Bool =>
    """Run up to `budget` functions' worth; true when all is done."""
    if not optimise then
      for f in m.funcs.values() do UnreachableBlocks(f) end
      return true
    end
    var n: USize = 0
    while (n < budget) and (_phase < 3) do
      if _at >= m.funcs.size() then
        _phase = _phase + 1
        _at = 0
        if _phase == 3 then UnusedFuncs(m) end
        if (_phase == 1) and Passes.no_inline() then _phase = 3 end
        if _phase == 1 then _inline = InlineState(m) end
        continue
      end
      try
        let f = m.funcs(_at)?
        match _phase
        | 0 => Passes.per_function(f)
        | 1 => match _inline | let st: InlineState => Inline.func(st, f) end
        | 2 => Passes.per_function(f)
        end
      end
      _at = _at + 1
      n = n + 1
    end
    _phase >= 3
