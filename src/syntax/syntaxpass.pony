primitive SyntaxPass
  """
  ponyc's syntax pass (src/libponyc/pass/syntax.c), as Shanks's parser
  makes it (shanks-parser.el's shanks--perror checks): what the grammar
  lets through but ponyc rejects before any names are looked up.  It
  reports every error it finds, as ponyc does, and the module is not
  checked further if it finds any.  The messages are ponyc's, after
  "syntax error: ", as hoof's parser gives its own.
  """
  fun apply(m: Node box, soft: Array[(USize, String)] box = Array[(USize, String)],
    deferred: Array[(USize, String)] = Array[(USize, String)])
    : Array[String] iso^
  =>
    """
    The errors that stop the module's checking; deferred gets those that
    don't (where likely, unlikely and exhaustive may appear), which the
    checker reports with its own.
    """
    let w = _SyntaxWalk(m.source.path, deferred)
    for (l, msg) in soft.values() do w.err(l, msg) end
    for e in m.children.values() do
      if e.id == Tk.k_use() then w.use_clause(e) else w.entity(e) end
    end
    w.errors = recover Array[String] end

class _SyntaxWalk
  let _path: String
  var errors: Array[String] iso = recover Array[String] end
  var _in_constraint: Bool = false
  let _deferred: Array[(USize, String)]
  // A repeat's until condition, where likely and unlikely may be.
  var _until: (Node box | None) = None

  new create(path: String, deferred: Array[(USize, String)]) =>
    _path = path
    _deferred = deferred

  fun ref err(line: USize, msg: String) =>
    errors.push(_path + ":" + line.string() + ": syntax error: " + msg)

  fun _kid(n: Node box, i: USize): (Node box | None) =>
    try
      let k = n.children(i)?
      if k.id == Tk.none() then None else k end
    end

  // ---- Definitions ----

  fun ref use_clause(u: Node box) =>
    _annotations(u)
    match _kid(u, 1)
    | let f: Node box if f.id == Tk.ffidecl() => _ffi(f, true)
    end
    match _kid(u, 2) | let g: Node box => _ifdef_cond(g, "use guard") end

  fun ref entity(n: Node box) =>
    _annotations(n)
    let k = Tk.name(n.id)
    let tps = _kid(n, 2)
    let provides = _kid(n, 3)
    if (n.id == Tk.k_type()) and (provides is None) then
      err(n.line, "a type alias must specify a type")
    elseif n.flag and (n.id != Tk.k_actor()) then
      err(n.line, (if n.id == Tk.k_type() then "type alias" else k end) + " cannot specify C api")
    elseif n.flag and (tps isnt None) then
      err(n.line, "generic actor cannot specify C api")
    end
    if (n.id == Tk.k_type()) and (provides is None) and _annotated(n, "c_api") then
      err(n.line, "exported type alias must have a target type")
    end
    if (tps isnt None) and (try n.children(0)?.text == "Main" else false end) then
      err(n.line, "the Main actor cannot have type parameters")
    end
    if (provides isnt None) and (n.id != Tk.k_type()) then
      if _annotated(n, "nosupertype") then
        err(n.line, "a 'nosupertype' type cannot specify a provides list")
      else
        match provides | let p: Node box => for t in p.children.values() do _provides_type(t) end end
      end
    end
    match tps | let t: Node box => _typeparams(t) end
    match provides | let p: Node box => for t in p.children.values() do _type(t) end end
    match _kid(n, 4) | let ms: Node box => _members(ms, false) end

  fun ref _members(ms: Node box, obj: Bool) =>
    for m in ms.children.values() do
      if (m.id == Tk.fvar()) or (m.id == Tk.flet()) or (m.id == Tk.fembed()) then
        if obj and (_kid(m, 2) is None) then
          err(m.line, "object literal fields must be initialized")
        end
        match _kid(m, 1) | let t: Node box => _type(t) end
        match _kid(m, 2) | let e: Node box => _expr(e) end
      else
        _method(m)
      end
    end

  fun ref _method(m: Node box) =>
    // [cap, name, typeparams, params, return type, partial, body, guard]
    _annotations(m)
    match _kid(m, 2) | let t: Node box => _typeparams(t) end
    match _kid(m, 3)
    | let ps: Node box =>
      for p in ps.children.values() do
        if p.id == Tk.ellipsis() then
          err(p.line, "... may only appear in FFI declarations")
        else
          match _kid(p, 1) | let t: Node box => _type(t) end
          match _kid(p, 2) | let e: Node box => _expr(e) end
        end
      end
    end
    match _kid(m, 4)
    | let r: Node box =>
      if (m.id == Tk.k_fun()) and Tk.is_cap(r.id) then
        err(r.line, "function return type: " + Tk.name(r.id))
      end
      _type(r)
    end
    match _kid(m, 6) | let b: Node box => _seq(b, true, false) end

  fun _annotated(n: Node box, name: String): Bool =>
    match n.annotations
    | let a: Array[String] box =>
      for x in a.values() do if x == name then return true end end
    end
    false

  fun ref _annotations(n: Node box) =>
    """syntax_annotation: no ponyint, and only inline takes a value."""
    match n.annotations
    | let a: Array[String] box =>
      for name in a.values() do
        if name.at("ponyint") then
          err(n.line, "annotations starting with 'ponyint' are reserved for internal use")
        end
      end
    end
    match n.annotation_values
    | let vs: Array[(String, String)] box =>
      for (name, v) in vs.values() do
        if v == "?" then continue end
        if name != "inline" then
          err(n.line, "annotation '" + name + "' does not accept an argument")
        else
          let digits = recover val v.clone().>remove("_") end
          if _all(digits, '0') then
            err(n.line, "'inline' argument must be a positive integer")
          elseif _too_large(digits) then
            err(n.line, "'inline' argument is too large")
          end
        end
      end
    end

  fun ref _annotation_place(n: Node box) =>
    """check_annotation_location, for an expression's annotations."""
    match n.annotations
    | let a: Array[String] box =>
      for name in a.values() do
        if ((name == "likely") or (name == "unlikely"))
          and (n.id != Tk.k_if()) and (n.id != Tk.k_while()) and (n.id != Tk.k_case())
          and not (match _until | let u: Node box => u is n else false end)
        then
          _deferred.push((n.line, "a '" + name
            + "' annotation can only appear on the condition of an if, while, or until, or on the case of a match"))
        elseif (name == "exhaustive") and (n.id != Tk.k_match()) then
          _deferred.push((n.line, "an 'exhaustive' annotation can only appear on a match expression"))
        end
      end
    end

  fun _all(s: String, c: U8): Bool =>
    for x in s.values() do if x != c then return false end end
    true

  fun _too_large(s: String): Bool =>
    """Whether the integer s is more than 2^64 - 1."""
    if s.at("0x") or s.at("0b") then
      return try s.u128()? > U64.max_value().u128() else true end
    end
    var t = s
    while t.at("0") and (t.size() > 1) do t = t.substring(1) end
    let max = "18446744073709551615"
    (t.size() > max.size()) or ((t.size() == max.size()) and (t > max))

  // ---- Types ----

  fun ref _typeparams(tps: Node box) =>
    for tp in tps.children.values() do
      match _kid(tp, 1)
      | let c: Node box =>
        _constraint_ephemeral(c)
        let saved = _in_constraint
        _in_constraint = true
        _type(c)
        _in_constraint = saved
      end
      match _kid(tp, 2) | let d: Node box => _type(d) end
    end

  fun ref _provides_type(t: Node box): Bool =>
    """Only interfaces, traits and intersections of them (check_provides_type)."""
    match t.id
    | Tk.nominal() =>
      match _kid(t, 3)
      | let c: Node box =>
        err(c.line, "can't specify a capability in a provides type")
        return false
      end
      match _kid(t, 4)
      | let e: Node box =>
        err(e.line, "can't specify ephemeral in a provides type")
        return false
      end
      true
    | Tk.isecttype() =>
      for k in t.children.values() do if not _provides_type(k) then return false end end
      true
    else
      err(t.line, "invalid provides type. Can only be interfaces, traits and "
        + "intersects of those.")
      false
    end

  fun ref _constraint_ephemeral(c: Node box) =>
    if c.id == Tk.nominal() then
      match _kid(c, 4)
      | let e: Node box if e.id == Tk.ephemeral() =>
        err(e.line, "can't specify ephemeral (^) in a type parameter constraint")
      end
    elseif (c.id == Tk.uniontype()) or (c.id == Tk.isecttype()) or (c.id == Tk.tupletype()) then
      for k in c.children.values() do _constraint_ephemeral(k) end
    end

  fun ref _type(t: Node box) =>
    match t.id
    | Tk.nominal() =>
      match _kid(t, 3)
      | let c: Node box if Tk.is_gencap(c.id) and not _in_constraint =>
        err(c.line, "a capability set can only appear in a type constraint")
      end
      match _kid(t, 2)
      | let ta: Node box =>
        let saved = _in_constraint
        _in_constraint = false
        for a in ta.children.values() do _type(a) end
        _in_constraint = saved
      end
    | Tk.thistype() => err(t.line, "in a type, 'this' can only be used as a viewpoint")
    | Tk.arrowtype() =>
      for k in t.children.values() do
        if k.id != Tk.thistype() then _type(k) end
      end
    | Tk.lambdatype() | Tk.barelambdatype() =>
      // [cap, name, typeparams, params, return, partial, objcap, eph]
      if t.id == Tk.barelambdatype() then
        if _kid(t, 0) isnt None then
          err(t.line, "a bare lambda cannot specify a receiver capability")
        elseif _kid(t, 2) isnt None then
          err(t.line, "a bare lambda cannot specify type parameters")
        else
          match _kid(t, 6)
          | let c: Node box if c.id != Tk.c_val() =>
            err(t.line, "a bare lambda can only have a 'val' capability")
          end
        end
      end
      match _kid(t, 6)
      | let c: Node box if Tk.is_gencap(c.id) and not _in_constraint =>
        err(c.line, "a capability set can only appear in a type constraint")
      end
      let saved = _in_constraint
      _in_constraint = false
      match _kid(t, 2) | let tps: Node box => _typeparams(tps) end
      match _kid(t, 3) | let ps: Node box => for p in ps.children.values() do _type(p) end end
      match _kid(t, 4) | let r: Node box => _type(r) end
      _in_constraint = saved
    | Tk.constant() => err(t.line, "Compile time expressions not yet supported")
    | Tk.int() | Tk.float() | Tk.string() | Tk.k_true() | Tk.k_false() =>
      err(t.line, "Value formal parameters not yet supported")
    else
      for k in t.children.values() do if k.id != Tk.none() then _type(k) end end
    end

  // ---- Expressions ----

  fun ref _ffi(f: Node box, decl: Bool) =>
    """syntax_ffi: one return type, no defaults or named arguments, no ?."""
    // [name, typeargs, params or positional, named, partial]
    let targs = _kid(f, 1)
    let n = match targs | let ta: Node box => ta.children.size() else 0 end
    if (decl and (n == 0)) or (n > 1) then
      err(f.line, "FFI functions must specify a single return type")
    end
    match targs | let ta: Node box => for t in ta.children.values() do _type(t) end end
    let last = try f.children(f.children.size() - 1)? else return end
    if last.id == Tk.question_mark() then
      err(last.line,
        if decl then
          "Partial FFI is no longer supported. 'pony_error()' has been removed, so an FFI declaration can no longer be partial. Remove the '?'."
        else
          "Partial FFI is no longer supported. 'pony_error()' has been removed, so an FFI call can no longer be partial. Remove the '?'."
        end)
    end
    match _kid(f, 2)
    | let ps: Node box =>
      var i: USize = 0
      while i < ps.children.size() do
        try
          let p = ps.children(i)?
          if decl then
            if p.id == Tk.param() then
              if _kid(p, 2) isnt None then err(p.line, "FFIs parameters cannot have default values") end
              match _kid(p, 1) | let t: Node box => _type(t) end
            elseif (p.id == Tk.ellipsis()) and ((i + 1) < ps.children.size()) then
              err(p.line, "... must be the last parameter")
            end
          else
            _expr(p)
          end
        end
        i = i + 1
      end
    end
    if not decl then
      match _kid(f, 3)
      | let na: Node box if na.children.size() > 0 => err(na.line, "FFIs cannot take named arguments")
      end
    end

  fun ref _ifdef_cond(n: Node box, context: String) =>
    """syntax_ifdef_cond: and, or, not, platform flags and quoted user flags."""
    match n.id
    | Tk.k_and() | Tk.k_or() | Tk.k_not() =>
      for k in n.children.values() do _ifdef_cond(k, context) end
    | Tk.string() =>
      if _platform(n.text.lower()) or (n.text.lower() == "ndebug")
        or (n.text.lower() == "unknown_os") or (n.text.lower() == "unknown_size")
      then
        err(n.line, "\"" + n.text + "\" is not a valid user build flag")
      end
    | Tk.reference() =>
      if not _platform(n.text) then
        err(n.line, "\"" + n.text + "\" is not a valid platform flag")
      end
    | Tk.seq() =>
      if n.children.size() > 1 then
        err(n.line, "Sequence not allowed in " + context)
      else
        for k in n.children.values() do _ifdef_cond(k, context) end
      end
    | Tk.none() => None
    else
      err(n.line, "Invalid " + context)
    end

  fun _platform(s: String): Bool =>
    """ponyc's platform flags (os_is_target), with riscv from ponyc main."""
    for f in ["bsd"; "freebsd"; "dragonfly"; "openbsd"; "linux"; "osx"; "windows"
      "posix"; "x86"; "arm"; "lp64"; "llp64"; "ilp32"; "native128"; "debug"
      "bigendian"; "littleendian"; "runtimestats"; "runtimestatsmessages"
      "riscv"].values()
    do
      if s == f then return true end
    end
    false

  fun _jumps(k: Node box): Bool =>
    """A jump, or a sequence (parenthesised) ending in one."""
    match k.id
    | Tk.k_return() | Tk.k_break() | Tk.k_continue() | Tk.k_error() => true
    | Tk.seq() => try _jumps(k.children(k.children.size() - 1)?) else false end
    else false
    end

  fun ref _seq(s: Node box, body: Bool, clause: Bool) =>
    """
    A sequence: a method's body (body) or an ifdef's clause (clause),
    where a compile intrinsic or a compile error may be.
    """
    if s.id != Tk.seq() then
      _expr(s)
      return
    end
    var at: USize = 0
    for k in s.children.values() do
      at = at + 1
      // After a jump, in this sequence or as the end of one in it (ponyc's
      // syntax_return walks up the sequences it's in).
      if (at < s.children.size()) and _jumps(k) then
        try err(s.children(at)?.line, "Unreachable code") end
      end
      if k.id == Tk.k_compile_error() then
        let reason = _kid(k, 0)
        if not clause then
          err(k.line, "a compile error must be in an ifdef")
        elseif not (match reason
          | let r: Node box =>
            (r.id == Tk.string()) or
              ((r.id == Tk.seq()) and (try r.children(0)?.id == Tk.string() else false end))
          else false end)
        then
          err(k.line, "a compile error must have a string literal reason for the error")
        elseif (s.children.size() > 1) or
          (match reason | let r: Node box => (r.id == Tk.seq()) and (r.children.size() > 1) else false end)
        then
          err(k.line, "a compile error must be the entire ifdef clause")
        end
      elseif k.id == Tk.k_compile_intrinsic() then
        if not body then err(k.line, "a compile intrinsic must be a method body") end
        var first: USize = 0
        if try s.children(0)?.id == Tk.string() else false end then first = 1 end
        if (try not (s.children(first)? is k) else true end)
          or (s.children.size() > (first + 1)) or (_kid(k, 0) isnt None)
        then
          err(k.line, "a compile intrinsic must be the entire body")
        end
      end
    end
    for k in s.children.values() do
      if (k.id == Tk.k_compile_error()) or (k.id == Tk.k_compile_intrinsic()) then
        match _kid(k, 0) | let v: Node box => _expr(v) end
      else
        _expr(k)
      end
    end

  fun ref _expr(n: Node box) =>
    _annotations(n)
    _annotation_place(n)
    if n.id == Tk.k_repeat() then _until = _kid(n, 1) end
    match n.id
    | Tk.seq() => _seq(n, false, false)
    | Tk.fficall() => _ffi(n, false)
    | Tk.k_ifdef() =>
      // [cond, then, else]
      match _kid(n, 0) | let c: Node box => _ifdef_cond(c, "ifdef condition") end
      match _kid(n, 1) | let t: Node box => _seq(t, false, true) end
      match _kid(n, 2)
      | let e: Node box => if e.id == Tk.k_ifdef() then _expr(e) else _seq(e, false, true) end
      end
    | Tk.k_consume() =>
      match _kid(n, 1)
      | let t: Node box =>
        let ok = match t.id
          | Tk.k_this() | Tk.reference() => true
          | Tk.dot() =>
            try
              let l = t.children(0)?
              (l.id != Tk.call()) and (l.id != Tk.seq())
            else false end
          else false
          end
        if not ok then err(t.line, "Consume expressions must specify an identifier or field") end
        _expr(t)
      end
    | Tk.k_embed() => err(n.line, "Local variables cannot be embedded")
    | Tk.qualify() =>
      // Type arguments on an expression that jumps away (shanks--qualify).
      var l = try n.children(0)? else return end
      while (l.id == Tk.seq()) and (l.children.size() == 1) do
        l = try l.children(0)? else break end
      end
      match l.id
      | Tk.k_return() | Tk.k_break() | Tk.k_continue() | Tk.k_error() =>
        err(n.line, "a receiver can't be an expression that jumps away with no value")
      else
        for k in n.children.values() do
          if k.id == Tk.none() then continue end
          if _is_type(k.id) then _type(k) else _expr(k) end
        end
      end
    | Tk.k_object() =>
      match _kid(n, 1) | let p: Node box => for t in p.children.values() do _type(t) end end
      match _kid(n, 2) | let ms: Node box => _members(ms, true) end
    | Tk.lambda() | Tk.barelambda() =>
      // [cap, name, typeparams, params, captures, return, partial, body, objcap]
      match _kid(n, 5)
      | let r: Node box =>
        if Tk.is_cap(r.id) then err(r.line, "lambda return type: " + Tk.name(r.id)) end
        _type(r)
      end
      match _kid(n, 4)
      | let cs: Node box =>
        for c in cs.children.values() do
          if c.id == Tk.k_this() then
            err(c.line, "use a named capture to capture 'this'")
          elseif (_kid(c, 1) isnt None) and (_kid(c, 2) is None) then
            err(c.line, "value missing for lambda expression capture (cannot specify type without value)")
          end
          match _kid(c, 1) | let t: Node box => _type(t) end
          match _kid(c, 2) | let v: Node box => _expr(v) end
        end
      end
      match _kid(n, 2) | let t: Node box => _typeparams(t) end
      match _kid(n, 3)
      | let ps: Node box =>
        for p in ps.children.values() do
          match _kid(p, 1) | let t: Node box => _type(t) end
          match _kid(p, 2) | let e: Node box => _expr(e) end
        end
      end
      match _kid(n, 7) | let b: Node box => _seq(b, false, false) end
    | Tk.k_match() =>
      // [subject, cases, else]
      match _kid(n, 1)
      | let cs: Node box =>
        try
          let last = cs.children(cs.children.size() - 1)?
          if _kid(last, 2) is None then err(last.line, "Last case in match must have a body") end
        end
      end
      for k in n.children.values() do if k.id != Tk.none() then _expr(k) end end
    | Tk.k_as() =>
      match _kid(n, 0)
      | let l: Node box if (l.id == Tk.int()) or (l.id == Tk.float()) =>
        err(l.line, "Cannot cast uninferred numeric literal")
      end
      match _kid(n, 0) | let l: Node box => _expr(l) end
      match _kid(n, 1) | let t: Node box => _type(t) end
    | Tk.constant() => err(n.line, "Compile time expressions not yet supported")
    | Tk.k_iftype() =>
      // [sub, super, then, else]: the supertype is a constraint.
      match _kid(n, 0) | let t: Node box => _type(t) end
      match _kid(n, 1)
      | let t: Node box =>
        let saved = _in_constraint
        _in_constraint = true
        _type(t)
        _in_constraint = saved
      end
      match _kid(n, 2) | let b: Node box => _expr(b) end
      match _kid(n, 3) | let b: Node box => _expr(b) end
    else
      for k in n.children.values() do
        if k.id == Tk.none() then continue end
        if _is_type(k.id) then _type(k) else _expr(k) end
      end
    end

  fun _is_type(k: U16): Bool =>
    match k
    | Tk.nominal() | Tk.uniontype() | Tk.isecttype() | Tk.tupletype() | Tk.arrowtype()
    | Tk.thistype() | Tk.lambdatype() | Tk.barelambdatype() | Tk.typeargs() => true
    else false
    end
