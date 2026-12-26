use "../syntax"

primitive Subtype
  """
  Subtyping: nominal (through `is` lists), structural (interfaces), unions,
  intersections and tuples.  With `caps`, capabilities are checked too,
  using the tables in caps.pony.
  """
  fun is_sub(prog: Program, a: Type, b: Type, caps: Bool = true): Bool =>
    // A recursive alias is itself (where its expansion comes round again).
    match (a, b)
    | (let x: TAlias, let y: TAlias) if (x.ent is y.ent) and (x.key() == y.key()) =>
      return true
    end
    // X->T is T when T is val throughout (ponyc's X->val is val).
    match Types.through_val(a) | let a': Type => return is_sub(prog, a', b, caps) end
    match Types.through_val(b) | let b': Type => return is_sub(prog, a, b', caps) end
    // A \nosupertype\ type is a subtype of nothing but itself.
    match (Types.lit(a), Types.lit(b))
    | (let x: TNominal, let y: TNominal)
      if (x.ent isnt y.ent) and x.ent.node.has_annotation("nosupertype") =>
      return false
    end
    match (Types.lit(a), Types.lit(b))
    | (_, let _: TError) => true
    | (let _: TError, _) => true
    | (let _: TJump, _) => true
    | (let l: TLit, let n: TNominal) =>
      n.ent.is_machine_word() and (n.ent.name != "Bool") and
        ((not l.is_float) or MachineWords.is_float(n.ent.name))
    | (let l: TLit, let u: TUnion) =>
      for m in u.types.values() do
        if is_sub(prog, l, m, caps) then return true end
      end
      false
    | (let l: TLit, let p: TParam) => true
    | (let x: TArrow, _)
      if match Types.lit(x.right) | let _: TUnion => true else false end
    =>
      // X->(A | B) is X->A | X->B, so each alternative on its own.
      let ts = Array[Type]
      match Types.lit(x.right)
      | let u: TUnion => for m in u.types.values() do ts.push(TArrow(x.left, m)) end
      end
      is_sub(prog, TUnion(ts), b, caps)
    | (let x: TUnion, _) =>
      for m in x.types.values() do
        if not is_sub(prog, m, b, caps) then return false end
      end
      true
    | (_, let y: TIsect) =>
      for m in y.types.values() do
        if not is_sub(prog, a, m, caps) then return false end
      end
      true
    | (_, let y: TUnion) =>
      // An intersection with a member under the whole union.
      match Types.lit(a)
      | let xi: TIsect =>
        for m in xi.types.values() do
          if is_sub(prog, m, b, caps) then return true end
        end
      end
      for m in y.types.values() do
        if is_sub(prog, a, m, caps) then return true end
      end
      false
    | (let x: TIsect, _) =>
      for m in x.types.values() do
        if is_sub(prog, m, b, caps) then return true end
      end
      // An interface whose methods the members have between them.
      match Types.lit(b)
      | let y: TNominal if y.ent.kind == Tk.k_interface() =>
        for im in Lookup.all_methods(prog, y.ent).values() do
          var found = false
          for mt0 in x.types.values() do
            let mt = match mt0 | let ar: TArrow => ar.right else mt0 end
            match Types.lit(mt)
            | let xn: TNominal =>
              match Lookup.method(prog, xn.ent, im.name)
              | let xm: Method if xm.kind == im.kind => found = true
              end
            | let xu: TUnion =>
              // Each alternative must have it.
              var all = xu.types.size() > 0
              for alt in xu.types.values() do
                match Types.lit(alt)
                | let an: TNominal =>
                  if Lookup.method(prog, an.ent, im.name) is None then all = false end
                else all = false
                end
              end
              if all then found = true end
            end
          end
          if not found then return false end
        end
        true
      else false
      end
    | (let x: TTuple, let y: TTuple) =>
      if x.elems.size() != y.elems.size() then return false end
      var i: USize = 0
      while i < x.elems.size() do
        try
          if not is_sub(prog, x.elems(i)?, y.elems(i)?, caps) then
            return false
          end
        end
        i = i + 1
      end
      true
    | (let x: TParam, let y: TParam) if x.param is y.param =>
      // The same parameter: its capability, whatever it turns out to be,
      // is the same one (a series in Shanks), so a set is below itself.
      if not caps then return true end
      (let xc, let xe) = Caps.aliasing(x.cap, x.eph)
      (let yc, let ye) = Caps.aliasing(y.cap, y.eph)
      if xc == yc then (ye != Eph.ephemeral()) or (xe == Eph.ephemeral())
      elseif (Caps.members(y.cap).size() > 1)
        and Caps.members(y.cap).contains(xc)
        and ((ye != Eph.ephemeral()) or (xe == Eph.ephemeral()))
      then
        // Narrowed (by an iftype) to one of the capabilities it may be.
        true
      elseif x.cap == y.cap then
        // One set, marked differently: each capability it may be.
        for m in Caps.members(x.cap).values() do
          if not Caps.sub(m, x.eph, m, y.eph) then return false end
        end
        true
      else Caps.sub(x.cap, x.eph, y.cap, y.eph)
      end
    | (let x: TParam, let y: TArrow) if _arrow_param(y, x) =>
      // A parameter against an arrow over itself: each capability it may be.
      if not caps then return true end
      try
        let yp = y.right as TParam
        (let lc, let le) = _left_cap(y.left)?
        for m in Caps.members(yp.cap).values() do
          let xc = if x.cap == yp.cap then m else x.cap end
          (let vc, let ve) = Caps.view(lc, le, m, yp.eph)
          if not Caps.sub(xc, x.eph, vc, ve) then return false end
        end
        true
      else false
      end
    | (let x: TParam, _) =>
      // A type parameter is a subtype of what its constraint is.
      match x.param.constraint
      | let c: Type => is_sub(prog, Types.with_cap(c, x.cap, x.eph), b, caps)
      else
        _is_any(b)
      end
    | (let x: TNominal, let y: TNominal) =>
      if caps and not Caps.sub(x.cap, x.eph, y.cap, y.eph) then
        return false
      end
      // Without capabilities (a test made at run time), an interface's
      // methods are compared by their types too.
      _nominal(prog, x, y, not caps)
    | (let x: TTuple, let y: TNominal) if _is_any(y) =>
      // A tuple is below an empty interface if each element is.
      for e in x.elems.values() do
        match Types.lit(e)
        | let en: TNominal if en.ent.kind == Tk.k_struct() => return false
        end
        if not is_sub(prog, e, y, caps) then return false end
      end
      true
    | (let x: TArrow, let y: TArrow) if Types.same(x.left, y.left, true) =>
      is_sub(prog, x.right, y.right, caps)
    | (let x: TArrow, _) => is_sub(prog, x.right, b, caps)
    | (_, let y: TArrow) => is_sub(prog, a, y.right, caps)
    else
      false
    end

  fun _arrow_param(y: TArrow, x: TParam): Bool =>
    """y is K->P, with K a capability we know and P the parameter x is."""
    match y.right
    | let p: TParam if p.param is x.param =>
      try _left_cap(y.left)?; true else false end
    else false
    end

  fun _left_cap(l: Type): (U8, U8) ? =>
    match l
    | let c: TCapType => (c.cap, Eph.none())
    | let n: TNominal => (n.cap, n.eph)
    else error
    end

  fun is_sub_constraint(prog: Program, a: Type, b: Type): Bool =>
    """
    a <: b as an iftype asks it (ponyc's is_subtype_constraint): a
    capability set on the right is met by any of its members.
    """
    is_sub(prog, a, b, false) and _caps_within(a, b)

  fun _caps_within(a: Type, b: Type): Bool =>
    match Types.lit(b)
    | let i: TIsect =>
      for t in i.types.values() do if not _caps_within(a, t) then return false end end
      true
    | let u: TUnion =>
      for t in u.types.values() do if _caps_within(a, t) then return true end end
      false
    | let yt: TTuple =>
      match Types.lit(a)
      | let xt: TTuple if xt.elems.size() == yt.elems.size() =>
        var k: USize = 0
        while k < xt.elems.size() do
          try if not _caps_within(xt.elems(k)?, yt.elems(k)?) then return false end end
          k = k + 1
        end
        true
      | let xu: TUnion =>
        for t in xu.types.values() do if not _caps_within(t, b) then return false end end
        true
      else true
      end
    | let yn: TNominal =>
      match Types.lit(a)
      | let xu: TUnion =>
        for t in xu.types.values() do if not _caps_within(t, b) then return false end end
        true
      | let xt: TTuple =>
        for t in xt.elems.values() do if not _caps_within(t, b) then return false end end
        true
      | let xi: TIsect =>
        for t in xi.types.values() do if _caps_within(t, b) then return true end end
        false
      | let xn: TNominal =>
        if (xn.cap == Cap.none()) or (yn.cap == Cap.none()) then return true end
        let set = Caps.members(yn.cap)
        if set.size() > 1 then
          for c in Caps.members(xn.cap).values() do
            if not set.contains(c) then return false end
          end
          true
        else
          Caps.sub(xn.cap, xn.eph, yn.cap, yn.eph)
        end
      else true
      end
    else true
    end

  fun _is_any(b: Type): Bool =>
    match b
    | let n: TNominal => (n.ent.kind == Tk.k_interface()) and
        (n.ent.methods.size() == 0)
    else false
    end

  fun _nominal(prog: Program, x: TNominal, y: TNominal, strict: Bool = false)
    : Bool
  =>
    if x.ent is y.ent then
      if Types.same(x, y) then return true end
      // Type arguments that are equivalent (each a subtype of the other,
      // as C and (C & Any), or two interfaces alike) make the same type.
      if x.args.size() != y.args.size() then return false end
      var i: USize = 0
      while i < x.args.size() do
        try
          let xa = x.args(i)?
          let ya = y.args(i)?
          // Alike but for capabilities (String iso and String iso!) are
          // different type arguments; otherwise, each under the other.
          if not Types.same(xa, ya, true) then
            if Types.same(xa, ya, false) then return false end
            if not (is_sub(prog, xa, ya, true) and is_sub(prog, ya, xa, true)) then
              return false
            end
          end
        end
        i = i + 1
      end
      return true
    end
    // A bare lambda is a function's address: a Pointer[None].
    if x.ent.bare and (y.ent.name == "Pointer") and y.ent.pkg.is_builtin then
      match try Types.lit(y.args(0)?) end
      | let a: TNominal => return (a.ent.name == "None") and a.ent.pkg.is_builtin
      end
    end
    // Through the `is` list.
    for p in prog.provides(x.ent).values() do
      let p' = Subst(p, x.ent.typeparams, x.args)
      match p'
      | let pn: TNominal =>
        if _nominal(prog, pn, y, strict) then return true end
      end
    end
    if y.ent.kind == Tk.k_interface() then
      if not structural(prog, x, y) then return false end
      if strict then return _signatures(prog, x, y) end
      return true
    end
    false

  fun _signatures(prog: Program, x: TNominal, y: TNominal): Bool =>
    """
    Each method interface `y` asks for has, in `x`, parameters at least
    as wide and a result at most as wide (capabilities aside), for
    methods without type parameters.  A pair already being compared is
    taken to hold, for interfaces that mention themselves.
    """
    let k: String = Types.string(x) + " <: " + Types.string(y)
    if prog.structural_assume.contains(k) then return true end
    prog.structural_assume.set(k)
    var ok = true
    try
      for m in Lookup.all_methods(prog, y.ent).values() do
        if m.typeparams.size() > 0 then continue end
        match Lookup.method(prog, x.ent, m.name)
        | let xm: Method =>
          if xm.typeparams.size() > 0 then continue end
          let yps = sig_params(prog, m, y)?
          let xps = sig_params(prog, xm, x)?
          if yps.size() != xps.size() then ok = false; break end
          var i: USize = 0
          while i < yps.size() do
            if not is_sub(prog, yps(i)?, xps(i)?, false) then ok = false end
            i = i + 1
          end
          if not ok then break end
          match (sig_result(prog, xm, x)?, sig_result(prog, m, y)?)
          | (let xr: Type, let yr: Type) =>
            if not is_sub(prog, xr, yr, false) then ok = false; break end
          end
        end
      end
    end
    prog.structural_assume.unset(k)
    ok

  fun sig_params(prog: Program, m: Method, self_ty: TNominal): Array[Type] ? =>
    let out = Array[Type]
    let scope = Scope(m.owner.modl, m.owner, m)
    let args = match Lookup.owner_args(prog, self_ty, m.owner) | let a: Array[Type] => a
      else error end
    for p in m.params()?.children.values() do
      if p.id == Tk.param() then
        out.push(Subst(prog.resolve(p(1)?, scope), m.owner.typeparams, args))
      end
    end
    out

  fun sig_result(prog: Program, m: Method, self_ty: TNominal): (Type | None) ? =>
    if m.kind != Tk.k_fun() then return None end
    let r = m.result()?
    if r.is_none() then return None end
    let args = match Lookup.owner_args(prog, self_ty, m.owner) | let a: Array[Type] => a
      else error end
    Subst(prog.resolve(r, Scope(m.owner.modl, m.owner, m)), m.owner.typeparams, args)

  fun structural(prog: Program, x: TNominal, y: TNominal): Bool =>
    """
    Does `x` have every method interface `y` asks for?  Method names and
    arities are compared; parameter and result types are not yet (the
    benefit of the doubt, as Shanks gives).
    """
    for m in Lookup.all_methods(prog, y.ent).values() do
      match Lookup.method(prog, x.ent, m.name)
      | let xm: Method =>
        // A behaviour does for a function with no result (as ponyc).
        let be_for_fun = (xm.kind == Tk.k_be()) and (m.kind == Tk.k_fun()) and
          (try m.result()?.is_none() else true end)
        if ((xm.kind != m.kind) and not be_for_fun) or (xm.is_bare() != m.is_bare())
        then return false end
        try
          if xm.params()?.size() != m.params()?.size() then return false end
        end
      else
        return false
      end
    end
    true

