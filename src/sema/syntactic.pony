use "collections"
use "../syntax"

primitive SyntaxChecks
  """
  Checks on code as written, for every type and method of a package,
  generic ones included (as ponyc's syntax and scope passes): iftype
  subjects (Shanks's ⊢ⁱˢ), method guards (⊢ᵍᵘᵃʳᵈ), a body that ends with
  a return, FFI calls in default methods, interfaces' private methods and
  `_` in a with binding.
  """
  fun apply(prog: Program, e: Entity) =>
    let abstract = (e.kind == Tk.k_trait()) or (e.kind == Tk.k_interface())
    for m0 in e.method_order.values() do
      let ms = Array[Method]
      ms.push(m0)
      for sp in m0.specs.values() do ms.push(sp) end
      for m in ms.values() do
        if (m.owner isnt e) then continue end
        let tps = Set[String]
        for tp in e.typeparams.values() do tps.set(tp.name) end
        for tp in m.typeparams.values() do tps.set(tp.name) end
        if (e.kind == Tk.k_interface()) and (m.name.size() > 0)
          and (try m.name(0)? == '_' else false end)
        then
          prog.err(m.node, "interfaces can't have private methods, only traits can")
        end
        try
          let g = m.node(7)?
          if not g.is_none() then _guard(prog, g, tps) end
        end
        try
          let body = m.node(6)?
          if body.is_none() then continue end
          match _final_return(body)
          | "method" =>
            prog.err(body, "use return only to exit early from a method, not at the end")
          | "with" =>
            prog.err(body, "use return only to exit early from a with block, not at the end")
          end
          let default = abstract and (m.kind != Tk.k_new())
          _walk(prog, body, tps, default)
        end
      end
    end

  fun more(prog: Program, e: Entity) =>
    """
    Smaller checks on code as written: bare methods (not partial, no
    this or fields), type parameters' constraints (not themselves
    directly, no ^), type names that clash with builtin ones, defaults
    that use parameters, and `?` on a partial application.
    """
    if not e.pkg.is_builtin then
      match prog.builtin
      | let b: Package =>
        if b.types.contains(e.name) and (e.anon_id == 0) then
          prog.err(e.node, "type name clashes with builtin type")
        end
      end
    end
    _typeparams_in(prog, e.node)
    for m0 in e.method_order.values() do
      let ms = Array[Method]
      ms.push(m0)
      for sp in m0.specs.values() do ms.push(sp) end
      for m in ms.values() do
        if m.owner isnt e then continue end
        let bare = m.node.flag
        if bare and (try not m.node(5)?.is_none() else false end) then
          prog.err(m.node, "a bare method cannot be partial")
        end
        try
          let body = m.node(6)?
          if bare and not body.is_none() then _bare_body(prog, e, body) end
          // Defaults can't use the parameters.
          let names = Set[String]
          for p in m.node(3)?.children.values() do
            if p.id == Tk.param() then try names.set(p(0)?.text) end end
          end
          for p in m.node(3)?.children.values() do
            if p.id != Tk.param() then continue end
            try
              let d = p(2)?
              if not d.is_none() then _default_uses(prog, d, names) end
            end
          end
          if not body.is_none() then _partial_apps(prog, body) end
        end
      end
    end

  fun _typeparams_in(prog: Program, n: Node) =>
    if n.id == Tk.typeparam() then
      try
        let name = n(0)?.text
        let c = n(1)?
        if not c.is_none() then
          if _names_directly(c, name) then
            prog.err(n, "type parameter '" + name
              + "' can't appear directly in its own constraint")
          end
          if (c.id == Tk.nominal()) and (try c(4)?.id == Tk.ephemeral() else false end) then
            prog.err(c, "can't specify ephemeral (^) in a type parameter constraint")
          end
        end
      end
    end
    for ch in n.children.values() do _typeparams_in(prog, ch) end

  fun _names_directly(c: Node, name: String): Bool =>
    match c.id
    | Tk.nominal() => try c(0)?.is_none() and (c(1)?.text == name) else false end
    | Tk.uniontype() | Tk.isecttype() =>
      for x in c.children.values() do if _names_directly(x, name) then return true end end
      false
    else false
    end

  fun _bare_body(prog: Program, e: Entity, n: Node) =>
    if n.id == Tk.k_this() then
      prog.err(n, "can't reference 'this' in a bare method")
      return
    end
    if (n.id == Tk.reference()) and (e.field(n.text) isnt None) then
      prog.err(n, "can't reference 'this' in a bare method")
      return
    end
    // An object literal's own this is its own.
    if n.id == Tk.k_object() then
      for ch in n.children.values() do _bare_object(prog, e, ch) end
      return
    end
    for ch in n.children.values() do _bare_body(prog, e, ch) end

  fun _bare_object(prog: Program, e: Entity, n: Node) =>
    """In an object literal: only the enclosing type's fields count."""
    if (n.id == Tk.reference()) and (e.field(n.text) isnt None) then
      prog.err(n, "can't reference 'this' in a bare method")
      return
    end
    for ch in n.children.values() do _bare_object(prog, e, ch) end

  fun _default_uses(prog: Program, n: Node, names: Set[String]) =>
    if (n.id == Tk.reference()) and names.contains(n.text) then
      prog.err(n, "can't reference a parameter in a default argument")
      return
    end
    // `f(x)`: f names a method (of this, or of an object literal).
    var first = true
    for ch in n.children.values() do
      if not (first and (n.id == Tk.call()) and (ch.id == Tk.reference())) then
        _default_uses(prog, ch, names)
      end
      first = false
    end

  fun _partial_apps(prog: Program, n: Node) =>
    if n.id == Tk.call() then
      try
        var f = n(0)?
        if f.id == Tk.qualify() then f = f(0)? end
        if (f.id == Tk.tilde()) and not n(3)?.is_none() then
          prog.err(n, "a partial application can't raise an error, so it "
            + "can't be marked with '?'; remove it")
        end
      end
    end
    for ch in n.children.values() do _partial_apps(prog, ch) end

  fun provides(prog: Program, e: Entity) =>
    """A type provides only traits and interfaces, or intersections of them."""
    try
      let ps = e.node(3)?
      if ps.is_none() then return end
      for pn in ps.children.values() do
        let before = prog.errors.size()
        let t = prog.resolve(pn, Scope(e.modl, e, None))
        if prog.errors.size() != before then continue end
        if not _provides_ok(t) then
          prog.err(pn, "invalid provides type. Can only be interfaces, traits "
            + "and intersects of those.")
        end
      end
    end

  fun _provides_ok(t: Type): Bool =>
    match t
    | let n: TNominal => (n.ent.kind == Tk.k_trait()) or (n.ent.kind == Tk.k_interface())
    | let i: TIsect =>
      for m in i.types.values() do if not _provides_ok(m) then return false end end
      true
    | let _: TError => true
    else false
    end

  fun guards(prog: Program, e: Entity) =>
    """
    ponyc's guard_shadows (Shanks's ⊢ᵐᵍ): a specialisation whose guard an
    earlier one's covers can never be chosen.
    """
    for m0 in e.method_order.values() do
      if m0.owner isnt e then continue end
      let gs = Array[(Method, Node)]
      for sp in m0.specs.values() do
        try
          let g = sp.node(7)?
          if not g.is_none() then gs.push((sp, g)) end
        end
      end
      var i: USize = 1
      while i < gs.size() do
        try
          (let mi, let gi) = gs(i)?
          var j: USize = 0
          while j < i do
            (let mj, let gj) = gs(j)?
            if _shadows(prog, e, mj, gj, mi, gi) then
              prog.err(gi, "specialization is unreachable because a previous "
                + "guard matches all the same types")
              break
            end
            j = j + 1
          end
        end
        i = i + 1
      end
    end

  fun _parts(g: Node): Array[Node] =>
    let out = Array[Node]
    for c in g.children.values() do out.push(c) end
    out

  fun _shadows(prog: Program, e: Entity, ma: Method, a: Node,
    mb: Method, b: Node): Bool
  =>
    """Whatever guard b (of mb) matches, guard a (of ma) does."""
    let ap = _parts(a)
    let bp = _parts(b)
    let a_or = (a.text == "or") and (ap.size() > 1)
    let b_or = (b.text == "or") and (bp.size() > 1)
    let a_and = (a.text != "or") and (ap.size() > 1)
    let b_and = (b.text != "or") and (bp.size() > 1)
    if b_or then
      // Each part of a later or is shadowed.
      var all = true
      for h in bp.values() do
        if not _shadows_sub(prog, e, ma, a, ap, a_or, a_and, mb, h) then
          all = false; break
        end
      end
      if all then return true end
    end
    if (bp.size() == 1) or b_and then
      try
        if bp.size() == 1 then
          return _shadows_sub(prog, e, ma, a, ap, a_or, a_and, mb, bp(0)?)
        end
      end
      if a_and and b_and then
        for h in ap.values() do
          var some = false
          for h' in bp.values() do
            if _single(prog, e, ma, h, mb, h') then some = true; break end
          end
          if not some then return false end
        end
        return true
      end
      if a_or then
        for h in ap.values() do
          for h' in bp.values() do
            if _single(prog, e, ma, h, mb, h') then return true end
          end
        end
        return false
      end
      if ap.size() == 1 then
        try
          for h' in bp.values() do
            if _single(prog, e, ma, ap(0)?, mb, h') then return true end
          end
        end
      end
    end
    false

  fun _shadows_sub(prog: Program, e: Entity, ma: Method, a: Node,
    ap: Array[Node], a_or: Bool, a_and: Bool, mb: Method, h: Node): Bool
  =>
    """Guard a shadows the single guard h."""
    if a_or then
      for x in ap.values() do if _single(prog, e, ma, x, mb, h) then return true end end
      false
    elseif a_and then
      false
    else
      try _single(prog, e, ma, ap(0)?, mb, h) else false end
    end

  fun _single(prog: Program, e: Entity, ma: Method, x: Node, mb: Method,
    y: Node): Bool
  =>
    """T <: σ shadows T <: σ′ if σ′ <: σ (no viewpoints)."""
    let before = prog.errors.size()
    let r = _single1(prog, e, ma, x, mb, y)
    // Resolving a guard here mustn't report: hoof's own limitations
    // (recursive aliases, say) then just mean no shadowing found.
    if prog.errors.size() != before then
      prog.errors.truncate(before)
      return false
    end
    r

  fun _single1(prog: Program, e: Entity, ma: Method, x: Node, mb: Method,
    y: Node): Bool
  =>
    try
      if not _same_subject(prog, e, ma, x(0)?, mb, y(0)?) then return false end
      if _has_lambda(x(1)?) or _has_lambda(y(1)?) then return false end
      let sx = prog.resolve(x(1)?, Scope(e.modl, e, ma))
      let sy = prog.resolve(y(1)?, Scope(e.modl, e, mb))
      if _viewed(sx) or _viewed(sy) then return false end
      if Types.has_param(sx) or Types.has_param(sy) then return false end
      if _has_anon(sx) or _has_anon(sy) then return false end
      // Something matching an interface needn't provide a trait.
      match (Types.lit(sx), Types.lit(sy))
      | (let tx: TNominal, let ty: TNominal)
        if (tx.ent.kind == Tk.k_trait()) and (ty.ent.kind == Tk.k_interface())
      => return false
      end
      Subtype.is_sub(prog, sy, sx)
    else false
    end

  fun _same_subject(prog: Program, e: Entity, ma: Method, a: Node,
    mb: Method, b: Node): Bool
  =>
    """The same type parameters: a method's by position, the type's by identity."""
    let ta = prog.resolve(a, Scope(e.modl, e, ma))
    let tb = prog.resolve(b, Scope(e.modl, e, mb))
    _same_param(ta, ma, tb, mb)

  fun _same_param(ta: Type, ma: Method, tb: Type, mb: Method): Bool =>
    match (ta, tb)
    | (let pa: TParam, let pb: TParam) =>
      if (pa.eph != pb.eph) or (pa.cap != pb.cap) then return false end
      if pa.param is pb.param then return true end
      var i: USize = 0
      while i < ma.typeparams.size() do
        try
          if (ma.typeparams(i)? is pa.param) then
            return try mb.typeparams(i)? is pb.param else false end
          end
        end
        i = i + 1
      end
      false
    | (let xa: TTuple, let xb: TTuple) =>
      if xa.elems.size() != xb.elems.size() then return false end
      var k: USize = 0
      while k < xa.elems.size() do
        try if not _same_param(xa.elems(k)?, ma, xb.elems(k)?, mb) then return false end end
        k = k + 1
      end
      true
    else false
    end

  fun _same_written(a: Node box, b: Node box): Bool =>
    if (a.id != b.id) or (a.text != b.text) or (a.children.size() != b.children.size())
    then return false end
    var i: USize = 0
    while i < a.children.size() do
      try if not _same_written(a.children(i)?, b.children(i)?) then return false end end
      i = i + 1
    end
    true

  fun _has_anon(t: Type): Bool =>
    """A lambda type (an anonymous interface), which may hide parameters."""
    match t
    | let n: TNominal =>
      if n.ent.anon_id != 0 then return true end
      for m in n.args.values() do if _has_anon(m) then return true end end
      false
    | let u: TUnion => for m in u.types.values() do if _has_anon(m) then return true end end; false
    | let i: TIsect => for m in i.types.values() do if _has_anon(m) then return true end end; false
    | let tu: TTuple => for m in tu.elems.values() do if _has_anon(m) then return true end end; false
    else false
    end

  fun _has_lambda(n: Node box): Bool =>
    if (n.id == Tk.lambdatype()) or (n.id == Tk.barelambdatype()) then return true end
    for c in n.children.values() do if _has_lambda(c) then return true end end
    false

  fun _viewed(t: Type): Bool =>
    match t
    | let _: TArrow => true
    | let u: TUnion => for m in u.types.values() do if _viewed(m) then return true end end; false
    | let i: TIsect => for m in i.types.values() do if _viewed(m) then return true end end; false
    | let tu: TTuple => for m in tu.elems.values() do if _viewed(m) then return true end end; false
    | let n: TNominal => for m in n.args.values() do if _viewed(m) then return true end end; false
    else false
    end

  fun _last(n: Node): Node =>
    var x = n
    while (x.id == Tk.seq()) and (x.children.size() > 0) do
      x = try x.children(x.children.size() - 1)? else return x end
    end
    x

  fun _final_return(body: Node): (String | None) =>
    let l = _last(body)
    if l.id == Tk.k_return() then return "method" end
    if l.id == Tk.k_with() then
      try if _last(l(1)?).id == Tk.k_return() then return "with" end end
    end
    None

  fun _is_tparam(t: Node, tps: Set[String]): Bool =>
    try (t.id == Tk.nominal()) and t(0)?.is_none() and tps.contains(t(1)?.text)
    else false end

  fun _subject(prog: Program, s: Node, tps: Set[String], what: String): Bool =>
    """⊢ⁱˢ: false once it has reported."""
    if _is_tparam(s, tps) then return true end
    if s.id == Tk.tupletype() then
      let seen = Set[String]
      for c in s.children.values() do
        if not _is_tparam(c, tps) then
          prog.err(s, "the subtype in an iftype " + what
            + " must be a type parameter or a tuple of type parameters")
          return false
        end
      end
      for c in s.children.values() do
        let nm = try c(1)?.text else "" end
        if seen.contains(nm) then
          prog.err(s, "the subtype in an iftype " + what
            + " names the type parameter '" + nm + "' more than once")
          return false
        end
        seen.set(nm)
      end
      return true
    end
    prog.err(s, "the subtype in an iftype " + what
      + " must be a type parameter or a tuple of type parameters")
    false

  fun _guard(prog: Program, g: Node, tps: Set[String]) =>
    if g.text == "or" then
      for c in g.children.values() do
        if not (try _is_tparam(c(0)?, tps) else false end) then
          prog.err(c, "the subtype in each branch of an iftype 'or' guard "
            + "must be a single type parameter")
          return
        end
      end
      return
    end
    for c in g.children.values() do
      try
        let s = c(0)?
        let t = c(1)?
        if not _subject(prog, s, tps, "guard") then continue end
        if s.id == Tk.tupletype() then
          if t.id != Tk.tupletype() then
            prog.err(c, "the subtype in an iftype guard is a tuple but the supertype is not")
          elseif s.children.size() != t.children.size() then
            prog.err(c, "the subtype and the supertype in an iftype guard "
              + "must have the same cardinality")
          end
        end
      end
    end

  fun _walk(prog: Program, n: Node, tps: Set[String], default: Bool) =>
    match n.id
    | Tk.k_object() | Tk.lambda() | Tk.barelambda() => return
    | Tk.fficall() =>
      if default then
        prog.err(n, "Can't call an FFI function in a default method or behavior")
      end
    | Tk.k_iftype() =>
      try
        let s = n(0)?
        let t = n(1)?
        if _subject(prog, s, tps, "condition") and (s.id == Tk.tupletype()) then
          if t.id != Tk.tupletype() then
            prog.err(n, "iftype subtype is a tuple but supertype isn't")
          elseif s.children.size() != t.children.size() then
            prog.err(n, "the subtype and the supertype in an iftype condition "
              + "must have the same cardinality")
          end
        end
      end
    | Tk.withelem() =>
      try
        if _has_dontcare(n(0)?) then
          prog.err(n, "_ isn't allowed for a variable in a with block")
        end
      end
    end
    for c in n.children.values() do _walk(prog, c, tps, default) end

  fun _has_dontcare(n: Node): Bool =>
    if n.id == Tk.dontcare() then return true end
    for c in n.children.values() do if _has_dontcare(c) then return true end end
    false

primitive FieldsDefined
  """
  ponyc's "field left undefined in constructor": every field with no
  initialiser must be assigned on every path through each constructor
  (a class or actor with none gets a `new create()` that assigns
  nothing).  A path that ends in a jump counts as assigning everything;
  where ponyc's flow analysis is finer this is lenient, never stricter.
  """
  fun apply(prog: Program, e: Entity) =>
    if not ((e.kind == Tk.k_class()) or (e.kind == Tk.k_actor())
      or (e.kind == Tk.k_struct()))
    then return end
    let need = Set[String]
    for f in e.fields.values() do
      if try f.node(2)?.is_none() else false end then need.set(f.name) end
    end
    if need.size() == 0 then return end
    var any_ctor = false
    for m in e.method_order.values() do
      if (m.kind != Tk.k_new()) or (m.owner isnt e) then continue end
      any_ctor = true
      try
        let body = m.node(6)?
        if body.is_none() then
          prog.err(m.node, "field left undefined in constructor")
          continue
        end
        match _defs(body, need)
        | let d: Set[String] =>
          for f in need.values() do
            if not d.contains(f) then
              prog.err(m.node, "field left undefined in constructor")
              break
            end
          end
        end
      end
    end
    if not any_ctor then prog.err(e.node, "field left undefined in constructor") end

  fun _defs(n: Node box, need: Set[String]): (Set[String] | None) =>
    """The fields n assigns on every path; None if every path jumps away."""
    match n.id
    | Tk.k_return() | Tk.k_error() | Tk.k_break() | Tk.k_continue()
    | Tk.k_compile_error() => return None
    | Tk.k_object() | Tk.lambda() | Tk.barelambda() => return Set[String]
    | Tk.assign() =>
      let d = try _seq([n.children(1)?], need) else Set[String] end
      match d
      | let s: Set[String] =>
        try _targets(n.children(0)?, s) end
        return s
      else return None
      end
    | Tk.k_if() | Tk.k_ifdef() =>
      try
        if n.children(2)?.is_none() then return _seq([n.children(0)?], need) end
        return _then(_seq([n.children(0)?], need),
          _meet(_defs(n.children(1)?, need), _defs(n.children(2)?, need)))
      end
    | Tk.k_iftype() =>
      try
        if n.children(3)?.is_none() then return Set[String] end
        return _meet(_defs(n.children(2)?, need), _defs(n.children(3)?, need))
      end
    | Tk.k_match() =>
      try
        var r: (Set[String] | None) = None
        var first = true
        for c in n.children(1)?.children.values() do
          let d = try _defs(c.children(2)?, need) else Set[String] end
          r = if first then d else _meet(r, d) end
          first = false
        end
        if not n.children(2)?.is_none() then
          r = if first then _defs(n.children(2)?, need) else _meet(r, _defs(n.children(2)?, need)) end
          first = false
        end
        if first then r = Set[String] end
        return _then(_seq([n.children(0)?], need), r)
      end
    | Tk.k_while() =>
      // The body ran (and left by its end or a jump), or the else did.
      try
        let e = if n.children(2)?.is_none() then Set[String]
          else _defs(n.children(2)?, need) end
        return _then(_seq([n.children(0)?], need),
          _meet(_defs(n.children(1)?, need), e))
      end
    | Tk.k_for() =>
      try
        let e = if n.children(3)?.is_none() then Set[String]
          else _defs(n.children(3)?, need) end
        return _then(_seq([n.children(1)?], need),
          _meet(_defs(n.children(2)?, need), e))
      end
    | Tk.k_repeat() =>
      try return _seq([n.children(0)?; n.children(1)?], need) end
    | Tk.k_try() =>
      try
        let after = if n.children(2)?.is_none() then Set[String] else _defs(n.children(2)?, need) end
        let mid = if n.children(1)?.is_none() then _defs(n.children(0)?, need)
          else _meet(_defs(n.children(0)?, need), _defs(n.children(1)?, need)) end
        return _then(mid, after)
      end
    end
    let cs = Array[Node box]
    for c in n.children.values() do cs.push(c) end
    _seq(cs, need)

  fun _seq(ns: Array[Node box] box, need: Set[String]): (Set[String] | None) =>
    var s: (Set[String] | None) = Set[String]
    for c in ns.values() do
      s = _then(s, _defs(c, need))
      if s is None then return None end
    end
    s

  fun _then(a: (Set[String] | None), b: (Set[String] | None)): (Set[String] | None) =>
    match (a, b)
    | (let x: Set[String], let y: Set[String]) =>
      let r = Set[String]
      for v in x.values() do r.set(v) end
      for v in y.values() do r.set(v) end
      r
    else None
    end

  fun _meet(a: (Set[String] | None), b: (Set[String] | None)): (Set[String] | None) =>
    match (a, b)
    | (None, _) => b
    | (_, None) => a
    | (let x: Set[String], let y: Set[String]) =>
      let r = Set[String]
      for v in x.values() do if y.contains(v) then r.set(v) end end
      r
    end

  fun _targets(l: Node box, s: Set[String]) =>
    match l.id
    | Tk.reference() => s.set(l.text)
    | Tk.dot() =>
      try if l.children(0)?.id == Tk.k_this() then s.set(l.children(1)?.text) end end
    | Tk.tuple() | Tk.seq() =>
      for c in l.children.values() do _targets(c, s) end
    end
