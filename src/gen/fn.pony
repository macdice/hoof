use "collections"
use "../syntax"
use "../sema"
use "../ir"

class Val
  """An IR operand with its Pony type."""
  let v: Operand
  let t: Type
  new create(v': Operand, t': Type) =>
    v = v'
    t = t'

class Loop
  let cont: Block
  let brk: Block
  let slot: (Operand | None)
  let ty: Type
  let els: (Block | None)   // where a break with no value goes
  new create(cont': Block, brk': Block, slot': (Operand | None), ty': Type,
    els': (Block | None) = None)
  =>
    cont = cont'
    brk = brk'
    slot = slot'
    ty = ty'
    els = els'

class FnGen
  """Lowers one function to IR: a method body, a send function or a wrapper."""
  let g: Gen
  let inst: Inst
  let name: String
  var typer: Typer
  var b: Builder = Builder(Func("?", Array[String], ""))
  // A destructuring assignment's field targets' receivers, made first.
  let _dst_recvs: MapIs[Node, Val] = MapIs[Node, Val]
  var _tuple_pat: USize = 0
  // Where the next constructed object goes (an embedded field), if not
  // in the heap.
  var _embed_at: (Operand | None) = None
  // Objects made before their literal's constructor runs, and the one the
  // next constructor call sets up.
  let _lit_objs: Array[Operand] = Array[Operand]
  var _prealloc: (Operand | None) = None
  let _loops: Array[Loop] = Array[Loop]
  let _unwind: Array[Block] = Array[Block]   // where errors go, innermost last
  // The `then` clauses of the trys we are in, innermost last, each with
  // how many loops were open at its try: a break, continue or return
  // past it runs it first.
  // (Also how many trys' error targets were open, which its errors go to.)
  let _cleanups: Array[(Node, USize, USize)] = Array[(Node, USize, USize)]
  var _raise_block: (Block | None) = None
  var _ret_type: Type = TError
  var _ctx: (Operand | None) = None
  let _locals: MapIs[Local, Operand] = MapIs[Local, Operand]
  // GC polls (ponyc 0.78's): a behaviour's loops in statement position poll
  // at each iteration; a collection they begin traces the behaviour's
  // locals, its stack roots, which the poll knows (a stack map, as code).
  var _polls: Bool = false
  let _safe_loops: SetIs[Node] = SetIs[Node]
  // Other values a poll must trace: a for loop's iterator.
  let _extra_roots: Array[(Operand, Type)] = Array[(Operand, Type)]
  var _discard: Bool = false
  var _now_discard: Bool = false

  new create(g': Gen, inst': Inst, name': String) =>
    g = g'
    inst = inst'
    name = name'
    typer = Typer(g.prog, inst)

  // ---- Helpers ----

  fun ref repr(t: Type): String => g.repr(t)

  fun ref ty(n: Node): Type =>
    try typer.default_lit(typer.types(n)?) else TError end

  fun ref c(ty': String, text: String): Operand => Operand.const(ty', text)

  fun ref ctx(): Operand =>
    match _ctx
    | let o: Operand => o
    else
      // Computed once, at the top of the entry block.
      let saved = b.bb
      b.bb = b.entry
      let i = b.f.instr("call", "ptr")
      i.aux = g.rt("pony_ctx")
      try b.entry.instrs.insert(0, i)? end
      b.bb = saved
      let o = i.result()
      _ctx = o
      o
    end

  fun ref none_val(): Val =>
    let nt = typer.none_type()
    match nt
    | let n: TNominal => g.need_type(n)
    end
    Val(b.sym("None.$inst"), nt)

  fun ref err_target(): Block =>
    """Where an error goes: the innermost try, or out of the function."""
    try return _unwind(_unwind.size() - 1)? end
    match _raise_block
    | let rb: Block => rb
    else
      let saved = b.bb
      let rb = b.block("raise")
      b.bb = rb
      if b.f.partial then b.raise_error() else b.unreachable() end
      b.bb = saved
      _raise_block = rb
      rb
    end

  fun ref call_fn(ty': String, callee: String, args: Array[Operand],
    may_raise: Bool): Operand
  =>
    b.call(ty', callee, args, if may_raise then err_target() else None end)

  // ---- Function kinds ----

  fun ref _this_repr(): String =>
    if inst.self_ty.ent.is_machine_word() then
      MachineWords.ir(inst.self_ty.ent.name)
    else "ptr" end

  fun ref _ret_repr(): String =>
    match inst.meth.kind
    | Tk.k_be() => ""
    | Tk.k_new() =>
      if inst.self_ty.ent.kind == Tk.k_actor() then "" else _this_repr() end
    else repr(_ret_type)
    end

  fun ref method() =>
    if not typer.run() then return end
    (let ptypes, let rt) = typer.signature()
    _ret_type = rt
    // A bare function has no receiver.
    let bare = inst.meth.is_bare()
    let pts = Array[String]
    if not bare then pts.push(_this_repr()) end
    for p in ptypes.values() do pts.push(repr(p)) end
    let f = Func(name, pts, _ret_repr())
    f.partial = inst.meth.partial()
    b = Builder(f)
    // Locals live in stack slots; mem2reg can make registers of them.
    for l in typer.all_locals.values() do
      _locals(l) = b.slot(repr(l.ty))
    end
    _polls = _may_poll()
    if _polls then
      // Every local's slot starts null: a poll traces those set so far.
      for l in typer.all_locals.values() do
        if repr(l.ty) == "ptr" then
          try b.store(c("ptr", "null"), _locals(l)?) end
        end
      end
      try _mark_loops(inst.meth.body()?, true) end
    end
    var i: USize = 0
    for l in typer.params.values() do
      try b.store(f.param(if bare then i else i + 1 end), _locals(l)?) end
      i = i + 1
    end
    if inst.meth.is_intrinsic() then
      Intrinsics(this).method(ptypes)
    else
      try
        let body = inst.meth.body()?
        _discard = match inst.meth.kind
          | Tk.k_fun() => inst.meth.result()?.is_none()
          | Tk.k_new() => not inst.self_ty.ent.is_machine_word()
          else true
          end
        match gen(body)
        | let bv: Val => _return(bv)
        end
      end
    end
    if not b.terminated() then b.unreachable() end
    g.m.funcs.push(f)

  fun ref _may_poll(): Bool =>
    """
    Whether this method's loops poll: a behaviour's (no caller's locals are
    on the stack beneath it, and the actor's fields are all set), with
    hoof's runtime, whose locals can all be traced from their slots (no
    raw pointers, structs or tuples of references).
    """
    // TODO: polls in functions a behaviour calls.  Only a behaviour polls
    // now, since a function's callers keep locals beneath it on the stack
    // that its poll couldn't trace.  ponyc 0.78 polls there too, in
    // "collecting copies" of such functions, which reach their callers'
    // roots through a chain of frames (gengc.c's gc_parent; the frame
    // argument of ponyint_gc_poll, null here).  Until then a program that
    // does all its work in calls below one behaviour (hoof compiling
    // itself) frees nothing until that behaviour ends.
    if inst.meth.kind != Tk.k_be() then
      // An actor's constructor runs as a behaviour too.  Its fields may
      // not all be set yet, so it polls only if none needs tracing (no
      // field is a reference): Main's create doing all a program's work.
      if not ((inst.meth.kind == Tk.k_new()) and (inst.self_ty.ent.kind == Tk.k_actor()))
      then
        return false
      end
      let info = g.need_type(inst.self_ty)
      for (_, ft) in info.fields.values() do
        if g.needs_trace(ft) then return false end
      end
    end
    for l in typer.all_locals.values() do
      if g.is_pointer_type(l.ty) then return false end
      match Types.lit(l.ty)
      | let n: TNominal if n.ent.kind == Tk.k_struct() => return false
      end
      if g.needs_trace(l.ty) and (repr(l.ty) != "ptr") then return false end
    end
    true

  fun ref _mark_loops(n: Node, safe: Bool) =>
    """
    Loops in statement position, with no value of an enclosing expression
    pending in a register while they run: where a poll knows every root.
    """
    try
      match n.id
      | Tk.seq() => for x in n.children.values() do _mark_loops(x, safe) end
      | Tk.k_if() =>
        _mark_loops(n(0)?, false); _mark_loops(n(1)?, safe); _mark_loops(n(2)?, safe)
      | Tk.k_ifdef() | Tk.k_iftype() =>
        for x in n.children.values() do _mark_loops(x, safe) end
      | Tk.k_while() =>
        if safe then _safe_loops.set(n) end
        _mark_loops(n(0)?, false); _mark_loops(n(1)?, safe); _mark_loops(n(2)?, safe)
      | Tk.k_repeat() =>
        if safe then _safe_loops.set(n) end
        _mark_loops(n(0)?, safe); _mark_loops(n(1)?, false); _mark_loops(n(2)?, safe)
      | Tk.k_for() =>
        try return _mark_loops(typer.desugared(n)?, safe) end
        if safe then _safe_loops.set(n) end
        _mark_loops(n(1)?, false); _mark_loops(n(2)?, safe); _mark_loops(n(3)?, safe)
      | Tk.k_try() =>
        for x in n.children.values() do _mark_loops(x, safe) end
      | Tk.k_match() =>
        _mark_loops(n(0)?, false)
        for cs in n(1)?.children.values() do
          var k: USize = 0
          for x in cs.children.values() do
            _mark_loops(x, safe and (k == (cs.size() - 1)))
            k = k + 1
          end
        end
        _mark_loops(n(2)?, safe)
      | Tk.k_recover() => _mark_loops(n(1)?, safe)
      | Tk.assign() =>
        let lhs = n(0)?
        let local = (lhs.id == Tk.k_let()) or (lhs.id == Tk.k_var())
          or ((lhs.id == Tk.reference()) and
            (try typer.targets(n)?.kind == TargetKind.local_write() else false end))
        _mark_loops(lhs, false)
        _mark_loops(n(1)?, safe and local)
      else
        for x in n.children.values() do _mark_loops(x, false) end
      end
    end

  fun ref _poll() =>
    """
    A poll: if it begins a collection, the behaviour's locals (and loop
    iterators) are traced into it, then it finishes.
    """
    let tc = b.call("ptr", g.rt("ponyint_gc_poll"), [ctx(); c("ptr", "null")])
    let trace_b = b.block("gc.trace")
    let resume = b.block("gc.resume")
    b.cbr(b.cmp("icmp", "ne", tc, c("ptr", "null")), trace_b, resume)
    b.bb = trace_b
    for l in typer.all_locals.values() do
      if g.needs_trace(l.ty) then
        try _trace_root(tc, b.load("ptr", _locals(l)?), l.ty) end
      end
    end
    for (sl, st) in _extra_roots.values() do
      if g.needs_trace(st) and (repr(st) == "ptr") then
        _trace_root(tc, b.load("ptr", sl), st)
      end
    end
    b.call("i1", g.rt("ponyint_gc_finish"), [tc])
    b.br(resume)
    b.bb = resume

  fun ref _trace_root(tc: Operand, v: Operand, t: Type) =>
    let yes = b.block("gc.root")
    let next = b.block("gc.root.next")
    b.cbr(b.cmp("icmp", "ne", v, c("ptr", "null")), yes, next)
    b.bb = yes
    g.trace_value(b, tc, v, t)
    b.br(next)
    b.bb = next

  fun ref this_val(): Val =>
    Val(b.f.param(0), typer.this_type())

  fun ref _return(v: Val) =>
    match inst.meth.kind
    | Tk.k_be() => b.ret()
    | Tk.k_new() =>
      if inst.self_ty.ent.kind == Tk.k_actor() then b.ret()
      elseif inst.self_ty.ent.is_machine_word() then
        b.ret(coerce(v, inst.self_ty).v)
      else
        b.ret(b.f.param(0))
      end
    else
      let no_result = try inst.meth.result()?.is_none() else true end
      if no_result then b.ret(none_val().v)
      else b.ret(coerce(v, _ret_type).v) end
    end

  fun ref send() =>
    """`T.m.send`: package the arguments in a message and send it."""
    (let ptypes, let rt) = typer.signature()
    let info = g.need_type(inst.self_ty)
    let body_fn = g.fn_name(inst.self_ty, inst.meth, inst.meth_args)
    let id = g.add_behaviour(info, inst.meth, body_fn, ptypes)
    let mt = g.msg_type(ptypes)
    (let offs, let msize) = Layout.struct_layout(mt)
    let pts = Array[String]
    pts.push("ptr")
    for p in ptypes.values() do pts.push(repr(p)) end
    let f = Func(name, pts, "")
    b = Builder(f)
    let cx = b.call("ptr", g.rt("pony_ctx"), Array[Operand])
    let msg = b.call("ptr", g.rt("pony_alloc_msg"), [
      c("i32", g.pool_index(msize).string()); c("i32", id.string())])
    var i: USize = 0
    for p in ptypes.values() do
      b.store(f.param(i + 1), msg, try offs(i + 3)? else 0 end)
      i = i + 1
    end
    var traced = false
    i = 0
    for p in ptypes.values() do
      if g.needs_trace(p) then
        if not traced then
          b.call("", g.rt("pony_gc_send"), [cx; f.param(0)])
          traced = true
        end
        g.trace_value(b, cx, f.param(i + 1), p)
      end
      i = i + 1
    end
    if traced then b.call("", g.rt("pony_send_done"), [cx]) end
    b.call("", g.rt("pony_sendv"), [cx; f.param(0); msg; msg; c("i1", "1")])
    b.ret()
    g.m.funcs.push(f)

  fun ref dyn() =>
    """
    `T.m.dyn`: the vtable entry.  Values come and go boxed, but for the
    machine words its slot's signature names (DynSig), which come and go
    as themselves, converted for the method's own types.
    """
    (let ptypes, let rt) = typer.signature()
    (let rk, let pks) = DynSig.parse(name)
    let pts = Array[String]
    pts.push("ptr")
    for (k, p) in ptypes.pairs() do
      let pk = try pks(k)? else "_" end
      pts.push(if pk == "_" then "ptr" else repr(_word_type(pk)) end)
    end
    let f = Func(name, pts, if rk == "_" then "ptr" else repr(_word_type(rk)) end)
    f.partial = inst.meth.partial()
    b = Builder(f)
    var this_v = Val(f.param(0), TNominal(inst.self_ty.ent, inst.self_ty.args,
      Cap.cbox()))
    if inst.self_ty.ent.is_machine_word() then
      this_v = unbox_val(f.param(0), inst.self_ty)
    end
    let args = Array[Operand]
    args.push(this_v.v)
    var i: USize = 0
    for p in ptypes.values() do
      let pk = try pks(i)? else "_" end
      // A tuple comes boxed, maybe with other element types than this
      // method's (an interface's (U64, U64) for (Any val, U64)).
      let a = if pk != "_" then
          // Another machine word here: a type with a same-named method
          // that the call's interface isn't, so never called this way.
          if (DynSig.word(p) != "_") and (DynSig.word(p) != pk) then c(repr(p), "undef")
          else coerce(Val(f.param(i + 1), _word_type(pk)), p).v end
        else
          match Types.lit(p)
          | let pt: TTuple => _unbox_any(f.param(i + 1), pt).v
          else
            if g.is_word(p) then unbox_val(f.param(i + 1), p).v
            else f.param(i + 1) end
          end
        end
      args.push(a)
      i = i + 1
    end
    if inst.meth.kind == Tk.k_be() then
      b.call("", g.need_send(inst.self_ty, inst.meth, inst.meth_args), args)
      b.ret(none_val().v)
    else
      let target = g.need_method(inst.self_ty, inst.meth, inst.meth_args)
      let res = call_fn(repr(rt), target, args, inst.meth.partial())
      if rk == "_" then b.ret(coerce(Val(res, rt), TError).v)
      elseif (DynSig.word(rt) != "_") and (DynSig.word(rt) != rk) then
        b.ret(c(repr(_word_type(rk)), "undef"))       // (as above)
      else b.ret(coerce(Val(res, rt), _word_type(rk)).v) end
    end
    g.m.funcs.push(f)

  fun ref _word_type(k: String): Type =>
    """A builtin machine word's type, by name (DynSig)."""
    match g.prog.builtin_entity(k)
    | let e: Entity => TNominal(e, Array[Type], Cap.cval())
    else TError
    end

  // ---- Values ----

  fun ref coerce(v: Val, to': Type): Val =>
    """
    Convert a value to the representation of another type: box a machine
    word going into an abstract type, unbox one coming out.  `TError` as
    the target means "boxed".
    """
    // Through viewpoints: `this->(A, B)` is kept as (A, B).
    let from_t = match typer.default_lit(v.t)
      | let a: TArrow => a.right
      | let t': Type => t'
      end
    let to = match to' | let a: TArrow => a.right else to' end
    let fr = repr(from_t)
    let tr = match to | let _: TError => "ptr" else repr(to) end
    if fr == tr then return Val(v.v, from_t) end
    match from_t
    | let _: TJump => return Val(c(tr, "undef"), to)
    | let _: TError =>
      if tr != "ptr" then
        match Types.lit(to) | let tt: TTuple => return _unbox_any(v.v, tt) end
        return unbox_val(v.v, to)
      end
    end
    match (Types.lit(from_t), Types.lit(to))
    | (let ft: TTuple, _) if tr == "ptr" => return box_tuple(v.v, ft)
    | (_, let tt: TTuple) if fr == "ptr" => return _unbox_any(v.v, tt)
    end
    if (tr == "ptr") and g.is_word(from_t) then
      return box_val(Val(v.v, from_t))
    end
    if (fr == "ptr") and g.is_word(to) then return unbox_val(v.v, to) end
    if (fr != "ptr") and (tr != "ptr") and not fr.at("{") and not tr.at("{")
    then
      return Intrinsics(this).convert(v, fr, tr, from_t, to)
    end
    if fr.at("{") and tr.at("{") then
      // Tuples whose members convert: rebuild member by member.
      match (Types.lit(from_t), Types.lit(to))
      | (let a: TTuple, let tt: TTuple) =>
        var acc = c(tr, "undef")
        var i: USize = 0
        while i < a.elems.size() do
          try
            let e = b.ins("extract", repr(a.elems(i)?), [v.v], i.string())
            let ce = coerce(Val(e, a.elems(i)?), tt.elems(i)?)
            acc = b.ins("insert", tr, [acc; ce.v], i.string())
          end
          i = i + 1
        end
        return Val(acc, to)
      end
    end
    g.err(inst.meth.node, "hoof can't yet convert " + Types.string(from_t)
      + " to " + Types.string(to) + " (boxing tuples is not supported)")
    Val(c(tr, "undef"), to)

  fun ref box_val(v: Val): Val =>
    match Types.lit(v.t)
    | let n: TNominal =>
      let info = g.need_type(n)
      let p = b.call("ptr", g.rt("pony_alloc"), [ctx()
        c("i64", info.size.string())])
      b.store(b.sym(info.desc()), p)
      b.store(v.v, p, info.box_off)
      Val(p, TError)
    else
      Val(c("ptr", "undef"), TError)
    end

  fun ref box_tuple(v: Operand, tt: TTuple): Val =>
    let es = Array[Type]
    for e in tt.elems.values() do es.push(typer.default_lit(e)) end
    let ft = TTuple(es)
    let tb = g.need_tuple_box(ft)
    let p = b.call("ptr", g.rt("pony_alloc"), [ctx(); c("i64", tb.size().string())])
    b.store(b.sym(tb.desc()), p)
    var i: USize = 0
    for e in ft.elems.values() do
      let ev = b.ins("extract", repr(e), [v], i.string())
      let stored = match Types.lit(e)
        | let et: TTuple => box_tuple(ev, et).v
        else ev
        end
      b.store(stored, p, TupleSlot(i))
      i = i + 1
    end
    Val(p, TError)

  fun ref _unbox_any(p: Operand, tt: TTuple): Val =>
    """
    A boxed tuple read as tt.  When an element of tt is abstract or a
    tuple, the box may keep it differently (a number, not a pointer to
    one), so a reader goes by the box's descriptor.
    """
    var mixed = false
    for e in tt.elems.values() do
      match Types.lit(e)
      | let _: TTuple => mixed = true
      else if (repr(e) == "ptr") and g.may_box(e) then mixed = true end
      end
    end
    if not mixed then return unbox_tuple(p, tt) end
    Val(b.call(repr(tt), g.need_unbox_conv(tt, inst), [p]), tt)

  fun ref unbox_tuple(p: Operand, tt: TTuple, skip: Array[Bool] = Array[Bool])
    : Val
  =>
    """Read a boxed tuple as `tt`, leaving out the elements `skip` marks."""
    let kept = Array[Type]
    var i: USize = 0
    for e in tt.elems.values() do
      if not (try skip(i)? else false end) then kept.push(e) end
      i = i + 1
    end
    let rt = if kept.size() == 1 then try kept(0)? else TError end
      else TTuple(kept) end
    var acc = c(repr(rt), "undef")
    var single: (Operand | None) = None
    i = 0
    var j: USize = 0
    for e in tt.elems.values() do
      if not (try skip(i)? else false end) then
        let ev = match Types.lit(e)
          | let et: TTuple => unbox_tuple(b.load("ptr", p, TupleSlot(i)), et).v
          else b.load(repr(e), p, TupleSlot(i))
          end
        if kept.size() == 1 then single = ev
        else acc = b.ins("insert", repr(rt), [acc; ev], j.string()) end
        j = j + 1
      end
      i = i + 1
    end
    match single | let s: Operand => return Val(s, rt) end
    Val(acc, rt)

  fun ref unbox_val(p: Operand, to: Type): Val =>
    let r = repr(to)
    (let offs, let _) = Layout.struct_layout(["ptr"; r])
    Val(b.load(r, p, try offs(1)? else 8 end), to)

  fun _bare(t: Type): Bool =>
    match Types.lit(t)
    | let n: TNominal => n.ent.bare
    | let ar: TArrow => _bare(ar.right)
    else false
    end

  fun ref load_local(l: Local): Val =>
    try Val(b.load(repr(l.ty), _locals(l)?), l.ty)
    else Val(c(repr(l.ty), "undef"), l.ty) end

  fun ref store_local(l: Local, v: Val) =>
    try b.store(coerce(v, l.ty).v, _locals(l)?) end

  // ---- Expressions ----

  fun ref gen(n: Node): (Val | None) =>
    """Lower an expression; None if control does not continue."""
    // Whether this expression's value is used is for it alone to know.
    _now_discard = _discard
    _discard = false
    let r = _gen(n)
    match r
    | let _: Val => if b.terminated() then return None end
    end
    r

  fun ref _gen_as(n: Node, used: Bool): (Val | None) =>
    """Lower a part of a compound expression whose value is used or not."""
    if not used then _discard = true end
    gen(n)

  fun ref _used(): Bool =>
    """Is the value of the expression being lowered used?"""
    let u = not _now_discard
    _now_discard = false
    u

  fun ref _gen(n: Node): (Val | None) =>
    match n.id
    | Tk.seq() =>
      // Values of all but the last expression are not used.
      let discard_last = not _used()
      // An object literal whose initialisers use `this`: the object is
      // made first, and its constructor call (the last) sets it up.
      let lit = try g.prog.literal_seqns(n)? end
      match lit
      | let call: Node =>
        match ty(call)
        | let st: TNominal => _lit_objs.push(alloc_object(st))
        end
      end
      var last: (Val | None) = none_val()
      var i: USize = 0
      for e in n.children.values() do
        i = i + 1
        _discard = (i < n.size()) or discard_last
        if (lit isnt None) and (i == n.size()) then
          _prealloc = try _lit_objs.pop()? end
        end
        last = gen(e)
        _discard = false
        if last is None then return None end
      end
      last
    | Tk.int() => _int(n)
    | Tk.neg() if not typer.targets.contains(n) =>
      // A negative literal (see the typer).
      try
        let lit = n(0)?
        let t = ty(n)
        if lit.id == Tk.float() then
          Val(c(repr(t), FloatText.hex(-(try lit.text.f64()? else 0 end), repr(t))), t)
        else
          let v = _int(lit)
          Val(b.bin("sub", repr(t), c(repr(t), "0"), v.v), t)
        end
      else none_val() end
    | Tk.float() =>
      let t = ty(n)
      Val(c(repr(t), FloatText.hex(try n.text.f64()? else 0 end, repr(t))), t)
    | Tk.string() => Val(b.sym(g.string_const(n.text)), ty(n))
    | Tk.k_true() => Val(c("i1", "1"), ty(n))
    | Tk.loc() => _loc(n)
    | Tk.k_false() => Val(c("i1", "0"), ty(n))
    | Tk.k_this() if g.prog.literal_this.contains(n) =>
      // In an object literal's initialiser: the object being made.
      try Val(_lit_objs(_lit_objs.size() - 1)?, ty(n)) else this_val() end
    | Tk.k_this() => this_val()
    | Tk.reference() => _reference(n)
    | Tk.dot() => _dot(n)
    | Tk.call() =>
      // A partial application: the lambda it stands for.
      try return gen(typer.desugared(n)?) end
      _call(n)
    | Tk.assign() => _assign(n)
    | Tk.tuple() => _tuple(n)
    | Tk.k_if() => _if(n)
    | Tk.k_ifdef() | Tk.k_iftype() => _static_if(n)
    | Tk.k_while() => _while(n)
    | Tk.k_repeat() => _repeat(n)
    | Tk.k_for() =>
      try return gen(typer.desugared(n)?) end   // over several iterators
      _for(n)
    | Tk.k_match() => _match(n)
    | Tk.k_try() => _try(n)
    | Tk.k_let() | Tk.k_var() => none_val()   // a local with no value yet
    | Tk.lambda() | Tk.barelambda() | Tk.k_object() | Tk.k_with() =>
      try gen(typer.desugared(n)?) else None end
    | Tk.k_recover() =>
      match _const_array(n)
      | let v: Val => v
      else try gen(n(1)?) else None end
      end
    | Tk.k_consume() =>
      let r = try gen(n(1)?) else None end
      // (A poll mustn't trace what a consumed local held.)
      if _polls then
        try
          let x = n(1)?
          if x.id == Tk.reference() then
            let tg = typer.targets(x)?
            if tg.kind == TargetKind.local_read() then
              match tg.local
              | let l: Local if repr(l.ty) == "ptr" =>
                b.store(c("ptr", "null"), _locals(l)?)
              end
            end
          end
        end
      end
      r
    | Tk.k_return() => _ret(n)
    | Tk.k_break() => _break(n)
    | Tk.k_continue() => _continue()
    | Tk.k_error() =>
      b.br(err_target())
      None
    | Tk.k_compile_error() => b.unreachable(); None
    | Tk.k_as() => _as(n)
    | Tk.k_not() | Tk.neg() | Tk.neg_tilde() => _unary(n)
    | Tk.k_digestof() => _digestof(n)
    | Tk.k_addressof() => _addressof(n)
    | Tk.fficall() => _ffi(n)
    | Tk.array() => _array(n)
    | Tk.qualify() =>
      match try typer.targets(n)? end
      | let tg: Target if tg.kind == TargetKind.ctor() => _ctor(n, tg)
      | let tg: Target if tg.kind == TargetKind.prim_value() => _prim_value(tg)
      else none_val()
      end
    else
      if Tk.is_binop(n.id) then _binop(n)
      else
        g.err(n, "hoof can't lower " + Names(n.id) + " yet")
        none_val()
      end
    end

  fun ref _int(n: Node): Val =>
    let t = ty(n)
    let r = repr(t)
    let v = IntText(n.text)
    if Layout.is_float(r) then
      return Val(c(r, FloatText.hex(v.f64(), r)), t)
    end
    // Values with the top bit set are written as negative numbers.
    let bits = Layout.bits(r).u128()
    if bits == 1 then return Val(c(r, if v == 0 then "0" else "1" end), t) end
    let text: String =
      if (bits < 128) and (v >= (U128(1) << (bits - 1))) then
        "-" + ((U128(1) << bits) - v).string()
      elseif (bits == 128) and (v >= (U128(1) << 127)) then
        "-" + ((not v) + 1).string()
      else
        v.string()
      end
    Val(c(r, text), t)

  fun ref _loc(n: Node): Val =>
    """__loc: a HoofSourceLoc of where it is, in this method."""
    let st = match ty(n) | let s: TNominal => s else return none_val() end
    let meth = match Lookup.method(g.prog, st.ent, "create")
      | let m: Method => m else return none_val() end
    let tg = Target(0)
    tg.result = st
    let size_t = g.prog.builtin_type("USize")
    (let tname, let mname) = try g.prog.loc_override(n)?
      else (inst.self_ty.ent.name, inst.meth.name) end
    new_object(st, meth, tg, [_str(n.source.path); _str(tname)
      _str(mname); Val(c("i64", n.line.string()), size_t)
      Val(c("i64", n.col.string()), size_t)])

  fun ref _str(s: String): Val =>
    Val(b.sym(g.string_const(s)), g.prog.builtin_type("String", Cap.cval()))

  fun ref _reference(n: Node): (Val | None) =>
    match try typer.targets(n)? end
    | let tg: Target =>
      match tg.kind
      | TargetKind.local_read() =>
        match tg.local | let l: Local => return load_local(l) end
      | TargetKind.field_read() => return _field_read(this_val(), tg)
      | TargetKind.prim_value() => return _prim_value(tg)
      | TargetKind.type_value() => return none_val()
      | TargetKind.ctor() => return _ctor(n, tg)
      end
    end
    g.err(n, "hoof can't lower this name")
    none_val()

  fun ref _prim_value(tg: Target): Val =>
    match tg.self_ty
    | let st: TNominal =>
      if st.ent.is_machine_word() then
        let r = repr(st)
        return Val(c(r, if Layout.is_float(r) then FloatText.hex(0, r)
          else "0" end), st)
      end
      if st.ent.bare then return _bare_value(st) end
      let info = g.need_type(st)
      Val(b.sym(info.inst()), TNominal(st.ent, st.args, Cap.cval()))
    else
      none_val()
    end

  fun ref _bare_value(st: TNominal): Val =>
    """A bare lambda's value: the address of its bare apply."""
    for m in st.ent.method_order.values() do
      if m.is_bare() then
        return Val(b.sym(g.need_method(st, m, Array[Type])), st)
      end
    end
    none_val()

  fun ref _field_read(recv: Val, tg: Target): Val =>
    match (tg.self_ty, tg.field)
    | (let st: TNominal, let f: Field) =>
      let info = g.need_type(st)
      // An embedded object is where the field is.
      if f.kind == Tk.fembed() then
        return Val(b.ptradd(recv.v, c("i64", g.field_offset(info, f).string())), tg.result)
      end
      Val(b.load(repr(tg.result), recv.v, g.field_offset(info, f)), tg.result)
    else
      Val(c("ptr", "undef"), TError)
    end

  fun ref _dot(n: Node): (Val | None) =>
    try
      let tg = typer.targets(n)?
      match tg.kind
      | TargetKind.field_read() =>
        let rv = match gen(n(0)?) | let v: Val => v else return None end
        return _field_read(rv, tg)
      | TargetKind.tuple_elem() =>
        let rv = match gen(n(0)?) | let v: Val => v else return None end
        // The tuple type as the typer saw it (the value's may be seen
        // through a viewpoint, `this->(A, B)`).
        let et = match tg.recv
          | let tt: TTuple => tt.elems(tg.index)?
          else
            match Types.lit(rv.t)
            | let tt: TTuple => tt.elems(tg.index)?
            | let a: TArrow =>
              match Types.lit(a.right) | let tt: TTuple => tt.elems(tg.index)?
              else TError end
            else TError
            end
          end
        return Val(b.ins("extract", repr(et), [rv.v], tg.index.string()), et)
      | TargetKind.prim_value() => return _prim_value(tg)
      | TargetKind.type_value() => return none_val()
      | TargetKind.ctor() => return _ctor(n, tg)
      end
    end
    g.err(n, "hoof can't lower this field access")
    none_val()

  // ---- Calls ----

  fun ref _call(n: Node): (Val | None) =>
    let tg = try typer.targets(n)? else
        g.err(n, "hoof can't lower this call")
        return none_val()
      end
    match tg.kind
    | TargetKind.ctor() => _ctor(n, tg)
    | TargetKind.call() =>
      // The receiver: the call's dot or qualify, or this.
      let recv_node: (Node | None) = try
          let f = n(0)?
          match f.id
          | Tk.chain() => f(0)?
          | Tk.dot() =>
            // `a.f(args)` through a field f is `a.f.apply(args)`.
            if f(1)?.text == tg.name then f(0)? else f end
          | Tk.qualify() =>
            if f(0)?.id == Tk.dot() then f(0)?(0)? else None end
          | Tk.reference() =>
            match try typer.targets(f)? end
            | let _: Target => f
            else None
            end
          | Tk.none() => None
          else f
          end
        else None end
      // As ponyc: the arguments given, in the order written, then the
      // receiver, then the defaults of those left out.
      // (An infix operator's left side comes first.)
      let infix = g.prog.infix_calls.contains(n)
      var rv0: (Val | None) = None
      if infix then
        match recv_node
        | let rn: Node => rv0 = match gen(rn) | let v: Val => v else return None end
        end
      end
      let given = match _gen_given(n, tg) | let gm: MapIs[Node, Val] => gm else return None end
      let rv = match rv0
        | let v0: Val => v0
        else
          match recv_node
          | let rn: Node => match gen(rn) | let v: Val => v else return None end
          else this_val()
          end
        end
      let r = if given.size() > 0 then
          let meth = match tg.meth | let m': Method => m' else return none_val() end
          let avs = match gen_args(tg, tg.args, given) | let a: Array[Val] => a else return None end
          call_values(n, tg, meth, rv, avs)
        else call_target(n, tg, rv, tg.args) end
      if try n(0)?.id == Tk.chain() else false end then
        if b.terminated() then return None end
        return rv
      end
      // The result as the typer saw it, through the receiver's viewpoint
      // (`this->(A, B)` from a box receiver is (A box, B box)).
      match r
      | let v: Val =>
        let tn = ty(n)
        match tn | let _: TError => None
        else if repr(tn) == repr(v.t) then return Val(v.v, tn) end end
      end
      r
    else
      g.err(n, "hoof can't lower this call")
      none_val()
    end

  fun ref _gen_given(n: Node, tg: Target): (MapIs[Node, Val] | None) =>
    """The arguments a call gives, made in the order they are written."""
    let out = MapIs[Node, Val]
    let wanted = SetIs[Node]
    for a in tg.args.values() do wanted.set(a) end
    try
      if n(1)?.id == Tk.positionalargs() then
        for a in n(1)?.children.values() do
          if wanted.contains(a) then
            match gen(a) | let v: Val => out(a) = v else return None end
          end
        end
      end
      if n(2)?.id == Tk.namedargs() then
        for na in n(2)?.children.values() do
          let a = na(1)?
          if wanted.contains(a) then
            match gen(a) | let v: Val => out(a) = v else return None end
          end
        end
      end
    end
    out

  fun ref gen_args(tg: Target, args: Array[Node],
    given: MapIs[Node, Val] = MapIs[Node, Val]): (Array[Val] | None)
  =>
    let out = Array[Val]
    var i: USize = 0
    for a in args.values() do
      let v = try given(a)? else match gen(a) | let v': Val => v' else return None end end
      let pt = try tg.param_types(i)? else v.t end
      // An address as a USize, given for a pointer (ponyc 0.61's String
      // calls memmove so): the same bits, not a boxed number.
      if g.is_pointer_type(pt) and (repr(v.t) == "i64") then
        out.push(Val(b.conv("inttoptr", "ptr", v.v), pt))
      else
        out.push(coerce(v, pt))
      end
      i = i + 1
    end
    out

  fun ref call_target(n: Node, tg: Target, recv: Val, args: Array[Node])
    : (Val | None)
  =>
    let meth = match tg.meth | let m': Method => m' else return none_val() end
    let avs = match gen_args(tg, args) | let a: Array[Val] => a else
      return None end
    call_values(n, tg, meth, recv, avs)

  fun _word_operator(st: TNominal, meth: Method): Bool =>
    """
    An operator method of a machine word (add, lt, shl...): its operation,
    as ponyc compiles it, whatever its body says (ponyc's builtin defines
    add as `this + y`, which is the operation itself).
    """
    if not (st.ent.is_machine_word() and st.ent.pkg.is_builtin) then return false end
    var op = meth.name
    if op.contains("_unsafe") then
      try op = op.substring(0, op.find("_unsafe")?) end
    end
    match op
    | "add" | "sub" | "mul" | "div" | "rem" | "mod" | "neg" | "eq" | "ne"
    | "lt" | "le" | "gt" | "ge" | "op_and" | "op_or" | "op_xor" | "op_not"
    | "shl" | "shr" => true
    else false
    end

  fun ref call_values(n: Node, tg: Target, meth: Method, recv: Val,
    avs: Array[Val]): Val
  =>
    match tg.self_ty
    | let st: TNominal =>
      // A static call: the receiver's concrete type is known.
      let rv = coerce(recv, st)
      if meth.is_intrinsic() or _word_operator(st, meth) then
        return Intrinsics(this).call(st, meth, tg, rv, avs)
      end
      let args = Array[Operand]
      if not meth.is_bare() then args.push(rv.v) end
      for a in avs.values() do args.push(a.v) end
      if meth.kind == Tk.k_be() then
        b.call("", g.need_send(st, meth, tg.meth_args), args)
        return none_val()
      end
      let f = g.need_method(st, meth, tg.meth_args)
      Val(call_fn(repr(tg.result), f, args, meth.partial()), tg.result)
    else
      if meth.is_bare() then
        // A bare lambda type's value is the function's address.
        let fp = coerce(recv, tg.recv).v
        let args = Array[Operand]
        var k: USize = 0
        for a in avs.values() do
          let pt = try tg.param_types(k)? else a.t end
          args.push(coerce(a, pt).v)
          k = k + 1
        end
        let res = b.call_ind(repr(tg.result), fp, args, None)
        return Val(res, tg.result)
      end
      // A dynamic call through the receiver's vtable.
      var tsel: String = ""
      var concrete = true
      for ta in tg.meth_args.values() do if Types.has_param(ta) then concrete = false end end
      if (tg.meth_args.size() > 0) and concrete then
        tsel = "["
        for (ti, ta) in tg.meth_args.pairs() do
          if ti > 0 then tsel = tsel + "," end
          tsel = tsel + g.key(ta)
        end
        tsel = tsel + "]"
      end
      // Machine words go and come back as themselves (the slot is the
      // name's with these types: its entry converts for the method
      // there); anything else boxed.
      let rk = if meth.kind == Tk.k_be() then "_" else DynSig.word(tg.result) end
      let pks = Array[String]
      for (k, a) in avs.pairs() do
        pks.push(try DynSig.word(tg.param_types(k)?) else "_" end)
      end
      let sig = DynSig(rk, pks)
      let sel: String = meth.name + tsel + "/" + avs.size().string() + sig
      g.dyn_selectors.set(sel)
      if (tg.meth_args.size() > 0) and concrete then g.dyn_targs(sel) = tg.meth_args end
      let idx = g.selector(sel)
      let rv = coerce(recv, TError)
      let d = b.load("ptr", rv.v)
      let fp = b.load("ptr", d, 120 + (idx * 8))
      let args = Array[Operand]
      args.push(rv.v)
      for (k, a) in avs.pairs() do
        let pk = try pks(k)? else "_" end
        args.push(if pk == "_" then coerce(a, TError).v
          else coerce(a, try tg.param_types(k)? else a.t end).v end)
      end
      let res = b.call_ind(if rk == "_" then "ptr" else repr(tg.result) end, fp, args,
        if meth.partial() then err_target() else None end)
      if meth.kind == Tk.k_be() then return none_val() end
      if rk == "_" then coerce(Val(res, TError), tg.result) else Val(res, tg.result) end
    end

  fun ref _ctor(n: Node, tg: Target): (Val | None) =>
    // The receiver is used for its type, but what it does still happens:
    // `(out.print("x"); C).create()` prints.
    try
      let callee = n(0)?
      let recv = match callee.id
        | Tk.dot() => callee(0)?
        | Tk.qualify() => if callee(0)?.id == Tk.dot() then callee(0)?(0)? else None end
        else None
        end
      // The arguments given first (as ponyc), then the receiver (but an
      // infix operator's left side first).
      let infix = g.prog.infix_calls.contains(n)
      if infix then match recv | let r: Node => _receiver_effects(r) end end
      if b.terminated() then return None end
      let at0 = _embed_at = None
      let given = match _gen_given(n, tg) | let gm: MapIs[Node, Val] => gm else return None end
      _embed_at = at0
      if not infix then match recv | let r: Node => _receiver_effects(r) end end
      if b.terminated() then return None end
      let st = match tg.self_ty | let s: TNominal => s else return none_val() end
      let meth = match tg.meth | let m': Method => m' else return none_val() end
      let at = _embed_at = None
      let avs = match gen_args(tg, tg.args, given) | let a: Array[Val] => a else
        return None end
      _embed_at = at
      return new_object(st, meth, tg, avs)
    end
    if b.terminated() then return None end
    let st = match tg.self_ty | let s: TNominal => s else return none_val() end
    let meth = match tg.meth | let m': Method => m' else return none_val() end
    // (An embedded field's place is this object's, not its arguments'.)
    let at = _embed_at = None
    let avs = match gen_args(tg, tg.args) | let a: Array[Val] => a else
      return None end
    _embed_at = at
    new_object(st, meth, tg, avs)

  fun ref _receiver_effects(r: Node) =>
    """Run what a constructor's receiver expression does, for its effects."""
    try
      match r.id
      | Tk.seq() =>
        var i: USize = 0
        while (i + 1) < r.size() do
          gen(r(i)?)
          if b.terminated() then return end
          i = i + 1
        end
        if r.size() > 0 then _receiver_effects(r(r.size() - 1)?) end
      | Tk.call() | Tk.assign() => gen(r)
      | Tk.dot() =>
        // A field of a receiver: the receiver's effects.
        match typer.types.get_or_else(r(0)?, TError)
        | let _: TTypeRef => None
        | let _: TPackageRef => None
        else _receiver_effects(r(0)?)
        end
      end
    end

  fun ref alloc_object(st: TNominal): Operand =>
    """An actor or object made, its constructor not yet run."""
    let info = g.need_type(st)
    if st.ent.kind == Tk.k_actor() then
      b.call("ptr", g.rt("pony_create"), [ctx(); b.sym(info.desc()); c("i1", "0")])
    else
      let alloc = if g.has_final(info) then "pony_alloc_final" else "pony_alloc" end
      let p = b.call("ptr", g.rt(alloc), [ctx(); c("i64", info.size.string())])
      if not info.is_struct() then b.store(b.sym(info.desc()), p) end
      p
    end

  fun ref new_object(st: TNominal, meth: Method, tg: Target, avs: Array[Val])
    : Val
  =>
    if meth.is_intrinsic() and not st.ent.is_machine_word() then
      // Pointer.create() and the like.
      return Intrinsics(this).call(st, meth, tg, Val(c("ptr", "null"), st), avs)
    end
    let info = g.need_type(st)
    let args = Array[Operand]
    let pre = _prealloc = None
    match st.ent.kind
    | Tk.k_actor() =>
      let a = match pre
        | let pa: Operand => pa
        else alloc_object(st)
        end
      args.push(a)
      for av in avs.values() do args.push(av.v) end
      b.call("", g.need_send(st, meth, tg.meth_args), args)
      Val(a, tg.result)
    | Tk.k_primitive() =>
      if st.ent.is_machine_word() then
        let r = repr(st)
        let zero = c(r, if Layout.is_float(r) then FloatText.hex(0, r) else "0" end)
        if meth.is_intrinsic() then
          return Intrinsics(this).call(st, meth, tg, Val(zero, st), avs)
        end
        args.push(zero)
        for av in avs.values() do args.push(av.v) end
        let f = g.need_method(st, meth, tg.meth_args)
        return Val(call_fn(r, f, args, meth.partial()), st)
      end
      if st.ent.bare then return _bare_value(st) end
      args.push(b.sym(info.inst()))
      for av in avs.values() do args.push(av.v) end
      let f = g.need_method(st, meth, tg.meth_args)
      Val(call_fn("ptr", f, args, meth.partial()), tg.result)
    else
      // An object with a finaliser: the runtime keeps a note of it.
      let alloc = if g.has_final(info) then "pony_alloc_final"
        else "pony_alloc" end
      let p = match pre
        | let pa: Operand => pa   // made already (its descriptor set)
        else
          let p' = match _embed_at
            | let at: Operand =>
              // Made in place, as an embedded field.
              _embed_at = None
              at
            else b.call("ptr", g.rt(alloc), [ctx(); c("i64", info.size.string())])
            end
          if not info.is_struct() then b.store(b.sym(info.desc()), p') end
          p'
        end
      args.push(p)
      for av in avs.values() do args.push(av.v) end
      let f = g.need_method(st, meth, tg.meth_args)
      if meth.partial() and g.has_final(info) then
        // A constructor that raises leaves an object that never was: its
        // finaliser doesn't run.
        let fail = b.block("ctor.raised")
        b.call("ptr", f, args, fail)
        let here = b.bb
        b.bb = fail
        b.call("", g.rt("hoof_unfinal"), [p])
        b.br(err_target())
        b.bb = here
      else
        call_fn("ptr", f, args, meth.partial())
      end
      Val(p, tg.result)
    end

  fun ref _ffi(n: Node): (Val | None) =>
    let tg = try typer.targets(n)? else return none_val() end
    let avs = match gen_args(tg, tg.args) | let a: Array[Val] => a else
      return None end
    let rr = if Types.same(tg.result, typer.none_type()) then ""
      else repr(tg.result) end
    // param_types holds the declared parameters (tg.index of them), then
    // the types of any extra arguments of a variadic call.
    let decl = Array[String]
    var i: USize = 0
    for p in tg.param_types.values() do
      if tg.variadic and (i >= tg.index) then break end
      decl.push(repr(p))
      i = i + 1
    end
    let partial = try not n(4)?.is_none() else false end
    var callee = tg.name
    // LLVM's intrinsics, for hoof's own back end: the runtime's Pony.
    if tg.name.at("llvm.") then
      match g.prog.builtin_entity("_LlvmShim")
      | let le: Entity =>
        let mname: String val = tg.name.substring(5).clone()
          .>replace(".", "_")
        if Lookup.method(g.prog, le, mname) isnt None then
          callee = "hoof.llvm." + mname
        end
      end
    end
    // Structs by value: through a C wrapper that takes them by reference.
    var byv = tg.byval_result
    for bv in tg.byval.values() do if bv then byv = true end end
    if byv then
      let decl_ts = Array[Type]
      var k: USize = 0
      for p in tg.param_types.values() do
        if k >= tg.index then break end
        decl_ts.push(p)
        k = k + 1
      end
      callee = g.byval_wrapper(tg.name, decl_ts, tg.byval, tg.result,
        tg.byval_result, rr == "")
      let args = Array[Operand]
      var out: (Val | None) = None
      if tg.byval_result then
        match Types.lit(tg.result)
        | let st: TNominal =>
          let info = g.need_type(st)
          let o = b.call("ptr", "pony_alloc", [ctx(); c("i64", info.size.string())])
          out = Val(o, tg.result)
          args.push(o)
          decl.unshift("ptr")
        end
      end
      for a in avs.values() do args.push(a.v) end
      g.m.add_extern(Extern(callee, decl, if tg.byval_result then "" else rr end))
      let res = call_fn(if tg.byval_result then "" else rr end, callee, args, partial)
      match out | let ov: Val => return ov end
      return if rr == "" then none_val() else Val(res, tg.result) end
    end
    g.m.add_extern(Extern(callee, decl, rr, tg.variadic))
    let args = Array[Operand]
    for a in avs.values() do args.push(a.v) end
    let res = call_fn(rr, callee, args, partial)
    if rr == "" then none_val() else Val(res, tg.result) end

  fun ref _const_array(n: Node): (Val | None) =>
    """
    `recover val [1; 2; 3] end`: an array literal of machine-word
    literals alone, made val, is a constant (as ponyc), not made at run
    time.
    """
    try
      if n(0)?.id != Tk.c_val() then return None end
      let body = n(1)?
      let arr = if body.id == Tk.seq() then
          if body.size() != 1 then return None end
          body(0)?
        else body end
      if arr.id != Tk.array() then return None end
      let tg = typer.targets(arr)?
      let st = match tg.self_ty | let s': TNominal => s' else return None end
      let et = st.args(0)?
      let er = repr(et)
      let item = match er
        | "i1" => "i8" | "i8" => "i8" | "i16" => "i16" | "i32" => "i32"
        | "i64" => "i64"
        else return None
        end
      if tg.args.size() == 0 then return None end
      let data = Global(g.global_name("carr")).in_section(2)
      for e in tg.args.values() do
        match e.id
        | Tk.int() => data.add(item, _int(e).v.text)
        | Tk.k_true() => data.add(item, "1")
        | Tk.k_false() => data.add(item, "0")
        else return None
        end
      end
      let vt = TNominal(st.ent, st.args, Cap.cval())
      let info = g.need_type(vt)
      let obj = Global(g.global_name("carr")).in_section(2)
      obj.add("ptr", "@" + info.desc())
        .add("i64", tg.args.size().string()).add("i64", tg.args.size().string())
        .add("ptr", "@" + data.name)
      g.m.globals.push(data)
      g.m.globals.push(obj)
      Val(b.sym(obj.name), ty(n))
    else
      None
    end

  fun ref _array(n: Node): (Val | None) =>
    let tg = try typer.targets(n)? else return none_val() end
    let st = match tg.self_ty | let s: TNominal => s else return none_val() end
    let meth = match tg.meth | let m': Method => m' else return none_val() end
    let size_t = g.prog.builtin_type("USize")
    let arr = new_object(st, meth, tg,
      [Val(c("i64", tg.args.size().string()), size_t)])
    let push = try tg.sub(0)? else return arr end
    let pm = match push.meth | let m': Method => m' else return arr end
    for e in tg.args.values() do
      let v = match gen(e) | let v': Val => v' else return None end
      let pt = try push.param_types(0)? else v.t end
      call_values(n, push, pm, arr, [coerce(v, pt)])
    end
    Val(arr.v, ty(n))

  // ---- Assignment ----

  fun ref _assign(n: Node): (Val | None) =>
    let tg = try typer.targets(n)? else
        // `let _ = e`: e's value is dropped, after it is made.
        try
          if ((n(0)?.id == Tk.k_let()) or (n(0)?.id == Tk.k_var()))
            and (n(0)?(0)?.text == "_")
          then
            return gen(n(1)?)
          end
        end
        return none_val()
      end
    try
      match tg.kind
      | TargetKind.local_write() =>
        let l = match tg.local | let l': Local => l' else error end
        let v = match gen(n(1)?) | let v': Val => v' else return None end
        let lhs = n(0)?
        if (lhs.id == Tk.k_let()) or (lhs.id == Tk.k_var()) then
          store_local(l, v)
          return coerce(v, l.ty)
        end
        let old = load_local(l)
        store_local(l, v)
        return old
      | TargetKind.field_write() =>
        let lhs = n(0)?
        let recv = if lhs.id == Tk.dot() then
            match gen(lhs(0)?) | let v: Val => v else return None end
          else this_val() end
        match (tg.self_ty, tg.field)
        | (let st: TNominal, let f: Field) if f.kind == Tk.fembed() =>
          let info = g.need_type(st)
          let dest = b.ptradd(recv.v, c("i64", g.field_offset(info, f).string()))
          _embed(dest, n(1)?, tg.result)
          return Val(dest, tg.result)
        end
        let v = match gen(n(1)?) | let v': Val => v' else return None end
        match (tg.self_ty, tg.field)
        | (let st: TNominal, let f: Field) =>
          let info = g.need_type(st)
          let off = g.field_offset(info, f)
          let old = b.load(repr(tg.result), recv.v, off)
          b.store(coerce(v, tg.result).v, recv.v, off)
          return Val(old, tg.result)
        end
      | TargetKind.call() =>
        // a(i) = v, which the typer turned into a.update(i, v): the
        // indices and the value, then the receiver, then defaults.
        let given = match _gen_given(n(0)?, tg) | let gm: MapIs[Node, Val] => gm else return None end
        for a in tg.args.values() do
          if a is n(1)? then
            match gen(a) | let v: Val => given(a) = v else return None end
          end
        end
        let recv = match gen(n(0)?(0)?) | let v: Val => v else return None end
        let meth = match tg.meth | let m': Method => m' else return none_val() end
        let avs = match gen_args(tg, tg.args, given) | let a: Array[Val] => a else return None end
        return call_values(n, tg, meth, recv, avs)
      | TargetKind.tuple_write() =>
        // The targets' receivers first, once; then the value; the result
        // is the targets' old values.
        _dst_recvs.clear()
        _dst_receivers(n(0)?)
        let v = match gen(n(1)?) | let v': Val => v' else return None end
        return _dstores(n(0)?, v)
      | TargetKind.dontcare() => return gen(n(1)?)
      end
    end
    g.err(n, "hoof can't lower this assignment")
    none_val()


  fun ref _as_tuple(v': Val, arity: USize): Val =>
    """A union of tuples, unboxed as the tuple of its elements' unions."""
    match tuple_of(v'.t) | let _: TTuple => return v' end
    match typer.tuple_view(v'.t, arity)
    | let tv: TTuple => coerce(v', tv)
    else v'
    end

  fun ref _embed(dest: Operand, rhs: Node, t: Type) =>
    """An embedded field set: its constructor makes it in place."""
    var r = rhs
    try while (r.id == Tk.seq()) and (r.size() == 1) do r = r(0)? end end
    match try typer.targets(r)? end
    | let tg: Target if tg.kind == TargetKind.ctor() =>
      _embed_at = dest
      gen(r)
      _embed_at = None
    else
      match gen(rhs) | let v: Val => _embed_copy(dest, v, t) end
    end

  fun ref _embed_copy(dest: Operand, v: Val, t: Type) =>
    """An object made elsewhere, copied into an embedded field."""
    match Types.lit(t)
    | let en: TNominal =>
      let size = g.need_type(en).size
      if size > 64 then
        // A loop of words, then the bytes left.
        let words = size / 8
        let slot = b.slot("i64")
        b.store(c("i64", "0"), slot)
        let loop = b.block("embed.copy")
        let body = b.block("embed.word")
        let done = b.block("embed.copied")
        b.br(loop)
        b.position(loop)
        let iv = b.load("i64", slot)
        b.cbr(b.cmp("icmp", "ult", iv, c("i64", words.string())), body, done)
        b.position(body)
        let off = b.bin("mul", "i64", iv, c("i64", "8"))
        b.store(b.load("i64", b.ptradd(v.v, off)), b.ptradd(dest, off))
        b.store(b.bin("add", "i64", iv, c("i64", "1")), slot)
        b.br(loop)
        b.position(done)
      end
      var i: USize = if size > 64 then (size / 8) * 8 else 0 end
      while (i + 8) <= size do
        b.store(b.load("i64", v.v, i), dest, i)
        i = i + 8
      end
      while i < size do
        b.store(b.load("i8", v.v, i), dest, i)
        i = i + 1
      end
    end

  fun ref _dst_receivers(lhs: Node) =>
    """A destructuring assignment's field targets' receivers, made first."""
    for el in lhs.children.values() do
      try
        var inner = el
        while (inner.id == Tk.seq()) and (inner.size() == 1) do inner = inner(0)? end
        if inner.id == Tk.tuple() then _dst_receivers(inner); continue end
        if inner.id == Tk.dot() then
          match try typer.targets(inner)? end
          | let ftg: Target if ftg.kind == TargetKind.field_write() =>
            match gen(inner(0)?) | let o: Val => _dst_recvs(inner) = o end
          end
        end
      end
    end

  fun ref _dstores(lhs: Node, v': Val): Val =>
    """
    Store a tuple's elements into a destructuring assignment's targets,
    in order; the targets' old values, as a tuple.
    """
    let v = _as_tuple(v', lhs.size())
    let olds = Array[Val]
    var i: USize = 0
    for el in lhs.children.values() do
      try
        let et = match tuple_of(v.t)
          | let tt: TTuple => tt.elems(i)?
          else TError
          end
        olds.push(_dstore(el, Val(b.ins("extract", repr(et), [v.v], i.string()), et))?)
      else
        olds.push(none_val())
      end
      i = i + 1
    end
    let ts = Array[Type]
    for o in olds.values() do ts.push(o.t) end
    let tt = TTuple(ts)
    let tr = repr(tt)
    var acc = c(tr, "undef")
    var k: USize = 0
    for o in olds.values() do
      acc = b.ins("insert", tr, [acc; o.v], k.string())
      k = k + 1
    end
    Val(acc, tt)

  fun ref _dstore(t: Node, ev: Val): Val ? =>
    var inner = t
    while (inner.id == Tk.seq()) and (inner.size() == 1) do inner = inner(0)? end
    if inner.id == Tk.tuple() then
      return _dstores(inner, ev)
    end
    match try typer.locals(inner)? end
    | let l: Local =>
      if (inner.id == Tk.k_let()) or (inner.id == Tk.k_var()) then
        store_local(l, ev)
        return coerce(ev, l.ty)
      end
      let old = load_local(l)
      store_local(l, ev)
      return old
    else
      match try typer.targets(inner)? end
      | let ftg: Target if ftg.kind == TargetKind.field_write() =>
        match (ftg.self_ty, ftg.field)
        | (let st: TNominal, let f: Field) =>
          let obj = if inner.id == Tk.dot() then
              try _dst_recvs(inner)?.v else
                match gen(inner(0)?) | let o: Val => o.v else error end
              end
            else this_val().v end
          let off = g.field_offset(g.need_type(st), f)
          if f.kind == Tk.fembed() then
            // An object made already: its contents moved into place.
            let dest = b.ptradd(obj, c("i64", off.string()))
            _embed_copy(dest, ev, ftg.result)
            return Val(dest, ftg.result)
          end
          let old = b.load(repr(ftg.result), obj, off)
          b.store(coerce(ev, ftg.result).v, obj, off)
          return Val(old, ftg.result)
        end
      end
    end
    ev

  // ---- Operators ----

  fun ref _binop(n: Node): (Val | None) =>
    // An operator the typer made a call of.
    try return gen(typer.desugared(n)?) end
    let tg = try typer.targets(n)? else
        g.err(n, "hoof can't lower this operator")
        return none_val()
      end
    try
      match tg.kind
      | TargetKind.andop() | TargetKind.orop() =>
        let slot = b.slot("i1")
        // (Either side may be a Bool seen as something else, boxed.)
        let l = match gen(n(0)?) | let v: Val => coerce(v, typer.bool_type())
          else return None end
        b.store(l.v, slot)
        let rhs_b = b.block("sc.rhs")
        let done = b.block("sc.done")
        if tg.kind == TargetKind.andop() then b.cbr(l.v, rhs_b, done)
        else b.cbr(l.v, done, rhs_b) end
        b.bb = rhs_b
        match gen(n(1)?)
        | let r: Val => b.store(coerce(r, typer.bool_type()).v, slot)
        end
        b.position(done)
        return Val(b.load("i1", slot), typer.bool_type())
      | TargetKind.isop() | TargetKind.isntop() =>
        let l = match gen(n(0)?) | let v: Val => v else return None end
        let r = match gen(n(1)?) | let v: Val => v else return None end
        var lv = l
        var rv = r
        if repr(l.t) != repr(r.t) then
          lv = coerce(l, TError)
          rv = coerce(r, TError)
        end
        // As ponyc's: numbers and tuples by value, boxed or not; values
        // of two different concrete types are never the same.
        // A bare function on either side: its address, never a box (and
        // $is.box mustn't read a descriptor from it).
        var x = if _disjoint(l.t, r.t) then b.c("i1", "0")
          elseif _bare(l.t) or _bare(r.t) then b.cmp("icmp", "eq", lv.v, rv.v)
          else g.identical(b, lv.v, rv.v, if repr(l.t) != repr(r.t) then TError else lv.t end) end
        if tg.kind == TargetKind.isntop() then x = b.bin("xor", "i1", x, b.c("i1", "1")) end
        return Val(x, typer.bool_type())
      | TargetKind.call() =>
        let l = match gen(n(0)?) | let v: Val => v else return None end
        return call_target(n, tg, l, tg.args)
      end
    end
    none_val()

  fun ref _disjoint(a: Type, b': Type): Bool =>
    """Static types no one value can have both of (I64 and U64...)."""
    match (Types.lit(typer.default_lit(a)), Types.lit(typer.default_lit(b')))
    | (let x: TNominal, let y: TNominal) =>
      // A bare function and a pointer are never the same value.
      if (x.ent.bare and g.is_pointer_type(y)) or (y.ent.bare and g.is_pointer_type(x)) then
        return true
      end
      // An object has one concrete type: two different ones never meet.
      if not (x.ent.is_concrete() and y.ent.is_concrete()) then return false end
      if x.ent isnt y.ent then return true end
      if x.args.size() != y.args.size() then return true end
      not Subtype.is_sub(g.prog, x, y, false) and not Subtype.is_sub(g.prog, y, x, false)
    | (let x: TTuple, let y: TTuple) =>
      if x.elems.size() != y.elems.size() then return true end
      var i: USize = 0
      while i < x.elems.size() do
        try if _disjoint(x.elems(i)?, y.elems(i)?) then return true end end
        i = i + 1
      end
      false
    | (let _: TTuple, let y: TNominal) => y.ent.is_concrete()
    | (let x: TNominal, let _: TTuple) => x.ent.is_concrete()
    else false
    end

  fun ref _unary(n: Node): (Val | None) =>
    let tg = try typer.targets(n)? else return none_val() end
    let v = match try gen(n(0)?) end | let v': Val => v' else return None end
    call_target(n, tg, v, Array[Node])

  fun ref _addressof(n: Node): (Val | None) =>
    """Where a local (its slot, which then stays in memory) or field is."""
    try
      let mt = typer.targets(n)?
      if mt.kind == TargetKind.method_address() then
        match (mt.self_ty, mt.meth)
        | (let st: TNominal, let m: Method) if st.ent.is_concrete() =>
          return Val(b.sym(g.need_method(st, m, Array[Type])), ty(n))
        end
        g.err(n, "hoof can only take the address of a concrete type's method")
        return none_val()
      end
    end
    try
      let x = n(0)?
      let tg = typer.targets(x)?
      match tg.kind
      | TargetKind.local_read() =>
        let l = match tg.local | let l': Local => l' else error end
        return Val(_locals(l)?, ty(n))
      | TargetKind.field_read() =>
        let recv = if x.id == Tk.dot() then
            match gen(x(0)?) | let v: Val => v else return None end
          else this_val() end
        match (tg.self_ty, tg.field)
        | (let st: TNominal, let f: Field) =>
          let off = g.field_offset(g.need_type(st), f)
          return Val(b.ptradd(recv.v, c("i64", off.string())), ty(n))
        end
      end
    end
    g.err(n, "hoof can only take the address of a local or a field")
    none_val()

  fun ref _digestof(n: Node): (Val | None) =>
    let v = match try gen(n(0)?) end | let v': Val => v' else return None end
    Val(g.digest_of(b, v.v, v.t), ty(n))

  fun ref _tuple(n: Node): (Val | None) =>
    let t = ty(n)
    let r = repr(t)
    var acc = c(r, "undef")
    var i: USize = 0
    let elems = match Types.lit(t) | let tt: TTuple => tt.elems
      else Array[Type] end
    for e in n.children.values() do
      let v = match gen(e) | let v': Val => v' else return None end
      let et = try elems(i)? else v.t end
      acc = b.ins("insert", r, [acc; coerce(v, et).v], i.string())
      i = i + 1
    end
    Val(acc, t)

  // ---- Control flow ----

  fun ref _slot(t: Type, used: Bool = true): (Operand | None) =>
    if not used then return None end
    match t
    | let _: TJump => None
    else b.slot(repr(t))
    end

  fun ref _store_slot(slot: (Operand | None), v: (Val | None), t: Type) =>
    match (slot, v)
    | (let s: Operand, let x: Val) => b.store(coerce(x, t).v, s)
    end

  fun ref _result(slot: (Operand | None), t: Type): (Val | None) =>
    """The value at the end of a compound expression."""
    match t
    | let _: TJump =>
      b.unreachable()
      return None
    end
    match slot
    | let s: Operand => Val(b.load(repr(t), s), t)
    else none_val()
    end

  fun ref _cond(n: Node): Operand =>
    match gen(n)
    | let v: Val => coerce(v, typer.bool_type()).v
    else c("i1", "undef")
    end

  fun ref _if(n: Node): (Val | None) =>
    let t = ty(n)
    let used = _used()
    let slot = _slot(t, used)
    let then_b = b.block("then")
    let else_b = b.block("else")
    let done = b.block("endif")
    try
      b.cbr(_cond(n(0)?), then_b, else_b)
      b.bb = then_b
      _store_slot(slot, _gen_as(n(1)?, used), t)
      if not b.terminated() then b.br(done) end
      b.bb = else_b
      let ev: (Val | None) = if n(2)?.is_none() then none_val() else _gen_as(n(2)?, used) end
      _store_slot(slot, ev, t)
      if not b.terminated() then b.br(done) end
    end
    b.bb = done
    _result(slot, t)

  fun ref _static_if(n: Node): (Val | None) =>
    let choice = try typer.choices(n)? else false end
    let k: USize = if n.id == Tk.k_ifdef() then 0 else 1 end
    try
      if choice then gen(n(1 + k)?)
      elseif n(2 + k)?.is_none() then none_val()
      else gen(n(2 + k)?) end
    else
      none_val()
    end

  fun ref _while(n: Node): (Val | None) =>
    let t = ty(n)
    let used = _used()
    let slot = _slot(t, used)
    let cond_b = b.block("while.cond")
    let body_b = b.block("while.body")
    let else_b = b.block("while.else")
    let done = b.block("while.end")
    try
      // The first test, and one after a continue, decides between the
      // body and the else clause; one after the body, between the body
      // and the end (ponyc's gen_while).
      // A break or continue in the condition is this loop's.
      _loops.push(Loop(cond_b, done, slot, t, else_b))
      b.br(cond_b)
      b.bb = cond_b
      b.cbr(_cond(n(0)?), body_b, else_b)
      b.bb = body_b
      if _safe_loops.contains(n) then _poll() end
      _store_slot(slot, _gen_as(n(1)?, used), t)
      if not b.terminated() then b.cbr(_cond(n(0)?), body_b, done) end
      try _loops.pop()? end
      b.bb = else_b
      let ev: (Val | None) = if n(2)?.is_none() then none_val() else _gen_as(n(2)?, used) end
      _store_slot(slot, ev, t)
      if not b.terminated() then b.br(done) end
    end
    b.bb = done
    _result(slot, t)

  fun ref _repeat(n: Node): (Val | None) =>
    let t = ty(n)
    let used = _used()
    let slot = _slot(t, used)
    let body_b = b.block("repeat.body")
    let cond_b = b.block("repeat.cond")
    let else_b = b.block("repeat.else")
    let done = b.block("repeat.end")
    try
      // After the body the condition decides between the end and the
      // body; after a continue, between the else clause and the body
      // (ponyc's gen_repeat).
      b.position(body_b)
      _loops.push(Loop(cond_b, done, slot, t, else_b))
      if _safe_loops.contains(n) then _poll() end
      _store_slot(slot, _gen_as(n(0)?, used), t)
      if not b.terminated() then b.cbr(_cond(n(1)?), done, body_b) end
      b.bb = cond_b
      b.cbr(_cond(n(1)?), else_b, body_b)
      try _loops.pop()? end
      b.bb = else_b
      let ev: (Val | None) = if n(2)?.is_none() then none_val() else _gen_as(n(2)?, used) end
      _store_slot(slot, ev, t)
      if not b.terminated() then b.br(done) end
    end
    b.bb = done
    _result(slot, t)

  fun ref _for(n: Node): (Val | None) =>
    let t = ty(n)
    let used = _used()
    let slot = _slot(t, used)
    let info = try typer.targets(n)? else return none_val() end
    let hn = try info.sub(0)? else return none_val() end
    let nx = try info.sub(1)? else return none_val() end
    let hm = match hn.meth | let m': Method => m' else return none_val() end
    let nm = match nx.meth | let m': Method => m' else return none_val() end
    let it = match try gen(n(1)?) end | let v: Val => v else return None end
    let it_slot = b.slot(repr(it.t))
    b.store(it.v, it_slot)
    // As ponyc's sugar, `while i.has_next() do let x = try i.next()?
    // else continue end; body else ... end`: the first has_next(), and
    // one after a continue, decides between the body and the else clause;
    // one after the body, between the body and the end.
    let init_b = b.block("for.init")
    let body_b = b.block("for.body")
    let else_b = b.block("for.else")
    let done = b.block("for.end")
    b.br(init_b)
    b.bb = init_b
    let itv0 = Val(b.load(repr(it.t), it_slot), it.t)
    let more0 = call_values(n, hn, hm, itv0, Array[Val])
    b.cbr(coerce(more0, typer.bool_type()).v, body_b, else_b)
    b.bb = body_b
    _extra_roots.push((it_slot, it.t))
    if _safe_loops.contains(n) then _poll() end
    let itv2 = Val(b.load(repr(it.t), it_slot), it.t)
    _unwind.push(init_b)
    let x = call_values(n, nx, nm, itv2, Array[Val])
    try _unwind.pop()? end
    try _bind(n(0)?, x) end
    _loops.push(Loop(init_b, done, slot, t, else_b))
    try _store_slot(slot, _gen_as(n(2)?, used), t) end
    try _loops.pop()? end
    try _extra_roots.pop()? end
    if not b.terminated() then
      let itv = Val(b.load(repr(it.t), it_slot), it.t)
      let more = call_values(n, hn, hm, itv, Array[Val])
      b.cbr(coerce(more, typer.bool_type()).v, body_b, done)
    end
    b.bb = else_b
    try
      let ev: (Val | None) = if n(3)?.is_none() then none_val() else _gen_as(n(3)?, used) end
      _store_slot(slot, ev, t)
    end
    if not b.terminated() then b.br(done) end
    b.bb = done
    _result(slot, t)

  fun ref tuple_of(t: Type): (TTuple | None) =>
    """The tuple type a value has, seen through viewpoints (`this->(A, B)`)."""
    match Types.lit(t)
    | let tt: TTuple => tt
    | let a: TArrow => tuple_of(a.right)
    else None
    end

  fun ref _bind(ids: Node, v: Val) =>
    match ids.id
    | Tk.id() =>
      match try typer.locals(ids)? end
      | let l: Local => store_local(l, v)
      end
    | Tk.idseq() =>
      var i: USize = 0
      let tv = _as_tuple(v, ids.size())
      let elems = match tuple_of(tv.t) | let tt: TTuple => tt.elems
        else Array[Type] end
      for ch in ids.children.values() do
        let et = try elems(i)? else TError end
        _bind(ch, Val(b.ins("extract", repr(et), [tv.v], i.string()), et))
        i = i + 1
      end
    end

  fun ref _break(n: Node): (Val | None) =>
    try
      let lp = _loops(_loops.size() - 1)?
      if not n(0)?.is_none() then _store_slot(lp.slot, gen(n(0)?), lp.ty) end
      if b.terminated() then return None end
      _run_cleanups(_loops.size())
      if not b.terminated() then
        // With no value, the else clause gives the loop's value.
        match (n(0)?.is_none(), lp.els)
        | (true, let eb: Block) => b.br(eb)
        else b.br(lp.brk)
        end
      end
    end
    None

  fun ref _continue(): (Val | None) =>
    try
      let lp = _loops(_loops.size() - 1)?
      _run_cleanups(_loops.size())
      if not b.terminated() then b.br(lp.cont) end
    end
    None

  fun ref _run_cleanups(depth: USize) =>
    """
    Run, innermost first, the `then` clauses of the trys opened inside
    the loop at depth (all of them for 0), as a jump leaves them.
    """
    let saved = _cleanups.clone()
    try
      while _cleanups.size() > 0 do
        (let cn, let d, let u) = _cleanups(_cleanups.size() - 1)?
        if (depth > 0) and (d < depth) then break end
        _cleanups.pop()?
        if b.terminated() then break end
        // Its errors go where errors from its try would.
        // Its errors go where errors from its try would, and its breaks
        // and continues to the loops around its try.
        let inner = Array[Block]
        while _unwind.size() > u do inner.unshift(_unwind.pop()?) end
        let inner_loops = Array[Loop]
        while _loops.size() > d do inner_loops.unshift(_loops.pop()?) end
        gen(cn)
        for ib in inner.values() do _unwind.push(ib) end
        for il in inner_loops.values() do _loops.push(il) end
      end
    end
    _cleanups.clear()
    for s in saved.values() do _cleanups.push(s) end

  fun ref _ret(n: Node): (Val | None) =>
    try
      let v: (Val | None) = if n(0)?.is_none() then none_val() else gen(n(0)?) end
      match v
      | let x: Val =>
        if b.terminated() then return None end
        if _cleanups.size() > 0 then
          // The value is worked out before the then clauses run.
          let keep = b.slot(repr(x.t))
          b.store(x.v, keep)
          _run_cleanups(0)
          if not b.terminated() then _return(Val(b.load(repr(x.t), keep), x.t)) end
        else
          _return(x)
        end
      end
    end
    None

  fun ref _try(n: Node): (Val | None) =>
    let t = ty(n)
    let used = _used()
    let slot = _slot(t, used)
    let else_b = b.block("try.else")
    let done = b.block("try.end")
    try
      let has_then = not n(2)?.is_none()
      let outer_unwind = _unwind.size()
      _unwind.push(else_b)
      if has_then then _cleanups.push((n(2)?, _loops.size(), outer_unwind)) end
      let bv = _gen_as(n(0)?, used)
      if has_then then try _cleanups.pop()? end end
      try _unwind.pop()? end
      _store_slot(slot, bv, t)
      // `then` runs after the body and after the else clause, and as a
      // break, continue, return or error leaves either.
      if has_then and not b.terminated() then gen(n(2)?) end
      if not b.terminated() then b.br(done) end
      b.bb = else_b
      let raise_b = b.block("try.then.raise")
      if has_then then
        _unwind.push(raise_b)
        _cleanups.push((n(2)?, _loops.size(), outer_unwind))
      end
      let ev: (Val | None) = if n(1)?.is_none() then none_val() else _gen_as(n(1)?, used) end
      if has_then then
        try _cleanups.pop()? end
        try _unwind.pop()? end
      end
      _store_slot(slot, ev, t)
      if has_then and not b.terminated() then gen(n(2)?) end
      if not b.terminated() then b.br(done) end
      if has_then then
        b.bb = raise_b
        gen(n(2)?)
        if not b.terminated() then b.br(err_target()) end
      else
        b.bb = raise_b
        b.unreachable()
      end
    end
    b.bb = done
    _result(slot, t)

  fun ref _as(n: Node): (Val | None) =>
    let v = match try gen(n(0)?) end | let v': Val => v' else return None end
    let t = ty(n)
    match try typer.as_tuples(n)? end
    | (let full: TTuple, let skip: Array[Bool]) =>
      // `as (_, T)`: test for the whole tuple, keep the other elements.
      match Types.lit(v.t)
      | let vt: TTuple =>
        let kept = Array[Val]
        var i: USize = 0
        for e in vt.elems.values() do
          if not (try skip(i)? else false end) then
            kept.push(coerce(Val(b.ins("extract", repr(e), [v.v], i.string()), e),
              try full.elems(i)? else e end))
          end
          i = i + 1
        end
        if kept.size() == 1 then return try kept(0)? else None end end
        var acc = c(repr(t), "undef")
        var j: USize = 0
        for k in kept.values() do
          acc = b.ins("insert", repr(t), [acc; k.v], j.string())
          j = j + 1
        end
        return Val(acc, t)
      end
      let yes = b.block("as.ok")
      b.cbr(b.call("i1", g.tuple_test(full, skip), [v.v]), yes, err_target())
      b.bb = yes
      return unbox_tuple(v.v, full, skip)
    end
    if Subtype.is_sub(g.prog, v.t, t, false) then return coerce(v, t) end
    if g.is_word(v.t) then
      // A machine word that isn't the type: always an error.
      b.br(err_target())
      return None
    end
    let yes = b.block("as.ok")
    b.cbr(test_type(v, t), yes, err_target())
    b.bb = yes
    coerce(Val(v.v, TError), t)

  fun ref test_type(v: Val, t: Type): Operand =>
    """An i1: does the object `v` have a type that is a subtype of `t`?"""
    if g.is_word(v.t) then
      return c("i1", if Subtype.is_sub(g.prog, v.t, t, false) then "1" else "0" end)
    end
    match Types.lit(t)
    | let tt: TTuple => return b.call("i1", g.tuple_test(tt, Array[Bool]), [v.v])
    end
    let d = b.load("ptr", v.v)
    b.call("i1", g.type_test(t), [d])

  fun ref _match(n: Node): (Val | None) =>
    let t = ty(n)
    let used = _used()
    let slot = _slot(t, used)
    let done = b.block("match.end")
    let sv = match try gen(n(0)?) end | let v: Val => v else return None end
    try
      let cs = n(1)?.children
      // Cases without a body fall through to the next body.
      let bodies = Array[Block]
      for _ in cs.values() do bodies.push(b.block("case.body")) end
      var i: USize = 0
      while i < cs.size() do
        let cn = cs(i)?
        let info = typer.cases(cn)?
        let next = b.block("case.next")
        var bi = i
        while (bi < cs.size()) and cs(bi)?(2)?.is_none() do bi = bi + 1 end
        _pattern(info, sv, next)
        if not cn(1)?.is_none() then
          let pass = b.block("case.guard")
          b.cbr(_cond(cn(1)?), pass, next)
          b.bb = pass
        end
        if bi < cs.size() then
          b.position(bodies(bi)?)
          if bi == i then
            _store_slot(slot, _gen_as(cs(bi)?(2)?, used), t)
            if not b.terminated() then b.br(done) end
          end
        else
          b.br(next)
        end
        b.bb = next
        i = i + 1
      end
      // The else clause.
      if n(2)?.is_none() and typer.exhaustive.contains(n) then
        b.unreachable()
      else
        let ev: (Val | None) = if n(2)?.is_none() then none_val()
          else _gen_as(n(2)?, used) end
        _store_slot(slot, ev, t)
        if not b.terminated() then b.br(done) end
      end
    end
    b.bb = done
    _result(slot, t)

  fun _only_tag(t: Type): Bool =>
    match Types.lit(t)
    | let n: TNominal =>
      // (A boxed tuple's unknown element is typed as Any, tag: not this.)
      if n.ent.pkg.is_builtin and (n.ent.name == "Any") then return false end
      Cap.seen(n.cap, n.eph) == Cap.ctag()
    | let p: TParam => Cap.seen(p.cap, p.eph) == Cap.ctag()
    | let u: TUnion =>
      for m in u.types.values() do if not _only_tag(m) then return false end end
      u.types.size() > 0
    | let a: TArrow => _only_tag(a.right)
    else false
    end

  fun _takes_tag(t: Type): Bool =>
    match Types.lit(t)
    | let n: TNominal => Cap.seen(n.cap, n.eph) == Cap.ctag()
    | let p: TParam => Cap.seen(p.cap, p.eph) == Cap.ctag()
    | let u: TUnion =>
      for m in u.types.values() do if _takes_tag(m) then return true end end
      false
    | let i: TIsect =>
      for m in i.types.values() do if not _takes_tag(m) then return false end end
      true
    | let a: TArrow => _takes_tag(a.right)
    else true
    end

  fun ref _staged(info: CaseInfo, bt: TTuple): Bool =>
    """
    A boxed tuple pattern to match element by element: one with a value
    before its last element, whose elements are all read plainly.
    """
    if bt.elems.size() != info.subs.size() then return false end
    var i: USize = 0
    for sub in info.subs.values() do
      if (i + 1) < info.subs.size() then
        if sub.is_tuple or (sub.value isnt None) then return true end
      end
      i = i + 1
    end
    false

  fun ref _pattern(info: CaseInfo, sv: Val, fail: Block) =>
    """Branch to `fail` unless the subject matches; bind captures."""
    if info.is_tuple then
      match Types.lit(sv.t)
      | let tt: TTuple if tt.elems.size() != info.subs.size() =>
        b.br(fail)   // another number of elements: never matches
      | let tt: TTuple =>
        var i: USize = 0
        // (A tuple element's type can be a join that lost which member
        // it came from: the tag rule below is for whole subjects.)
        for sub in info.subs.values() do
          let et = try tt.elems(i)? else TError end
          _pattern(sub, Val(b.ins("extract", repr(et), [sv.v], i.string()), et),
            fail)
          i = i + 1
        end
      else
        match info.boxed
        | let bt: TTuple if (match Types.lit(sv.t)
          | let wn: TNominal => wn.ent.is_machine_word() else false end) =>
          b.br(fail)   // a number: never a tuple
        | let bt: TTuple =>
          // A union holding boxed tuples: test, unbox, then match that.
          _tuple_pat = _tuple_pat + 1
          if _staged(info, bt) then
            // As ponyc: element by element, each one's type and then its
            // value, so an earlier value is compared before a later
            // element's type fails.
            let n = bt.elems.size()
            var k: USize = 0
            for sub in info.subs.values() do
              // The elements to come are anything, for now.
              let upto = Array[Type](n)
              let later = Array[Bool](n)
              var j: USize = 0
              while j < n do
                upto.push(if j > k then g.prog.builtin_type("Any", Cap.ctag())
                  else try bt.elems(j)? else TError end end)
                later.push(j > k)
                j = j + 1
              end
              let ut = TTuple(upto)
              let pass = b.block("case.tuple")
              b.cbr(b.call("i1", g.tuple_test(bt, later, later), [sv.v]),
                pass, fail)
              b.bb = pass
              let et = try upto(k)? else TError end
              let plain = match Types.lit(et)
                | let _: TTuple => false
                else not ((repr(et) == "ptr") and g.may_box(et))
                end
              let ev = if plain then
                  let only = Array[Bool](n)
                  var j2: USize = 0
                  while j2 < n do only.push(j2 != k); j2 = j2 + 1 end
                  unbox_tuple(sv.v, bt, only)
                else
                  let whole = _unbox_any(sv.v, ut)
                  Val(b.ins("extract", repr(et), [whole.v], k.string()), et)
                end
              _pattern(sub, ev, fail)
              k = k + 1
            end
          else
            let pass = b.block("case.tuple")
            b.cbr(b.call("i1", g.tuple_test(bt, Array[Bool]), [sv.v]), pass, fail)
            b.bb = pass
            _pattern(info, _unbox_any(sv.v, bt), fail)
          end
          _tuple_pat = _tuple_pat - 1
        else
          b.br(fail)
        end
      end
      return
    end
    var subject = sv
    // A value compared with eq: the subject must be what eq takes.
    let test_t: (Type | None) = match (info.value, info.eq)
      | (let _: Node, let e: Target) => try e.param_types(0)? else info.test_type end
      else info.test_type
      end
    match test_t
    | let tt: Type if (match Types.lit(sv.t) | let _: TTuple => true else false end)
      and not Subtype.is_sub(g.prog, sv.t, tt, false) =>
      // An inline tuple's type is known: it is the pattern's or never.
      b.br(fail)
      b.bb = b.block("case.dead")
      return
    | let tt: Type if (_tuple_pat == 0) and _only_tag(sv.t) and not _takes_tag(tt) =>
      // Nothing can be read through a tag: a capture that would read
      // never matches it.
      b.br(fail)
      b.bb = b.block("case.dead")
      return
    | let tt: Type =>
      if not Subtype.is_sub(g.prog, sv.t, tt, false) then
        let pass = b.block("case.type")
        b.cbr(test_type(sv, tt), pass, fail)
        b.bb = pass
        subject = coerce(Val(sv.v, TError), tt)
      else
        subject = coerce(sv, tt)
      end
    end
    match info.value
    | let vn: Node =>
      let pv = match gen(vn) | let v: Val => v else return end
      let eq = match info.eq
        | let e: Target =>
          match e.meth
          | let meth: Method =>
            let arg = coerce(subject, try e.param_types(0)? else subject.t end)
            coerce(call_values(vn, e, meth, pv, [arg]), typer.bool_type()).v
          else c("i1", "0")
          end
        else
          // A primitive without eq: compare identity.
          b.cmp("icmp", "eq", coerce(subject, TError).v, pv.v)
        end
      let pass = b.block("case.value")
      b.cbr(eq, pass, fail)
      b.bb = pass
    end
    match info.capture
    | let l: Local => store_local(l, subject)
    end

primitive DynSig
  """
  A dynamic call's slot is its method's name and arity, and which of its
  result and parameters are machine words of which type there (`_` for
  boxed): `size/0|USize:` and `apply/1|U8:USize`.  A number then goes
  through a vtable as itself, not boxed (an allocation each way).
  """
  fun word(t: Type): String =>
    match Types.lit(t)
    | let n: TNominal if n.ent.is_machine_word() and n.ent.pkg.is_builtin => n.ent.name
    else "_"
    end

  fun apply(rk: String, pks: Array[String] box): String =>
    var all = rk == "_"
    for k in pks.values() do if k != "_" then all = false end end
    if all then return "" end
    "|" + rk + ":" + ",".join(pks.values())

  fun parse(name: String): (String, Array[String]) =>
    """The signature in a selector's or an entry's name, if any."""
    let pks = Array[String]
    try
      let bar = name.rfind("|")?
      let colon = name.find(":", bar)?
      let rk: String val = name.substring(bar + 1, colon)
      let rest: String val = name.substring(colon + 1)
      if rest.size() > 0 then
        for k in rest.split(",").values() do pks.push(k) end
      end
      return (rk, pks)
    end
    ("_", pks)
