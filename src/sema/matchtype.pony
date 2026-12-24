use "../syntax"

primitive MatchResult
  fun accept(): U8 => 0
  fun reject(): U8 => 1     // the pattern can never match
  fun deny(): U8 => 2       // telling the cases apart needs capabilities

primitive Matchtype
  """
  Matching a value of the operand's type against a pattern's type, as
  ponyc's is_matchtype (type/matchtype.c), reduced: nominal types by the
  subtype relation without capabilities and then by subcapability; unions,
  intersections and tuples by their members; type parameters and arrows
  given the benefit of the doubt.  TError in a pattern stands for `_` (or
  a capture with no type): it matches anything.
  """
  fun apply(prog: Program, op: Type, pat: Type, tuple_top: Bool = false): U8 =>
    match pat
    | let _: TError => MatchResult.accept()
    | let pa: TArrow => apply(prog, op, pa.right, tuple_top)
    | let pi: TIsect =>
      var r = MatchResult.accept()
      for p in pi.types.values() do
        let m = apply(prog, op, p, tuple_top)
        if m == MatchResult.reject() then return m end
        if m == MatchResult.deny() then r = m end
      end
      r
    else
      _operand(prog, op, pat, tuple_top)
    end

  fun _operand(prog: Program, op: Type, pat: Type, tuple_top: Bool): U8 =>
    """A union operand matches if a member does, and is denied if any is."""
    match op
    | let u: TUnion =>
      var r = MatchResult.reject()
      for o in u.types.values() do
        match _operand(prog, o, pat, tuple_top)
        | MatchResult.deny() => return MatchResult.deny()
        | MatchResult.accept() => r = MatchResult.accept()
        end
      end
      r
    | let i: TIsect =>
      var r = MatchResult.accept()
      for o in i.types.values() do
        let m = _operand(prog, o, pat, tuple_top)
        if m == MatchResult.deny() then return m end
        if m == MatchResult.reject() then r = m end
      end
      r
    | let a: TArrow => _operand(prog, a.right, pat, tuple_top)
    else _leaf(prog, op, pat, tuple_top)
    end

  fun _leaf(prog: Program, o: Type, pat: Type, tuple_top: Bool): U8 =>
    match pat
    | let pu: TUnion =>
      // The best of the pattern's members.
      var best = MatchResult.reject()
      for p in pu.types.values() do
        let r = apply(prog, o, p, tuple_top)
        if r == MatchResult.accept() then return r end
        if r == MatchResult.deny() then best = r end
      end
      best
    | let pt: TTuple =>
      match o
      | let ot: TTuple =>
        if ot.elems.size() != pt.elems.size() then return MatchResult.reject() end
        // The first element that doesn't accept decides, as ponyc.
        var k: USize = 0
        while k < ot.elems.size() do
          let m = try apply(prog, ot.elems(k)?, pt.elems(k)?, tuple_top)
            else MatchResult.accept() end
          if m != MatchResult.accept() then return m end
          k = k + 1
        end
        MatchResult.accept()
      | let on: TNominal =>
        // A tuple out of an empty interface (Any): element by element.
        // A denial beats a rejecting element (code generation tests the
        // elements in order), and a tuple can't be read through a tag.
        if _is_top(on) then
          var deny = false
          var reject = false
          for pe in pt.elems.values() do
            match apply(prog, on, pe, tuple_top)
            | MatchResult.deny() => deny = true
            | MatchResult.reject() => reject = true
            end
          end
          if deny or _can_be_tag(on) then MatchResult.deny()
          elseif reject then MatchResult.reject()
          else MatchResult.accept()
          end
        else MatchResult.reject()
        end
      else MatchResult.accept()
      end
    | let pn: TNominal =>
      match o
      | let on: TNominal => _nominal(prog, on, pn, tuple_top)
      | let ot: TTuple =>
        if _is_top(pn) then
          var r = MatchResult.accept()
          for e in ot.elems.values() do
            let m = apply(prog, e, pn, true)
            if m == MatchResult.reject() then return m end
            if m == MatchResult.deny() then r = m end
          end
          r
        else MatchResult.reject()
        end
      else MatchResult.accept()
      end
    else MatchResult.accept()
    end

  fun _last(n: Node box): Node box =>
    var x = n
    while (x.id == Tk.seq()) and (x.children.size() > 0) do
      x = try x.children(x.children.size() - 1)? else return x end
    end
    x

  fun _can_be_tag(t: TNominal): Bool => Caps.can_be_tag(t.cap, t.eph)

  fun _is_top(t: TNominal): Bool =>
    """An empty interface, such as Any."""
    (t.ent.kind == Tk.k_interface()) and (t.ent.method_order.size() == 0)

  fun as_entity(prog: Program, t: TNominal, e: Entity, depth: USize = 0): TNominal =>
    """t as the entity e it provides (through its `is` list), else t."""
    if (t.ent is e) or (depth > 16) then return t end
    for pt in prog.provides(t.ent).values() do
      match Subst(pt, t.ent.typeparams, t.args)
      | let pn: TNominal =>
        let r = as_entity(prog, pn, e, depth + 1)
        if r.ent is e then return r end
      end
    end
    t

  fun eph_args_differ(o: TNominal, p: TNominal): Bool =>
    """Type arguments of one entity alike but in ephemerality somewhere."""
    if (o.ent isnt p.ent) or (o.args.size() != p.args.size()) then return false end
    var i: USize = 0
    while i < o.args.size() do
      try
        match (Types.lit(o.args(i)?), Types.lit(p.args(i)?))
        | (let x: TNominal, let y: TNominal) =>
          if (x.ent is y.ent) and (x.cap == y.cap)
            and ((x.eph == Eph.ephemeral()) != (y.eph == Eph.ephemeral()))
          then return true end
          if eph_args_differ(x, y) then return true end
        end
      end
      i = i + 1
    end
    false

  fun _nominal(prog: Program, o: TNominal, p: TNominal, tuple_top: Bool): U8 =>
    let p_abstract = (p.ent.kind == Tk.k_trait()) or (p.ent.kind == Tk.k_interface())
    let o_abstract = (o.ent.kind == Tk.k_trait()) or (o.ent.kind == Tk.k_interface())
    if not p_abstract then
      // A class, actor or primitive pattern must provide the operand.
      // (Type arguments that differ, even in ephemerality alone, are
      // another type: G[String iso] can't be a G[String iso^].)
      if (not (Subtype.is_sub(prog, p, o, false) or (p.ent is o.ent)))
        or eph_args_differ(o, as_entity(prog, p, o.ent))
      then
        return MatchResult.reject()
      end
      if not Caps.sub(o.cap, o.eph, p.cap, p.eph) then return MatchResult.deny() end
      MatchResult.accept()
    else
      // A trait or interface: a concrete operand must provide it (a
      // struct provides none).
      if (o.ent.kind == Tk.k_struct()) and (o.ent isnt p.ent) then
        return MatchResult.reject()
      end
      if (not o_abstract) and not Subtype.is_sub(prog, o, p, false) then
        return MatchResult.reject()
      end
      let oe = if tuple_top then o.eph else Eph.ephemeral() end
      if not Caps.sub(o.cap, oe, p.cap, p.eph) then return MatchResult.deny() end
      MatchResult.accept()
    end

  fun unique_part(t: Type): Bool =>
    """Some part of t is iso or trn and not aliased (it needs ephemeral)."""
    match t
    | let n: TNominal =>
      ((n.cap == Cap.ciso()) or (n.cap == Cap.ctrn()) or (n.cap == Cap.send())
        or (n.cap == Cap.any())) and (n.eph != Eph.aliased())
    | let u: TUnion =>
      for m in u.types.values() do if unique_part(m) then return true end end
      false
    | let i: TIsect =>
      for m in i.types.values() do if unique_part(m) then return true end end
      false
    | let tu: TTuple =>
      for m in tu.elems.values() do if unique_part(m) then return true end end
      false
    | let a: TArrow => unique_part(a.right)
    else false
    end

  fun sound(prog: Program, op: Type, capture: Type): Bool =>
    """
    A capture that could be iso or trn takes the operand's own reference:
    each member of the operand that could match it must be ephemeral, or
    not unique at all (Shanks's ⊢ᵉᵖʰ).
    """
    if not unique_part(capture) then return true end
    let members = match op
      | let u: TUnion => u.types
      else [op]
      end
    for m in members.values() do
      match m
      | let mn: TNominal =>
        if (mn.eph != Eph.ephemeral()) and unique_part(mn) and
          (Matchtype(prog, mn, capture) != MatchResult.reject())
        then
          return false
        end
      | let mt: TTuple =>
        if unique_part(mt) and (Matchtype(prog, mt, capture) != MatchResult.reject())
          and not _all_ephemeral(mt)
        then
          return false
        end
      end
    end
    true

  fun _all_ephemeral(t: TTuple): Bool =>
    for e in t.elems.values() do
      match e
      | let n: TNominal => if unique_part(n) and (n.eph != Eph.ephemeral()) then return false end
      | let tt: TTuple => if not _all_ephemeral(tt) then return false end
      end
    end
    true