primitive Lookup
  fun method(prog: Program, e: Entity, name: String): (Method | None) =>
    """
    Find a method on an entity, including default implementations
    inherited from the traits and interfaces it provides.
    """
    var implicit: (Method | None) = None
    try
      let own = e.methods(name)?
      // A primitive's own eq and ne give way to inherited ones.
      if not own.implicit then return own end
      implicit = own
    end
    // A default body wins over an abstract declaration of the same
    // method in another trait provided, whichever comes first (ponyc
    // 0.78.2: trait-default-body tests).
    var abstract: (Method | None) = None
    for p in prog.provides(e).values() do
      match p
      | let n: TNominal =>
        match method(prog, n.ent, name)
        | let m: Method =>
          if m.has_body() then return m end
          if abstract is None then abstract = m end
        end
      end
    end
    match abstract | let m: Method => m else implicit end

  fun select(prog: Program, m: Method, self_ty: TNominal, targs: Array[Type])
    : Method
  =>
    """
    The definition of a method group that a call on self_ty with method
    type arguments targs uses: the first specialization whose guard holds
    for those type arguments, else the default.  (ponyc picks it when it
    reifies the method.)
    """
    // A group with no default of its own (only specializations) merges
    // with the one it inherits.
    if m.guard() isnt None then
      for p in prog.provides(m.owner).values() do
        match p
        | let pn: TNominal =>
          match method(prog, pn.ent, m.name)
          | let im: Method => return _select_merged(prog, m, im, self_ty, targs)
          end
        end
      end
    end
    for sp in m.specs.values() do
      if guard_holds(prog, sp, self_ty, targs) then return sp end
    end
    m

  fun _this_view(cap: U8, t: Type): Type =>
    """`this->X` in a guard: X as the method's receiver sees it."""
    match t
    | let a: TArrow =>
      match a.left
      | let _: TThis => Types.view_cap(cap, Eph.none(), _this_view(cap, a.right))
      else TArrow(_this_view(cap, a.left), _this_view(cap, a.right))
      end
    | let n: TNominal =>
      if n.args.size() == 0 then return n end
      let args = Array[Type](n.args.size())
      for x in n.args.values() do args.push(_this_view(cap, x)) end
      TNominal(n.ent, args, n.cap, n.eph)
    | let u: TUnion =>
      let ts = Array[Type](u.types.size())
      for x in u.types.values() do ts.push(_this_view(cap, x)) end
      TUnion(ts)
    | let i: TIsect =>
      let ts = Array[Type](i.types.size())
      for x in i.types.values() do ts.push(_this_view(cap, x)) end
      TIsect(ts)
    | let tt: TTuple =>
      let ts = Array[Type](tt.elems.size())
      for x in tt.elems.values() do ts.push(_this_view(cap, x)) end
      TTuple(ts)
    else t
    end

  fun _select_merged(prog: Program, m: Method, im: Method, self_ty: TNominal,
    targs: Array[Type]): Method
  =>
    """
    The local specializations m (and m.specs) over the inherited group im,
    as ponyc merges them: an inherited specialization whose guard, simplified
    for the type arguments the owner gives, is a local one's, gives way to
    it in place; the other local ones come after the inherited ones, before
    the default; an inherited one that always holds is the default.
    """
    let locals = Array[Method]
    locals.push(m)
    for l in m.specs.values() do locals.push(l) end
    let used = Array[Bool].init(false, locals.size())
    for sp in im.specs.values() do
      if _always(prog, sp, self_ty) then
        var i: USize = 0
        for l in locals.values() do
          if (not (try used(i)? else true end))
            and guard_holds(prog, l, self_ty, targs)
          then return l end
          i = i + 1
        end
        return sp
      end
      let key = _guard_key(prog, sp, self_ty)
      var cand = sp
      var i: USize = 0
      for l in locals.values() do
        if (not (try used(i)? else true end)) and (_guard_key(prog, l, self_ty) == key) then
          cand = l
          try used(i)? = true end
          break
        end
        i = i + 1
      end
      if guard_holds(prog, cand, self_ty, targs) then return cand end
    end
    var j: USize = 0
    for l in locals.values() do
      if (not (try used(j)? else true end)) and guard_holds(prog, l, self_ty, targs)
      then return l end
      j = j + 1
    end
    select(prog, im, self_ty, targs)

  fun _clauses(prog: Program, sp: Method, self_ty: TNominal)
    : (Bool, Array[(Type, Type)])
  =>
    """A guard's clauses, the owner's type arguments put in; true if `or`."""
    let out = Array[(Type, Type)]
    match sp.guard()
    | let g: Node =>
      let tps = Array[TypeParam]
      let tas = Array[Type]
      match owner_args(prog, self_ty, sp.owner)
      | let oa: Array[Type] =>
        for tp in sp.owner.typeparams.values() do tps.push(tp) end
        for a in oa.values() do tas.push(a) end
      end
      let scope = Scope(sp.owner.modl, sp.owner, sp)
      for c in g.children.values() do
        try
          out.push((Subst(prog.resolve(c(0)?, scope), tps, tas),
            Subst(prog.resolve(c(1)?, scope), tps, tas)))
        end
      end
      (g.text == "or", out)
    else
      (false, out)
    end

  fun _always(prog: Program, sp: Method, self_ty: TNominal): Bool =>
    """A guard that holds whatever the method's type arguments."""
    (let any, let cs) = _clauses(prog, sp, self_ty)
    if cs.size() == 0 then return false end
    for (a, b) in cs.values() do
      let fixed = not (Types.has_param(a) or Types.has_param(b))
      let holds = fixed and Subtype.is_sub(prog, a, b)
      if any and holds then return true end
      if (not any) and (not holds) then return false end
    end
    not any

  fun _guard_key(prog: Program, sp: Method, self_ty: TNominal): String =>
    """A guard with the clauses that always hold left out, as text."""
    (let any, let cs) = _clauses(prog, sp, self_ty)
    var out = if any then "or:" else "and:" end
    for (a, b) in cs.values() do
      let fixed = not (Types.has_param(a) or Types.has_param(b))
      if fixed and (not any) and Subtype.is_sub(prog, a, b) then continue end
      out = out + Types.string(a) + "<:" + Types.string(b) + ";"
    end
    out

  fun guard_holds(prog: Program, m: Method, self_ty: TNominal,
    targs: Array[Type]): Bool
  =>
    match m.guard()
    | let g: Node =>
      let tps = Array[TypeParam]
      let tas = Array[Type]
      match owner_args(prog, self_ty, m.owner)
      | let oa: Array[Type] =>
        for tp in m.owner.typeparams.values() do tps.push(tp) end
        for a in oa.values() do tas.push(a) end
      end
      for tp in m.typeparams.values() do tps.push(tp) end
      for a in targs.values() do tas.push(a) end
      let scope = Scope(m.owner.modl, m.owner, m)
      let any = g.text == "or"
      for c in g.children.values() do
        let holds = try
            let sub = _this_view(m.cap, Subst(prog.resolve(c(0)?, scope), tps, tas))
            let sup = _this_view(m.cap, Subst(prog.resolve(c(1)?, scope), tps, tas))
            Subtype.is_sub(prog, sub, sup)
          else false end
        if any and holds then return true end
        if (not any) and (not holds) then return false end
      end
      not any
    else
      true
    end

  fun all_methods(prog: Program, e: Entity): Array[Method] =>
    let out = Array[Method]
    let seen = Array[String]
    _collect(prog, e, out, seen)
    out

  fun _collect(prog: Program, e: Entity, out: Array[Method],
    seen: Array[String])
  =>
    for m in e.method_order.values() do
      if not seen.contains(m.name, {(a, b) => a == b}) then
        seen.push(m.name)
        out.push(m)
      end
    end
    for p in prog.provides(e).values() do
      match p
      | let n: TNominal => _collect(prog, n.ent, out, seen)
      end
    end

  fun owner_args(prog: Program, self_ty: TNominal, owner: Entity)
    : (Array[Type] | None)
  =>
    """
    The type arguments that `owner` (an entity `self_ty` provides,
    directly or not) has as seen from `self_ty`.
    """
    if self_ty.ent is owner then return self_ty.args end
    for p in prog.provides(self_ty.ent).values() do
      match Subst(p, self_ty.ent.typeparams, self_ty.args)
      | let pn: TNominal =>
        match owner_args(prog, pn, owner)
        | let a: Array[Type] => return a
        end
      end
    end
    None
