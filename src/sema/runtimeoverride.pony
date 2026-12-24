use "collections"
use "../syntax"

class RuntimeOverride
  """
  The runtime_override_defaults method of the Main actor runs before the
  runtime starts, so it can only call functions on primitives: there, and
  in the methods of primitives it calls (Shanks's calls-non-primitive).
  Every member of a union receiver counts, and each specialisation.
  """
  let _prog: Program
  let _seen: Set[String] = Set[String]

  new create(prog: Program) => _prog = prog

  fun ref apply(main: Entity, m: Method) =>
    if _calls_non_primitive(TNominal(main, Array[Type], Cap.cref()), m,
      Array[Type])
    then
      _prog.err(m.node, "the runtime_override_defaults method of the Main "
        + "actor can only call functions on primitives")
    end

  fun ref _calls_non_primitive(self_ty: TNominal, m: Method,
    targs: Array[Type]): Bool
  =>
    let key: String val = self_ty.ent.name + "." + m.name + "#" + m.spec_index.string()
    if _seen.contains(key) then return false end
    _seen.set(key)
    if (not m.has_body()) or m.is_intrinsic() then return false end
    let before = _prog.errors.size()
    let t = Typer(_prog, Inst(self_ty, m, targs))
    t.run()
    _prog.errors.truncate(before)
    for tg in t.targets.values() do
      if (tg.kind != TargetKind.call()) and (tg.kind != TargetKind.ctor()) then
        continue
      end
      let name = match tg.meth | let mm: Method => mm.name else continue end
      let recvs = Array[TNominal]
      match tg.self_ty
      | let s: TNominal => recvs.push(s)
      else _nominals(tg.recv, recvs)
      end
      if recvs.size() == 0 then continue end
      if recvs.size() == 1 then
        // One receiver: the method (or specialisation) the typer chose.
        try
          let r = recvs(0)?
          if r.ent.kind != Tk.k_primitive() then return true end
          match tg.meth
          | let mm: Method =>
            if _calls_non_primitive(r, mm, tg.meth_args) then return true end
          end
        end
        continue
      end
      for r in recvs.values() do
        if r.ent.kind != Tk.k_primitive() then return true end
        match Lookup.method(_prog, r.ent, name)
        | let callee: Method =>
          if _calls_non_primitive(r, callee, tg.meth_args) then return true end
          for sp in callee.specs.values() do
            if _calls_non_primitive(r, sp, tg.meth_args) then return true end
          end
        end
      end
    end
    false

  fun _nominals(t: Type, out: Array[TNominal]) =>
    match Types.lit(t)
    | let n: TNominal => out.push(n)
    | let u: TUnion => for m in u.types.values() do _nominals(m, out) end
    | let a: TArrow => _nominals(a.right, out)
    | let r: TTypeRef => out.push(r.ty)
    end