primitive TupleLayout
  """
  Shanks's ⊢ᵗˡ: code generation converts a captured value as an assigned
  value is converted, from a subtype, so each tuple among the operand's
  alternatives must be all concrete, unable to match the pattern, or a
  subtype of it ignoring capabilities (with no type parameter element).
  """
  fun ok(prog: Program, op: Type, pat: Type): Bool =>
    let parts = Array[TTuple]
    _parts(op, parts)
    for u in parts.values() do
      if not (_concrete(u)
        or (Matchtype(prog, u, pat) == MatchResult.reject())
        or ((not _tparam_elem(pat)) and Subtype.is_sub(prog, u, pat, false)))
      then
        return false
      end
    end
    true

  fun _parts(t: Type, out: Array[TTuple]) =>
    match t
    | let tt: TTuple => out.push(tt)
    | let u: TUnion => for m in u.types.values() do _parts(m, out) end
    | let i: TIsect => for m in i.types.values() do _parts(m, out) end
    | let a: TArrow => _parts(a.right, out)
    end

  fun _concrete(t: TTuple): Bool =>
    for e in t.elems.values() do
      let e' = match e | let a: TArrow => a.right else e end
      match e'
      | let n: TNominal =>
        let k = n.ent.kind
        if not ((k == Tk.k_class()) or (k == Tk.k_actor())
          or (k == Tk.k_primitive()) or (k == Tk.k_struct()))
        then return false end
      | let tt: TTuple => if not _concrete(tt) then return false end
      else return false
      end
    end
    true

  fun _tparam_elem(t: Type): Bool =>
    match t
    | let _: TParam => true
    | let u: TUnion =>
      for m in u.types.values() do if _tparam_elem(m) then return true end end
      false
    | let i: TIsect =>
      for m in i.types.values() do if _tparam_elem(m) then return true end end
      false
    | let tt: TTuple =>
      for m in tt.elems.values() do if _tparam_elem(m) then return true end end
      false
    | let a: TArrow => _tparam_elem(a.right)
    else false
    end

