use "collections"
use "../sexp"

primitive Format4
  """
  Format 4 of the rule file (Shanks's rules-format-4.md) abbreviates
  format 3; a file of format 4 is read by writing each abbreviation out,
  as Shanks's shanks-rules-format4-down does, and then reading the
  format 3 it gives (Format3):

  - `(= A B)`, `(≠ A B)`, `(∈ X L)`, `(∉ X L)`: equal? and member;
    `(eq? A B)` and `(memq X L)`: eqv? and memv;
  - `(case X ((K...) E)... [(else E)])`: a cond of member tests;
  - the binder forms `(W X ∈ L E)` (find, filter, remove, map, any,
    every), X a name or a pattern of names: `(W (fn (X) E) L)`, and
    `(first (filter ...))` for find;
  - a judgment of one output used as an expression: `(first (J ...))`;
  - a table called by name: a search of `(table-rows 'T)`;
  - `(Γ PART [KEY])`, `(set-Γ PART V)`, `(Δ N)`, `(dom Δ)`,
    `(builtin T)`, the names some operations take quoted;
  - `(when E...)`, several, and `(unless E)`, as premises;
  - the vocabulary's templates, as arities.
  """
  fun version(forms: Array[SExp] val): I64 => Format3.version(forms)

  fun down(forms: Array[SExp] val): Array[SExp] val ? =>
    """The forms of a format 4 file as format 3 writes them."""
    if version(forms) != 4 then return forms end
    let st = _Down
    for f in forms.values() do
      match f
      | let l: SList if Format3._is_judgment(l) =>
        let sig = _signature(l)?
        let name = (sig(0)? as SSym).name
        var arrow: (USize | None) = None
        var k: USize = 0
        while k < sig.size() do
          match sig(k)? | let s: SSym if s.name == "→" => arrow = k end
          k = k + 1
        end
        let outs = Array[USize]
        match arrow
        | let a: USize =>
          let n = sig.size() - a - 1
          var i: USize = 0
          while i < n do outs.push((a - 1) + i); i = i + 1 end
        end
        st.judgments(name) = (outs.size(), outs)
      | let l: SList if l.head_is("table") =>
        let cols = l(3)? as SList
        var arrow: (USize | None) = None
        var k: USize = 0
        while k < cols.size() do
          match cols(k)? | let s: SSym if s.name == "→" => arrow = k end
          k = k + 1
        end
        let nkeys = match arrow | let a: USize => a else cols.size() end
        let nouts = match arrow | let a: USize => cols.size() - a - 1 else 0 end
        let rest = if nouts > 0 then
            match cols(cols.size() - 1)?
            | let s: SSym => s.name.contains("...")
            else false
            end
          else false end
        st.tables((l(1)? as SSym).name) = (nkeys, nouts, rest)
      end
    end
    let out = recover trn Array[SExp] end
    for f in forms.values() do
      match f
      | let l: SList if l.head_is("format") =>
        out.push(_list([SSym("format"); SInt(3)], l.line))
      | let l: SList if l.head_is("vocabulary") => out.push(_vocabulary(l)?)
      | let l: SList if l.head_is("table") =>
        let cols = Array[SExp]
        for c in (l(3)? as SList).items.values() do
          match c | let s: SSym if s.name == "→" => None else cols.push(c) end
        end
        let parts = Array[SExp]
        parts.push(l(0)?); parts.push(l(1)?); parts.push(l(2)?)
        parts.push(_from(cols, l.line))
        var i: USize = 4
        while i < l.size() do parts.push(l(i)?); i = i + 1 end
        out.push(_from(parts, l.line))
      | let l: SList if l.head_is("operation") => out.push(_operation(l)?)
      | let l: SList if Format3._is_judgment(l) =>
        let parts = Array[SExp]
        for x in l.items.values() do
          match x
          | let r: SList if r.head_is("rule") => parts.push(_rule(st, r)?)
          else parts.push(x)
          end
        end
        out.push(_from(parts, l.line))
      else out.push(f)
      end
    end
    consume out

  // ---- Building lists ----

  fun _list(xs: Array[SExp] box, line: USize = 0): SList =>
    _from(xs, line)

  fun _from(xs: Array[SExp] box, line: USize = 0): SList =>
    let a = recover trn Array[SExp] end
    for x in xs.values() do a.push(x) end
    SList(consume a, None, line)

  fun _q(x: SExp): SExp => _list([SSym("quote"); x])

  fun _is(x: SExp, name: String): Bool =>
    match x | let s: SSym => s.name == name else false end

  fun _signature(l: SList): SList ? =>
    var i: USize = 0
    while not _is(l(i)?, "judgment") do i = i + 1 end
    match l(i + 1)?
    | let s: SSym => l(i + 2)? as SList
    else l(i + 1)? as SList
    end

  // ---- Forms ----

  fun _operation(l: SList): SExp ? =>
    var name = (l(1)? as SSym).name
    let from: USize = match l(2)? | let _: SSym => 3 else 2 end
    if name == "Γ" then name = "gamma" elseif name == "set-Γ" then name = "set-gamma" end
    let parts = Array[SExp]
    parts.push(SSym("operation"))
    parts.push(SSym(name))
    var i = from
    while i < l.size() do
      let x = l(i)?
      match x
      | let a: SList if (name == "gamma") and a.head_is("arity") =>
        parts.push(_list([SSym("arity"); SInt(1); SInt(1)], a.line))
      else parts.push(x)
      end
      i = i + 1
    end
    _from(parts, l.line)

  fun _vocabulary(l: SList): SExp ? =>
    """
    Each word's templates, ((WORD ARG...) DESCRIPTION), as format 3's
    (WORD ARITY DESCRIPTION); the words format 4 adds are written out,
    and format 3's comparisons are offered in their place.
    """
    let skip = ["≠"; "∈"; "∉"; "eq?"; "memq"; "case"; "find"; "builtin"; "Δ"; "dom"]
    let binders = ["find"; "filter"; "remove"; "map"; "any"; "every"]
    let order = Array[String]
    let entries = Map[String, Array[(SList, String)]]
    var i: USize = 1
    while i < l.size() do
      let e = l(i)? as SList
      let tpl = e(0)? as SList
      let w = (tpl(0)? as SSym).name
      let d = (e(1)? as SStr).value
      if not entries.contains(w) then
        order.push(w)
        entries(w) = Array[(SList, String)]
      end
      entries(w)?.push((tpl, d))
      i = i + 1
    end
    let parts = Array[SExp]
    parts.push(SSym("vocabulary"))
    for w in order.values() do
      if _hasstr(skip, w) then continue end
      let es = entries(w)?
      var dots = false
      var lo = USize.max_value()
      var hi: USize = 0
      let desc = String
      for (tpl, d) in es.values() do
        let n = tpl.size() - 1
        lo = lo.min(n)
        hi = hi.max(n)
        for x in tpl.items.values() do if _is(x, "...") then dots = true end end
        if desc.size() > 0 then desc.append("; ") end
        desc.append(SPrint(tpl))
        desc.append(": ")
        desc.append(d)
      end
      let arity: SExp =
        if _hasstr(binders, w) then SInt(2)
        elseif dots then SSym("n")
        elseif lo != hi then _list([SInt(lo.i128()); SInt(hi.i128())])
        else SInt(lo.i128()) end
      parts.push(_list([SSym(w); arity; SStr(desc.clone())], l.line))
    end
    for (w, d) in [("equal?", "structural equality"); ("member", "membership, by equal?")
      ("eqv?", "identity, or equal symbols and numbers"); ("memv", "membership, by eqv?")
    ].values() do
      if not entries.contains(w) then parts.push(_list([SSym(w); SInt(2); SStr(d)])) end
    end
    _from(parts, l.line)

  // ---- Rules ----

  fun _rule(st: _Down, r: SList): SExp ? =>
    let parts = Array[SExp]
    parts.push(r(0)?)
    parts.push(r(1)?)
    var i: USize = 2
    while i < (r.size() - 1) do
      parts.push(_premise(st, r(i)?)?)
      i = i + 1
    end
    parts.push(_conclusion(st, r(r.size() - 1)? as SList)?)
    _from(parts, r.line)

  fun _conclusion(st: _Down, c: SList): SExp ? =>
    let outs = try st.judgments((c(0)? as SSym).name)?._2 else Array[USize] end
    let parts = Array[SExp]
    parts.push(c(0)?)
    var i: USize = 1
    while i < c.size() do
      parts.push(if _has(outs, i - 1) then _expr(st, c(i)?)? else c(i)? end)
      i = i + 1
    end
    _from(parts, c.line)

  fun _premise(st: _Down, p: SExp): SExp ? =>
    let l = match p
      | let l': SList => l'
      | let s: SSym if Format3._is_line(s.name) => return p
      else error
      end
    let h = try (l(0)? as SSym).name else "" end
    match h
    | "when" =>
      if l.size() > 2 then
        let a = Array[SExp]
        a.push(SSym("and"))
        var i: USize = 1
        while i < l.size() do a.push(_expr(st, l(i)?)?); i = i + 1 end
        _list([SSym("when"); _from(a, l.line)], l.line)
      else
        _list([SSym("when"); _expr(st, l(1)?)?], l.line)
      end
    | "if" => _list([SSym("if"); _expr(st, l(1)?)?], l.line)
    | "unless" =>
      _list([SSym("if"); _list([SSym("not"); _expr(st, l(1)?)?])], l.line)
    | "≡" => _list([l(0)?; l(1)?; _expr(st, l(2)?)?], l.line)
    | "¬" =>
      let a = Array[SExp]
      a.push(l(0)?)
      var i: USize = 1
      while i < l.size() do a.push(_premise(st, l(i)?)?); i = i + 1 end
      _from(a, l.line)
    | "∀" | "∃" =>
      let a = Array[SExp]
      a.push(l(0)?); a.push(l(1)?); a.push(l(2)?)
      a.push(_expr(st, l(3)?)?)
      var i: USize = 4
      while i < l.size() do a.push(_premise(st, l(i)?)?); i = i + 1 end
      _from(a, l.line)
    | "do" =>
      let a = Array[SExp]
      a.push(l(0)?)
      var i: USize = 1
      while i < l.size() do a.push(_expr(st, l(i)?)?); i = i + 1 end
      _from(a, l.line)
    | "with" =>
      let bs = Array[SExp]
      for b in (l(1)? as SList).items.values() do
        let bl = b as SList
        bs.push(_list([bl(0)?; _expr(st, bl(1)?)?], bl.line))
      end
      let a = Array[SExp]
      a.push(l(0)?)
      a.push(_from(bs, l.line))
      var i: USize = 2
      while i < l.size() do a.push(_premise(st, l(i)?)?); i = i + 1 end
      _from(a, l.line)
    | "expect" =>
      let a = Array[SExp]
      a.push(l(0)?)
      a.push(_premise(st, l(1)?)?)
      a.push(l(2)?)
      var i: USize = 3
      while i < l.size() do a.push(_expr(st, l(i)?)?); i = i + 1 end
      _from(a, l.line)
    else
      // A judgment: its inputs are expressions, its outputs patterns.
      let outs = st.judgments(h)?._2
      let a = Array[SExp]
      a.push(l(0)?)
      var i: USize = 1
      while i < l.size() do
        a.push(if _has(outs, i - 1) then l(i)? else _expr(st, l(i)?)? end)
        i = i + 1
      end
      _from(a, l.line)
    end

  // ---- Expressions ----

  fun _name_at(h: String): (USize | None) =>
    match h
    | "Γ" | "set-Γ" | "context" | "table-rows" | "note" | "builtin" => 0
    | "entity-part" | "method-part" | "local-part" | "node-part" => 1
    else None
    end

  fun _binder(l: SList): Bool =>
    try
      let h = (l(0)? as SSym).name
      (l.size() == 5) and _is(l(2)?, "∈") and
        ((h == "find") or (h == "filter") or (h == "remove") or (h == "map")
          or (h == "any") or (h == "every"))
    else false end

  fun _expr(st: _Down, e: SExp): SExp ? =>
    let l = match e | let l': SList => l' else return e end
    if l.size() == 0 then return e end
    let h = match l(0)? | let s: SSym => s.name else return _map(st, l)? end
    // An operation's name arguments, quoted.
    let args = Array[SExp]
    var i: USize = 1
    let at = _name_at(h)
    while i < l.size() do
      let a = l(i)?
      match at
      | let n: USize if n == (i - 1) =>
        match a
        | let _: SSym => args.push(_q(a))
        else error   // a name argument that isn't a name
        end
      else args.push(a)
      end
      i = i + 1
    end
    match h
    | "quote" => e
    | "function" => e
    | "fn" => _list([l(0)?; l(1)?; _expr(st, l(2)?)?], l.line)
    | "=" => _call("equal?", _subs(st, args)?, l.line)
    | "≠" => _list([SSym("not"); _call("equal?", _subs(st, args)?, l.line)], l.line)
    | "∈" =>
      _list([SSym("if"); _call("member", _subs(st, args)?, l.line); SSym("t"); SSym("nil")],
        l.line)
    | "∉" => _list([SSym("not"); _call("member", _subs(st, args)?, l.line)], l.line)
    | "eq?" => _call("eqv?", _subs(st, args)?, l.line)
    | "memq" => _call("memv", _subs(st, args)?, l.line)
    | "case" =>
      let x = _expr(st, args(0)?)?
      let cs = Array[SExp]
      cs.push(SSym("cond"))
      var k: USize = 1
      while k < args.size() do
        let c = args(k)? as SList
        if _is(c(0)?, "else") then
          cs.push(_list([SSym("else"); _expr(st, c(1)?)?], c.line))
        else
          cs.push(_list([_list([SSym("member"); x; _q(c(0)?)]); _expr(st, c(1)?)?], c.line))
        end
        k = k + 1
      end
      _from(cs, l.line)
    | "cond" =>
      let cs = Array[SExp]
      cs.push(l(0)?)
      for c in args.values() do cs.push(_map(st, c as SList)?) end
      _from(cs, l.line)
    | "Γ" =>
      if args.size() > 1 then
        let v = st.fresh()
        let part = ((args(0)? as SList)(1)? as SSym).name
        let key: SExp = if part == "env" then
            _list([SSym("local-part"); v; _q(SSym("name"))])
          else _list([SSym("first"); v]) end
        let test = _list([SSym("equal?"); key; _expr(st, args(1)?)?])
        let fn' = _list([SSym("fn"); _list([v]); test])
        _list([SSym("first"); _list([SSym("filter"); fn'
          _list([SSym("gamma"); _q(SSym(part))])])], l.line)
      else
        _list([SSym("gamma"); args(0)?], l.line)
      end
    | "set-Γ" => _list([SSym("set-gamma"); args(0)?; _expr(st, args(1)?)?], l.line)
    | "Δ" =>
      let v = st.fresh()
      let test = _list([SSym("equal?"); _list([SSym("first"); v]); _expr(st, args(0)?)?])
      _list([SSym("rest"); _list([SSym("first"); _list([SSym("filter")
        _list([SSym("fn"); _list([v]); test])
        _list([SSym("gamma"); _q(SSym("tparams"))])])])], l.line)
    | "dom" =>
      _list([SSym("map"); _list([SSym("function"); SSym("first")])
        _list([SSym("gamma"); _q(SSym("tparams"))])], l.line)
    | "builtin" =>
      let n = (args(0)? as SList)(1)?
      _list([SSym("if"); _list([SSym("entity"); _q(n)])
        _q(_list([SSym("nom"); n; SSym("nil"); SSym("val"); SSym("nil")]))
        _q(_list([SSym("unknown")]))], l.line)
    else
      if _binder(l) then return _binder_down(st, l)? end
      if st.tables.contains(h) then return _table_call(st, h, _subs(st, args)?, l.line)? end
      let call = _call(h, _subs(st, args)?, l.line)
      try
        if st.judgments(h)?._1 == 1 then return _list([SSym("first"); call], l.line) end
      end
      call
    end

  fun _has(a: Array[USize] box, v: USize): Bool =>
    for x in a.values() do if x == v then return true end end
    false

  fun _hasstr(a: Array[String] box, v: String): Bool =>
    for x in a.values() do if x == v then return true end end
    false

  fun _subs(st: _Down, xs: Array[SExp] box): Array[SExp] ? =>
    let out = Array[SExp]
    for x in xs.values() do out.push(_expr(st, x)?) end
    out

  fun _call(h: String, args: Array[SExp] box, line: USize): SList =>
    let a = Array[SExp]
    a.push(SSym(h))
    for x in args.values() do a.push(x) end
    _from(a, line)

  fun _map(st: _Down, l: SList): SList ? =>
    let a = Array[SExp]
    for x in l.items.values() do a.push(_expr(st, x)?) end
    let tail = match l.tail | let t: SExp => _expr(st, t)? else None end
    let items = recover trn Array[SExp] end
    for x in a.values() do items.push(x) end
    SList(consume items, tail, l.line)

  fun _table_call(st: _Down, name: String, args: Array[SExp] box, line: USize): SExp ? =>
    (let _, let outs, let rest) = st.tables(name)?
    let v = st.fresh()
    let conj = Array[SExp]
    conj.push(SSym("and"))
    var i: USize = 0
    for a in args.values() do
      conj.push(_list([SSym("equal?"); _list([SSym("nth"); SInt(i.i128()); v]); a]))
      i = i + 1
    end
    let row = _list([SSym("first"); _list([SSym("filter")
      _list([SSym("fn"); _list([v]); _from(conj)])
      _list([SSym("table-rows"); _q(SSym(name))])])])
    let rests = {(row': SExp, n: USize): SExp =>
      var x = row'
      var k: USize = 0
      while k < n do x = Format4._list([SSym("rest"); x]); k = k + 1 end
      x }
    if outs == 0 then
      _list([SSym("if"); row; SSym("t"); SSym("nil")], line)
    elseif (outs == 1) and rest then
      rests(row, args.size())
    elseif outs == 1 then
      _list([SSym("nth"); SInt(args.size().i128()); row], line)
    else
      let vals = Array[SExp]
      vals.push(SSym("list"))
      var k: USize = 0
      while k < outs do
        vals.push(if rest and (k == (outs - 1)) then rests(row, args.size() + k)
          else _list([SSym("nth"); SInt((args.size() + k).i128()); row]) end)
        k = k + 1
      end
      _list([SSym("if"); row; _from(vals); SSym("nil")], line)
    end

  fun _binder_down(st: _Down, l: SList): SExp ? =>
    """(W PATTERN ∈ L BODY) as (W (fn (X) BODY′) L)."""
    let w = (l(0)? as SSym).name
    let pat = l(1)?
    let lst = _expr(st, l(3)?)?
    (let var', let body) = match pat
      | let s: SSym => (s, _expr(st, l(4)?)?)
      else
        let v = st.fresh()
        (v, _expr(st, _subst(l(4)?, _accessors(pat, v)))?)
      end
    let f = _list([SSym("fn"); _list([var']); body])
    if w == "find" then
      _list([SSym("first"); _list([SSym("filter"); f; lst])], l.line)
    else
      _list([SSym(w); f; lst], l.line)
    end

  fun _accessors(p: SExp, v: SSym): Map[String, SExp] =>
    """For the binder pattern p taking apart v, each name's accessor."""
    let out = Map[String, SExp]
    match p
    | let l: SList =>
      var path: SExp = v
      var i: USize = 0
      for x in l.items.values() do
        match x
        | let s: SSym if (s.name != "_") and (s.name != "nil") =>
          out(s.name) = match i
            | 0 => _list([SSym("first"); v])
            | 1 => _list([SSym("second"); v])
            else _list([SSym("nth"); SInt(i.i128()); v])
            end
        end
        path = _list([SSym("rest"); path])
        i = i + 1
      end
      match l.tail
      | let s: SSym if s.name != "_" => out(s.name) = path
      end
    end
    out

  fun _names(p: SExp, out: Array[String]) =>
    match p
    | let s: SSym => if (s.name != "_") and (s.name != "nil") then out.push(s.name) end
    | let l: SList =>
      for x in l.items.values() do _names(x, out) end
      match l.tail | let t: SExp => _names(t, out) end
    end

  fun _subst(e: SExp, alist: Map[String, SExp] box): SExp =>
    """e with the free names in alist replaced, minding quotes and binders."""
    match e
    | let s: SSym => try alist(s.name)? else e end
    | let l: SList =>
      if l.size() == 0 then return e end
      if l.head_is("quote") then return e end
      if l.head_is("fn") then
        try
          let inner = Map[String, SExp]
          let bound = Array[String]
          _names(l(1)?, bound)
          for (k, v) in alist.pairs() do
            if not _hasstr(bound, k) then inner(k) = v end
          end
          return _list([l(0)?; l(1)?; _subst(l(2)?, inner)], l.line)
        end
      end
      if _binder(l) then
        try
          let inner = Map[String, SExp]
          let bound = Array[String]
          _names(l(1)?, bound)
          for (k, v) in alist.pairs() do
            if not _hasstr(bound, k) then inner(k) = v end
          end
          return _list([l(0)?; l(1)?; l(2)?; _subst(l(3)?, alist); _subst(l(4)?, inner)],
            l.line)
        end
      end
      let items = recover trn Array[SExp] end
      for x in l.items.values() do items.push(_subst(x, alist)) end
      let tail = match l.tail | let t: SExp => _subst(t, alist) else None end
      SList(consume items, tail, l.line)
    else e
    end

class _Down
  """While writing format 4 out: the judgments and tables, and a counter."""
  // name -> (number of outputs, the argument indices of the outputs)
  let judgments: Map[String, (USize, Array[USize])] = Map[String, (USize, Array[USize])]
  // name -> (key columns, output columns, whether the last takes the rest)
  let tables: Map[String, (USize, USize, Bool)] = Map[String, (USize, USize, Bool)]
  var _n: USize = 0

  new create() => None

  fun ref fresh(): SSym =>
    _n = _n + 1
    SSym("υ" + _n.string() + "₄")
