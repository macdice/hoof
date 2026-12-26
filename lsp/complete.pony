use "collections"
use "files"
use "json"
use "../src/syntax"
use "../src/sema"

class Complete
  """
  What may be written where the cursor is: after a dot, the members of
  the type of what's before it; elsewhere, the locals, fields, methods
  and types in scope.  The text being typed rarely checks, so the names
  and types come from the last analysis that did, and what's before the
  dot is read from the text as it is now (a chain of names, each
  perhaps called with no arguments: `env.out`, `this.name().size`).
  """
  let _a: Analysis
  let _path: String
  let _line: USize
  let _modl: Module

  new create(a: Analysis, path: String, line: USize) ? =>
    _a = a
    _path = path
    _line = line
    _modl = _module(a, path)?

  fun ref items(text: String, line: USize, col: USize): JSONArray =>
    let s = try text.split_by("\n")(line - 1)? else "" end
    // The word being typed, then what's before it.
    var i = (col - 1).min(s.size())
    while (i > 0) and _word(try s(i - 1)? else ' ' end) do i = i - 1 end
    let typer = _typer()
    var out = JSONArray
    if (i > 0) and (try s(i - 1)? == '.' else false end) then
      match _chain_type(s.substring(0, (i - 1).isize()), typer)
      | let t: Type => out = _members(t, out, false)
      | let e: Entity => out = _members(TTypeRef(_self_of(e)), out, true)
      end
      return out
    end
    // Names in scope.
    let seen = Set[String]
    match typer
    | let t: Typer =>
      for (n, l) in t.locals.pairs() do
        if (n.line <= _line) and (l.name != "_") and not l.name.at("$")
          and not seen.contains(l.name)
        then
          seen.set(l.name)
          out = out.push(_item(l.name, if l.is_param then 6 else 6 end,
            Types.string(l.ty), ""))
        end
      end
      out = _members(_self_of(t.inst.meth.owner), out, false, seen)
    end
    for e in _visible().values() do
      if not seen.contains(e.name) then
        seen.set(e.name)
        out = out.push(_item(e.name, _type_kind(e.kind), _kind_word(e.kind), e.node.text))
      end
    end
    out

  // ---- Signatures ----

  fun ref signature(text: String, line: USize, col: USize): JSONValue =>
    """
    The method a call the cursor is in the arguments of calls: its
    signature, and which parameter the cursor is at.
    """
    let s = try text.split_by("\n")(line - 1)? else return None end
    // Back to the call's unmatched (, counting the commas at its depth.
    var i = (col - 1).min(s.size())
    var depth: USize = 0
    var commas: I64 = 0
    while i > 0 do
      let c = try s(i - 1)? else ' ' end
      if (c == ')') or (c == ']') or (c == '}') then depth = depth + 1
      elseif (c == '[') or (c == '{') then
        if depth == 0 then return None end
        depth = depth - 1
      elseif c == '(' then
        if depth == 0 then break end
        depth = depth - 1
      elseif (c == ',') and (depth == 0) then commas = commas + 1
      elseif c == '"' then return None   // (in a string: not worked out)
      end
      i = i - 1
    end
    if i == 0 then return None end
    let before: String val = s.substring(0, (i - 1).isize())
    let segs = _segments(before)
    let name = try segs(segs.size() - 1)? else return None end
    let typer = _typer()
    let m: Method = try
        if segs.size() == 1 then
          // f(...) on this, or Type(...) for its create.
          match _first(name, typer)
          | let e: Entity => e.methods("create")?
          else
            match typer
            | let t: Typer =>
              Lookup.method(_a.prog, t.inst.meth.owner, name) as Method
            else error
            end
          end
        else
          let recv: String val = before.substring(0, (before.size() - name.size() - 1).isize())
          match _chain_type(recv, typer)
          | let t: Type =>
            Lookup.method(_a.prog, (_nominal(t) as TNominal).ent, name) as Method
          | let e: Entity => Lookup.method(_a.prog, e, name) as Method
          else error
          end
        end
      else return None
      end
    let label = Decl.method(m)
    var params = JSONArray
    try
      for p in m.node(3)?.children.values() do
        let pt: String val = p(0)?.text + (try ": " + _written(p(1)?) else "" end)
        params = params.push(JSONObject.update("label", pt))
      end
    end
    JSONObject
      .update("signatures", JSONArray.push(JSONObject
        .update("label", label)
        .update("documentation", JSONObject.update("kind", "markdown").update("value", Decl.doc(m)))
        .update("parameters", params)))
      .update("activeSignature", I64(0))
      .update("activeParameter", commas)

  fun _written(n: Node): String =>
    """A type as its source writes it."""
    let lines = n.source.text.split_by("\n")
    try
      let s = lines(n.line - 1)?
      // To the next , or ) or = at its depth.
      var i = n.col - 1
      var depth: USize = 0
      while i < s.size() do
        let c = s(i)?
        if (c == '(') or (c == '[') then depth = depth + 1
        elseif ((c == ')') or (c == ']')) then
          if depth == 0 then break end
          depth = depth - 1
        elseif ((c == ',') or (c == '=')) and (depth == 0) then break
        end
        i = i + 1
      end
      let out: String ref = s.substring((n.col - 1).isize(), i.isize()).clone()
      out.strip()
      out.clone()
    else ""
    end

  // ---- What's before the dot ----

  fun ref _chain_type(before: String, typer: (Typer | None)): (Type | Entity | None) =>
    """The type of a chain of names (or the type a type's name is)."""
    let segs = _segments(before)
    if segs.size() == 0 then return None end
    var cur: (Type | Entity | None) = None
    var first = true
    for seg in segs.values() do
      cur = if first then _first(seg, typer) else
          match cur
          | let t: Type => _member_type(t, seg)
          | let e: Entity => _static_member_type(e, seg)
          else None
          end
        end
      first = false
      if cur is None then return None end
    end
    cur

  fun _segments(before: String): Array[String] =>
    """`a.b().c` (at the end of before) as a, b, c; none if it isn't one."""
    let out = Array[String]
    var i = before.size()
    while true do
      // Skip an empty call's parentheses.
      if (i >= 2) and (try (before(i - 1)? == ')') and (before(i - 2)? == '(') else false end) then
        i = i - 2
      end
      var j = i
      if (j > 0) and (try before(j - 1)? == '"' else false end) then
        // A string literal: back to its opening quote.
        j = j - 1
        while (j > 0) and not ((try before(j - 1)? == '"' else true end)
          and not (try before(j - 2)? == '\\' else false end)) do j = j - 1 end
        if j == 0 then return Array[String] end
        j = j - 1
        out.unshift("\"")
      else
        while (j > 0) and _word(try before(j - 1)? else ' ' end) do j = j - 1 end
        if j == i then return Array[String] end
        out.unshift(before.substring(j.isize(), i.isize()))
      end
      if (j > 0) and (try before(j - 1)? == '.' else false end) then i = j - 1
      else break
      end
    end
    out

  fun ref _first(name: String, typer: (Typer | None)): (Type | Entity | None) =>
    if name == "\"" then
      match _a.prog.lookup_type(_modl, "String") | let e: Entity => return _self_of(e) end
    end
    match typer
    | let t: Typer =>
      if name == "this" then return _self_of(t.inst.meth.owner) end
      // The local of that name declared nearest before the line.
      var best: (Local | None) = None
      var at: USize = 0
      for (n, l) in t.locals.pairs() do
        if (l.name == name) and (n.line <= _line) and (n.line >= at) then
          best = l
          at = n.line
        end
      end
      match best | let l: Local => return l.ty end
      match _member_type(_self_of(t.inst.meth.owner), name)
      | let ft: Type => return ft
      end
    end
    match _a.prog.lookup_type(_modl, name) | let e: Entity => e end

  fun ref _member_type(t: Type, name: String): (Type | None) =>
    """A field's type, or a method's result, on a value of type t."""
    match _nominal(t)
    | let n: TNominal =>
      for f in n.ent.fields.values() do
        if f.name == name then
          return try _in(n, f.node(1)?, n.ent.modl, None) end
        end
      end
      match Lookup.method(_a.prog, n.ent, name)
      | let m: Method => try _in(n, m.node(4)?, m.owner.modl, m) end
      end
    end

  fun ref _static_member_type(e: Entity, name: String): (Type | None) =>
    """`Foo.create()`, `Prim.f()`: a constructor's type, or the result."""
    match Lookup.method(_a.prog, e, name)
    | let m: Method =>
      if m.kind == Tk.k_new() then _self_of(e)
      else try _in(_self_of(e), m.node(4)?, m.owner.modl, m) end
      end
    end

  fun ref _in(n: TNominal, tn: Node, modl: Module, m: (Method | None)): (Type | None) =>
    """A type written in n's entity (or its method m), n's arguments put in."""
    if tn.is_none() then return None end
    let t = _a.prog.resolve(tn, Scope(modl, n.ent, m))
    Subst(t, n.ent.typeparams, n.args)

  // ---- Members ----

  fun ref _members(t: Type, out': JSONArray, static: Bool,
    seen: Set[String] = Set[String]): JSONArray
  =>
    var out = out'
    let n = match _nominal(t) | let n': TNominal => n' else return out end
    let mine = n.ent.pkg is _modl.pkg
    if not static then
      for f in n.ent.fields.values() do
        if (f.name.at("_") and not mine) or seen.contains(f.name) then continue end
        seen.set(f.name)
        out = out.push(_item(f.name, 5, Decl.field(f), ""))
      end
    end
    let names = Array[Method]
    _all_methods(n.ent, names)
    for m in names.values() do
      if (m.name.at("_") and not mine) or seen.contains(m.name) then continue end
      // On a type's name, its constructors (and a primitive's functions);
      // on a value, its functions and behaviours.
      if static and (m.kind != Tk.k_new()) and (n.ent.kind != Tk.k_primitive()) then continue end
      if (not static) and (m.kind == Tk.k_new()) then continue end
      seen.set(m.name)
      out = out.push(_item(m.name, if m.kind == Tk.k_new() then 4 else 2 end,
        Decl.method(m), Decl.doc(m)))
    end
    out

  fun ref _all_methods(e: Entity, out: Array[Method]) =>
    """e's methods in source order, then those it gets from its traits."""
    let names = Set[String]
    for m in e.method_order.values() do names.set(m.name); out.push(m) end
    for (name, _) in e.methods.pairs() do
      if not names.contains(name) then
        match Lookup.method(_a.prog, e, name) | let m: Method => out.push(m) end
      end
    end

  fun _nominal(t: Type): (TNominal | None) =>
    match Types.lit(t)
    | let n: TNominal => n
    | let r: TTypeRef => r.ty
    | let a: TArrow => _nominal(a.right)
    else None
    end

  fun _self_of(e: Entity): TNominal =>
    let args = Array[Type]
    for tp in e.typeparams.values() do args.push(TParam(tp, Cap.none())) end
    TNominal(e, args, e.defcap)

  // ---- Where ----

  fun tag _module(a: Analysis, path: String): Module ? =>
    for p in a.prog.packages.values() do
      for m in p.modules.values() do
        if Path.clean(m.node.source.path) == path then return m end
      end
    end
    error

  fun ref _typer(): (Typer | None) =>
    """The typer of the method the line is in: the last to begin before it."""
    var best: (Typer | None) = None
    var at: USize = 0
    for t in _a.typers.values() do
      let n = t.inst.meth.node
      if (Path.clean(n.source.path) == _path) and (n.line <= _line) and (n.line >= at) then
        best = t
        at = n.line
      end
    end
    best

  fun ref _visible(): Array[Entity] =>
    """The types the module sees: its package's, what it opens, builtin's."""
    let out = Array[Entity]
    let pkgs = Array[Package]
    pkgs.push(_modl.pkg)
    for p in _modl.opened.values() do pkgs.push(p) end
    match _a.prog.builtin | let b: Package => pkgs.push(b) end
    for p in pkgs.values() do
      let mine = p is _modl.pkg
      for e in p.declared.values() do
        if mine or not e.name.at("_") then out.push(e) end
      end
    end
    out

  // ---- Items ----

  fun _item(label: String, kind: I64, detail: String, doc: String): JSONObject =>
    var o = JSONObject.update("label", label).update("kind", kind)
    if detail.size() > 0 then o = o.update("detail", detail) end
    if doc.size() > 0 then
      o = o.update("documentation", JSONObject.update("kind", "markdown").update("value", doc))
    end
    o

  fun _type_kind(k: U16): I64 =>
    """CompletionItemKind: Class 7, Interface 8, Struct 22, TypeParameter 25."""
    if (k == Tk.k_trait()) or (k == Tk.k_interface()) then 8
    elseif (k == Tk.k_struct()) or (k == Tk.k_primitive()) then 22
    elseif k == Tk.k_type() then 25
    else 7
    end

  fun _kind_word(k: U16): String =>
    if k == Tk.k_class() then "class"
    elseif k == Tk.k_actor() then "actor"
    elseif k == Tk.k_primitive() then "primitive"
    elseif k == Tk.k_struct() then "struct"
    elseif k == Tk.k_trait() then "trait"
    elseif k == Tk.k_interface() then "interface"
    else "type"
    end

  fun _word(c: U8): Bool =>
    ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z'))
      or ((c >= '0') and (c <= '9')) or (c == '_') or (c == '\'')