primitive Recovery
  """
  Shanks's ⇑ᵉ, as a check: whether a recover's value σ can be recovered
  to κ (Cap.none() if not written).  Sharing states, for the elements of a
  tuple (⊕ʳ): 0 outside a tuple, 1 none yet, 2 lifted to iso or trn,
  3 lifted to val, 4 kept mutable.  Type parameters get the benefit of
  the doubt.
  """
  fun ok(t: Type, k: U8): Bool => _part(t, k, 0) isnt None

  fun _add(s: U8, x: U8): (U8 | None) =>
    """⊕ʳ: x is 0 for none of these."""
    if (s == 0) or (x == 0) then s
    elseif s == 1 then x
    elseif (s == x) and (x != 2) then x
    else None
    end

  fun _part(t: Type, k: U8, s: U8): (U8 | None) =>
    match t
    | let u: TUnion => _each(u.types, k, s)
    | let i: TIsect => _each(i.types, k, s)
    | let tu: TTuple =>
      match _each(tu.elems, k, if s == 0 then 1 else s end)
      | let s1: U8 => if s == 0 then 0 else s1 end
      else None
      end
    | let n: TNominal => _cap(n.cap, n.eph, k, s)
    else s
    end

  fun _each(ts: Array[Type], k: U8, s: U8): (U8 | None) =>
    var cur = s
    for m in ts.values() do
      match _part(m, k, cur)
      | let c: U8 => cur = c
      else return None
      end
    end
    cur

  fun _cap(c: U8, e: U8, k: U8, s: U8): (U8 | None) =>
    (let kt, _) = Caps.aliasing(c, e)
    if kt == Cap.ciso() then
      let r = if k == Cap.none() then Cap.ciso() else k end
      if (e == Eph.ephemeral()) or (r == Cap.ciso()) or (r == Cap.ctag())
      then s else None end
    elseif (kt == Cap.ctrn()) or (kt == Cap.cref()) then
      let r = if k == Cap.none() then Cap.ciso() else k end
      let x: U8 = if (r == Cap.ciso()) or (r == Cap.ctrn()) then 2
        elseif r == Cap.cval() then 3 else 0 end
      _add(s, x)
    elseif (kt == Cap.cval()) or (kt == Cap.cbox()) or (kt == Cap.read()) then
      let r = if k == Cap.none() then Cap.cval() else k end
      if not ((r == Cap.cval()) or (r == Cap.cbox()) or (r == Cap.ctag())
        or (r == Cap.share()))
      then return None end
      _add(s, if (r == Cap.cval()) and (kt != Cap.cval()) then 3 else 0 end)
    elseif (kt == Cap.ctag()) or (kt == Cap.send()) or (kt == Cap.share())
      or (kt == Cap.alias()) or (kt == Cap.any())
    then
      let r = if k == Cap.none() then kt else k end
      if not ((k == Cap.none()) or (k == Cap.ctag()) or (k == kt)) then
        return None
      end
      _add(s, if (r != Cap.ctag()) and ((kt == Cap.alias()) or (kt == Cap.any()))
        then 4 else 0 end)
    else s
    end

primitive Bindable
  """
  Shanks's ⊢ᵇⁱⁿᵈ: a parameter may have type τ unless it is an ephemeral
  iso or trn, or an intersection of capabilities that can't coexist
  (unions and tuples by their parts).  Viewpoints and type parameters get
  the benefit of the doubt for now.
  """
  fun apply(t: Type): Bool =>
    match t
    | let n: TNominal =>
      not ((n.eph == Eph.ephemeral()) and
        ((n.cap == Cap.ciso()) or (n.cap == Cap.ctrn())))
    | let p: TParam =>
      not ((p.eph == Eph.ephemeral()) and
        ((p.cap == Cap.ciso()) or (p.cap == Cap.ctrn())))
    | let u: TUnion => for m in u.types.values() do if not apply(m) then return false end end; true
    | let tu: TTuple => for m in tu.elems.values() do if not apply(m) then return false end end; true
    | let i: TIsect =>
      for m in i.types.values() do if not apply(m) then return false end end
      for a in i.types.values() do
        for b in i.types.values() do
          match (a, b)
          | (let x: TNominal, let y: TNominal) if x isnt y =>
            if not Caps.compatible(x.cap, x.eph, y.cap, y.eph) then return false end
          end
        end
      end
      true
    else true
    end
