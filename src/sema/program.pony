use "collections"
use "files"
use "../syntax"

class Package
  let name: String
  let path: String
  let node: Node
  let types: Map[String, Entity] = Map[String, Entity]
  let declared: Array[Entity] = Array[Entity]   // types, in source order
  let modules: Array[Module] = Array[Module]
  var is_builtin: Bool = false
  // For the C files in its directory: `use "cdefine:X"` and
  // `use "cincludedir:D"`; and the name its \c_api\ exports go by (an
  // alias it is used under, or its name).
  let cdefines: Array[String] = Array[String]
  let cincludes: Array[String] = Array[String]
  var export_name: String = ""

  new create(name': String, path': String, node': Node) =>
    name = name'
    path = path'
    node = node'

class Module
  """A source file: what it `use`s decides which names it can see."""
  let pkg: Package
  let node: Node
  let aliases: Map[String, Package] = Map[String, Package]
  let opened: Array[Package] = Array[Package]
  let ffi: Map[String, Node] = Map[String, Node]

  new create(pkg': Package, node': Node) =>
    pkg = pkg'
    node = node'

class TypeParam
  let name: String
  let node: Node
  var constraint: (Type | None) = None
  new create(name': String, node': Node) =>
    name = name'
    node = node'

class Field
  let name: String
  let node: Node
  let kind: U16          // Tk.fvar, Tk.flet or Tk.fembed
  let index: USize
  new create(name': String, node': Node, kind': U16, index': USize) =>
    name = name'
    node = node'
    kind = kind'
    index = index'

class Method
  let name: String
  let node: Node
  let kind: U16          // Tk.k_fun, Tk.k_be or Tk.k_new
  let owner: Entity
  let typeparams: Array[TypeParam] = Array[TypeParam]
  var cap: U8
  // A method group's specializations (ponyc 0.77's `fun f(): T iftype
  // A <: X`), in declaration order, on the group's unguarded default.
  let specs: Array[Method] = Array[Method]
  var spec_index: USize = 0   // 0 for a default, k for its k-th spec
  var implicit: Bool = false  // a primitive's eq or ne that hoof adds

  new create(name': String, node': Node, owner': Entity) =>
    name = name'
    node = node'
    kind = node'.id
    owner = owner'
    let c = try Cap.from_tk(node'(0)?.id) else Cap.none() end
    cap =
      if c != Cap.none() then c
      elseif kind == Tk.k_fun() then Cap.cbox()
      elseif kind == Tk.k_be() then Cap.cref()
      else
        match owner'.kind
        | Tk.k_primitive() => Cap.cval()
        | Tk.k_actor() => Cap.ctag()
        else Cap.cref()
        end
      end
    try
      for tp in node'(2)?.children.values() do
        typeparams.push(TypeParam(tp(0)?.text, tp))
      end
    end

  fun ref params(): Node ? => node(3)?
  fun ref result(): Node ? => node(4)?
  fun ref partial(): Bool => try not node(5)?.is_none() else false end
  fun ref body(): Node ? => node(6)?
  fun ref is_bare(): Bool => node.flag

  fun ref has_body(): Bool => try not node(6)?.is_none() else false end
  fun ref guard(): (Node | None) =>
    try
      let g = node(7)?
      if g.is_none() then None else g end
    end

  fun ref is_intrinsic(): Bool =>
    try
      // compile_intrinsic, perhaps after a docstring.
      let b = node(6)?
      var i: USize = 0
      while (i < b.size()) and (b(i)?.id == Tk.string()) do i = i + 1 end
      (i < b.size()) and (b(i)?.id == Tk.k_compile_intrinsic())
    else
      false
    end

class Entity
  let name: String
  let node: Node
  let kind: U16
  let pkg: Package
  let modl: Module
  let typeparams: Array[TypeParam] = Array[TypeParam]
  let fields: Array[Field] = Array[Field]
  let methods: Map[String, Method] = Map[String, Method]
  let method_order: Array[Method] = Array[Method]
  var provides: Array[Type] = Array[Type]
  var provides_done: Bool = false
  var alias_of: (Type | None) = None   // for `type X is ...`
  var defcap: U8
  var anon_id: USize = 0   // an anonymous type's number, for its symbols
  // A bare lambda (a primitive whose apply is a bare function) or a bare
  // lambda type (an interface whose values are function addresses).
  var bare: Bool = false

  new create(name': String, node': Node, pkg': Package, modl': Module) =>
    name = name'
    node = node'
    kind = node'.id
    pkg = pkg'
    modl = modl'
    let c = try Cap.from_tk(node'(1)?.id) else Cap.none() end
    defcap =
      if c != Cap.none() then c
      else
        match kind
        | Tk.k_primitive() => Cap.cval()
        | Tk.k_actor() => Cap.ctag()
        else Cap.cref()
        end
      end
    try
      for tp in node'(2)?.children.values() do
        typeparams.push(TypeParam(tp(0)?.text, tp))
      end
    end

  fun ref is_concrete(): Bool =>
    match kind
    | Tk.k_class() | Tk.k_actor() | Tk.k_primitive() | Tk.k_struct() => true
    else false
    end

  fun ref is_machine_word(): Bool =>
    """Numbers and Bool, kept as plain values rather than objects."""
    pkg.is_builtin and (kind == Tk.k_primitive()) and
      (MachineWords.llvm(name) != "")

  fun ref field(n: String): (Field | None) =>
    for f in fields.values() do if f.name == n then return f end end
    None

  fun ref string(): String => name

primitive MachineWords
  fun ir(name: String): String =>
    """The IR type of a machine word."""
    match name
    | "F32" => "f32"
    | "F64" => "f64"
    else llvm(name)
    end

  fun llvm(name: String): String =>
    match name
    | "Bool" => "i1"
    | "I8" | "U8" => "i8"
    | "I16" | "U16" => "i16"
    | "I32" | "U32" => "i32"
    | "I64" | "U64" | "ILong" | "ULong" | "ISize" | "USize" => "i64"
    | "I128" | "U128" => "i128"
    | "F32" => "float"
    | "F64" => "double"
    else ""
    end

  fun is_signed(name: String): Bool =>
    match name
    | "I8" | "I16" | "I32" | "I64" | "I128" | "ILong" | "ISize" => true
    else false
    end

  fun is_float(name: String): Bool =>
    (name == "F32") or (name == "F64")

  fun bits(name: String): USize =>
    match name
    | "Bool" => 1
    | "I8" | "U8" => 8
    | "I16" | "U16" => 16
    | "I32" | "U32" | "F32" => 32
    | "I128" | "U128" => 128
    else 64
    end

class Program
  """
  The whole program: its packages, their entities, and the errors found
  so far.  `load` reads the main package, builtin and everything they
  use; `resolve` turns type syntax into types.
  """
  let loader: Loader
  let errors: Array[String] = Array[String]
  // Field initialisers' assignments at the start of constructors.
  let field_inits: SetIs[Node] = SetIs[Node]
  // Calls on a value of a type parameter, as generic code types them: the
  // constraint's method, whose default arguments every reification uses
  // (as ponyc, which types the generic code once).
  let tparam_calls: MapIs[Node, Method] = MapIs[Node, Method]
  // Calls made of infix operators (`a + b` as `a.add(b)`): the receiver
  // is evaluated first, as the operator's left side.
  let infix_calls: SetIs[Node] = SetIs[Node]
  // An object literal's field initialisers run as its constructor would
  // (ponyc runs them there): `this` in them is the new object, made
  // first (the literal's sequence of initialisers, to its constructor
  // call); `__loc` in them is in `create` of the literal.
  let literal_this: SetIs[Node] = SetIs[Node]
  let literal_seqns: MapIs[Node, Node] = MapIs[Node, Node]
  let loc_override: MapIs[Node, (String, String)] =
    MapIs[Node, (String, String)]
  let packages: Array[Package] = Array[Package]
  // Libraries to link with (`use "lib:X"`).
  let libs: Array[String] = Array[String]
  let _by_dir: Map[String, Package] = Map[String, Package]
  var builtin: (Package | None) = None
  var main: (Package | None) = None
  let entities: Array[Entity] = Array[Entity]
  // Anonymous types: object literals, lambdas and lambda types, as ponyc
  // makes them (expr/lambda.c).  Types already worked out, for nodes
  // made for them; the anonymous entities, by literal and instance.
  let _resolved: MapIs[Node, Type] = MapIs[Node, Type]
  let anon_cache: Map[String, Entity] = Map[String, Entity]
  let _lambda_types: MapIs[Node, Entity] = MapIs[Node, Entity]
  // Lambda types outside generic code, by what they say: two written
  // alike are one interface.
  let _lambda_sigs: Map[String, Entity] = Map[String, Entity]
  // Subtype tests of interfaces' signatures under way (Subtype).
  let structural_assume: Set[String] = Set[String]
  var _anon_count: USize = 0
  let _expanding: SetIs[Entity] = SetIs[Entity]   // aliases being expanded
  let _recursive: SetIs[Entity] = SetIs[Entity]   // aliases that mention themselves
  var os: String = "linux"     // the target, for ifdef
  var arch: String = "x86_64"  // x86_64 or aarch64
  let defines: Set[String] = Set[String]   // -D names, for ifdef
  var hoofrt: Bool = false     // hoof's own runtime: ifdef "hoofrt"
  // Packages used that couldn't be found, when only checking.
  let missing: Array[String] = Array[String]
  var libc: Bool = false       // linked with the C library: ifdef "libc"

  new create(loader': Loader) =>
    loader = loader'

  fun ref err(n: Node, msg: String) =>
    errors.push(n.pos() + ": " + msg)

  fun ref load(main_dir: String, builtin_dir: String): Bool =>
    match _load_package(builtin_dir, "builtin")
    | let b: Package =>
      b.is_builtin = true
      builtin = b
    else
      errors.push(builtin_dir + ": cannot load the builtin package")
      return false
    end
    match _load_package(main_dir, "main")
    | let m: Package => main = m
    else return false
    end
    errors.append(loader.errors)
    errors.size() == 0

  fun ref _load_package(dir: String, name: String): (Package | None) =>
    let key = Path.clean(dir)
    try return _by_dir(key)? end
    let node = match loader.load_package(key, name)
      | let n: Node => n
      else return None
      end
    let pkg = Package(name, key, node)
    _by_dir(key) = pkg
    packages.push(pkg)
    // Entities first, so that packages that use each other can be loaded.
    for m in node.children.values() do
      let modl = Module(pkg, m)
      pkg.modules.push(modl)
      for d in m.children.values() do
        if d.id == Tk.k_use() then continue end
        try
          let ename = d(0)?.text
          if pkg.types.contains(ename) then
            err(d, "type '" + ename + "' is already defined")
            continue
          end
          let e = Entity(ename, d, pkg, modl)
          pkg.types(ename) = e
          pkg.declared.push(e)
          entities.push(e)
          _members(e)
        end
      end
    end
    for umod in pkg.modules.values() do
      for u in umod.node.children.values() do
        if u.id != Tk.k_use() then continue end
        try
          // `use ... if condition`: only where the condition holds.
          if (u.size() > 2) and not u(2)?.is_none() and not platform(u(2)?) then
            continue
          end
          let target = u(1)?
          if target.id == Tk.ffidecl() then
            umod.ffi(target(0)?.text) = target
            continue
          end
          let path = target.text
          // A library to link with, and what the package's C files are
          // compiled with.
          if path.at("lib:") then
            let lib: String = path.substring(4)
            if not libs.contains(lib, {(a, b) => a == b }) then libs.push(lib) end
            continue
          end
          if path.at("cdefine:") then
            pkg.cdefines.push(path.substring(8))
            continue
          end
          if path.at("cincludedir:") then
            pkg.cincludes.push(Path.join(pkg.path, path.substring(12)))
            continue
          end
          if path.contains(":") then
            // (Checking alone, the checker's rules say what is wrong.)
            if hoofrt then err(u, "package schemes are not supported: " + path) end
            continue
          end
          let base = try path.substring(path.rfind("/")? + 1) else path end
          // `use "builtin"`: the builtin package already loaded.
          if path == "builtin" then
            match builtin
            | let b: Package =>
              if u(0)?.is_none() then umod.opened.push(b)
              else umod.aliases(u(0)?.text) = b end
              continue
            end
          end
          match loader.find_package(path, key)
          | let found: String =>
            match _load_package(found, base)
            | let p: Package =>
              if u(0)?.is_none() then
                umod.opened.push(p)
              else
                umod.aliases(u(0)?.text) = p
                if p.export_name == "" then p.export_name = u(0)?.text end
              end
            end
          else
            // Checking alone, the checker's rules go first: a missing
            // package is reported only if they find nothing else.
            if hoofrt then err(u, "can't load package '" + path + "'")
            else missing.push(u.pos() + ": couldn't locate this path: '" + path + "'") end
          end
        end
      end
    end
    pkg

  fun ref _members(e: Entity) =>
    try
      let ms = e.node(4)?
      var idx: USize = 0
      var has_new = false
      for m in ms.children.values() do
        match m.id
        | Tk.fvar() | Tk.flet() | Tk.fembed() =>
          e.fields.push(Field(m(0)?.text, m, m.id, idx))
          idx = idx + 1
        | Tk.k_new() => has_new = true
        end
      end
      if e.is_concrete() and (not has_new) and
        (not _has_member(ms, "create"))
      then
        // ponyc's default constructor: `new iso create()` on classes and
        // structs, `new create()` elsewhere.
        let src = e.node.source
        let l = e.node.line
        let c = e.node.col
        let n = Node(Tk.k_new(), src, l, c)
        n.add(if (e.kind == Tk.k_class()) or (e.kind == Tk.k_struct()) then
            Node(Tk.c_iso(), src, l, c) else Node(Tk.none(), src, l, c) end)
        n.add(Node(Tk.id(), src, l, c, "create"))
        n.add(Node(Tk.none(), src, l, c))
        n.add(Node(Tk.params(), src, l, c))
        n.add(Node(Tk.none(), src, l, c))
        n.add(Node(Tk.none(), src, l, c))
        n.add(Node(Tk.seq(), src, l, c).add(Node(Tk.k_true(), src, l, c)))
        ms.add(n)
      end
      // ponyc's eq and ne for primitives: `this is that`.
      if (e.kind == Tk.k_primitive()) and not e.is_machine_word() then
        for (mname, negate) in [("eq", false); ("ne", true)].values() do
          if not _has_member(ms, mname) then ms.add(_prim_eq(e, mname, negate)) end
        end
      end
      // Field initialisers go at the start of every constructor.
      for ctor in ms.children.values() do
        if ctor.id == Tk.k_new() then
          let body = ctor(6)?
          if body.is_none() then continue end
          var at: USize = 0
          for f in ms.children.values() do
            if ((f.id == Tk.fvar()) or (f.id == Tk.flet()) or
              (f.id == Tk.fembed())) and not f(2)?.is_none()
            then
              let a = Node(Tk.assign(), f.source, f.line, f.col)
              a.add(Node(Tk.reference(), f.source, f.line, f.col, f(0)?.text))
              a.add(f(2)?)
              field_inits.set(a)
              body.children.insert(at, a)?
              at = at + 1
            end
          end
        end
      end
      for mn in ms.children.values() do
        match mn.id
        | Tk.k_fun() | Tk.k_be() | Tk.k_new() =>
          let name = mn(1)?.text
          let meth = Method(name, mn, e)
          meth.implicit = mn.has_annotation("hoof_implicit")
          match try e.methods(name)? end
          | let old: Method =>
            if (meth.guard() is None) and (old.guard() is None) then
              err(mn, "can't reuse name '" + name + "'")
            elseif meth.guard() is None then
              // The default comes after its specializations: it heads
              // the group.
              meth.specs.push(old)
              for sp in old.specs.values() do meth.specs.push(sp) end
              old.specs.clear()
              var k: USize = 1
              for sp2 in meth.specs.values() do sp2.spec_index = k; k = k + 1 end
              e.methods(name) = meth
              try e.method_order(e.method_order.find(old)?)? = meth end
            else
              old.specs.push(meth)
              meth.spec_index = old.specs.size()
            end
            continue
          end
          e.methods(name) = meth
          e.method_order.push(meth)
        end
      end
    end

  fun ref _prim_eq(e: Entity, name: String, negate: Bool): Node =>
    """`fun box eq(that: P): Bool => this is that` (or ne, `isnt`)."""
    let src = e.node.source
    let l = e.node.line
    let c = e.node.col
    let none = {(): Node => Node(Tk.none(), src, l, c) }
    let nominal = {(name': String, def: (Entity | None), cap: U16): Node =>
      let id = Node(Tk.id(), src, l, c, name')
      id.def = def
      Node(Tk.nominal(), src, l, c).>add(none()).>add(id).>add(none())
        .>add(Node(cap, src, l, c)).>add(none()) }
    let f = Node(Tk.k_fun(), src, l, c)
    f.annotations = ["hoof_implicit"]
    f.add(Node(Tk.c_box(), src, l, c))
    f.add(Node(Tk.id(), src, l, c, name))
    f.add(none())
    let ps = Node(Tk.params(), src, l, c)
    ps.add(Node(Tk.param(), src, l, c).>add(Node(Tk.id(), src, l, c, "that"))
      .>add(nominal(e.name, e, Tk.c_box())).>add(none()))
    f.add(ps)
    f.add(nominal("Bool", None, Tk.none()))
    f.add(none())
    let test = Node(if negate then Tk.k_isnt() else Tk.k_is() end, src, l, c)
    test.add(Node(Tk.k_this(), src, l, c))
    test.add(Node(Tk.reference(), src, l, c, "that"))
    f.add(Node(Tk.seq(), src, l, c).>add(test))
    f.add(none())
    f

  fun ref _has_member(ms: Node, name: String): Bool =>
    for m in ms.children.values() do
      try if m(1)?.text == name then return true end end
      try if m(0)?.text == name then return true end end
    end
    false

  // ---- Looking up names ----

  fun ref builtin_entity(name: String): (Entity | None) =>
    match builtin
    | let b: Package => try b.types(name)? end
    end

  fun ref builtin_type(name: String, cap: U8 = Cap.none()): Type =>
    match builtin_entity(name)
    | let e: Entity =>
      TNominal(e, Array[Type], if cap == Cap.none() then e.defcap else cap end)
    else
      TError
    end

  fun ref lookup_type(modl: Module, name: String): (Entity | Package | None) =>
    try return modl.pkg.types(name)? end
    try return modl.aliases(name)? end
    for p in modl.opened.values() do
      try
        let e = p.types(name)?
        if (name.size() > 0) and (try name(0)? != '_' else false end) then
          return e
        end
      end
    end
    // builtin's own types, _Name, are private to it as any package's.
    match builtin
    | let b: Package if (modl.pkg is b) or (not name.at("_")) =>
      try return b.types(name)? end
    end
    None

  // ---- Type syntax to types ----

  fun ref resolved_node(t: Type, at: Node): Node =>
    """A type node standing for a type already worked out."""
    let n = Node(Tk.nominal(), at.source, at.line, at.col)
    _resolved(n) = t
    n

  fun ref anon_entity(def: Node, modl: Module): Entity =>
    """
    Add an anonymous type, from its definition (as a class, actor,
    primitive or interface node), to modl's package (but not its names).
    """
    let e = Entity(try def(0)?.text else "?" end, def, modl.pkg, modl)
    _anon_count = _anon_count + 1
    e.anon_id = _anon_count
    entities.push(e)
    _members(e)
    e

  fun ref scope_typeparams(scope: Scope): Array[TypeParam] =>
    """The type parameters in scope: the entity's, then the method's."""
    let out = Array[TypeParam]
    match scope.ent
    | let e: Entity => for tp in e.typeparams.values() do out.push(tp) end
    end
    match scope.meth
    | let m: Method => for tp in m.typeparams.values() do out.push(tp) end
    end
    out

  fun ref typeparams_node(tps: Array[TypeParam], at: Node): Node =>
    if tps.size() == 0 then return Node(Tk.none(), at.source, at.line, at.col) end
    let n = Node(Tk.typeparams(), at.source, at.line, at.col)
    for tp in tps.values() do n.add(tp.node) end
    n

  fun ref _lambda_type(n: Node, scope: Scope): Type =>
    """
    `{(A, B): R ?} cap^` is an anonymous interface with an apply method
    (or the named one), generic over the type parameters in scope, as
    ponyc's sugar_lambdatype.
    """
    try
      let is_bare = n.id == Tk.barelambdatype()
      let tps = scope_typeparams(scope)
      let e = try _lambda_types(n)? else
          let src = n.source
          let def = Node(Tk.k_interface(), src, n.line, n.col)
          // A name as ponyc prints it: {(U8, String): Bool ?}.
          var nice: String = if is_bare then "@{(" else "{(" end
          var first = true
          for pt in n(3)?.children.values() do
            if not first then nice = nice + ", " end
            first = false
            nice = nice + Types.string(resolve(pt, scope))
          end
          nice = nice + ")"
          if not n(4)?.is_none() then
            nice = nice + ": " + Types.string(resolve(n(4)?, scope))
          end
          if not n(5)?.is_none() then nice = nice + " ?" end
          nice = nice + "}"
          let sig: String = n(0)?.id.string() + " " +
            (if n(1)?.is_none() then "apply" else n(1)?.text end) + " " + nice
          let found: (Entity | None) =
            if tps.size() == 0 then try _lambda_sigs(sig)? end else None end
          match found
          | let same: Entity =>
            _lambda_types(n) = same
            same
          else
            def.add(Node(Tk.id(), src, n.line, n.col, nice))
            def.add(Node(Tk.none(), src, n.line, n.col))
            def.add(typeparams_node(tps, n))
            def.add(Node(Tk.none(), src, n.line, n.col))
            let ms = Node(Tk.members(), src, n.line, n.col)
            let f = Node(Tk.k_fun(), src, n.line, n.col)
            f.flag = is_bare
            f.add(n(0)?)
            f.add(if n(1)?.is_none() then Node(Tk.id(), src, n.line, n.col, "apply")
              else n(1)? end)
            f.add(n(2)?)
            let ps = Node(Tk.params(), src, n.line, n.col)
            var k: USize = 0
            for pt in n(3)?.children.values() do
              k = k + 1
              let p = Node(Tk.param(), src, pt.line, pt.col)
              p.add(Node(Tk.id(), src, pt.line, pt.col, "p" + k.string()))
              p.add(pt)
              p.add(Node(Tk.none(), src, pt.line, pt.col))
              ps.add(p)
            end
            f.add(ps)
            f.add(n(4)?)
            f.add(n(5)?)
            f.add(Node(Tk.none(), src, n.line, n.col))
            f.add(Node(Tk.none(), src, n.line, n.col))
            ms.add(f)
            def.add(ms)
            let made = anon_entity(def, scope.modl)
            made.bare = is_bare
            _lambda_types(n) = made
            if tps.size() == 0 then _lambda_sigs(sig) = made end
            made
          end
        end
      let args = Array[Type]
      for tp in tps.values() do args.push(TParam(tp, tp_cap(tp, scope), Eph.none())) end
      let cap = Cap.from_tk(n(6)?.id)
      let eph = match n(7)?.id
        | Tk.ephemeral() => Eph.ephemeral()
        | Tk.aliased() => Eph.aliased()
        else Eph.none()
        end
      let dcap = if e.bare then Cap.cval() else e.defcap end
      TNominal(e, args, if cap == Cap.none() then dcap else cap end, eph)
    else
      TError
    end

  fun ref resolve(n: Node, scope: Scope): Type =>
    """Turn a type node into a type, in the scope of an entity/method."""
    try return _resolved(n)? end
    match n.id
    | Tk.nominal() => _nominal(n, scope)
    | Tk.uniontype() =>
      let ts = Array[Type]
      for c in n.children.values() do ts.push(resolve(c, scope)) end
      TUnion(ts)
    | Tk.isecttype() =>
      let ts = Array[Type]
      for c in n.children.values() do ts.push(resolve(c, scope)) end
      TIsect(ts)
    | Tk.tupletype() =>
      let ts = Array[Type]
      for c in n.children.values() do ts.push(resolve(c, scope)) end
      TTuple(ts)
    | Tk.arrowtype() =>
      try TArrow(resolve(n(0)?, scope), resolve(n(1)?, scope)) else TError end
    | Tk.thistype() => TThis
    | Tk.lambdatype() | Tk.barelambdatype() => _lambda_type(n, scope)
    else
      if Tk.is_cap(n.id) or Tk.is_gencap(n.id) then
        TCapType(Cap.from_tk(n.id))
      else
        err(n, "not a type")
        TError
      end
    end

  fun ref _nominal(n: Node, scope: Scope): Type =>
    try
      // A type named by the entity itself (hoof's own eq for primitives).
      match n(1)?.def
      | let de: Entity =>
        let dc = Cap.from_tk(n(3)?.id)
        // Its own type parameters as its arguments.
        let das = Array[Type]
        for tp in de.typeparams.values() do das.push(TParam(tp, tp_cap(tp, scope), Eph.none())) end
        return TNominal(de, das, if dc == Cap.none() then de.defcap else dc end)
      end
      let pkgname = n(0)?
      let name = n(1)?.text
      let cap = Cap.from_tk(n(3)?.id)
      let eph = match n(4)?.id
        | Tk.ephemeral() => Eph.ephemeral()
        | Tk.aliased() => Eph.aliased()
        else Eph.none()
        end
      let args = Array[Type]
      if not n(2)?.is_none() then
        for a in n(2)?.children.values() do args.push(resolve(a, scope)) end
      end
      if pkgname.is_none() then
        match scope.typeparam(name)
        | let tp: TypeParam =>
          if args.size() > 0 then
            err(n, "type parameters can't have type arguments")
          end
          let c = if cap != Cap.none() then cap else tp_cap(tp, scope) end
          return TParam(tp, c, eph)
        end
      end
      let found =
        if pkgname.is_none() then
          lookup_type(scope.modl, name)
        else
          match lookup_type(scope.modl, pkgname.text)
          | let p: Package => try p.types(name)? end
          else
            err(n, "can't find package '" + pkgname.text + "'")
            return TError
          end
        end
      match found
      | let e: Entity =>
        if e.kind == Tk.k_type() then
          return _alias(e, args, cap, eph, n)
        end
        // Default type arguments.
        if args.size() < e.typeparams.size() then
          var i = args.size()
          while i < e.typeparams.size() do
            let tpn = e.typeparams(i)?.node
            if tpn(2)?.is_none() then
              err(n, "not enough type arguments for " + e.name)
              return TError
            end
            args.push(resolve(tpn(2)?, Scope(e.modl, e, None)))
            i = i + 1
          end
        elseif args.size() > e.typeparams.size() then
          err(n, "too many type arguments for " + e.name)
          return TError
        end
        TNominal(e, args, if cap == Cap.none() then e.defcap else cap end, eph)
      else
        err(n, "can't find definition of '" + name + "'")
        TError
      end
    else
      TError
    end

  fun ref tp_cap(tp: TypeParam, scope: Scope, depth: USize = 0): U8 =>
    """
    A type parameter's capability comes from its constraint: a nominal
    type's own; a union's or intersection's the smallest capability or set
    covering what its members allow (as ponyc's constraint mask); another
    type parameter's its own.
    """
    try
      let c = tp.node(1)?
      if c.is_none() then return Cap.any() end
      return _mask_cap(_cap_mask(c, scope, depth))
    end
    Cap.any()

  fun ref _cap_mask(c: Node, scope: Scope, depth: USize): U8 =>
    """Bits: iso 1, trn 2, ref 4, val 8, box 16, tag 32."""
    let all: U8 = 63
    if depth > 8 then return all end
    try
      match c.id
      | Tk.nominal() =>
        let k = Cap.from_tk(c(3)?.id)
        if k != Cap.none() then return _cap_members(k) end
        if c(0)?.is_none() then
          match scope.typeparam(c(1)?.text)
          | let tp: TypeParam => return _cap_members(tp_cap(tp, scope, depth + 1))
          end
        end
        match lookup_type(scope.modl, c(1)?.text)
        | let e: Entity => return _cap_members(e.defcap)
        end
      | Tk.uniontype() =>
        var m: U8 = 0
        for x in c.children.values() do m = m or _cap_mask(x, scope, depth + 1) end
        return m
      | Tk.isecttype() =>
        var m: U8 = all
        for x in c.children.values() do m = m and _cap_mask(x, scope, depth + 1) end
        return if m == 0 then all else m end
      else
        if Tk.is_cap(c.id) or Tk.is_gencap(c.id) then
          return _cap_members(Cap.from_tk(c.id))
        end
      end
    end
    all

  fun _cap_members(k: U8): U8 =>
    match k
    | Cap.ciso() => 1 | Cap.ctrn() => 2 | Cap.cref() => 4
    | Cap.cval() => 8 | Cap.cbox() => 16 | Cap.ctag() => 32
    | Cap.read() => 4 or 8 or 16
    | Cap.send() => 1 or 8 or 32
    | Cap.share() => 8 or 32
    | Cap.alias() => 4 or 8 or 16 or 32
    else 63
    end

  fun _mask_cap(m: U8): U8 =>
    match m
    | 1 => Cap.ciso() | 2 => Cap.ctrn() | 4 => Cap.cref()
    | 8 => Cap.cval() | 16 => Cap.cbox() | 32 => Cap.ctag()
    else
      if (m and not U8(28)) == 0 then Cap.read()
      elseif (m and not U8(40)) == 0 then Cap.share()
      elseif (m and not U8(41)) == 0 then Cap.send()
      elseif (m and not U8(60)) == 0 then Cap.alias()
      else Cap.any()
      end
    end

  fun ref _alias(e: Entity, args: Array[Type], cap: U8, eph: U8, n: Node)
    : Type
  =>
    // A type alias that mentions itself (`type L is (None | Cons[L])`,
    // which ponyc accepts) would expand forever here.
    // A recursive alias (it mentions itself): always a reference,
    // expanded when looked at, so that it is one type everywhere.
    if _expanding.contains(e) then
      _recursive.set(e)
      return TAlias(this, e, args, cap, eph)
    end
    if _recursive.contains(e) and not _nominal_alias(e) then
      return TAlias(this, e, args, cap, eph)
    end
    _expanding.set(e)
    let t = try resolve(e.node(3)?(0)?, Scope(e.modl, e, None)) else TError end
    _expanding.unset(e)
    // (One that names a class, say Array[T], is that class: the type has
    // the same name everywhere already.)
    if _recursive.contains(e) then
      match t
      | let _: TNominal => None
      else return TAlias(this, e, args, cap, eph)
      end
    end
    var r: Type = Subst.apply(t, e.typeparams, args)
    if cap != Cap.none() then r = Types.with_cap(r, cap) end
    if eph != Eph.none() then r = Types.with_eph(r, eph) end
    r

  fun _nominal_alias(e: Entity): Bool =>
    try e.node(3)?(0)?.id == Tk.nominal() else false end

  fun ref alias_body(e: Entity, args: Array[Type], cap: U8, eph: U8): Type =>
    """A recursive alias, one level expanded."""
    _expanding.set(e)
    let t = try resolve(e.node(3)?(0)?, Scope(e.modl, e, None)) else TError end
    _expanding.unset(e)
    var r: Type = Subst.apply(t, e.typeparams, args)
    if cap != Cap.none() then r = Types.with_cap(r, cap) end
    if eph != Eph.none() then r = Types.with_eph(r, eph) end
    r

  fun ref platform(n: Node): Bool =>
    """Whether an `ifdef` or `use ... if` condition holds for the target."""
    try
      match n.id
      | Tk.seq() => platform(n(0)?)
      | Tk.reference() =>
        match n.text
        | "posix" | "unix" | "lp64" | "littleendian" | "native128" => true
        | "x86" | "avx" => arch == "x86_64"
        | "arm" | "aarch64" | "arm64" => arch == "aarch64"
        | "linux" => os == "linux"
        | "freebsd" | "bsd" => os == "freebsd"
        else defines.contains(n.text)
        end
      | Tk.string() => ((n.text == "hoofrt") and hoofrt) or ((n.text == "libc") and libc)
        or defines.contains(n.text)
      | Tk.k_not() => not platform(n(0)?)
      | Tk.k_and() => platform(n(0)?) and platform(n(1)?)
      | Tk.k_or() => platform(n(0)?) or platform(n(1)?)
      else false
      end
    else
      false
    end

  fun ref provides(e: Entity): Array[Type] =>
    if not e.provides_done then
      e.provides_done = true
      try
        let p = e.node(3)?
        if not p.is_none() then
          let t = resolve(p(0)?, Scope(e.modl, e, None))
          match t
          | let i: TIsect => e.provides = i.types
          else
            if e.kind == Tk.k_type() then e.alias_of = t
            else e.provides = [t] end
          end
        end
      end
    end
    e.provides

class Scope
  """Where type names are looked up: a module, an entity and a method."""
  let modl: Module
  let ent: (Entity | None)
  let meth: (Method | None)

  new create(modl': Module, ent': (Entity | None), meth': (Method | None)) =>
    modl = modl'
    ent = ent'
    meth = meth'

  fun ref typeparam(name: String): (TypeParam | None) =>
    match meth
    | let m: Method =>
      for tp in m.typeparams.values() do if tp.name == name then return tp end end
    end
    match ent
    | let e: Entity =>
      for tp in e.typeparams.values() do if tp.name == name then return tp end end
    end
    None

primitive Subst
  """Replace type parameters by type arguments."""
  fun apply(t: Type, params: Array[TypeParam], args: Array[Type])
    : Type
  =>
    if params.size() == 0 then return t end
    match t
    | let al: TAlias =>
      let as' = Array[Type]
      for a in al.args.values() do as'.push(apply(a, params, args)) end
      TAlias(al.prog, al.ent, as', al.cap, al.eph)
    | let p: TParam =>
      var i: USize = 0
      while i < params.size() do
        try
          if params(i)? is p.param then
            let a = args(i)?
            // A type parameter's own capability, if given, replaces the
            // argument's; an ephemeral or aliased mark carries over.
            var r: Type = a
            if p.eph != Eph.none() then r = Types.with_eph(r, p.eph) end
            return r
          end
        end
        i = i + 1
      end
      t
    | let n: TNominal =>
      if n.args.size() == 0 then return t end
      let as' = Array[Type]
      for a in n.args.values() do as'.push(apply(a, params, args)) end
      TNominal(n.ent, as', n.cap, n.eph)
    | let u: TUnion =>
      let ts = Array[Type]
      for m in u.types.values() do ts.push(apply(m, params, args)) end
      TUnion(ts)
    | let i: TIsect =>
      let ts = Array[Type]
      for m in i.types.values() do ts.push(apply(m, params, args)) end
      TIsect(ts)
    | let tu: TTuple =>
      let ts = Array[Type]
      for m in tu.elems.values() do ts.push(apply(m, params, args)) end
      TTuple(ts)
    | let a: TArrow => _arrow(apply(a.left, params, args),
      apply(a.right, params, args))
    else
      t
    end

  fun _arrow(l: Type, r: Type): Type =>
    """An arrow to a tuple is a tuple of arrows (each element seen so)."""
    match r
    | let tu: TTuple =>
      let ts = Array[Type]
      for e in tu.elems.values() do ts.push(_arrow(l, e)) end
      TTuple(ts)
    else TArrow(l, r)
    end
