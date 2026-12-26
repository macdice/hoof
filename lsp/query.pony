use "collections"
use "files"
use "../src/syntax"
use "../src/sema"

class Query
  """
  Questions about a place in a checked package: what is the name there
  (hover), and where is it defined.  The name is found in the syntax
  tree, and what it is from the checker's typers: a local's type, the
  receiver's type for a field or method, or the type named.
  """
  let _a: Analysis

  new create(a: Analysis) =>
    _a = a

  // ---- Hover ----

  fun ref hover(path: String, line: USize, col: USize): (String | None) =>
    (let x, let p, let t) = try _at(path, line, col)? else return None end
    let modl = try _module(path)? else return None end
    let ty = _type_of(x)
    // A name after a dot: a field or method of the receiver's type (the
    // method the checker picked, where it's called).
    if (p.id == Tk.dot()) and (try p(1)? is x else false end) then
      match _called(p, t)
      | let m: Method => return _method(m)
      end
      match _receiver_entity(p)
      | let e: Entity => return _member(e, x.text, _type_of(p))
      end
    end
    if x.id == Tk.reference() then
      match _local(x)
      | (let l: Local, _) => return _code(_local_kind(x, l) + " " + l.name + ": " + Types.string(l.ty))
      end
      match _enclosing(x)
      | let e: Entity =>
        match _member(e, x.text, ty) | let s: String => return s end
      end
      match _a.prog.lookup_type(modl, x.text)
      | let e: Entity =>
        // `Foo(...)` and `Foo`: the type, and the constructor called.
        match _called(x, t)
        | let m: Method if m.kind == Tk.k_new() =>
          return _entity(e) + "\n\n---\n\n" + _method(m)
        end
        return _entity(e)
      end
    end
    if (x.id == Tk.id()) and (p.id == Tk.nominal()) then
      match _a.prog.lookup_type(modl, x.text)
      | let e: Entity => return _entity(e)
      end
    end
    // Declarations: a parameter or local, a field, a method, a type.
    if (p.id == Tk.param()) or (p.id == Tk.k_let()) or (p.id == Tk.k_var()) then
      match _local(p)
      | (let l: Local, _) => return _code(_local_kind(p, l) + " " + l.name + ": " + Types.string(l.ty))
      end
    end
    if _is_entity(p) and (try p(0)? is x else false end) then
      match _a.prog.lookup_type(modl, x.text)
      | let e: Entity => return _entity(e)
      end
    end
    if _is_method(p) and (try p(1)? is x else false end) then
      match _enclosing(p)
      | let e: Entity =>
        match _member(e, x.text, None) | let s: String => return s end
      end
    end
    if _is_field(p) then
      match _enclosing_entity_at(modl, x)
      | let e: Entity => match _member(e, x.text, None) | let s: String => return s end
      end
    end
    match ty
    | let ty': Type => _code(Types.string(ty'))
    else None
    end

  fun ref _member(e: Entity, name: String, ty: (Type | None)): (String | None) =>
    for f in e.fields.values() do
      if f.name == name then
        let decl = Decl.text(f.node)
        return _code(match ty | let t: Type => decl + "\n// " + Types.string(t) else decl end)
          + "\n\n" + e.name + "." + name
      end
    end
    match Lookup.method(_a.prog, e, name)
    | let m: Method => _method(m)
    else None
    end

  fun _method(m: Method): String =>
    // A constructor the type is given (it has none of its own) has no
    // source of its own.
    var s = _code(Decl.method(m))
    let doc = Decl.doc(m)
    if doc.size() > 0 then s = s + "\n\n" + doc end
    s + "\n\n*" + m.owner.name + "." + m.name + "*"

  fun ref _called(n: Node, chain: Array[Node]): (Method | None) =>
    """
    The method a call of n (or n itself, a type standing for its
    constructor) resolved to.
    """
    var call: Node = n
    try
      let i = chain.find(n where predicate = {(a, b) => a is b})?
      let up = chain(i - 1)?
      if (up.id == Tk.call()) and (up(0)? is n) then call = up end
    end
    for t in _a.typers.values() do
      for k in [call; n].values() do
        if t.targets.contains(k) then
          try match t.targets(k)?.meth | let m: Method => return m end end
        end
      end
    end
    None

  fun _entity(e: Entity): String =>
    var s = _code(_kind(e.kind) + " " + e.name)
    if e.node.text.size() > 0 then s = s + "\n\n" + e.node.text end
    if not e.pkg.is_builtin and (e.pkg.name != "main") then
      s = s + "\n\n*package " + e.pkg.path + "*"
    end
    s

  // ---- Definition ----

  fun ref definition(path: String, line: USize, col: USize)
    : ((String, USize, USize, USize) | None)
  =>
    (let x, let p, let t) = try _at(path, line, col)? else return None end
    let modl = try _module(path)? else return None end
    if (p.id == Tk.dot()) and (try p(1)? is x else false end) then
      match _called(p, t)
      | let m: Method => return try _loc(m.node(1)?) else _loc(m.node) end
      end
      match _receiver_entity(p)
      | let e: Entity => return _member_loc(e, x.text)
      end
    end
    if x.id == Tk.reference() then
      match _local(x)
      | (let l: Local, let ty: Typer) =>
        match _decl_of(l, ty) | let d: Node => return _loc(d) end
      end
      match _enclosing(x)
      | let e: Entity =>
        match _member_loc(e, x.text)
        | (let f: String, let l: USize, let c: USize, let n: USize) => return (f, l, c, n)
        end
      end
    end
    if (x.id == Tk.reference()) or ((x.id == Tk.id()) and (p.id == Tk.nominal())) then
      match _a.prog.lookup_type(modl, x.text)
      | let e: Entity => return try _loc(e.node(0)?) else None end
      end
    end
    None

  fun ref _member_loc(e: Entity, name: String): ((String, USize, USize, USize) | None) =>
    for f in e.fields.values() do
      if f.name == name then return try _loc(f.node(0)?) else _loc(f.node) end end
    end
    match Lookup.method(_a.prog, e, name)
    | let m: Method => try _loc(m.node(1)?) else _loc(m.node) end
    else None
    end

  fun _loc(n: Node): (String, USize, USize, USize) =>
    (Path.clean(n.source.path), n.line, n.col, n.text.size().max(1))

  fun ref _decl_of(l: Local, t: Typer): (Node | None) =>
    """The parameter or local declaration a local's uses go back to."""
    var best: (Node | None) = None
    for (n, l') in t.locals.pairs() do
      if (l' is l) and ((n.id == Tk.param()) or (n.id == Tk.k_let()) or (n.id == Tk.k_var())) then
        best = try n(0)? else n end
      end
    end
    best

  // ---- References ----

  fun ref references(path: String, line: USize, col: USize, decl: Bool = true)
    : Array[(String, USize, USize, USize)]
  =>
    """
    Where the name at a place is used: a local in its method, a field,
    method or type wherever the checked package uses it (and its
    declaration, with decl).
    """
    let out = Array[(String, USize, USize, USize)]
    var name: String = ""
    match symbol(path, line, col)
    | (let l: Local, let t: Typer) =>
      name = l.name
      for (n, l') in t.locals.pairs() do
        if l' is l then
          let named = if n.id == Tk.reference() then n else try n(0)? else n end end
          if decl or (n.id == Tk.reference()) then out.push(_loc(named)) end
        end
      end
    | let f: Field =>
      name = f.name
      if decl then try out.push(_loc(f.node(0)?)) end end
      for t in _a.typers.values() do
        for (k, tg) in t.targets.pairs() do
          if (match tg.field | let f': Field => f' is f else false end) then
            match _name_node(k) | let nn: Node => out.push(_loc(nn)) end
          end
        end
      end
    | let m: Method =>
      name = m.name
      if decl then try out.push(_loc(m.node(1)?)) end end
      for t in _a.typers.values() do
        for (k, tg) in t.targets.pairs() do
          if (k.id == Tk.call()) and
            (match tg.meth | let m': Method => m' is m else false end)
          then
            match try _name_node(k(0)?) end | let nn: Node => out.push(_loc(nn)) end
          end
        end
      end
    | let e: Entity =>
      name = e.name
      if decl then try out.push(_loc(e.node(0)?)) end end
      for p in _a.prog.packages.values() do
        if p.is_builtin and not e.pkg.is_builtin then continue end
        for m in p.modules.values() do _type_uses(m, m.node, e, out) end
      end
    end
    // Each once, in order; and only where the name is written (not where
    // the checker made a node of its own, as a field's initialiser).
    let seen = Set[String]
    let uniq = Array[(String, USize, USize, USize)]
    for r in out.values() do
      if not _written(r, name) then continue end
      let key: String val = r._1 + ":" + r._2.string() + ":" + r._3.string()
      if not seen.contains(key) then seen.set(key); uniq.push(r) end
    end
    uniq

  fun ref _written(r: (String, USize, USize, USize), name: String): Bool =>
    """Whether the name is in the module's text at that place."""
    try
      let line = _module(r._1)?.node.source.text.split_by("\n")(r._2 - 1)?
      let at = (r._3 - 1).isize()
      let after = try line((r._3 - 1) + name.size())? else ' ' end
      (line.substring(at, at + name.size().isize()) == name)
        and not (((after >= 'a') and (after <= 'z')) or ((after >= 'A') and (after <= 'Z'))
          or ((after >= '0') and (after <= '9')) or (after == '_') or (after == '\''))
    else
      true
    end

  fun _name_node(k: Node): (Node | None) =>
    """The name in a use of a field or method: `x`, `a.x`, `x = v`."""
    match k.id
    | Tk.reference() => k
    | Tk.dot() => try k(1)? end
    | Tk.assign() => try _name_node(k(0)?) end
    end

  fun ref _type_uses(m: Module, n: Node, e: Entity,
    out: Array[(String, USize, USize, USize)])
  =>
    """The places in a module where e is named, as a type or a value."""
    let named = try
        ((n.id == Tk.nominal()) and (n(1)?.text == e.name)) or
        ((n.id == Tk.reference()) and (n.text == e.name))
      else false end
    if named then
      match _a.prog.lookup_type(m, e.name)
      | let e': Entity if e' is e =>
        out.push(_loc(if n.id == Tk.nominal() then try n(1)? else n end else n end))
      end
    end
    for c in n.children.values() do _type_uses(m, c, e, out) end

  fun ref symbol(path: String, line: USize, col: USize)
    : ((Local, Typer) | Field | Method | Entity | None)
  =>
    """What the name at a place stands for."""
    (let x, let p, let t) = try _at(path, line, col)? else return None end
    let modl = try _module(path)? else return None end
    if (p.id == Tk.dot()) and (try p(1)? is x else false end) then
      match _called(p, t) | let m: Method => return m end
      match _receiver_entity(p)
      | let e: Entity => return _member_of(e, x.text)
      end
      return None
    end
    if x.id == Tk.reference() then
      match _local(x) | (let l: Local, let ty: Typer) => return (l, ty) end
      match _enclosing(x)
      | let e: Entity =>
        match _member_of(e, x.text) | let f: Field => return f | let m: Method => return m end
      end
      match _a.prog.lookup_type(modl, x.text) | let e: Entity => return e end
      return None
    end
    if (x.id == Tk.id()) and (p.id == Tk.nominal()) then
      match _a.prog.lookup_type(modl, x.text) | let e: Entity => return e end
    end
    if (p.id == Tk.param()) or (p.id == Tk.k_let()) or (p.id == Tk.k_var()) then
      match _local(p) | (let l: Local, let ty: Typer) => return (l, ty) end
    end
    if (_is_field(p) and (try p(0)? is x else false end))
      or (_is_method(p) and (try p(1)? is x else false end))
    then
      match _enclosing_entity_at(modl, x)
      | let e: Entity =>
        if _is_method(p) then return try e.methods(x.text)? end end
        return _member_of(e, x.text)
      end
    end
    if _is_entity(p) and (try p(0)? is x else false end) then
      match _a.prog.lookup_type(modl, x.text) | let e: Entity => return e end
    end
    None

  fun ref _member_of(e: Entity, name: String): (Field | Method | None) =>
    for f in e.fields.values() do if f.name == name then return f end end
    Lookup.method(_a.prog, e, name)

  // ---- What is where ----

  fun ref _module(path: String): Module ? =>
    for p in _a.prog.packages.values() do
      for m in p.modules.values() do
        if Path.clean(m.node.source.path) == path then return m end
      end
    end
    error

  fun ref _at(path: String, line: USize, col: USize): (Node, Node, Array[Node]) ? =>
    """The name or token at a place, its parent, and the nodes above it."""
    let m = _module(path)?
    let chain = Array[Node]
    if not _find(m.node, line, col, chain) then error end
    let x = chain(chain.size() - 1)?
    let p = try chain(chain.size() - 2)? else x end
    (x, p, chain)

  fun ref _find(n: Node, line: USize, col: USize, chain: Array[Node]): Bool =>
    chain.push(n)
    if (n.children.size() == 0) and (n.text.size() > 0) and (n.line == line)
      and (n.col <= col) and (col < (n.col + n.text.size()))
    then
      return true
    end
    for c in n.children.values() do
      if _find(c, line, col, chain) then return true end
    end
    try chain.pop()? end
    false

  fun ref _type_of(n: Node): (Type | None) =>
    // (Asking each typer's map with `contains` first: a failed lookup is
    // an error, which costs a lot more than that under ponyc.)
    for t in _a.typers.values() do
      if t.types.contains(n) then try return t.types(n)? end end
    end
    None

  fun ref _local(n: Node): ((Local, Typer) | None) =>
    for t in _a.typers.values() do
      if t.locals.contains(n) then try return (t.locals(n)?, t) end end
    end
    None

  fun ref _receiver_entity(dot: Node): (Entity | None) =>
    try
      match _type_of(dot(0)?)
      | let t: Type => _entity_of(t)
      else
        // A type's name before the dot: its constructors and functions.
        match _a.prog.lookup_type(_module(Path.clean(dot.source.path))?, dot(0)?.text)
        | let e: Entity => e
        else None
        end
      end
    else None
    end

  fun _entity_of(t: Type): (Entity | None) =>
    match Types.lit(t)
    | let n: TNominal => n.ent
    | let r: TTypeRef => r.ty.ent
    | let a: TArrow => _entity_of(a.right)
    else None
    end

  fun ref _enclosing(n: Node): (Entity | None) =>
    """The type whose method the node is in (from the typer that saw it)."""
    for t in _a.typers.values() do
      if t.types.contains(n) or t.locals.contains(n) then return t.inst.meth.owner end
    end
    match n.source.path
    | let path: String => try _enclosing_entity_at(_module(Path.clean(path))?, n) else None end
    end

  fun ref _enclosing_entity_at(modl: Module, n: Node): (Entity | None) =>
    """The type declared before the node in its file."""
    var best: (Entity | None) = None
    for d in modl.node.children.values() do
      if (d.line < n.line) or ((d.line == n.line) and (d.col <= n.col)) then
        match try _a.prog.lookup_type(modl, d(0)?.text) else None end
        | let e: Entity => best = e
        end
      end
    end
    best

  // ---- Text ----

  fun _code(s: String): String =>
    "```pony\n" + s + "\n```"

  fun _local_kind(n: Node, l: Local): String =>
    if l.is_param then "param" elseif l.is_var then "var" else "let" end

  fun _kind(k: U16): String =>
    if k == Tk.k_class() then "class"
    elseif k == Tk.k_actor() then "actor"
    elseif k == Tk.k_primitive() then "primitive"
    elseif k == Tk.k_struct() then "struct"
    elseif k == Tk.k_trait() then "trait"
    elseif k == Tk.k_interface() then "interface"
    else "type"
    end

  fun _is_entity(n: Node): Bool =>
    (n.id == Tk.k_class()) or (n.id == Tk.k_actor()) or (n.id == Tk.k_primitive())
      or (n.id == Tk.k_struct()) or (n.id == Tk.k_trait()) or (n.id == Tk.k_interface())
      or (n.id == Tk.k_type())

  fun _is_method(n: Node): Bool =>
    (n.id == Tk.k_fun()) or (n.id == Tk.k_be()) or (n.id == Tk.k_new())

  fun _is_field(n: Node): Bool =>
    (n.id == Tk.fvar()) or (n.id == Tk.flet()) or (n.id == Tk.fembed())

primitive Decl
  """What the source says of a declaration."""
  fun text(n: Node): String =>
    """
    A declaration's source, from where it begins to its `=>` (or the end
    of its line, for a field or one with no body), on one line.
    """
    let lines = n.source.text.split_by("\n")
    let first: String val = try lines(n.line - 1)?.substring((n.col - 1).isize()) else return "" end
    if not (first.contains("=>") or _opens(first)) then
      let out: String ref = first.clone()
      out.rstrip()
      return out.clone()
    end
    let out = String
    var k = n.line - 1
    var cur: String = first
    while k < (n.line + 12) do
      let arrow = try cur.find("=>")? else -1 end
      let part: String ref = (if arrow >= 0 then cur.substring(0, arrow) else cur end).clone()
      part.strip()
      if (out.size() > 0) and (part.size() > 0) and not out.at("(", -1) then out.append(" ") end
      out.append(part)
      if arrow >= 0 then break end
      k = k + 1
      cur = try lines(k)?.clone() else break end
    end
    out.clone()

  fun _opens(s: String): Bool =>
    """Whether a signature goes on past this line: an unclosed bracket."""
    var depth: ISize = 0
    for c in s.values() do
      if (c == '(') or (c == '[') then depth = depth + 1
      elseif (c == ')') or (c == ']') then depth = depth - 1
      end
    end
    depth > 0

  fun method(m: Method): String =>
    """
    A method's signature; for a constructor the type is given (it has
    none of its own), which has no source of its own, as ponyc gives it.
    """
    if (m.node.line == m.owner.node.line) and (m.node.col == m.owner.node.col) then
      "new " + Cap.name(m.cap) + " " + m.name + "()"
    else
      text(m.node)
    end

  fun field(f: Field): String =>
    """A field's declaration, without its initialiser."""
    let t: String val = text(f.node)
    let out: String ref = (try t.substring(0, t.find(" = ")?) else t end).clone()
    out.rstrip()
    out.clone()

  fun doc(m: Method): String =>
    """A method's docstring: the string its body starts with."""
    try
      for c in m.node.children.values() do
        if (c.id == Tk.seq()) and (c(0)?.id == Tk.string()) then return c(0)?.text end
      end
    end
    ""


primitive Rename
  fun valid(name: String, refs: Array[(String, USize, USize, USize)] box,
    docs: Map[String, String] box, auth: FileAuth): Bool
  =>
    """
    A name of the same sort as the old one: a type's capitalised, the
    rest not (a leading _ kept as it was, private or not); and a name.
    """
    if name.size() == 0 then return false end
    for c in name.values() do
      if not (((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z'))
        or ((c >= '0') and (c <= '9')) or (c == '_') or (c == '\''))
      then return false end
    end
    try
      (let p, let l, let c, _) = refs(0)?
      let text = try docs(p)? else Files.read(auth, p) end
      let old: String val = text.split_by("\n")(l - 1)?.substring((c - 1).isize())
      let up = {(s: String): Bool =>
        var i: USize = 0
        while (i < s.size()) and (try s(i)? == '_' else false end) do i = i + 1 end
        try (s(i)? >= 'A') and (s(i)? <= 'Z') else false end }
      if up(old) != up(name) then return false end
      if (try old(0)? == '_' else false end) != (try name(0)? == '_' else false end) then
        return false
      end
      if (name(0)? >= '0') and (name(0)? <= '9') then return false end
    end
    true
