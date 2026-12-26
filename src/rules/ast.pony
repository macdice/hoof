// hoof's parse trees as Shanks's: the shapes shanks-parser.el builds for
// expressions and types (its header lists them), which the rules of
// spec/pony-0.78.2/pony-0.78.2.rules match.  What Shanks's parser records about a node
// beyond its shape (a capability written on it, a call marked partial, a
// lambda's type parameters...) is kept beside it, in `info`, keyed by the
// node, for the host's node-part.

use "collections"
use "../sexp"
use "../syntax"

class RuleAst
  // What the parser recorded about each node: (KEY, VALUE) pairs, KEY one
  // of cap, partial, intrinsic, tparams, bare.
  let info: MapIs[SList, Array[(String, SExp)]] = MapIs[SList, Array[(String, SExp)]]
  // The package aliases the module's use clauses name.
  let aliases: Set[String] = Set[String]
  var _objects: USize = 0
  // Where each expression, field, method and entity starts: its line.
  let lines: MapIs[SList, USize] = MapIs[SList, USize]
  // Each method's and entity's annotations, as a list of symbols, and
  // each entity's written default capability.
  let annotations: MapIs[SList, SExp] = MapIs[SList, SExp]
  let entity_caps: MapIs[SList, SExp] = MapIs[SList, SExp]
  // Object literals' entities as they are made, for the host to know by
  // name ($objectN, as Shanks's shanks-object-entities).
  let objects: Array[SList] = Array[SList]
  // The type parameters in scope, innermost first: (NAME CONSTRAINT DEFAULT).
  var scope_tparams: Array[SExp] = Array[SExp]
  var _objects_made: USize = 0
  // The file each written type's name is written in (by the name's own
  // symbol), so that it means there what it means there, wherever the
  // rules look at it from.
  var file: String = ""
  let type_files: MapIs[SSym, String] = MapIs[SSym, String]

  new create() => None

  // ---- Building ----

  fun nilv(): SExp => SSym("nil")
  fun sym(s: String): SExp => SSym(s)

  fun list(xs: Array[SExp] val): SExp =>
    if xs.size() == 0 then nilv() else SList(xs, None, 0) end

  fun pair(a: SExp, b: SExp): SExp =>
    """(A . B): a list whose first element is A and rest B."""
    // A node with recorded facts keeps its identity, as the tail.
    match b
    | let bl: SList if info.contains(bl) => return SList(recover val [as SExp: a] end, bl, 0)
    end
    match b
    | let bl: SList if bl.tail is None =>
      let out = recover trn Array[SExp] end
      out.push(a)
      for x in bl.items.values() do out.push(x) end
      SList(consume out, None, 0)
    | let bl: SList =>
      // A dotted list (X ... . T): (A X ... . T).
      let out = recover trn Array[SExp] end
      out.push(a)
      for x in bl.items.values() do out.push(x) end
      SList(consume out, bl.tail, 0)
    | let bs: SSym if bs.nil => SList(recover val [as SExp: a] end, None, 0)
    else SList(recover val [as SExp: a] end, b, 0)
    end


  fun cons(a: SExp, b: SExp): SExp =>
    """
    (A . B) where B is a node: B keeps its identity, as the tail, as in a
    cons, so that what is recorded about it is found again from the
    rest of the list.
    """
    match b
    | let bl: SList if bl.items.size() > 0 => SList(recover val [as SExp: a] end, bl, 0)
    else pair(a, b)
    end

  fun l1(a: SExp): SExp => list(recover val [as SExp: a] end)
  fun l2(a: SExp, b: SExp): SExp => list(recover val [as SExp: a; b] end)
  fun l3(a: SExp, b: SExp, c: SExp): SExp => list(recover val [as SExp: a; b; c] end)
  fun l4(a: SExp, b: SExp, c: SExp, d: SExp): SExp => list(recover val [as SExp: a; b; c; d] end)
  fun l5(a: SExp, b: SExp, c: SExp, d: SExp, e: SExp): SExp =>
    list(recover val [as SExp: a; b; c; d; e] end)
  fun l6(a: SExp, b: SExp, c: SExp, d: SExp, e: SExp, f: SExp): SExp =>
    list(recover val [as SExp: a; b; c; d; e; f] end)
  fun l11(a: SExp, b: SExp, c: SExp, d: SExp, e: SExp, f: SExp, g: SExp,
    h: SExp, i: SExp, j: SExp, k: SExp): SExp
  =>
    list(recover val [as SExp: a; b; c; d; e; f; g; h; i; j; k] end)

  fun ref note(x: SExp, key: String, value: SExp): SExp =>
    match x
    | let l: SList =>
      try info(l)?.push((key, value)) else
        let a = Array[(String, SExp)]
        a.push((key, value))
        info(l) = a
      end
    end
    x

  fun _is_none(n: Node box): Bool => n.id == Tk.none()

  fun _kid(n: Node box, i: USize): Node box ? => n.children(i)?

  // ---- Types ----

  fun ref typ(n: Node box): SExp =>
    """A written type, or nil for none."""
    try
      match Names(n.id)
      | "-" => nilv()
      | "nominal" =>
        // [package, name, typeargs, cap, ephemeral]
        let pkg = _kid(n, 0)?
        let name = _kid(n, 1)?.text
        let full: String val = if _is_none(pkg) then name else pkg.text + "." + name end
        let s = SSym(full)
        type_files(s) = file
        let t = l3(sym("nom"), s, _types(_kid(n, 2)?))
        _cap_note(t, _kid(n, 3)?, _kid(n, 4)?)
      | "uniontype" => _tagged("union", n)
      | "isecttype" => _tagged("isect", n)
      | "tupletype" => _tagged("ttuple", n)
      | "arrowtype" =>
        l3(sym("arrow"), typ(_kid(n, 0)?), typ(_kid(n, 1)?))
      | "thistype" => l1(sym("thistype"))
      | "lambdatype" | "barelambdatype" =>
        // [cap, name, typeparams, params (types), return, partial, objcap, eph]
        let bare = n.id == Tk.barelambdatype()
        let ts = _types(_kid(n, 3)?)
        let ret = typ(_kid(n, 4)?)
        let t = _cap_note(l3(sym("lambdatype"), ts, ret), _kid(n, 6)?, _kid(n, 7)?)
        if bare then note(t, "bare", sym("t")) end
        if _is_none(_kid(n, 2)?) then
          note(t, "entity", _lambdatype_entity(n, ts, ret, bare)?)
        end
        t
      else
        // A capability on its own, as in a constraint.
        if Tk.is_cap(n.id) or Tk.is_gencap(n.id) then
          // A capability written as a type: Shanks keeps its name.
          l2(sym("cap"), SStr(_cap_name(n)))
        else
          l2(sym("??type"), sym(Names(n.id)))
        end
      end
    else nilv()
    end

  fun ref _lambdatype_entity(n: Node box, ts: SExp, ret: SExp, bare: Bool): SExp ? =>
    """
    shanks--lambdatype-entity: the interface ponyc's sugar pass makes of
    a lambda type, $lambdaN with one apply, over the type parameters in
    scope that it names.
    """
    let names = Array[String]
    _nom_names(ts, names)
    _nom_names(ret, names)
    let tps = recover trn Array[SExp] end
    let seen = Array[String]
    for tp in scope_tparams.values() do
      let name = try (V.elements(tp)?(0)? as SSym).name else continue end
      if seen.contains(name, {(a: String, b: String): Bool => a == b }) then continue end
      seen.push(name)
      if names.contains(name, {(a: String, b: String): Bool => a == b }) then tps.push(tp) end
    end
    let params = recover trn Array[SExp] end
    var i: USize = 1
    for t in V.elements(ts)?.values() do
      params.push(l3(sym("p" + i.string()), t, nilv()))
      i = i + 1
    end
    let partial: SExp = if _is_none(_kid(n, 5)?) then nilv() else sym("t") end
    let m = l11(sym("method"), sym("fun"), sym("apply"), nilv(), if bare then sym("t") else nilv() end,
      nilv(), list(consume params), ret, partial, nilv(), nilv())
    _at(m, n)
    _objects_made = _objects_made + 1
    let tpl = list(consume tps)
    let name = sym("$lambda" + _objects_made.string())
    let e = list(recover val [as SExp: SSym("entity"); SSym("interface"); name; tpl
      SSym("nil"); SSym("nil"); SSym("nil"); m] end)
    match e
    | let l: SList =>
      entity_caps(l) = sym(if bare then "val" else "ref" end)
      objects.push(l)
    end
    _at(e, n)

  fun _nom_names(x: SExp, out: Array[String]) =>
    match x
    | let l: SList =>
      try
        if ((l(0)? as SSym).name == "nom") and V.is_false(l(2)?) then
          out.push((l(1)? as SSym).name)
        end
      end
      for y in l.items.values() do _nom_names(y, out) end
    end

  fun ref _tagged(head: String, n: Node box): SExp =>
    let out = recover trn Array[SExp] end
    out.push(sym(head))
    for c in n.children.values() do out.push(typ(c)) end
    list(consume out)

  fun ref _types(n: Node box): SExp =>
    """A list of types (type arguments, parameter types), nil if none."""
    if _is_none(n) then return nilv() end
    let out = recover trn Array[SExp] end
    for c in n.children.values() do out.push(typ(c)) end
    list(consume out)

  fun _cap_name(n: Node box): String =>
    """A capability's name; a set's as the rule file spells it (:read)."""
    match n.id
    | Tk.cap_read() => ":read" | Tk.cap_send() => ":send"
    | Tk.cap_share() => ":share" | Tk.cap_alias() => ":alias"
    | Tk.cap_any() => ":any"
    else Names(n.id)
    end

  fun ref _cap_note(t: SExp, cap: Node box, eph: Node box): SExp =>
    """A type's written capability and ephemerality, as (CAP . EPH)."""
    let c: SExp = if _is_none(cap) then nilv() else sym(_cap_name(cap)) end
    let e: SExp = if _is_none(eph) then nilv() else sym(Names(eph.id)) end
    if _is_none(cap) and _is_none(eph) then return t end
    note(t, "cap", pair(c, e))

  // ---- Expressions ----

  fun ref expr(n: Node box): SExp =>
    let x = try _expr(n)? else l2(sym("??expr"), sym(Names(n.id))) end
    _annotations(x, n)
    _at(x, n)

  fun ref _at(x: SExp, n: Node box): SExp =>
    match x
    | let l: SList if not lines.contains(l) => lines(l) = n.line
    end
    x

  fun ref _annotations(x: SExp, n: Node box) =>
    match (x, n.annotations)
    | (let l: SList, let a: Array[String] box) =>
      let out = recover trn Array[SExp] end
      for s in a.values() do out.push(sym(s)) end
      annotations(l) = list(consume out)
    end

  fun ref _seq_body(n: Node box): SExp =>
    """A sequence: its one expression, or (seq E...)."""
    if _is_none(n) then return nilv() end
    if (Names(n.id) == "seq") then
      if n.children.size() == 1 then
        try return expr(n.children(0)?) end
      end
      let out = recover trn Array[SExp] end
      out.push(sym("seq"))
      for c in n.children.values() do out.push(expr(c)) end
      return list(consume out)
    end
    expr(n)

  fun ref _opt(n: Node box): SExp => if _is_none(n) then nilv() else _seq_body(n) end

  fun ref _exprs(n: Node box): SExp =>
    """A list of expressions (arguments, tuple elements), nil if none."""
    if _is_none(n) then return nilv() end
    let out = recover trn Array[SExp] end
    for c in n.children.values() do out.push(_seq_body(c)) end
    list(consume out)

  fun ref _named(n: Node box): SExp =>
    """Named arguments, as an alist ((NAME . E)...)."""
    if _is_none(n) then return nilv() end
    let out = recover trn Array[SExp] end
    for c in n.children.values() do
      try out.push(cons(sym(_kid(c, 0)?.text), _seq_body(_kid(c, 1)?))) end
    end
    list(consume out)

  fun _package_type(d: Node box): (String | None) =>
    """pkg.Type, pkg a package alias: the type's qualified name."""
    try
      let r = _kid(d, 0)?
      let name = _kid(d, 1)?.text
      if ((Names(r.id) == "reference") or (Names(r.id) == "identifier"))
        and aliases.contains(r.text) and _type_name(name)
      then
        return r.text + "." + name
      end
    end
    None

  fun ref ffi_return(n: Node box): SExp =>
    """shanks--ffi-return: the type an FFI call or declaration gives."""
    try
      let ta = _kid(n, 1)?
      if (not _is_none(ta)) and (ta.children.size() > 0) then return typ(ta.children(0)?) end
    end
    nilv()

  fun ref ffi_decl(n: Node box, package: String, guard: SExp): SExp =>
    """
    shanks--ffi-decl: (NAME RET PARAM-TYPES VARIADIC PACKAGE LINE GUARD).
    """
    let types = recover trn Array[SExp] end
    var variadic: SExp = nilv()
    try
      for p in _kid(n, 2)?.children.values() do
        if Names(p.id) == "..." then variadic = sym("t")
        else try types.push(typ(_kid(p, 1)?)) end
        end
      end
    end
    let name = try _kid(n, 0)?.text else "" end
    let ret = ffi_return(n)
    let ts = V.list(consume types)
    let v = variadic
    SList(recover val [as SExp: SStr(name); ret; ts; v; SStr(package); SInt(n.line.i128()); guard] end,
      None, n.line)

  fun ref use_clause(u: Node box) =>
    """Note a use clause's alias."""
    try
      let a = _kid(u, 0)?
      if not _is_none(a) then aliases.set(a.text) end
    end

  fun _type_name(s: String): Bool =>
    """A name that is a type's: it starts with a capital (after any _)."""
    for c in s.values() do
      if c == '_' then continue end
      return (c >= 'A') and (c <= 'Z')
    end
    false

  fun ref _expr(n: Node box): SExp ? =>
    let k = Names(n.id)
    match k
    | "seq" => _seq_body(n)
    | "reference" | "identifier" =>
      if _type_name(n.text) then
        l2(sym("typeref"), l3(sym("nom"), sym(n.text), nilv()))
      else
        l2(sym("ref"), sym(n.text))
      end
    | "int" => l2(sym("lit"), _int(n.text, false)?)
    | "float" => l2(sym("lit"), sym(n.text))
    | "true" => l2(sym("lit"), sym("t"))
    | "false" => l2(sym("lit"), nilv())
    | "string" => l2(sym("str"), SStr(n.text))
    | "this" => l1(sym("this"))
    | "_" | "dontcare" => l1(sym("dontcare"))
    | "__loc" | "location" => l2(sym("loc"), SInt(n.line.i128()))
    | "dot" =>
      match _package_type(n)
      | let full: String => l2(sym("typeref"), l3(sym("nom"), sym(full), nilv()))
      else l4(sym("dot"), expr(_kid(n, 0)?), sym(_kid(n, 1)?.text), nilv())
      end
    | "qualify" =>
      let inner = _kid(n, 0)?
      let targs = _types(_kid(n, 1)?)
      match Names(inner.id)
      | "dot" =>
        match _package_type(inner)
        | let full: String => l2(sym("typeref"), l3(sym("nom"), sym(full), targs))
        else l4(sym("dot"), expr(_kid(inner, 0)?), sym(_kid(inner, 1)?.text), targs)
        end
      | "chain" =>
        l6(sym("chain"), expr(_kid(inner, 0)?), sym(_kid(inner, 1)?.text), targs, nilv(), nilv())
      | "tilde" =>
        l6(sym("papp"), expr(_kid(inner, 0)?), sym(_kid(inner, 1)?.text), targs, nilv(), nilv())
      else
        if _type_name(inner.text) then
          l2(sym("typeref"), l3(sym("nom"), sym(inner.text), targs))
        else
          // A method of this, named with type arguments.
          l4(sym("dot"), l1(sym("this")), sym(inner.text), targs)
        end
      end
    | "call" =>
      // [receiver, positional, named, partial]
      let f = _kid(n, 0)?
      let args = _exprs(_kid(n, 1)?)
      let named = _named(_kid(n, 2)?)
      let partial = not _is_none(_kid(n, 3)?)
      // a.>m[T](args), a~m[T](args): the chain or partial application's
      // type arguments are on a qualify around it.
      var targs: SExp = nilv()
      var g = f
      if (Names(f.id) == "qualify") and
        (try (Names(_kid(f, 0)?.id) == "chain") or (Names(_kid(f, 0)?.id) == "tilde") else false end)
      then
        targs = _types(_kid(f, 1)?)
        g = _kid(f, 0)?
      end
      match Names(g.id)
      | "chain" =>
        // a.>m(args): the call is the chain's
        let c = l6(sym("chain"), expr(_kid(g, 0)?), sym(_kid(g, 1)?.text), targs, args, named)
        if partial then note(c, "partial", sym("t")) end
        c
      | "tilde" =>
        l6(sym("papp"), expr(_kid(g, 0)?), sym(_kid(g, 1)?.text), targs, args, named)
      else
        let c = l4(sym("call"), expr(f), args, named)
        if partial then note(c, "partial", sym("t")) end
        c
      end
    | "chain" =>
      l6(sym("chain"), expr(_kid(n, 0)?), sym(_kid(n, 1)?.text), nilv(), nilv(), nilv())
    | "tilde" =>
      l6(sym("papp"), expr(_kid(n, 0)?), sym(_kid(n, 1)?.text), nilv(), nilv(), nilv())
    | "tuple" =>
      let out = recover trn Array[SExp] end
      out.push(sym("tuple"))
      for c in n.children.values() do out.push(_seq_body(c)) end
      list(consume out)
    | "array" =>
      // [type, elements]
      let out = recover trn Array[SExp] end
      out.push(sym("array"))
      out.push(typ(_kid(n, 0)?))
      let els = _kid(n, 1)?
      if not _is_none(els) then
        for c in els.children.values() do out.push(_seq_body(c)) end
      end
      list(consume out)
    | "as" => l3(sym("as"), expr(_kid(n, 0)?), typ(_kid(n, 1)?))
    | "assign" => l3(sym("assign"), expr(_kid(n, 0)?), expr(_kid(n, 1)?))
    | "let" | "var" =>
      l3(sym(k), sym(_kid(n, 0)?.text), typ(_kid(n, 1)?))
    | "consume" =>
      let e = l2(sym("consume"), expr(_kid(n, 1)?))
      let cap = _kid(n, 0)?
      if not _is_none(cap) then note(e, "cap", l1(sym(_cap_name(cap)))) end
      e
    | "recover" =>
      let e = l2(sym("recover"), _seq_body(_kid(n, 1)?))
      let cap = _kid(n, 0)?
      if not _is_none(cap) then note(e, "cap", l1(sym(_cap_name(cap)))) end
      e
    | "return" => l2(sym("return"), _opt(_kid(n, 0)?))
    | "break" => l2(sym("break"), _opt(_kid(n, 0)?))
    | "continue" => l1(sym("continue"))
    | "error" => l1(sym("error"))
    | "compile_error" | "compile_intrinsic" =>
      note(l1(sym("error")), "intrinsic",
        sym(if k == "compile_error" then "compile-error" else "intrinsic" end))
    | "if" => _if(n)?
    | "ifdef" =>
      l4(sym("ifdef"), expr(_kid(n, 0)?), _seq_body(_kid(n, 1)?), _opt(_kid(n, 2)?))
    | "iftype" => _iftype(n)?
    | "while" =>
      l4(sym("while"), _seq_body(_kid(n, 0)?), _seq_body(_kid(n, 1)?), _opt(_kid(n, 2)?))
    | "repeat" =>
      l4(sym("repeat"), _seq_body(_kid(n, 0)?), _seq_body(_kid(n, 1)?), _opt(_kid(n, 2)?))
    | "for" =>
      l5(sym("for"), _pattern_ids(_kid(n, 0)?), _seq_body(_kid(n, 1)?), _seq_body(_kid(n, 2)?), _opt(_kid(n, 3)?))
    | "match" => _match(n)?
    | "try" =>
      l4(sym("try"), _seq_body(_kid(n, 0)?), _opt(_kid(n, 1)?), _opt(_kid(n, 2)?))
    | "with" => _with(n)?
    | "neg" if (try Names(_kid(n, 0)?.id) == "int" else false end) =>
      l2(sym("lit"), _int(_kid(n, 0)?.text, true)?)
    | "not" | "neg" | "neg~" | "addressof" | "digestof" =>
      let op = match k | "neg" => "-" | "neg~" => "-~" else k end
      l3(sym("unop"), sym(op), expr(_kid(n, 0)?))
    | "fficall" =>
      // [name, typeargs, positional, named, partial]
      l4(sym("ffi"), SStr(_kid(n, 0)?.text), _exprs(_kid(n, 2)?), ffi_return(n))
    | "object" => l2(sym("object"), _object(n)?)
    | "lambda" | "barelambda" => _lambda(n, k == "barelambda")?
    else
      if n.children.size() == 2 then
        // A binary operator.
        l4(sym("binop"), sym(if n.flag then k + "?" else k end), expr(_kid(n, 0)?), expr(_kid(n, 1)?))
      else
        l2(sym("??"), sym(k))
      end
    end

  fun ref _if(n: Node box): SExp ? =>
    """(if ((COND . BODY)...) ELSE): else-ifs as further clauses."""
    let clauses = recover trn Array[SExp] end
    var cur = n
    var els: SExp = nilv()
    while true do
      clauses.push(cons(_seq_body(_kid(cur, 0)?), _seq_body(_kid(cur, 1)?)))
      let e = _kid(cur, 2)?
      if _is_none(e) then break end
      // `elseif`: the else is a sequence of just an if, flagged.
      if false then cur = e; continue end
      if (Names(e.id) == "seq") and e.flag and (e.children.size() == 1) then
        cur = e.children(0)?
        continue
      end
      els = _seq_body(e)
      break
    end
    l3(sym("if"), list(consume clauses), els)

  fun ref _iftype(n: Node box): SExp ? =>
    // [sub, super, then, else]; elseifs as further clauses
    let clauses = recover trn Array[SExp] end
    var cur = n
    var els: SExp = nilv()
    while true do
      let cond = l3(sym("sub"), typ(_kid(cur, 0)?), typ(_kid(cur, 1)?))
      clauses.push(cons(cond, _seq_body(_kid(cur, 2)?)))
      let e = _kid(cur, 3)?
      if _is_none(e) then break end
      if false then cur = e; continue end
      if (Names(e.id) == "seq") and e.flag and (e.children.size() == 1) then
        cur = e.children(0)?
        continue
      end
      els = _seq_body(e)
      break
    end
    l3(sym("iftype"), list(consume clauses), els)

  fun ref _match(n: Node box): SExp ? =>
    // [subject, cases, else]; case [pattern, guard, body]
    // A case without a body shares the next case's (or an empty seq).
    let raw = Array[(SExp, SExp, (SExp | None))]
    let cs = _kid(n, 1)?
    if not _is_none(cs) then
      for c in cs.children.values() do
        let b = _kid(c, 2)?
        raw.push((_seq_body(_kid(c, 0)?), _opt(_kid(c, 1)?),
          if _is_none(b) then None else _seq_body(b) end))
      end
    end
    let bodies = Array[SExp]
    var next: SExp = l1(sym("seq"))
    var i = raw.size()
    while i > 0 do
      i = i - 1
      (_, _, let b) = raw(i)?
      match b | let x: SExp => next = x end
      bodies.unshift(next)
    end
    let cases = recover trn Array[SExp] end
    var k: USize = 0
    while k < raw.size() do
      (let p, let g, _) = raw(k)?
      cases.push(l3(p, g, bodies(k)?))
      k = k + 1
    end
    l4(sym("match"), _seq_body(_kid(n, 0)?), list(consume cases), _opt(_kid(n, 2)?))

  fun ref _with(n: Node box): SExp ? =>
    // [withelems, body]; withelem [ids, init]
    let elems = recover trn Array[SExp] end
    for w in _kid(n, 0)?.children.values() do
      elems.push(cons(_pattern_ids(_kid(w, 0)?), _seq_body(_kid(w, 1)?)))
    end
    l3(sym("with"), list(consume elems), _seq_body(_kid(n, 1)?))

  fun ref _pattern_ids(n: Node box): SExp =>
    """A for's or with's names: a name, or a list of them (nested)."""
    match Names(n.id)
    | "idseq" | "tuple" | "seq" =>
      if n.children.size() == 1 then
        try return _pattern_ids(n.children(0)?) end
      end
      let out = recover trn Array[SExp] end
      for c in n.children.values() do out.push(_pattern_ids(c)) end
      list(consume out)
    | "_" => sym("_")
    else
      if n.text.size() > 0 then sym(n.text) else expr(n) end
    end

  fun ref _lambda(n: Node box, bare: Bool): SExp ? =>
    // [cap, name, typeparams, params, captures, return, partial, body, objcap]
    let params = recover trn Array[SExp] end
    let ps = _kid(n, 3)?
    if not _is_none(ps) then
      for p in ps.children.values() do params.push(_param(p)?) end
    end
    let caps = recover trn Array[SExp] end
    let cs = _kid(n, 4)?
    if not _is_none(cs) then
      for c in cs.children.values() do caps.push(_param(c)?) end
    end
    let l = l5(sym("lambda"), list(consume params), list(consume caps), typ(_kid(n, 5)?), _seq_body(_kid(n, 7)?))
    // (RECEIVER-CAP OBJECT-CAP . PARTIAL), always.
    let cap = _kid(n, 0)?
    let ocap = try _kid(n, 8)? else Node(Tk.none(), n.source, 0, 0) end
    note(l, "cap", pair(if _is_none(cap) then nilv() else sym(_cap_name(cap)) end,
      pair(if _is_none(ocap) then nilv() else sym(_cap_name(ocap)) end,
        if _is_none(_kid(n, 6)?) then nilv() else sym("t") end)))
    let tps = _kid(n, 2)?
    if not _is_none(tps) then note(l, "tparams", _tparams(tps)) end
    if bare then note(l, "bare", sym("t")) end
    l

  fun ref _param(p: Node box): SExp ? =>
    """(NAME TYPE DEFAULT)"""
    l3(sym(_kid(p, 0)?.text), typ(_kid(p, 1)?), if p.children.size() > 2 then _opt(_kid(p, 2)?) else nilv() end)

  fun ref _provides(n: Node box): SExp =>
    """Provided types; an intersection written there gives its members."""
    if _is_none(n) then return nilv() end
    let out = recover trn Array[SExp] end
    for c in n.children.values() do
      if Names(c.id) == "isecttype" then
        for m in c.children.values() do out.push(typ(m)) end
      else out.push(typ(c))
      end
    end
    list(consume out)

  fun ref _constraint(c: Node box): SExp =>
    """A constraint: a capability alone is Any with it."""
    if Tk.is_cap(c.id) or Tk.is_gencap(c.id) then
      note(l3(sym("nom"), sym("Any"), nilv()), "cap", pair(sym(_cap_name(c)), nilv()))
    else typ(c)
    end

  fun ref _tparams(n: Node box): SExp =>
    if _is_none(n) then return nilv() end
    let out = recover trn Array[SExp] end
    for tp in n.children.values() do
      try
        out.push(l3(sym(_kid(tp, 0)?.text), _constraint(_kid(tp, 1)?), typ(_kid(tp, 2)?)))
      end
    end
    list(consume out)

  fun ref _object(n: Node box): SExp ? =>
    // [cap, provides, members]: as an entity, named $object
    let out = recover trn Array[SExp] end
    out.push(sym("entity"))
    // An object literal with behaviours is an actor.
    var actor' = false
    try
      for m in _kid(n, 2)?.children.values() do
        if Names(m.id) == "be" then actor' = true end
      end
    end
    _objects_made = _objects_made + 1
    out.push(sym(if actor' then "actor" else "class" end))
    out.push(sym("$object" + _objects_made.string()))
    out.push(nilv())
    out.push(_provides(_kid(n, 1)?))
    (let fields, let methods) = _members(_kid(n, 2)?)
    out.push(fields)
    out.push(nilv())
    for m in methods.values() do out.push(m) end
    let r = list(consume out)
    match r
    | let l: SList =>
      let c = _kid(n, 0)?
      if not _is_none(c) then entity_caps(l) = sym(_cap_name(c)) end
      objects.push(l)
      _at(r, n)
    end
    r

  // ---- Definitions ----

  fun ref entity(n: Node box): SExp ? =>
    """(entity KIND NAME TPARAMS PROVIDES FIELDS ALIAS METHOD...)"""
    // [name, cap, typeparams, provides, members]
    let k = Names(n.id)
    let out = recover trn Array[SExp] end
    out.push(sym("entity"))
    out.push(sym(k))
    out.push(sym(_kid(n, 0)?.text))
    let etps = _tparams(_kid(n, 2)?)
    out.push(etps)
    scope_tparams = Array[SExp]
    try for tp in V.elements(etps)?.values() do scope_tparams.push(tp) end end
    if k == "type" then
      out.push(nilv()); out.push(nilv())
      out.push(try typ(_kid(n, 3)?.children(0)?) else nilv() end)
    else
      out.push(_provides(_kid(n, 3)?))
      (let fields, let methods) = _members(_kid(n, 4)?)
      out.push(fields)
      out.push(nilv())
      for m in methods.values() do out.push(m) end
    end
    let r = list(consume out)
    _annotations(r, n)
    try
      let c = _kid(n, 1)?
      if not _is_none(c) then
        match r | let l: SList => entity_caps(l) = sym(_cap_name(c)) end
      end
    end
    _at(r, n)

  fun ref _members(n: Node box): (SExp, Array[SExp]) =>
    let fields = recover trn Array[SExp] end
    let methods = Array[SExp]
    if _is_none(n) then return (nilv(), methods) end
    for m in n.children.values() do
      try
        match Names(m.id)
        | "fvar" | "flet" | "fembed" =>
          let fk = match Names(m.id) | "fvar" => "var" | "flet" => "let" else "embed" end
          fields.push(_at(l4(sym(fk), sym(_kid(m, 0)?.text), typ(_kid(m, 1)?), _opt(_kid(m, 2)?)), m))
        | "fun" | "be" | "new" => methods.push(method(m)?)
        end
      end
    end
    (list(consume fields), methods)

  fun ref method(m: Node box): SExp ? =>
    """(method KIND NAME CAP BARE TPARAMS PARAMS RET PARTIAL GUARD BODY)"""
    // [cap, name, typeparams, params, return type, partial, body, guard]
    let mtps = _tparams(_kid(m, 2)?)
    let outer = scope_tparams
    scope_tparams = Array[SExp]
    try for tp in V.elements(mtps)?.values() do scope_tparams.push(tp) end end
    scope_tparams.append(outer)
    let params = recover trn Array[SExp] end
    let ps = _kid(m, 3)?
    if not _is_none(ps) then
      for p in ps.children.values() do try params.push(_param(p)?) end end
    end
    let cap = _kid(m, 0)?
    let r = l11(sym("method"), sym(Names(m.id)), sym(_kid(m, 1)?.text), if _is_none(cap) then nilv() else sym(_cap_name(cap)) end, if m.flag then sym("t") else nilv() end, mtps, list(consume params), typ(_kid(m, 4)?), if _is_none(_kid(m, 5)?) then nilv() else sym("t") end, _guard(_kid(m, 7)?), _opt(_kid(m, 6)?))
    scope_tparams = outer
    _annotations(r, m)
    _at(r, m)

  fun ref _guard(g: Node box): SExp =>
    if _is_none(g) then return nilv() end
    let out = recover trn Array[SExp] end
    for c in g.children.values() do
      try out.push(l3(sym("sub"), typ(_kid(c, 0)?), typ(_kid(c, 1)?))) end
    end
    let parts: Array[SExp] val = consume out
    // (op (op G1 G2) G3)...
    var acc = try parts(0)? else return nilv() end
    var i: USize = 1
    while i < parts.size() do
      acc = l3(sym(if g.text == "or" then "or" else "and" end), acc, try parts(i)? else nilv() end)
      i = i + 1
    end
    acc

  // ---- Printing, as tools/shanks-ast and Shanks's dump do ----

  fun _int(text: String, neg: Bool): SExp ? =>
    """
    An integer literal's value.  One beyond 128 bits (Emacs has bignums)
    is a symbol of its decimal digits, which prints the same.
    """
    // (String.u128 doesn't notice overflow.)
    let dec = _big_decimal(text)?
    let max = "340282366920938463463374607431768211455"
    if (dec.size() > max.size()) or ((dec.size() == max.size()) and (dec > max)) then
      return sym((if neg then "-" else "" end) + dec)
    end
    let u = text.u128()?
    if u <= 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF then
      let v = u.i128()
      SInt(if neg then -v else v end)
    elseif neg and (u == 0x80000000000000000000000000000000) then
      SInt(I128.min_value())
    else
      sym((if neg then "-" else "" end) + u.string())
    end

  fun _big_decimal(text: String): String ? =>
    """The decimal digits of an integer literal of any size."""
    var base: U32 = 10
    var digits = text
    if text.at("0x") or text.at("0X") then base = 16; digits = text.substring(2)
    elseif text.at("0b") or text.at("0B") then base = 2; digits = text.substring(2)
    end
    // Little-endian decimal digits.
    let acc = Array[U32]
    acc.push(0)
    for c in digits.values() do
      if c == '_' then continue end
      let d: U32 =
        if (c >= '0') and (c <= '9') then (c - '0').u32()
        elseif (c >= 'a') and (c <= 'f') then (c - 'a').u32() + 10
        elseif (c >= 'A') and (c <= 'F') then (c - 'A').u32() + 10
        else error end
      if d >= base then error end
      var carry = d
      var i: USize = 0
      while i < acc.size() do
        let v = (acc(i)? * base) + carry
        acc(i)? = v % 10
        carry = v / 10
        i = i + 1
      end
      while carry > 0 do acc.push(carry % 10); carry = carry / 10 end
    end
    let out = String
    var i = acc.size()
    while i > 0 do
      i = i - 1
      out.push(acc(i)?.u8() + '0')
    end
    out.clone()

  fun print(x: SExp): String =>
    """x with each node's recorded facts as (@ ((KEY . VALUE)...) NODE)."""
    let out = String
    _print(x, out)
    out.clone()

  fun _print(x: SExp, out: String ref) =>
    match x
    | let l: SList =>
      try
        let a = info(l)?
        out.append("(@ (")
        var first = true
        for (key, v) in a.values() do
          if not first then out.push(' ') end
          first = false
          out.append(SPrint(pair(sym(key), v)))
        end
        out.append(") ")
        _print_list(l, out)
        out.push(')')
      else
        _print_list(l, out)
      end
    | let t: SStr =>
      // As Emacs prints a string with print-escape-newlines.
      out.push('"')
      for c in t.value.values() do
        match c
        | '\n' => out.append("\\n")
        | '\x0C' => out.append("\\f")
        | '"' => out.append("\\\"")
        | '\\' => out.append("\\\\")
        else out.push(c)
        end
      end
      out.push('"')
    else out.append(SPrint(x))
    end

  fun _print_list(l: SList, out: String ref) =>
    out.push('(')
    var first = true
    for e in l.items.values() do
      if not first then out.push(' ') end
      first = false
      _print(e, out)
    end
    match l.tail
    | let tl: SList =>
      // (A . (B ...)): printed as (A B ...), an annotated tail as
      // (A @ ((KEY . VALUE)...) (B ...)), as Emacs prints Shanks's dump.
      if info.contains(tl) then
        out.append(" @ (")
        try
          var first' = true
          for (key, v) in info(tl)?.values() do
            if not first' then out.push(' ') end
            first' = false
            out.append(SPrint(pair(sym(key), v)))
          end
        end
        out.append(") ")
        _print_list(tl, out)
      else
        _print_rest(tl, out)
      end
    | let t: SExp => out.append(" . "); _print(t, out)
    end
    out.push(')')

  fun _print_rest(tl: SList, out: String ref) =>
    """The elements of a tail (B ...) after (A, as Emacs prints them."""
    for e in tl.items.values() do out.push(' '); _print(e, out) end
    match tl.tail
    | let t2: SList if info.contains(t2) =>
      out.append(" @ (")
      try
        var first = true
        for (key, v) in info(t2)?.values() do
          if not first then out.push(' ') end
          first = false
          out.append(SPrint(pair(sym(key), v)))
        end
      end
      out.append(") ")
      _print_list(t2, out)
    | let t2: SList => _print_rest(t2, out)
    | let t2: SExp => out.append(" . "); _print(t2, out)
    end
