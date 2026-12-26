use "../syntax"

primitive Checker
  """
  Checks the program's own code: every method of every non-generic type
  in the main package is typed with the checks turned on.  Generic code
  is checked when it is instantiated, as Shanks gives generic code the
  benefit of the doubt.
  """
  fun apply(prog: Program, all: Bool = false, generic: Bool = false,
    keep: (Array[Typer] | None) = None, generic_errors: Bool = true,
    only: (Array[Package] box | None) = None): Bool
  =>
    """
    With `all`, every package loaded, not just the main one; with `only`,
    those packages.  `keep` collects each method's typer, with what it
    found (hoof-lsp asks it).  Without `generic_errors`, generic code is
    typed but not judged.
    """
    let before = prog.errors.size()
    let pkgs = Array[Package]
    match only
    | let o: Array[Package] box => for p in o.values() do pkgs.push(p) end
    else
      if all then
        for p in prog.packages.values() do pkgs.push(p) end
      else
        match prog.main | let p: Package => pkgs.push(p) end
      end
    end
    // Generic code (with `generic`) after the rest, so that what typing
    // it leaves behind can't change the verdicts on the rest.
    for abstract in (if generic then [false; true] else [false] end).values() do
      for p in pkgs.values() do
        for e in p.declared.values() do
          if abstract then None
          elseif (e.name == "Main") and (e.kind == Tk.k_actor()) then
            try
              let rod = e.methods("runtime_override_defaults")?
              RuntimeOverride(prog)(e, rod)
            end
          end
          if (e.kind != Tk.k_type()) and not abstract then
            SyntaxChecks(prog, e)
            SyntaxChecks.guards(prog, e)
            SyntaxChecks.provides(prog, e)
            SyntaxChecks.more(prog, e)
            FieldsDefined(prog, e)
          end
          if e.kind == Tk.k_type() then continue end
          if (e.typeparams.size() > 0) and not abstract then continue end
          // Generic code (with `generic`): each type parameter stands for
          // itself, with its constraint's capability.
          let eargs = Array[Type]
          for tp in e.typeparams.values() do
            _constrain(prog, tp, Scope(e.modl, e, None))
            eargs.push(TParam(tp, prog.tp_cap(tp, Scope(e.modl, e, None))))
          end
          let self_ty = TNominal(e, eargs, e.defcap)
          for m in e.method_order.values() do
            if ((e.typeparams.size() > 0) or (m.typeparams.size() > 0))
              != abstract
            then continue end
            if not m.has_body() then continue end
            let margs = Array[Type]
            for tp in m.typeparams.values() do
              _constrain(prog, tp, Scope(e.modl, e, m))
              margs.push(TParam(tp, prog.tp_cap(tp, Scope(e.modl, e, m))))
            end
            let t = Typer(prog, Inst(self_ty, m, margs))
            t.checking = true
            t.abstract_params = abstract
            if (m.kind == Tk.k_be()) or
              ((m.kind == Tk.k_new()) and (e.kind == Tk.k_actor()))
            then
              _sendable_params(prog, t, m)
            end
            let before_run = prog.errors.size()
            t.run()
            match keep | let k: Array[Typer] => k.push(t) end
            if t.abstract_params then
              // hoof's own limitations aren't verdicts on generic code that
              // nothing instantiates.
              let kept = Array[String]
              var k = before_run
              while k < prog.errors.size() do
                try
                  let msg = prog.errors(k)?
                  if generic_errors and not (msg.contains("not supported yet")
                    or msg.contains("hoof does not infer"))
                  then kept.push(msg) end
                end
                k = k + 1
              end
              prog.errors.truncate(before_run)
              prog.errors.append(kept)
            end
          end
        end
      end
    end
    prog.errors.size() == before

  fun _constrain(prog: Program, tp: TypeParam, scope: Scope) =>
    """
    A type parameter's constraint, resolved where it is declared.  One
    that leads back to itself through other parameters (`A: B, B: A`)
    is dropped: it says nothing and would be followed forever.
    """
    if tp.constraint isnt None then return end
    try
      let c = tp.node(1)?
      if c.is_none() then return end
      let r = prog.resolve(c, scope)
      var x: Type = r
      var steps: USize = 0
      while steps < 32 do
        match x
        | let p: TParam =>
          if p.param is tp then return end
          match p.param.constraint
          | let pc: Type => x = pc
          else
            // Not resolved yet: resolve it in the same scope to follow it.
            let pn = try p.param.node(1)? else break end
            if pn.is_none() then break end
            x = prog.resolve(pn, scope)
          end
        else break
        end
        steps = steps + 1
      end
      if steps >= 32 then return end
      tp.constraint = r
    end

  fun _sendable_params(prog: Program, t: Typer, m: Method) =>
    """Behaviours (and actor constructors) take only sendable arguments."""
    try
      for p in m.params()?.children.values() do
        if p.id != Tk.param() then continue end
        if not _sendable(t.resolve(p(1)?)) then
          prog.err(p, "this parameter must be sendable (iso, val or tag)")
        end
      end
    end

  fun _sendable(t: Type): Bool =>
    match t
    | let n: TNominal => Caps.sendable(n.cap) or (n.ent.kind == Tk.k_actor())
    | let p: TParam => Caps.sendable(p.cap)
    | let u: TUnion =>
      for m in u.types.values() do if not _sendable(m) then return false end end
      true
    | let i: TIsect =>
      for m in i.types.values() do if _sendable(m) then return true end end
      false
    | let tu: TTuple =>
      for m in tu.elems.values() do if not _sendable(m) then return false end end
      true
    else true
    end
