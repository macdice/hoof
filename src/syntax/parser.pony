class Parser
  """
  A recursive-descent parser for Pony, following ponyc's grammar
  (src/libponyc/ast/parser.c).  Each `_rule` method parses one grammar
  rule and returns its node; absent optional parts become `none` nodes so
  that every node kind has a fixed shape (see README.md, "Syntax trees").

  Newlines matter in three places, as in ponyc: a `(` or `[` that starts a
  line is never a call or type arguments, and a `-` that starts a line is
  never a binary minus.
  """
  let _src: Source
  let _toks: Array[Token]
  // Errors ponyc's syntax pass reports that don't stop the parse:
  // (LINE, MESSAGE).
  let soft: Array[(USize, String)] = Array[(USize, String)]
  var _pos: USize = 0
  var error_message: String = ""
  var _in_case: Bool = false

  new create(src: Source, toks: Array[Token]) =>
    _src = src
    _toks = toks

  // ---- Token helpers ----

  fun _tok(): Token =>
    try _toks(_pos)? else Token(Tk.eof(), "", 0, 0, true) end

  fun _la(n: USize): Token =>
    try _toks(_pos + n)? else Token(Tk.eof(), "", 0, 0, true) end

  fun _id(): U16 => _tok().id

  fun ref _next(): Token =>
    let t = _tok()
    if _pos < (_toks.size() - 1) then _pos = _pos + 1 end
    t

  fun ref _accept(k: U16): Bool =>
    if _id() == k then _next(); true else false end

  fun ref _fail(msg: String) ? =>
    let t = _tok()
    error_message = _src.path + ":" + t.line.string() + ":" + t.col.string()
      + ": " + msg
    error

  fun ref _expect(k: U16, ctx: String): Token ? =>
    if _id() != k then
      _fail("syntax error: expected " + Tk.name(k) + " " + ctx + ", found "
        + _describe(_tok()))?
    end
    _next()

  fun _describe(t: Token): String =>
    match t.id
    | Tk.id() => "'" + t.text + "'"
    | Tk.eof() => "end of file"
    | Tk.int() => "integer " + t.text
    | Tk.string() => "a string"
    else "'" + Tk.name(t.id) + "'"
    end

  fun _mk(k: U16, t: Token, text: String = ""): Node =>
    Node(k, _src, t.line, t.col, text)

  fun _none(): Node =>
    let t = _tok()
    Node(Tk.none(), _src, t.line, t.col)

  fun ref _ident(ctx: String): Node ? =>
    let t = _expect(Tk.id(), ctx)?
    _mk(Tk.id(), t, t.text)

  fun ref _annotations(n: Node) ? =>
    if _id() == Tk.backslash() then
      _next()
      let as' = Array[String]
      repeat
        let name = _expect(Tk.id(), "in annotation")?.text
        as'.push(name)
        // A value, \name(...)\, as ponyc main allows: kept as text for
        // the syntax pass to check, but otherwise skipped.
        if _id() == Tk.lparen() then
          let v = _la(1).text
          let vs = match n.annotation_values
            | let a: Array[(String, String)] => a
            else
              let a = Array[(String, String)]
              n.annotation_values = a
              a
            end
          vs.push((name, if _la(1).id == Tk.int() then v else "?" end))
          var depth: USize = 0
          repeat
            if _id() == Tk.lparen() then depth = depth + 1
            elseif _id() == Tk.rparen() then depth = depth - 1
            elseif _id() == Tk.eof() then _fail("syntax error: an annotation's value isn't closed")?
            end
            _next()
          until depth == 0 end
        end
      until not _accept(Tk.comma()) end
      _expect(Tk.backslash(), "to end annotations")?
      n.annotations = as'
    end

  // ---- Modules and entities ----

  fun ref module(): Node ? =>
    let m = _mk(Tk.module(), _tok())
    if _id() == Tk.string() then
      m.text = _next().text
    end
    while _id() == Tk.k_use() do
      m.add(_use()?)
    end
    while _id() != Tk.eof() do
      match _id()
      | Tk.k_type() | Tk.k_interface() | Tk.k_trait() | Tk.k_primitive()
      | Tk.k_struct() | Tk.k_class() | Tk.k_actor() =>
        m.add(_class_def()?)
      | Tk.k_use() =>
        _fail("syntax error: 'use' must come before any type definition")?
      else
        if _id() == Tk.semi() then _fail("syntax error: unexpected token ;")? end
        _fail("syntax error: expected a type definition, found "
          + _describe(_tok()))?
      end
    end
    m

  fun ref _use(): Node ? =>
    let u = _mk(Tk.k_use(), _next())
    if (_id() == Tk.id()) and (_la(1).id == Tk.assign()) then
      u.add(_ident("")?)
      _next()
    else
      u.add(_none())
    end
    if _id() == Tk.string() then
      let t = _next()
      u.add(_mk(Tk.string(), t, t.text))
    elseif _id() == Tk.at() then
      u.add(_use_ffi()?)
    else
      _fail("syntax error: expected a package or FFI declaration in 'use'")?
    end
    if _accept(Tk.k_if()) then u.add(_infix()?) else u.add(_none()) end
    u

  fun ref _use_ffi(): Node ? =>
    // [name, typeargs, params, partial]
    let f = _mk(Tk.ffidecl(), _next())
    if (_id() == Tk.id()) or (_id() == Tk.string()) then
      let t = _next()
      f.add(_mk(Tk.id(), t, t.text))
    else
      _fail("syntax error: expected FFI function name")?
    end
    f.add(_typeargs()?)
    _expect(Tk.lparen(), "in FFI declaration")?
    f.add(_params()?)
    _expect(Tk.rparen(), "to end FFI parameters")?
    f.add(_partial())
    f

  fun ref _partial(): Node =>
    if _id() == Tk.question() then _mk(Tk.question_mark(), _next())
    else _none() end

  fun ref _class_def(): Node ? =>
    // [name, cap, typeparams, provides, members]; text is the docstring
    let c = _mk(_id(), _next())
    _annotations(c)?
    if _accept(Tk.at()) then c.flag = true end
    let cap = _cap_opt()
    c.add(_ident("for type name")?)
    c.add(cap)
    c.add(_typeparams_opt()?)
    if _accept(Tk.k_is()) then
      let p = _mk(Tk.provides(), _tok())
      p.add(_type()?)
      c.add(p)
    else
      c.add(_none())
    end
    if _id() == Tk.string() then c.text = _next().text end
    c.add(_members()?)
    c

  fun ref _cap_opt(): Node =>
    if Tk.is_cap(_id()) then
      let t = _next()
      _mk(t.id, t)
    else
      _none()
    end

  fun ref _members(): Node ? =>
    let ms = _mk(Tk.members(), _tok())
    while true do
      match _id()
      | Tk.k_var() | Tk.k_let() | Tk.k_embed() => ms.add(_field()?)
      | Tk.k_fun() | Tk.k_be() | Tk.k_new() => ms.add(_method()?)
      else
        break
      end
    end
    ms

  fun ref _field(): Node ? =>
    // [name, type, init]
    let t = _next()
    let k = match t.id
      | Tk.k_var() => Tk.fvar()
      | Tk.k_let() => Tk.flet()
      else Tk.fembed()
      end
    let f = _mk(k, t)
    f.add(_ident("for field name")?)
    _expect(Tk.colon(), "before field type")?
    f.add(_type()?)
    if _accept(Tk.assign()) then f.add(_infix()?) else f.add(_none()) end
    if _id() == Tk.string() then f.text = _next().text end
    f

  fun ref _method(): Node ? =>
    // [cap, name, typeparams, params, return type, partial, body, guard]
    let m = _mk(_id(), _next())
    _annotations(m)?
    if _accept(Tk.at()) then
      m.flag = true
      m.add(_none())
    else
      m.add(_cap_opt())
    end
    m.add(_ident("for method name")?)
    m.add(_typeparams_opt()?)
    _expect(Tk.lparen(), "before parameters")?
    m.add(_params()?)
    _expect(Tk.rparen(), "after parameters")?
    if _accept(Tk.colon()) then m.add(_type()?) else m.add(_none()) end
    let guard = _method_guard()?
    m.add(_partial())
    if _id() == Tk.string() then m.text = _next().text end
    if _accept(Tk.dblarrow()) then m.add(_rawseq()?) else m.add(_none()) end
    m.add(guard)
    m

  fun ref _method_guard(): Node ? =>
    """
    A specialization's guard (ponyc 0.77): `iftype A <: T and B <: U`,
    or with `or`.  An iftype node of subtype nodes [sub, super]; its
    text says how they combine ("and" or "or").
    """
    if _id() != Tk.k_iftype() then return _none() end
    let g = _mk(Tk.k_iftype(), _next())
    g.text = "and"
    var more = true
    while more do
      let c = _mk(Tk.subtype(), _tok())
      c.add(_type()?)
      _expect(Tk.subtype(), "in an iftype guard")?
      c.add(_type()?)
      g.add(c)
      if _accept(Tk.k_or()) then g.text = "or"
      elseif not _accept(Tk.k_and()) then more = false
      end
    end
    g

  fun ref _params(): Node ? =>
    let ps = _mk(Tk.params(), _tok())
    if _id() == Tk.rparen() then return ps end
    repeat
      if _id() == Tk.ellipsis() then
        ps.add(_mk(Tk.ellipsis(), _next()))
      else
        let p = _mk(Tk.param(), _tok())
        p.add(_ident("for parameter")?)
        _expect(Tk.colon(), "before parameter type")?
        p.add(_type()?)
        if _accept(Tk.assign()) then p.add(_infix()?) else p.add(_none()) end
        ps.add(p)
      end
    until not _accept(Tk.comma()) end
    ps

  // ---- Types ----

  fun ref _typeparams_opt(): Node ? =>
    if _id() != Tk.lsquare() then return _none() end
    let tp = _mk(Tk.typeparams(), _next())
    repeat
      let p = _mk(Tk.typeparam(), _tok())
      p.add(_ident("for type parameter")?)
      if _accept(Tk.colon()) then p.add(_type()?) else p.add(_none()) end
      if _accept(Tk.assign()) then p.add(_typearg()?) else p.add(_none()) end
      tp.add(p)
    until not _accept(Tk.comma()) end
    _expect(Tk.rsquare(), "after type parameters")?
    tp

  fun ref _typeargs(): Node ? =>
    if _id() != Tk.lsquare() then return _none() end
    let ta = _mk(Tk.typeargs(), _next())
    repeat
      ta.add(_typearg()?)
    until not _accept(Tk.comma()) end
    _expect(Tk.rsquare(), "after type arguments")?
    ta

  fun ref _typearg(): Node ? =>
    match _id()
    | Tk.int() | Tk.float() | Tk.string() | Tk.k_true() | Tk.k_false() =>
      _literal()
    | Tk.constant() =>
      let c = _mk(Tk.constant(), _next())
      c.add(_postfix()?)
      c
    else
      _type()?
    end

  fun ref _type(): Node ? =>
    let t = _atomtype()?
    let r = if _id() == Tk.arrow() then
      let a = _mk(Tk.arrowtype(), _next())
      a.add(t)
      a.add(_type()?)
      a
    else
      t
    end
    // A type may be annotated after it: `Point \by_value\` in an FFI
    // declaration.
    if (_id() == Tk.backslash()) and (r.annotations is None) then _annotations(r)? end
    r

  fun ref _atomtype(): Node ? =>
    match _id()
    | Tk.k_this() => _mk(Tk.thistype(), _next())
    | Tk.lparen() =>
      let t = _next()
      let inner = _infixtype()?
      if _id() == Tk.comma() then
        let tt = _mk(Tk.tupletype(), t)
        tt.add(inner)
        while _accept(Tk.comma()) do tt.add(_infixtype()?) end
        _expect(Tk.rparen(), "after tuple type")?
        tt
      else
        _expect(Tk.rparen(), "after type")?
        inner
      end
    | Tk.id() => _nominal()?
    | Tk.lbrace() => _lambdatype(Tk.lambdatype())?
    | Tk.atlbrace() => _lambdatype(Tk.barelambdatype())?
    else
      if Tk.is_cap(_id()) or Tk.is_gencap(_id()) then
        let t = _next()
        _mk(t.id, t)
      else
        _fail("syntax error: expected a type, found " + _describe(_tok()))?
        _none()
      end
    end

  fun ref _infixtype(): Node ? =>
    var left = _type()?
    while (_id() == Tk.pipe()) or (_id() == Tk.amp()) do
      let k = if _id() == Tk.pipe() then Tk.uniontype() else Tk.isecttype() end
      let t = _next()
      let right = _type()?
      if left.id == k then
        left.add(right)
      else
        let n = _mk(k, t)
        n.add(left)
        n.add(right)
        left = n
      end
    end
    left

  fun ref _nominal(): Node ? =>
    // [package, name, typeargs, cap, ephemeral]
    let n = _mk(Tk.nominal(), _tok())
    let first = _ident("")?
    if (_id() == Tk.dot()) and (_la(1).id == Tk.id()) then
      _next()
      n.add(first)
      n.add(_ident("")?)
    else
      n.add(_none())
      n.add(first)
    end
    n.add(_typeargs()?)
    n.add(_capgen_opt())
    n.add(_eph_opt())
    n

  fun ref _capgen_opt(): Node =>
    if Tk.is_cap(_id()) or Tk.is_gencap(_id()) then
      let t = _next()
      _mk(t.id, t)
    else
      _none()
    end

  fun ref _eph_opt(): Node =>
    if (_id() == Tk.ephemeral()) or (_id() == Tk.aliased()) then
      let t = _next()
      _mk(t.id, t)
    else
      _none()
    end

  fun ref _lambdatype(k: U16): Node ? =>
    // [cap, name, typeparams, params (types), return, partial, objcap, eph]
    let l = _mk(k, _next())
    l.add(_cap_opt())
    if _id() == Tk.id() then l.add(_ident("")?) else l.add(_none()) end
    l.add(_typeparams_opt()?)
    _expect(Tk.lparen(), "in lambda type")?
    let ps = _mk(Tk.params(), _tok())
    if _id() != Tk.rparen() then
      repeat ps.add(_type()?) until not _accept(Tk.comma()) end
    end
    l.add(ps)
    _expect(Tk.rparen(), "in lambda type")?
    if _accept(Tk.colon()) then l.add(_type()?) else l.add(_none()) end
    l.add(_partial())
    _expect(Tk.rbrace(), "to end lambda type")?
    l.add(_capgen_opt())
    l.add(_eph_opt())
    l

  // ---- Expressions ----

  fun _starts_expr(k: U16): Bool =>
    match k
    | Tk.id() | Tk.k_this() | Tk.int() | Tk.float() | Tk.string()
    | Tk.k_true() | Tk.k_false() | Tk.lparen() | Tk.lsquare() | Tk.lbrace()
    | Tk.at() | Tk.atlbrace() | Tk.loc() | Tk.k_object() | Tk.k_if()
    | Tk.k_ifdef() | Tk.k_iftype() | Tk.k_match() | Tk.k_while()
    | Tk.k_repeat() | Tk.k_for() | Tk.k_with() | Tk.k_try()
    | Tk.k_recover() | Tk.k_consume() | Tk.k_var() | Tk.k_let()
    | Tk.k_embed() | Tk.k_not() | Tk.k_addressof() | Tk.k_digestof()
    | Tk.minus() | Tk.minus_tilde() | Tk.constant() => true
    else
      _is_jump(k)
    end

  fun _is_jump(k: U16): Bool =>
    match k
    | Tk.k_return() | Tk.k_break() | Tk.k_continue() | Tk.k_error()
    | Tk.k_compile_intrinsic() | Tk.k_compile_error() => true
    else false
    end

  fun ref _rawseq(): Node ? =>
    let s = _mk(Tk.seq(), _tok())
    while true do
      if _is_jump(_id()) then
        s.add(_jump()?)
        break
      end
      s.add(_assignment()?)
      if _id() == Tk.semi() then
        let semi = _next()
        if _tok().nl_before then
          soft.push((semi.line, "Unexpected semicolon, only use to separate expressions on the same line"))
        end
        if not _starts_expr(_id()) then
          _fail("syntax error: expected an expression after ';'")?
        end
        continue
      end
      if not _starts_expr(_id()) then break end
      // A following expression on the same line is an error in ponyc
      // unless separated by ';'.
      if not _tok().nl_before then
        match _id()
        | Tk.minus() | Tk.minus_tilde() => break
        end
        _fail("syntax error: Use a semi colon to separate expressions on the same line")?
      end
    end
    s

  fun ref _annotatedrawseq(): Node ? =>
    let a = Node(Tk.none(), _src, 0, 0)
    _annotations(a)?
    let s = _rawseq()?
    s.annotations = a.annotations
    s

  fun ref _jump(): Node ? =>
    let j = _mk(_id(), _next())
    if _starts_expr(_id()) and not ((_id() == Tk.minus()) and false) then
      j.add(_rawseq()?)
    else
      j.add(_none())
    end
    j

  fun ref _assignment(): Node ? =>
    let left = _infix()?
    if _id() == Tk.assign() then
      let a = _mk(Tk.assign(), _next())
      a.add(left)
      a.add(_assignment()?)
      a
    else
      left
    end

  fun ref _infix(): Node ? =>
    var left = _term()?
    var first_op: U16 = 0
    while true do
      let k = _id()
      if Tk.is_binop(k) then
        if ((k == Tk.minus()) or (k == Tk.minus_tilde())) and _tok().nl_before
        then
          break
        end
        let t = _next()
        if (first_op != 0) and (first_op != k) then
          _pos = _pos - 1
          _fail("syntax error: Operator precedence is not supported. "
            + "Parentheses required.")?
        end
        first_op = k
        let b = _mk(k, t)
        if _accept(Tk.question()) then b.flag = true end
        b.add(left)
        b.add(_term()?)
        left = b
      elseif k == Tk.k_as() then
        let t = _next()
        let a = _mk(Tk.k_as(), t)
        a.add(left)
        a.add(_type()?)
        left = a
      else
        break
      end
    end
    left

  fun ref _term(): Node ? =>
    match _id()
    | Tk.k_if() => _if()?
    | Tk.k_ifdef() => _ifdef()?
    | Tk.k_iftype() => _iftype()?
    | Tk.k_match() => _match()?
    | Tk.k_while() => _while()?
    | Tk.k_repeat() => _repeat()?
    | Tk.k_for() => _for()?
    | Tk.k_with() => _with()?
    | Tk.k_try() => _try()?
    | Tk.k_recover() => _recover()?
    | Tk.k_consume() =>
      let c = _mk(Tk.k_consume(), _next())
      c.add(_cap_opt())
      c.add(_term()?)
      c
    | Tk.constant() =>
      let c = _mk(Tk.constant(), _next())
      c.add(_postfix()?)
      c
    else
      _pattern()?
    end

  fun ref _pattern(): Node ? =>
    match _id()
    | Tk.k_var() | Tk.k_let() | Tk.k_embed() =>
      // [name, type]
      let d = _mk(_id(), _next())
      d.add(_ident("for local variable")?)
      if _accept(Tk.colon()) then d.add(_type()?) else d.add(_none()) end
      d
    else
      _parampattern()?
    end

  fun ref _parampattern(): Node ? =>
    match _id()
    | Tk.k_not() | Tk.k_addressof() | Tk.k_digestof() =>
      let u = _mk(_id(), _next())
      u.add(_parampattern()?)
      u
    | Tk.minus() =>
      let u = _mk(Tk.neg(), _next())
      u.add(_parampattern()?)
      u
    | Tk.minus_tilde() =>
      let u = _mk(Tk.neg_tilde(), _next())
      u.add(_parampattern()?)
      u
    else
      _postfix()?
    end

  fun ref _postfix(): Node ? =>
    var e = _atom()?
    while true do
      match _id()
      | Tk.dot() =>
        let d = _mk(Tk.dot(), _next())
        d.add(e)
        d.add(_ident("after '.'")?)
        e = d
      | Tk.tilde() =>
        let d = _mk(Tk.tilde(), _next())
        d.add(e)
        d.add(_ident("after '~'")?)
        e = d
      | Tk.chain() =>
        let d = _mk(Tk.chain(), _next())
        d.add(e)
        d.add(_ident("after '.>'")?)
        e = d
      | Tk.lsquare() if not _tok().nl_before =>
        let q = _mk(Tk.qualify(), _tok())
        q.add(e)
        q.add(_typeargs()?)
        e = q
      | Tk.lparen() if not _tok().nl_before =>
        // [receiver, positional, named, partial]
        let c = _mk(Tk.call(), _next())
        c.add(e)
        _args(c)?
        _expect(Tk.rparen(), "after arguments")?
        c.add(_partial())
        e = c
      else
        break
      end
    end
    e

  fun ref _args(c: Node) ? =>
    let pos' = _mk(Tk.positionalargs(), _tok())
    let named = _mk(Tk.namedargs(), _tok())
    let saved = _in_case
    _in_case = false
    if (_id() != Tk.rparen()) and (_id() != Tk.k_where()) then
      repeat pos'.add(_rawseq()?) until not _accept(Tk.comma()) end
    end
    if _accept(Tk.k_where()) then
      repeat
        let na = _mk(Tk.namedarg(), _tok())
        na.add(_ident("for named argument")?)
        _expect(Tk.assign(), "in named argument")?
        na.add(_rawseq()?)
        named.add(na)
      until not _accept(Tk.comma()) end
    end
    _in_case = saved
    c.add(if pos'.size() > 0 then pos' else _none() end)
    c.add(if named.size() > 0 then named else _none() end)

  fun ref _literal(): Node =>
    let t = _next()
    _mk(t.id, t, t.text)

  fun ref _atom(): Node ? =>
    match _id()
    | Tk.id() =>
      let t = _next()
      if t.text == "_" then _mk(Tk.dontcare(), t)
      else _mk(Tk.reference(), t, t.text) end
    | Tk.k_this() => _mk(Tk.k_this(), _next())
    | Tk.int() | Tk.float() | Tk.string() | Tk.k_true() | Tk.k_false() =>
      _literal()
    | Tk.lparen() =>
      let t = _next()
      let saved = _in_case
      _in_case = false
      let first = _rawseq()?
      let r =
        if _id() == Tk.comma() then
          let tu = _mk(Tk.tuple(), t)
          tu.add(first)
          while _accept(Tk.comma()) do tu.add(_rawseq()?) end
          tu
        else
          first
        end
      _in_case = saved
      _expect(Tk.rparen(), "to close '('")?
      r
    | Tk.lsquare() =>
      // [type, elements]
      let a = _mk(Tk.array(), _next())
      let saved = _in_case
      _in_case = false
      if _accept(Tk.k_as()) then
        a.add(_type()?)
        _expect(Tk.colon(), "after array element type")?
      else
        a.add(_none())
      end
      if _id() == Tk.rsquare() then a.add(_none()) else a.add(_rawseq()?) end
      _in_case = saved
      _expect(Tk.rsquare(), "to close array literal")?
      a
    | Tk.k_object() =>
      // [cap, provides, members]
      let o = _mk(Tk.k_object(), _next())
      _annotations(o)?
      o.add(_cap_opt())
      if _accept(Tk.k_is()) then
        let p = _mk(Tk.provides(), _tok())
        p.add(_type()?)
        o.add(p)
      else
        o.add(_none())
      end
      let saved = _in_case
      _in_case = false
      o.add(_members()?)
      _in_case = saved
      _expect(Tk.k_end(), "to end object literal")?
      o
    | Tk.lbrace() => _lambda(Tk.lambda())?
    | Tk.atlbrace() => _lambda(Tk.barelambda())?
    | Tk.at() =>
      // [name, typeargs, positional, named, partial]
      let f = _mk(Tk.fficall(), _next())
      if (_id() == Tk.id()) or (_id() == Tk.string()) then
        let t = _next()
        f.add(_mk(Tk.id(), t, t.text))
      else
        _fail("syntax error: expected FFI function name")?
      end
      f.add(_typeargs()?)
      _expect(Tk.lparen(), "in FFI call")?
      _args(f)?
      _expect(Tk.rparen(), "after FFI arguments")?
      f.add(_partial())
      f
    | Tk.loc() => _mk(Tk.loc(), _next())
    | Tk.k_if() if not _in_case => _if()?
    | Tk.k_while() => _while()?
    | Tk.k_for() => _for()?
    else
      _fail("syntax error: expected an expression, found "
        + _describe(_tok()))?
      _none()
    end

  fun ref _lambda(k: U16): Node ? =>
    // [cap, name, typeparams, params, captures, return, partial, body,
    //  objcap]
    let l = _mk(k, _next())
    _annotations(l)?
    let saved = _in_case
    _in_case = false
    l.add(_cap_opt())
    if _id() == Tk.id() then l.add(_ident("")?) else l.add(_none()) end
    l.add(_typeparams_opt()?)
    _expect(Tk.lparen(), "before lambda parameters")?
    let ps = _mk(Tk.params(), _tok())
    if _id() != Tk.rparen() then
      repeat
        let p = _mk(Tk.param(), _tok())
        p.add(_ident("for lambda parameter")?)
        if _accept(Tk.colon()) then p.add(_type()?) else p.add(_none()) end
        if _accept(Tk.assign()) then p.add(_infix()?) else p.add(_none()) end
        ps.add(p)
      until not _accept(Tk.comma()) end
    end
    _expect(Tk.rparen(), "after lambda parameters")?
    l.add(ps)
    if _id() == Tk.lparen() then
      let cs = _mk(Tk.lambdacaptures(), _next())
      repeat
        if _id() == Tk.k_this() then
          cs.add(_mk(Tk.k_this(), _next()))
        else
          let c = _mk(Tk.lambdacapture(), _tok())
          c.add(_ident("for lambda capture")?)
          if _accept(Tk.colon()) then c.add(_type()?) else c.add(_none()) end
          if _accept(Tk.assign()) then c.add(_infix()?) else c.add(_none()) end
          cs.add(c)
        end
      until not _accept(Tk.comma()) end
      _expect(Tk.rparen(), "after lambda captures")?
      l.add(cs)
    else
      l.add(_none())
    end
    if _accept(Tk.colon()) then l.add(_type()?) else l.add(_none()) end
    l.add(_partial())
    _expect(Tk.dblarrow(), "in lambda")?
    l.add(_rawseq()?)
    _expect(Tk.rbrace(), "to end lambda")?
    l.add(_cap_opt())
    _in_case = saved
    l

  // ---- Control structures ----

  fun ref _if(): Node ? =>
    // [cond, then, else]
    let n = _mk(Tk.k_if(), _next())
    _annotations(n)?
    _if_rest(n, false)?
    _expect(Tk.k_end(), "to end 'if'")?
    n

  fun ref _if_rest(n: Node, is_ifdef: Bool) ? =>
    let saved = _in_case
    _in_case = false
    // A condition's locals are seen to the construct's end (flag).
    n.add(if is_ifdef then _infix()? else _rawseq()?.>set_flag() end)
    _expect(Tk.k_then(), "in 'if'")?
    n.add(_rawseq()?)
    if _id() == Tk.k_elseif() then
      let e = _mk(n.id, _next())
      _annotations(e)?
      _if_rest(e, is_ifdef)?
      let s = _mk(Tk.seq(), _tok())
      s.flag = true   // written elseif
      s.add(e)
      n.add(s)
    elseif _accept(Tk.k_else()) then
      n.add(_annotatedrawseq()?)
    else
      n.add(_none())
    end
    _in_case = saved

  fun ref _ifdef(): Node ? =>
    let n = _mk(Tk.k_ifdef(), _next())
    _annotations(n)?
    _if_rest(n, true)?
    _expect(Tk.k_end(), "to end 'ifdef'")?
    n

  fun ref _iftype(): Node ? =>
    let n = _mk(Tk.k_iftype(), _next())
    _annotations(n)?
    _iftype_rest(n)?
    _expect(Tk.k_end(), "to end 'iftype'")?
    n

  fun ref _iftype_rest(n: Node) ? =>
    // [sub, super, then, else]
    n.add(_type()?)
    _expect(Tk.subtype(), "in 'iftype'")?
    n.add(_type()?)
    _expect(Tk.k_then(), "in 'iftype'")?
    n.add(_rawseq()?)
    if _id() == Tk.k_elseif() then
      let e = _mk(Tk.k_iftype(), _next())
      _annotations(e)?
      _iftype_rest(e)?
      let s = _mk(Tk.seq(), _tok())
      s.flag = true   // written elseif
      s.add(e)
      n.add(s)
    elseif _accept(Tk.k_else()) then
      n.add(_annotatedrawseq()?)
    else
      n.add(_none())
    end

  fun ref _match(): Node ? =>
    // [subject, cases, else]
    let n = _mk(Tk.k_match(), _next())
    _annotations(n)?
    let saved = _in_case
    _in_case = false
    n.add(_rawseq()?)
    let cs = _mk(Tk.cases(), _tok())
    while _id() == Tk.pipe() do
      // [pattern, guard, body]
      let c = _mk(Tk.k_case(), _next())
      _annotations(c)?
      if (_id() == Tk.k_if()) or (_id() == Tk.dblarrow()) then
        c.add(_none())
      else
        _in_case = true
        c.add(_pattern()?)
        _in_case = false
      end
      if _accept(Tk.k_if()) then c.add(_rawseq()?.>set_flag()) else c.add(_none()) end
      if _accept(Tk.dblarrow()) then c.add(_rawseq()?) else c.add(_none()) end
      cs.add(c)
    end
    n.add(cs)
    if _accept(Tk.k_else()) then n.add(_annotatedrawseq()?)
    else n.add(_none()) end
    _in_case = saved
    if _id() != Tk.k_end() then _fail("syntax error: unterminated match")? end
    _next()
    n

  fun ref _else_opt(): Node ? =>
    if _accept(Tk.k_else()) then _annotatedrawseq()? else _none() end

  fun ref _while(): Node ? =>
    // [cond, body, else]
    let n = _mk(Tk.k_while(), _next())
    _annotations(n)?
    let saved = _in_case
    _in_case = false
    n.add(_rawseq()?.>set_flag())
    _expect(Tk.k_do(), "in 'while'")?
    n.add(_rawseq()?)
    n.add(_else_opt()?)
    _in_case = saved
    if _id() != Tk.k_end() then _fail("syntax error: unterminated while loop")? end
    _next()
    n

  fun ref _repeat(): Node ? =>
    // [body, cond, else]
    let n = _mk(Tk.k_repeat(), _next())
    _annotations(n)?
    let saved = _in_case
    _in_case = false
    n.add(_rawseq()?)
    _expect(Tk.k_until(), "in 'repeat'")?
    n.add(_annotatedrawseq()?)
    n.add(_else_opt()?)
    _in_case = saved
    _expect(Tk.k_end(), "to end 'repeat'")?
    n

  fun ref _idseq(): Node ? =>
    if _id() == Tk.lparen() then
      let s = _mk(Tk.idseq(), _next())
      repeat s.add(_idseq()?) until not _accept(Tk.comma()) end
      _expect(Tk.rparen(), "in identifier list")?
      s
    else
      let t = _expect(Tk.id(), "in identifier list")?
      if t.text == "_" then _mk(Tk.dontcare(), t) else _mk(Tk.id(), t, t.text) end
    end

  fun ref _for(): Node ? =>
    // [ids, iterator, body, else]
    let n = _mk(Tk.k_for(), _next())
    _annotations(n)?
    let saved = _in_case
    _in_case = false
    n.add(_idseq()?)
    _expect(Tk.k_in(), "in 'for'")?
    n.add(_rawseq()?)
    _expect(Tk.k_do(), "in 'for'")?
    n.add(_rawseq()?)
    n.add(_else_opt()?)
    _in_case = saved
    _expect(Tk.k_end(), "to end 'for'")?
    n

  fun ref _with(): Node ? =>
    // [withelems, body]
    let n = _mk(Tk.k_with(), _next())
    _annotations(n)?
    let saved = _in_case
    _in_case = false
    let ws = _mk(Tk.withelems(), _tok())
    repeat
      let w = _mk(Tk.withelem(), _tok())
      w.add(_idseq()?)
      _expect(Tk.assign(), "in 'with'")?
      w.add(_rawseq()?)
      ws.add(w)
    until not _accept(Tk.comma()) end
    n.add(ws)
    _expect(Tk.k_do(), "in 'with'")?
    n.add(_rawseq()?)
    _in_case = saved
    _expect(Tk.k_end(), "to end 'with'")?
    n

  fun ref _try(): Node ? =>
    // [body, else, then]
    let n = _mk(Tk.k_try(), _next())
    _annotations(n)?
    let saved = _in_case
    _in_case = false
    n.add(_rawseq()?)
    n.add(_else_opt()?)
    if _accept(Tk.k_then()) then n.add(_annotatedrawseq()?)
    else n.add(_none()) end
    _in_case = saved
    if _id() != Tk.k_end() then _fail("syntax error: unterminated try expression")? end
    _next()
    n

  fun ref _recover(): Node ? =>
    // [cap, body]
    let n = _mk(Tk.k_recover(), _next())
    _annotations(n)?
    let saved = _in_case
    _in_case = false
    n.add(_cap_opt())
    n.add(_rawseq()?)
    _in_case = saved
    _expect(Tk.k_end(), "to end 'recover'")?
    n
