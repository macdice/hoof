use "../ir"

class Builder
  """Appends IR to a function, block by block."""
  let f: Func
  var bb: Block
  let entry: Block
  var _nslots: USize = 0

  new create(f': Func) =>
    f = f'
    entry = f.new_block("entry")
    bb = entry

  fun c(ty: String, text: String): Operand => Operand.const(ty, text)

  fun sym(name: String): Operand => Operand.const("ptr", "@" + name)

  fun ref block(prefix: String): Block => f.new_block(prefix)

  fun ref position(b: Block) =>
    """Continue at `b`, falling through to it if the current block is open."""
    if not bb.terminated() then br(b) end
    bb = b

  fun ref _open() =>
    if bb.terminated() then bb = f.new_block("dead") end

  fun ref ins(op: String, ty: String, args: Array[Operand],
    aux: String = ""): Operand
  =>
    _open()
    let i = f.instr(op, ty)
    for a in args.values() do i.args.push(a) end
    i.aux = aux
    bb.instrs.push(i)
    if ty == "" then c("", "") else i.result() end

  fun ref slot(ty: String): Operand =>
    let i = f.instr("slot", "ptr")
    i.aux = ty
    try entry.instrs.insert(_nslots, i)? end
    _nslots = _nslots + 1
    i.result()

  fun ref load(ty: String, p: Operand, off: USize = 0): Operand =>
    ins("load", ty, [p], off.string())

  fun ref store(v: Operand, p: Operand, off: USize = 0) =>
    ins("store", "", [v; p], off.string())

  fun ref ptradd(p: Operand, n: Operand): Operand =>
    ins("ptradd", "ptr", [p; n])

  fun ref bin(op: String, ty: String, a: Operand, b: Operand): Operand =>
    ins(op, ty, [a; b])

  fun ref cmp(op: String, pred: String, a: Operand, b: Operand): Operand =>
    ins(op, "i1", [a; b], pred)

  fun ref conv(op: String, ty: String, v: Operand): Operand =>
    ins(op, ty, [v])

  fun ref call(ty: String, callee: String, args: Array[Operand],
    err: (Block | None) = None): Operand
  =>
    """A direct call; with `err`, a terminator with an error edge."""
    _open()
    let i = f.instr("call", ty)
    i.aux = callee
    for a in args.values() do i.args.push(a) end
    _finish_call(i, err)

  fun ref call_ind(ty: String, fp: Operand, args: Array[Operand],
    err: (Block | None) = None): Operand
  =>
    _open()
    let i = f.instr("call", ty)
    i.args.push(fp)
    for a in args.values() do i.args.push(a) end
    _finish_call(i, err)

  fun ref _finish_call(i: Instr, err: (Block | None)): Operand =>
    bb.instrs.push(i)
    match err
    | let e: Block =>
      let normal = f.new_block("cont")
      i.targets.push(normal)
      i.targets.push(e)
      bb = normal
    end
    if i.ty == "" then c("", "") else i.result() end

  fun ref _term(op: String, args: Array[Operand], targets: Array[Block])
  =>
    _open()
    let i = f.instr(op, "")
    for a in args.values() do i.args.push(a) end
    for t in targets.values() do i.targets.push(t) end
    bb.instrs.push(i)

  fun ref br(b: Block) => _term("br", [], [b])

  fun ref cbr(cond: Operand, t: Block, e: Block) => _term("cbr", [cond], [t; e])

  fun ref ret(v: (Operand | None) = None) =>
    match v
    | let o: Operand => _term("ret", [o], [])
    else _term("ret", [], [])
    end

  fun ref raise_error() => _term("raise", [], [])

  fun ref unreachable() => _term("unreachable", [], [])

  fun ref switch(v: Operand, default: Block, cases: Array[(String, Block)]) =>
    _open()
    let i = f.instr("switch", "")
    i.args.push(v)
    i.targets.push(default)
    for (k, b) in cases.values() do
      i.keys.push(k)
      i.targets.push(b)
    end
    bb.instrs.push(i)

  fun terminated(): Bool => bb.terminated()
