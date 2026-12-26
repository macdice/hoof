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
        let decl = _decl_text(f.node)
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
    let given = (m.node.line == m.owner.node.line) and (m.node.col == m.owner.node.col)
    var s = _code(if given then "new " + Cap.name(m.cap) + " " + m.name + "()"
      else _decl_text(m.node) end)
    let doc = _method_doc(m)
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

  fun _decl_text(n: Node): String =>
    """A declaration's source, up to its `=>` or the end of its line."""
    let lines = n.source.text.split_by("\n")
    let s = try lines(n.line - 1)? else return "" end
    let from = (n.col - 1).isize()
    let line: String = s.substring(from)
    let arrow = try line.find("=>")? else line.size().isize() end
    let out: String ref = line.substring(0, arrow)
    out.rstrip()
    out.clone()

  fun _method_doc(m: Method): String =>
    """A method's docstring: the string its body starts with."""
    try
      for c in m.node.children.values() do
        if (c.id == Tk.seq()) and (c(0)?.id == Tk.string()) then return c(0)?.text end
      end
    end
    ""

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
