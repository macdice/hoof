// The host of Shanks's rules (spec/pony-0.78.2/pony-0.78.2.rules) for hoof's interpreter
// of them (src/rules): what the rules ask of the checker around them.  It
// holds the program, as Shanks's trees (RuleAst), Γ's record and the
// checker's context, and answers the rules' operations (bind, entity,
// method-part, gamma...), the judgments that have no rules (⊑ₛ, ≡ₜ) and
// those that Shanks runs through a function of its own (expr, subtype,
// safe-to-move, method-sub).  It mirrors shanks-check.el, whose names are
// given beside each part.
//
// Entities, methods and locals are handles: symbols #eN, #mN and #vN, so
// eqv? compares them and the interpreter's memo keys stay short.  An
// object literal's entity is its (entity ...) node, which entity-part
// also takes.

use "collections"
use "../sexp"
use "../syntax"

class ERec
  """A definition (shanks-entity)."""
  let handle: SSym
  let node: SList   // (entity KIND NAME TPARAMS PROVIDES FIELDS ALIAS METHOD...)
  let methods: Array[SExp] = Array[SExp]
  let specs: Array[SExp] = Array[SExp]
  let package: String
  let file: String
  let line: USize
  let cap: SExp
  let annotations: SExp
  var default_ctor: SExp = SSym("nil")
  var ctor_made: Bool = false

  new create(handle': SSym, node': SList, package': String, file': String,
    line': USize, cap': SExp, annotations': SExp)
  =>
    handle = handle'
    node = node'
    package = package'
    file = file'
    line = line'
    cap = cap'
    annotations = annotations'

  fun part(i: USize): SExp => try node(i)? else SSym("nil") end
  fun kind(): String => try (node(1)? as SSym).name else "" end
  fun name(): String => try (node(2)? as SSym).name else "" end

class MRec
  """A method (shanks-method)."""
  var kind: SExp = SSym("nil")
  var name: SExp = SSym("nil")
  var cap: SExp = SSym("nil")
  var bare: SExp = SSym("nil")
  var tparams: SExp = SSym("nil")
  var params: SExp = SSym("nil")
  var ret: SExp = SSym("nil")
  var partial: SExp = SSym("nil")
  var guard: SExp = SSym("nil")
  var body: SExp = SSym("nil")
  var annotations: SExp = SSym("nil")
  var entity: SExp = SSym("nil")
  var line: SExp = SSym("nil")

  new create() => None

class VRec
  """A local (shanks-check-var)."""
  let name: SExp
  let typ: SExp
  let kind: SExp
  let recover_depth: SExp
  let line: SExp

  new create(name': SExp, typ': SExp, kind': SExp, recover_depth': SExp,
    line': SExp)
  =>
    name = name'
    typ = typ'
    kind = kind'
    recover_depth = recover_depth'
    line = line'

class MoRec
  """A module (shanks-module): its uses and FFI declarations."""
  let file: String
  let package: String
  // (URI, ALIAS or "", GUARD, LINE) of each package use.
  let uses: Array[(String, String, SExp, USize)] = Array[(String, String, SExp, USize)]
  let ffi: Array[SExp] = Array[SExp]

  new create(file': String, package': String) =>
    file = file'
    package = package'

interface HostFiles
  """
  What the host asks of the file system: where a package used from a
  file is, and whether a directory holds files of an extension.
  """
  fun ref package_dir(name: String, from: String): (String | None)
  fun ref has_files(dir: String, ext: String): Bool
  fun ref dir_of(file: String): String
  fun ref files_with(dir: String, ext: String): Array[String] val
  fun ref read(path: String): String
  fun ref is_dir(path: String): Bool

class RuleHost is Host
  let book: RuleBook
  let ast: RuleAst = RuleAst
  // Γ's parts and the context's, by the names gamma and context use.
  var g: Map[String, SExp] = Map[String, SExp]
  let ents: Map[String, ERec] = Map[String, ERec]
  let ent_nodes: MapIs[SList, ERec] = MapIs[SList, ERec]
  let meths: Map[String, MRec] = Map[String, MRec]
  let meth_nodes: MapIs[SList, SExp] = MapIs[SList, SExp]
  let locals: Map[String, VRec] = Map[String, VRec]
  // Names of types to their entities: the first definition of a name,
  // and each package's own (shanks-check--entities, --package-entities).
  let global: Map[String, SExp] = Map[String, SExp]
  let packages: Map[String, Map[String, SExp]] = Map[String, Map[String, SExp]]
  // Each file's package aliases: alias to package; and the packages it
  // opens (a use with no alias), by their keys in packages.
  let file_uses: Map[String, Map[String, String]] = Map[String, Map[String, String]]
  let file_opens: Map[String, Array[String] val] = Map[String, Array[String] val]
  let file_packages: Map[String, String] = Map[String, String]
  let path_keys: Map[String, SExp] = Map[String, SExp]
  let targets: MapIs[SList, SExp] = MapIs[SList, SExp]
  let sendable: SetIs[SList] = SetIs[SList]
  let marks: SetIs[SList] = SetIs[SList]
  let like_lines: MapIs[SList, USize] = MapIs[SList, USize]
  // The program's own definitions, in order, and their modules' files.
  let own: Array[SExp] = Array[SExp]
  let own_modules: Array[MoRec] = Array[MoRec]
  // (PACKAGE NAME) to the FFI declarations of NAME there, in order.
  let ffi_decls: Map[String, Array[SExp]] = Map[String, Array[SExp]]
  var files: (HostFiles | None) = None
  var debug_reports: Bool = false
  // The steps of a check: (KIND, DEFINITION, METHOD, ITS Γ, THE Γ OUTSIDE):
  // 0 a definition to begin, 1 a method, 2 a definition to end.
  let _tasks: Array[(U8, ERec, SExp, Map[String, SExp], Map[String, SExp])] =
    Array[(U8, ERec, SExp, Map[String, SExp], Map[String, SExp])]
  // Γ errors: the list's token, the last given, and the lists given out.
  var _errors_gen: I128 = 0
  var _errors_count: I128 = 0
  let _snapshots: Map[I128, Array[(String, USize, String)]] = Map[I128, Array[(String, USize, String)]]
  let debug_log: Array[String] = Array[String]
  // The syntax pass's errors that leave the rest to check, by file.
  let deferred: Map[String, Array[(USize, String)]] = Map[String, Array[(USize, String)]]
  // shanks-check--ffi-functions: as code generation would declare them.
  var ffi_functions: SExp = SSym("nil")
  // The build flags of the platform checked for (shanks-check-target-flags),
  // and whether code generation's errors are reported too.
  var target: Array[String] val = ["linux"; "x86"; "lp64"; "littleendian"]
  var codegen: Bool = true
  // ponyc's --output and --triple, for its C shim pass, if given.
  var output_dir: String = ""
  var triple: String = ""
  // As ponyc's module_add_safe(""): only builtin may have C source files.
  var safe: Bool = false
  // UseTest's handler for test: uses (ALIAS GUARD RETURN), if set.
  var test_handler: ((Bool, Bool, Bool) | None) = None
  let errors: Array[(String, USize, String)] = Array[(String, USize, String)]
  var intrinsic: Bool = false
  // shanks-check--part-failed: one flag for each expression and method
  // being checked, set once a part of it has failed; ponyc checks no
  // further such an expression, so its own errors are left out.
  let failed: Array[Bool] = Array[Bool]
  var strict_generics: Bool = false
  var problem: String = ""
  var _n: USize = 0

  new create(book': RuleBook) =>
    book = book'
    for w in ["expr"; "subtype"; "safe-to-move"; "method-sub"].values() do
      book.wrapped.set(w)
    end
    _defaults()

  fun ref _defaults() =>
    g.clear()
    g("loop-value-used") = SSym("t")
    g("uses-value") = SSym("t")
    g("this-value-used") = SSym("t")
    g("error-count") = SInt(0)
    g("recover") = SInt(0)
    g("line") = SInt(1)

  // ---- Values ----

  fun nilv(): SExp => SSym("nil")
  fun tv(): SExp => SSym("t")
  fun bool(b: Bool): SExp => if b then tv() else nilv() end
  fun sym(s: String): SExp => SSym(s)

  fun cons(a: SExp, b: SExp): SExp =>
    """(A . B), flat where B is a list (see RuleBook._pair)."""
    match b
    | let l: SList =>
      try
        let ys = V.elements(l)?
        let out = recover trn Array[SExp](ys.size() + 1) end
        out.push(a)
        for e in ys.values() do out.push(e) end
        return SList(consume out, None, 0)
      end
    end
    if V.is_false(b) then SList(recover val [as SExp: a] end, None, 0)
    else SList(recover val [as SExp: a] end, b, 0)
    end

  fun is_nil(x: SExp): Bool => V.is_false(x)

  fun head(x: SExp): String =>
    match x
    | let l: SList => match try l(0)? end | let y: SSym => y.name else "" end
    else ""
    end

  fun _sym_name(x: SExp): String =>
    match x | let s: SSym => s.name else "" end

  fun ref _fresh(prefix: String): SSym =>
    _n = _n + 1
    SSym(prefix + _n.string())

  // ---- The program ----

  fun ref add_module(m: Node box, file: String, package: String, mine: Bool) =>
    """The definitions of a module: the program's own if mine."""
    ast.aliases.clear()
    ast.file = file
    file_packages(file) = package
    let uses = Map[String, String]
    let mo = MoRec(file, package)
    for e in m.children.values() do
      if Names(e.id) == "use" then
        ast.use_clause(e)
        try
          let a = e.children(0)?
          let u = e.children(1)?
          let gn = e.children(2)?
          let guard = if gn.id == Tk.none() then nilv() else ast.expr(gn) end
          let alias = if a.id != Tk.none() then a.text else "" end
          if Names(u.id) == "string" then
            if alias != "" then uses(alias) = u.text end
            mo.uses.push((u.text, alias, guard, e.line))
          else
            let d = ast.ffi_decl(u, package, guard)
            mo.ffi.push(d)
            let key: String = package + "\x00" + (try (V.elements(d)?(0)? as SStr).value else "" end)
            try ffi_decls(key)?.push(d) else ffi_decls(key) = [d] end
          end
        end
      end
    end
    file_uses(file) = uses
    if mine then own_modules.push(mo) end
    for e in m.children.values() do
      match Names(e.id)
      | "class" | "actor" | "primitive" | "struct" | "trait" | "interface" | "type" =>
        try
          let node = ast.entity(e)? as SList
          let h = _entity_record(node, package, file)
          let name = try (node(2)? as SSym).name else "" end
          if not global.contains(name) then global(name) = h end
          let pkg = try packages(package)? else
              let p = Map[String, SExp]
              packages(package) = p
              p
            end
          if not pkg.contains(name) then pkg(name) = h end
          if mine then own.push(h) end
        end
      end
    end
    // Its object literals' entities, by name.
    for o in ast.objects.values() do
      let h = _entity_record(o, package, file)
      global(try (o(2)? as SSym).name else "" end) = h
    end
    ast.objects.clear()

  fun ref _entity_record(node: SList, package: String, file: String): SExp =>
    let h = _fresh("#e")
    let line = try ast.lines(node)? else 1 end
    let cap = try ast.entity_caps(node)? else nilv() end
    let ann = try ast.annotations(node)? else nilv() end
    let r = ERec(h, node, package, file, line, cap, ann)
    ents(h.name) = r
    ent_nodes(node) = r
    var i: USize = 7
    while i < node.size() do
      try
        let mn = node(i)? as SList
        let mh = _method_record(mn, h)
        r.methods.push(mh)
        if not is_nil(try mn(9)? else nilv() end) then r.specs.push(mh) end
      end
      i = i + 1
    end
    h

  fun ref _method_record(mn: SList, entity: SExp): SExp =>
    """(method KIND NAME CAP BARE TPARAMS PARAMS RET PARTIAL GUARD BODY)"""
    let h = _fresh("#m")
    let m = MRec
    try
      m.kind = mn(1)?
      m.name = mn(2)?
      m.cap = mn(3)?
      m.bare = mn(4)?
      m.tparams = mn(5)?
      m.params = mn(6)?
      m.ret = mn(7)?
      m.partial = mn(8)?
      m.guard = mn(9)?
      m.body = mn(10)?
    end
    m.annotations = try ast.annotations(mn)? else nilv() end
    m.line = try SInt(ast.lines(mn)?.i128()) else nilv() end
    m.entity = entity
    meths(h.name) = m
    meth_nodes(mn) = h
    h

  fun ref _erec(x: SExp): ERec ? =>
    match x
    | let s: SSym => ents(s.name)?
    | let l: SList =>
      // An object literal's entity, met in an expression.
      try ent_nodes(l)? else
        let h = _entity_record(l, try (g("package")? as SStr).value else "" end,
          try (g("file")? as SStr).value else "" end)
        ents((h as SSym).name)?
      end
    else error
    end

  fun ref _mrec(x: SExp): MRec ? =>
    match x
    | let s: SSym => meths(s.name)?
    | let l: SList => meths((meth_nodes(l)? as SSym).name)?
    else error
    end

  // ---- Lookup (shanks-check-entity) ----

  fun ref find_entity(n: SExp): SExp =>
    let s = _sym_name(n)
    // Where the name is written: a written type's own file, else the file
    // being checked.
    let file = match n
      | let sy: SSym if ast.type_files.contains(sy) => try ast.type_files(sy)? else "" end
      else try (g("file")? as SStr).value else "" end
      end
    let package = try file_packages(file)? else
        match g.get_or_else("package", nilv()) | let p: SStr => p.value else "" end
      end
    // (Lookups that miss are common: tested, not tried, as an error
    // costs far more than a test.)
    var dot: ISize = s.size().isize() - 1
    while (dot >= 0) and (try s(dot.usize())? != '.' else false end) do dot = dot - 1 end
    let short: String = if dot >= 0 then s.substring(dot + 1) else s end
    if dot >= 0 then
      try
        let alias: String = s.substring(0, dot)
        let es = packages(file_uses(file)?(alias)?)?
        if es.contains(short) then return es(short)? end
      end
    end
    if packages.contains(package) then
      try
        let es = packages(package)?
        if es.contains(short) then return es(short)? end
      end
    end
    // Then what the file opens, and builtin, before any other package's
    // (a type of the same name in a package only another file uses).
    // Last, the first definition anywhere (and object literals').
    if file_opens.contains(file) then
      try
        for k in file_opens(file)?.values() do
          let es = packages(k)?
          if es.contains(short) then return es(short)? end
        end
      end
    end
    try
      let es = packages("builtin")?
      if es.contains(short) then return es(short)? end
    end
    global.get_or_else(short, nilv())

  // ---- Operations ----

  fun ref operation(name: String, args: Array[SExp] val): SExp ? =>
    match name
    | "gamma" => gamma(args(0)?)
    | "set-gamma" =>
      // The FFI functions declared so far outlive each method's Γ.
      let k = _sym_name(args(0)?)
      if k == "ffi-functions" then ffi_functions = args(1)?
      elseif k == "errors" then
        match args(1)?
        | let i: SInt =>
          errors.clear()
          try errors.append(_snapshots(i.value)?) end
          _errors_gen = i.value
        else
          errors.clear()
          _errors_count = _errors_count + 1
          _errors_gen = _errors_count
        end
      else g(k) = args(1)? end
      nilv()
    | "context" => context(_sym_name(args(0)?))
    | "entity" => find_entity(args(0)?)
    | "entity-part" => _entity_part(args(0)?, _sym_name(args(1)?))?
    | "method-part" => _method_part(args(0)?, _sym_name(args(1)?))?
    | "local-part" => _local_part(args(0)?, _sym_name(args(1)?))?
    | "node-part" => _node_part(args(0)?, _sym_name(args(1)?))
    | "bind" => _bind(args(0)?, args(1)?, args(2)?, args(3)?)
    | "make-method" =>
      let h = _fresh("#m")
      let m = MRec
      m.kind = args(0)?
      m.name = args(1)?
      m.ret = args(2)?
      m.partial = args(3)?
      m.bare = args(4)?
      meths(h.name) = m
      h
    | "path-key" => _path_key(args(0)?)
    | "note" =>
      match (_sym_name(args(0)?), args(1)?)
      | ("target", let l: SList) => targets(l) = args(2)?
      | ("sendable-args", let l: SList) => sendable.set(l)
      end
      nilv()
    | "node-like" =>
      match (args(0)?, args(1)?)
      | (let n: SList, let l: SList) =>
        if marks.contains(l) or _info_has(l, "partial") then marks.set(n) end
        try like_lines(n) = _line_of(l)? end
      end
      nilv()
    | "throw-intrinsic" =>
      intrinsic = true
      error
    else
      problem = "no operation " + name
      error
    end

  fun ref gamma(key: SExp): SExp =>
    let k = _sym_name(key)
    // The errors so far: nil before the first, else a token for this
    // list of them, the same while it doesn't change.  Γ errors set to
    // nil starts a new list (with, to see what a check reports); set to
    // a token, it is that list again.
    if k == "errors" then
      if errors.size() == 0 then return nilv() end
      if not _snapshots.contains(_errors_gen) then _snapshots(_errors_gen) = errors.clone() end
      return SInt(_errors_gen)
    end
    if k == "strict-generics" then return bool(strict_generics) end
    if k == "ffi-functions" then return ffi_functions end
    g.get_or_else(k, nilv())

  fun ref context(key: String): SExp =>
    match key
    | "outer-method" =>
      let o = g.get_or_else("outer-method", nilv())
      if is_nil(o) then g.get_or_else("method", nilv()) else o end
    | "lambda" => bool(not is_nil(g.get_or_else("outer-env", nilv())))
    | "inferring-targs" => g.get_or_else("infer-targs", nilv())
    | "value-used" => g.get_or_else("this-value-used", tv())
    | "explain" => nilv()
    | "target" =>
      let out = recover trn Array[SExp] end
      for f in target.values() do out.push(SStr(f)) end
      V.list(consume out)
    | "codegen" => bool(codegen)
    else g.get_or_else(key, nilv())
    end

  fun ref _bind(name: SExp, typ: SExp, kind: SExp, defined: SExp): SExp =>
    """shanks-check--bind: a local, put in Γ's env, defined or not."""
    let h = _fresh("#v")
    locals(h.name) = VRec(name, typ, kind, g.get_or_else("recover", SInt(0)),
      g.get_or_else("line", nilv()))
    g("env") = cons(h, g.get_or_else("env", nilv()))
    // (VAR DEFINED . CONSUMED), CONSUMED nil
    g("state") = cons(SList(recover val [as SExp: h; defined] end, None, 0),
      g.get_or_else("state", nilv()))
    h

  fun ref _path_key(entry: SExp): SExp =>
    """shanks-check--path-key: the pseudo-local for (PATH . ROOT)."""
    let key = SPrint(entry)
    try path_keys(key)? else
      // x.f, or f for a field of this.
      let path = try V.elements(_first(entry))? else recover val Array[SExp] end end
      let name = recover trn String end
      var i: USize = 0
      for p in path.values() do
        if (i == 0) and (_sym_name(p) == "this") and (path.size() > 1) then
          i = i + 1
          continue
        end
        if name.size() > 0 then name.append(".") end
        name.append(SPrint(p))
        i = i + 1
      end
      let h = _fresh("#v")
      locals(h.name) = VRec(SSym(consume name), nilv(), SSym("field-path"), nilv(), nilv())
      path_keys(key) = h
      h
    end

  fun _first(x: SExp): SExp =>
    match x
    | let l: SList => try l(0)? else SSym("nil") end
    else SSym("nil")
    end

  fun ref _entity_part(e: SExp, part: String): SExp ? =>
    if is_nil(e) then return nilv() end
    let r = _erec(e)?
    match part
    | "kind" => r.part(1)
    | "name" => r.part(2)
    | "tparams" => r.part(3)
    | "provides" => r.part(4)
    | "fields" => r.part(5)
    | "alias" => r.part(6)
    | "methods" => V.list(_vals(r.methods))
    | "specialisations" => V.list(_vals(r.specs))
    | "cap" => r.cap
    | "annotations" => r.annotations
    | "package" => SStr(r.package)
    | "file" => SStr(r.file)
    | "line" => SInt(r.line.i128())
    | "default-ctor" => _default_ctor(r)
    else
      problem = "no entity part " + part
      error
    end

  fun _vals(a: Array[SExp] box): Array[SExp] val =>
    let out = recover trn Array[SExp] end
    for x in a.values() do out.push(x) end
    consume out

  fun ref _default_ctor(r: ERec): SExp =>
    """
    shanks-check--default-ctor: `new iso create()` for a class or struct
    with no constructor, `new create()` for a primitive or actor.
    """
    let k = r.kind()
    if not ((k == "class") or (k == "struct") or (k == "primitive") or (k == "actor")) then
      return nilv()
    end
    for mh in r.methods.values() do
      try
        let m = _mrec(mh)?
        if (_sym_name(m.kind) == "new") or (_sym_name(m.name) == "create") then
          return nilv()
        end
      end
    end
    if not r.ctor_made then
      let h = _fresh("#m")
      let m = MRec
      m.kind = SSym("new")
      m.name = SSym("create")
      m.entity = r.handle
      m.cap = if (k == "class") or (k == "struct") then SSym("iso") else nilv() end
      m.body = SList(recover val [as SExp: SSym("seq")] end, None, 0)
      meths(h.name) = m
      r.default_ctor = h
      r.ctor_made = true
    end
    r.default_ctor

  fun ref _method_part(mh: SExp, part: String): SExp ? =>
    if is_nil(mh) then return nilv() end
    let m = _mrec(mh)?
    match part
    | "kind" => m.kind
    | "name" => m.name
    | "cap" => m.cap
    | "bare" => bool(not is_nil(m.bare))
    | "tparams" => m.tparams
    | "params" => m.params
    | "ret" => m.ret
    | "partial" => m.partial
    | "guard" => m.guard
    | "body" => m.body
    | "annotations" => m.annotations
    | "entity" => m.entity
    | "line" => m.line
    else
      problem = "no method part " + part
      error
    end

  fun ref _local_part(v: SExp, part: String): SExp ? =>
    if is_nil(v) then return nilv() end
    let r = locals(_sym_name(v))?
    match part
    | "name" => r.name
    | "type" => r.typ
    | "kind" => r.kind
    | "recover" => r.recover_depth
    | "line" => r.line
    else
      problem = "no local part " + part
      error
    end

  fun _info(n: SList, key: String): (SExp | None) =>
    try
      for (k, v) in ast.info(n)?.values() do
        if k == key then return v end
      end
    end
    None

  fun _info_has(n: SList, key: String): Bool => not (_info(n, key) is None)

  fun _line_of(n: SList): USize ? =>
    try like_lines(n)? else ast.lines(n)? end

  fun ref _node_part(node: SExp, part: String): SExp =>
    """shanks-check--node-part: what the parser recorded about a node."""
    let n = match node | let l: SList => l else return nilv() end
    match part
    | "cap" =>
      match _info(n, "cap") | let c: SExp => _first(c) else nilv() end
    | "object-cap" =>
      match _info(n, "cap") | let c: SExp => _first(_rest(c)) else nilv() end
    | "partial" =>
      match _info(n, "cap") | let c: SExp => _rest(_rest(c)) else nilv() end
    | "eph" =>
      match _info(n, "cap")
      | let c: SList =>
        // (CAP . EPH) for a type; a lambda's note has a list there.
        match c.tail | let e: SSym => e else
          if (c.items.size() == 2) and (c.tail is None) then
            match try c(1)? else nilv() end | let e: SSym => e else nilv() end
          else nilv() end
        end
      else nilv()
      end
    | "call-partial" => bool(marks.contains(n) or _info_has(n, "partial"))
    | "tparams" => match _info(n, "tparams") | let t: SExp => t else nilv() end
    | "bare" => bool(_info_has(n, "bare"))
    | "intrinsic" => match _info(n, "intrinsic") | let t: SExp => t else nilv() end
    | "sendable-args" => bool(sendable.contains(n))
    | "line" => try SInt(_line_of(n)?.i128()) else nilv() end
    | "children" => _children(n)
    | "target" => try targets(n)? else nilv() end
    | "annotations" => try ast.annotations(n)? else nilv() end
    | "entity" => match _info(n, "entity") | let e: SExp => e else nilv() end
    | "declarations" =>
      if head(n) != "ffi" then return nilv() end
      let pkg = try _erec(g("entity")?)?.package else "" end
      let name = try (n(1)? as SStr).value else "" end
      let out = recover trn Array[SExp] end
      try
        for d in ffi_decls(pkg + "\x00" + name)?.values() do
          let l = V.elements(d)?
          out.push(V.list(recover val [as SExp: l(1)?; l(2)?; l(3)?; l(6)?] end))
        end
      end
      V.list(consume out)
    else nilv()
    end

  fun _rest(x: SExp): SExp =>
    match x
    | let l: SList if l.items.size() > 1 =>
      let out = recover trn Array[SExp] end
      var i: USize = 1
      while i < l.items.size() do
        try out.push(l.items(i)?) end
        i = i + 1
      end
      SList(consume out, l.tail, l.line)
    | let l: SList if l.items.size() == 1 =>
      match l.tail | let t: SExp => t else SSym("nil") end
    else SSym("nil")
    end

  fun _children(n: SList): SExp =>
    """
    shanks-check--children: a node's parts: all its elements for a list
    of nodes, else those after its kind; an if's clauses' conditions and
    bodies, and its else.
    """
    let out = recover trn Array[SExp] end
    if head(n) == "if" then
      try
        for c in V.elements(n(1)?)?.values() do
          out.push(_first(c))
          out.push(_rest(c))
        end
      end
      out.push(try n(2)? else SSym("nil") end)
      return V.list(consume out)
    end
    var parts: SExp = match try n(0)? else SSym("nil") end
      | let l: SList => n
      else _rest(n)
      end
    while true do
      match parts
      | let l: SList if l.items.size() > 0 =>
        try out.push(l(0)?) end
        parts = _rest(l)
      | let s: SSym if s.nil => break
      | let x: SExp => out.push(x); break
      end
    end
    V.list(consume out)

  // ---- Judgments ----

  fun ref judge(name: String, ins: Array[SExp] val): (Array[SExp] val | None) ? =>
    match name
    | "expr" => _expr(ins)?
    | "subtype" =>
      match book.ask_rules(name, ins)?
      | let o: Array[SExp] val => o
      else
        if (not strict_generics) and (_has_param(ins(0)?) or _has_param(ins(1)?)) then
          recover val Array[SExp] end
        else None end
      end
    | "safe-to-move" => _holds(_safe_to_move(ins(0)?, ins(1)?, ins(2)?)?)
    | "method-sub" =>
      let saved = g.get_or_else("this-cap", nilv())
      g("this-cap") = nilv()
      let r = try book.ask_rules(name, ins)? else g("this-cap") = saved; error end
      g("this-cap") = saved
      r
    | "subcap-generic" => _holds(_subcap_generic(ins(0)?, ins(1)?, ins(2)?, ins(3)?)?)
    | "eqtype" =>
      let a = ins(0)?
      let b = ins(1)?
      _holds(V.equal(a, b) or (head(a) == "unknown") or (head(b) == "unknown")
        or (_subtype(a, b)? and _subtype(b, a)?))
    else
      problem = "no judgment " + name
      error
    end

  fun _holds(b: Bool): (Array[SExp] val | None) =>
    if b then recover val Array[SExp] end else None end

  fun ref _subtype(a: SExp, b: SExp): Bool ? =>
    book.ask("subtype", recover val [as SExp: a; b] end)? isnt None

  fun ref _expr(ins: Array[SExp] val): (Array[SExp] val | None) ? =>
    """
    shanks-check-expr: an expression's check, at its line, knowing
    whether its value is used; a failure inside makes its type unknown.
    """
    let node = ins(0)?
    let before = errors.size()
    let parent = failed.size()
    failed.push(false)
    let r = try _expr_at(node, ins)? else
        failed.truncate(parent)
        error
      end
    failed.truncate(parent)
    if parent > 0 then
      var i = before
      while i < errors.size() do
        try
          let m = errors(i)?._3
          // A verify pass error is ponyc's after expr, which it doesn't
          // stop; nor does a method named without a call.
          if _expr_error(m) and (not _verify_error(m))
            and (m != "can't reference a method without calling it")
          then
            failed(parent - 1)? = true
          end
        end
        i = i + 1
      end
    end
    r

  fun ref _expr_at(node: SExp, ins: Array[SExp] val): (Array[SExp] val | None) ? =>
    let saved_line = g.get_or_else("line", nilv())
    let saved_this = g.get_or_else("this-value-used", tv())
    let saved_used = g.get_or_else("uses-value", tv())
    match node
    | let l: SList => try g("line") = SInt(_line_of(l)?.i128()) end
    end
    g("this-value-used") = saved_used
    let h = head(node)
    g("uses-value") =
      if h == "break" then g.get_or_else("loop-value-used", tv())
      elseif (h == "seq") or (h == "if") or (h == "ifdef") or (h == "iftype")
        or (h == "while") or (h == "repeat") or (h == "for") or (h == "match")
        or (h == "try") or (h == "recover") or (h == "with")
      then saved_used
      else tv() end
    let result = try book.ask_rules("expr", ins)? else
        g("line") = saved_line
        g("this-value-used") = saved_this
        g("uses-value") = saved_used
        if intrinsic then error end
        return recover val [as SExp: SList(recover val [as SExp: SSym("unknown")] end, None, 0)] end
      end
    g("line") = saved_line
    g("this-value-used") = saved_this
    g("uses-value") = saved_used
    match result
    | let o: Array[SExp] val => o
    else recover val [as SExp: SList(recover val [as SExp: SSym("unknown")] end, None, 0)] end
    end

  fun ref _out1(name: String, ins: Array[SExp] val): SExp ? =>
    match book.ask(name, ins)?
    | let o: Array[SExp] val => o(0)?
    else error
    end

  fun ref _members(k: SExp): Array[SExp] val ? =>
    """shanks-check-cap-members: a series' results' capabilities, a set's."""
    if head(k) == "series" then
      let out = recover trn Array[SExp] end
      for r in V.elements(_out1("series-results", recover val [as SExp: k] end)?)?.values() do
        let c = _first(r)
        var seen = false
        for x in out.values() do if V.equal(x, c) then seen = true end end
        if not seen then out.push(c) end
      end
      consume out
    else
      V.elements(_out1("cap-members", recover val [as SExp: k] end)?)?
    end

  fun ref _safe_to_move(into: SExp, cap: SExp, dir: SExp): Bool ? =>
    if head(into) == "series" then
      for k in _members(into)?.values() do
        if not _safe_to_move(k, cap, dir)? then return false end
      end
      true
    elseif head(cap) == "series" then
      for k in _members(cap)?.values() do
        if not _safe_to_move(into, k, dir)? then return false end
      end
      true
    else
      book.ask_rules("safe-to-move", recover val [as SExp: into; cap; dir] end)? isnt None
    end

  fun ref _norm(k: SExp, e: SExp): (SExp, SExp) ? =>
    match book.ask("cap-norm", recover val [as SExp: k; e] end)?
    | let o: Array[SExp] val => (o(0)?, o(1)?)
    else error
    end

  fun ref _subcap_generic(sub: SExp, se: SExp, sup: SExp, pe: SExp): Bool ? =>
    """shanks-check-subcap."""
    if not is_nil(g.get_or_else("constraint-mode", nilv())) then
      let sets = V.elements(_table("capability-sets"))?
      var is_set = false
      for row in sets.values() do
        if V.equal(_first(row), sup) then is_set = true end
      end
      if is_set then
        (let a, _) = _norm(sub, se)?
        let supers = _members(sup)?
        for k in _members(a)?.values() do
          var found = false
          for x in supers.values() do if V.equal(x, k) then found = true end end
          if not found then return false end
        end
        return true
      end
    end
    _subcap(sub, se, sup, pe)?

  fun ref _table(name: String): SExp =>
    try book.tables(name)? else SSym("nil") end

  fun ref _result_for(s: SExp, k: SExp): SExp ? =>
    _out1("series-result-for", recover val [as SExp: s; k] end)?

  fun ref _subcap(sub: SExp, se: SExp, sup: SExp, pe: SExp): Bool ? =>
    """shanks-check--subcap: through type parameters' series."""
    if (head(sub) == "series") and (head(sup) == "series") then
      (let a, _) = _norm(sub, se)?
      (let b, _) = _norm(sup, pe)?
      let bs = V.elements(_out1("series-starts", recover val [as SExp: b] end)?)?
      for k in V.elements(_out1("series-starts", recover val [as SExp: a] end)?)?.values() do
        var common = false
        for x in bs.values() do if V.equal(x, k) then common = true end end
        if not common then continue end
        let ra = _result_for(a, k)?
        let rb = _result_for(b, k)?
        if is_nil(ra) or is_nil(rb) then continue end
        if not _normal(_first(ra), _pair_rest(ra), _first(rb), _pair_rest(rb))? then
          return false
        end
      end
      true
    elseif head(sub) == "series" then
      (let a, _) = _norm(sub, se)?
      for r in V.elements(_out1("series-results", recover val [as SExp: a] end)?)?.values() do
        if not _subcap(_first(r), _pair_rest(r), sup, pe)? then return false end
      end
      true
    elseif head(sup) == "series" then
      (let b, _) = _norm(sup, pe)?
      for r in V.elements(_out1("series-results", recover val [as SExp: b] end)?)?.values() do
        if not _subcap(sub, se, _first(r), _pair_rest(r))? then return false end
      end
      true
    else
      _normal(sub, se, sup, pe)?
    end

  fun ref _normal(a: SExp, ae: SExp, b: SExp, be': SExp): Bool ? =>
    book.ask("subcap-eph", recover val [as SExp: a; ae; b; be'] end)? isnt None

  fun _pair_rest(p: SExp): SExp =>
    """The cdr of (K . E)."""
    match p
    | let l: SList if l.items.size() == 1 =>
      match l.tail | let t: SExp => t else SSym("nil") end
    | let l: SList => _rest(l)
    else SSym("nil")
    end

  fun ref _tparam(n: SExp): (SExp | None) =>
    try
      for p in V.elements(g("tparams")?)?.values() do
        if V.equal(_first(p), n) then return _pair_rest(p) end
      end
    end
    None

  fun ref _has_param(t: SExp): Bool =>
    """
    shanks-check--has-param-p: a type parameter of a kind the checker
    doesn't follow yet (a tuple or arrow constraint), or a viewpoint.
    """
    match t
    | let l: SList =>
      match head(t)
      | "param" =>
        match _tparam(try l(1)? else nilv() end)
        | let c: SExp => (head(c) == "tuple") or (head(c) == "arrow")
        else false
        end
      | "arrow" =>
        let left = try l(1)? else nilv() end
        if (head(left) == "thistype") then
          _has_param(try l(2)? else nilv() end)
        else true end
      | "nom" =>
        try
          for a in V.elements(l(2)?)?.values() do if _has_param(a) then return true end end
        end
        false
      | "union" | "isect" | "tuple" =>
        var i: USize = 1
        while i < l.size() do
          if _has_param(try l(i)? else nilv() end) then return true end
          i = i + 1
        end
        false
      else false
      end
    else false
    end

  // ---- Errors ----

  fun ref report(message: String) =>
    """shanks-check-error: once for a line, for two of ponyc's messages."""
    let file = try (g("file")? as SStr).value else "" end
    let line = try (g("line")? as SInt).value.usize() else 0 end
    if debug_reports then
      debug_log.push("report " + line.string() + ": " + message + " failed="
        + (try failed(failed.size() - 1)?.string() else "-" end))
    end
    if (try failed(failed.size() - 1)? else false end) and _expr_error(message) then
      return
    end
    if (message == "left side must be something that can be assigned to")
      or (message == "Cannot reference consumed field or a field of the same type after consume or in any function called.")
    then
      for (f, l, m) in errors.values() do
        if (f == file) and (l == line) and (m == message) then return end
      end
    end
    errors.push((file, line, message))
    _errors_count = _errors_count + 1
    _errors_gen = _errors_count

  // ---- Checking a program (shanks-check-modules) ----

  fun ref _ask(name: String, ins: Array[SExp] val): (Array[SExp] val | None) =>
    """A judgment for its effects; a failure inside is the rules' problem."""
    try book.ask(name, ins)? else None end

  fun ref _resolve(t: SExp, quiet: Bool): SExp =>
    try
      match book.ask("resolve", recover val [as SExp: t; bool(quiet)] end)?
      | let o: Array[SExp] val => o(0)?
      else _unknown()
      end
    else _unknown()
    end

  fun _unknown(): SExp => SList(recover val [as SExp: SSym("unknown")] end, None, 0)

  fun ref _resolve_tparams(e: SExp, m: SExp): SExp =>
    try
      match book.ask("resolve-tparams", recover val [as SExp: e; m] end)?
      | let o: Array[SExp] val => o(0)?
      else nilv()
      end
    else nilv()
    end

  fun ref _append(a: SExp, b: SExp): SExp =>
    let out = recover trn Array[SExp] end
    try for x in V.elements(a)?.values() do out.push(x) end end
    try for x in V.elements(b)?.values() do out.push(x) end end
    V.list(consume out)

  fun ref check(): Array[(String, USize, String)] =>
    """
    Check the program's own definitions: the errors, in ponyc's order
    (by line), without those of ponyc's verify pass where there are
    others.  (check_start, check_step until it is done, check_finish: a
    driver that is an actor runs a step a behaviour, so that the garbage
    of a long check is collected as it goes.)
    """
    check_start()
    while check_step() do None end
    check_finish()

  fun ref check_start() =>
    """The modules' checks; the definitions' are then the steps'."""
    book.forget()
    let c_dirs = Array[String]
    for mo in own_modules.values() do
      g("file") = SStr(mo.file)
      g("line") = SInt(1)
      for (uri, alias, guard, line) in mo.uses.values() do
        _use_ok(uri, alias, guard, line)
        if not is_nil(guard) then
          g("line") = SInt(line.i128())
          _ask("use-guard", recover val [as SExp: guard] end)
        end
      end
      try
        for (l, msg) in deferred(mo.file)?.values() do
          g("line") = SInt(l.i128())
          report(msg)
        end
      end
      _packages_load(mo)
      // A cdefine: or cincludedir: is for the package's C source files,
      // so a package with none can't have one (ponyc's C shim pass).
      for (uri, _, _, line) in mo.uses.values() do
        if uri.at("cdefine:") or uri.at("cincludedir:") then
          let dir = match files | let f: HostFiles => f.dir_of(mo.file) else "" end
          let has_c = match files | let f: HostFiles => f.has_files(dir, ".c") else false end
          if (not c_dirs.contains(dir, {(a: String, b: String): Bool => a == b }))
            and (not has_c)
          then
            c_dirs.push(dir)
            g("line") = SInt(line.i128())
            report("cdefine:/cincludedir: in a module with no C source files")
          end
          break
        end
      end
      // Its FFI declarations' types, as ponyc's expr pass resolves them.
      for d in mo.ffi.values() do
        try g("line") = V.elements(d)?(5)? end
        _ask("ffi-declaration", recover val [as SExp: d] end)
      end
      // A package alias is a name too (ponyc's check_id_module).
      for (_, alias, _, line) in mo.uses.values() do
        if alias != "" then
          g("line") = SInt(line.i128())
          _ask("id-ok", recover val [as SExp: SSym(alias); SStr("module")
            V.list(recover val [as SExp: SSym("lower"); SSym("underscore")] end)] end)
          _ask("name-ok", recover val [as SExp: SSym(alias)] end)
        end
      end
    end
    for h in own.values() do
      try _tasks.push((0, ents(_sym_name(h))?, nilv(), g.clone(), g.clone())) end
    end

  fun ref check_step(): Bool =>
    """A definition begun, a method checked or a definition ended: whether there is more."""
    // The function values made while checking the last step are done with.
    book.closures.clear()
    try
      (let kind, let r, let mh, let eg, let outer) = _tasks.shift()?
      match kind
      | 0 =>
        // Its own checks, then its methods' and its groups' as steps.
        let saved: Map[String, SExp] = g.clone()
        _entity_begin(r)
        let at: Map[String, SExp] = g.clone()
        g = saved
        var i: USize = 0
        for m in r.methods.values() do
          _tasks.insert(i, (1, r, m, at, saved))?
          i = i + 1
        end
        _tasks.insert(i, (2, r, nilv(), at, saved))?
      | 1 =>
        let saved = g
        g = eg.clone()
        intrinsic = false
        try _check_method(r, mh, _mrec(mh)?)? end
        intrinsic = false
        g = saved
      | 2 =>
        g = eg.clone()
        _entity_end(r)
        g = outer
      end
    end
    _tasks.size() > 0

  fun ref check_finish(): Array[(String, USize, String)] =>
    """The checks after the definitions', and the errors."""
    // As ponyc's verify_main_create, where there is an Env to take.
    if global.contains("Env") then
      for h in own.values() do
        try
          let r = ents(_sym_name(h))?
          if (r.kind() == "actor") and (r.name() == "Main") then
            let added = _default_ctor(r)
            var f: SExp = added
            for mh in r.methods.values() do
              if _sym_name(_mrec(mh)?.name) == "create" then f = mh; break end
            end
            if not is_nil(f) then
              let saved: Map[String, SExp] = g.clone()
              g("entity") = r.handle
              g("method") = f
              g("file") = SStr(r.file)
              let m = _mrec(f)?
              g("line") = if not is_nil(m.line) then m.line else SInt(r.line.i128()) end
              _ask("main-create", recover val [as SExp: f; bool(f is added)] end)
              g = saved
            end
          end
        end
      end
    end
    // ponyc's finaliser pass, with every body checked.
    for h in own.values() do
      try
        let r = ents(_sym_name(h))?
        let k = r.kind()
        if (k == "class") or (k == "actor") or (k == "struct") or (k == "primitive") then
          for mh in r.methods.values() do
            let m = _mrec(mh)?
            let n = _sym_name(m.name)
            let saved: Map[String, SExp] = g.clone()
            g("entity") = r.handle
            g("method") = mh
            g("file") = SStr(r.file)
            if not is_nil(m.line) then g("line") = m.line end
            if (n == "_final") and (_sym_name(m.kind) == "fun") then
              _ask("finaliser", recover val [as SExp: mh] end)
            end
            if (n == "runtime_override_defaults") and (k == "actor") and (r.name() == "Main") then
              _ask("runtime-override", recover val [as SExp: mh] end)
            end
            g = saved
          end
        end
      end
    end
    var others = false
    for (_, _, m) in errors.values() do if not _verify_error(m) then others = true end end
    var kept = Array[(String, USize, String)]
    for e in errors.values() do
      if not (others and _verify_error(e._3)) then kept.push(e) end
    end
    // Nor its later passes, if its scope pass found one; nor its expr
    // pass, if its refer pass found one.
    var early = false
    var refer = false
    for (_, _, m) in kept.values() do
      if _matches(m, _early_errors()) then early = true end
      if _prefixed(m, _refer_only_errors()) then refer = true end
    end
    if early then
      let k = Array[(String, USize, String)]
      for e in kept.values() do if _matches(e._3, _early_errors()) then k.push(e) end end
      kept = k
    end
    if refer then
      let k = Array[(String, USize, String)]
      for e in kept.values() do
        if _matches(e._3, _early_errors()) or _matches(e._3, _refer_errors()) then k.push(e) end
      end
      kept = k
    end
    // The passes after the finaliser run only if the type system found
    // nothing, and each only if those before it found nothing.
    var late_first: USize = USize.max_value()
    var others' = false
    for (_, _, m) in kept.values() do
      let p = _late_pass(m)
      if p == USize.max_value() then others' = true elseif p < late_first then late_first = p end
    end
    if late_first != USize.max_value() then
      let k = Array[(String, USize, String)]
      for e in kept.values() do
        let p = _late_pass(e._3)
        if (others' and (p == USize.max_value())) or ((not others') and (p == late_first)) then
          k.push(e)
        end
      end
      kept = k
    end
    // A stable sort by line.
    let sorted = Array[(String, USize, String)]
    for e in kept.values() do
      var i = sorted.size()
      while (i > 0) and (try sorted(i - 1)?._2 > e._2 else false end) do i = i - 1 end
      try sorted.insert(i, e)? end
    end
    sorted

  fun _late_pass(m: String): USize =>
    """
    shanks-check--late-pass: the pass after ponyc's finaliser that gives
    the error m, by its place in ponyc's order (c, reach, ir), or none.
    """
    for (p, n) in [ as (String, USize):
      ("cross-compiling", 0); ("output path for C shim object is too long", 0)
      ("use of undeclared identifier", 0)
      ("reached the maximum type instantiation depth", 1)
      ("shift amount greater than type width", 2)
      ("conflicting calls for FFI function", 2)
      ("conflicting declarations for FFI function", 2)
      ("as an FFI name: name is already in use by the internal ABI", 2)
    ].values() do
      if m.contains(p) then return n end
    end
    USize.max_value()

  fun _matches(m: String, ps: Array[String] val): Bool =>
    for p in ps.values() do if m.contains(p) then return true end end
    false

  fun _prefixed(m: String, ps: Array[String] val): Bool =>
    for p in ps.values() do if m.at(p) then return true end end
    false

  fun _expr_error(m: String): Bool =>
    """shanks-check--expr-error-p: one of ponyc's expr pass."""
    not (_matches(m, _early_errors()) or _matches(m, _refer_errors()))

  fun _refer_only_errors(): Array[String] val => Passes.refer_only()

  fun _refer_errors(): Array[String] val => Passes.refer()

  fun _early_errors(): Array[String] val => Passes.early()

  fun _verify_error(m: String): Bool =>
    """shanks-check--verify-error-p, after the quoted name it may start with."""
    for p in Passes.verify().values() do if m.at(p) then return true end end
    if m.at("'") then
      try
        let rest: String val = m.substring(m.find("'", 1)?)
        for p in Passes.verify().values() do if rest.at(p) then return true end end
      end
    end
    false

  fun ref _entity_begin(r: ERec) =>
    """shanks-check-entity-definition, up to its methods."""
    g("entity") = r.handle
    g("file") = SStr(r.file)
    g("package") = SStr(r.package)
    g("line") = SInt(r.line.i128())
    g("tparams") = _append(_resolve_tparams(r.handle, nilv()), g.get_or_else("tparams", nilv()))
    _ask("entity-form", recover val [as SExp: r.handle] end)
    if r.kind() == "type" then
      _resolve(r.part(6), false)
    else
      try
        for tp in V.elements(r.part(3))?.values() do
          let c = try (tp as SList)(1)? else nilv() end
          if not is_nil(c) then _ask("constraint-shape", recover val [as SExp: c] end) end
        end
      end
      try
        for p in V.elements(r.part(4))?.values() do
          _ask("provides", recover val [as SExp: _resolve(p, false)] end)
        end
      end
      try
        for f in V.elements(r.part(5))?.values() do
          let fl = f as SList
          let saved_line = g.get_or_else("line", nilv())
          try g("line") = SInt(ast.lines(fl)?.i128()) end
          _ask("name-ok", recover val [as SExp: fl(1)?] end)
          let ftype = _resolve(fl(2)?, false)
          let init = fl(3)?
          if not is_nil(init) then
            let inner: Map[String, SExp] = g.clone()
            g("this") = SList(recover val [as SExp: SSym("nom"); r.part(2); nilv(); SSym("ref"); nilv()] end, None, 0)
            let mh = _fresh("#m")
            let m = MRec
            m.kind = SSym("new")
            m.name = SSym("$field")
            meths(mh.name) = m
            g("method") = mh
            g("env") = nilv()
            g("state") = nilv()
            g("exits") = nilv()
            g("reported") = nilv()
            _ask("field-init", recover val [as SExp: init; ftype] end)
            g = inner
          end
          g("line") = saved_line
        end
      end
    end

  fun ref _entity_end(r: ERec) =>
    """shanks-check-entity-definition, after its methods."""
    if r.kind() != "type" then
      // Each method's specialisations, in order.
      let names = Array[String]
      for sh in r.specs.values() do
        try
          let n = _sym_name(_mrec(sh)?.name)
          if not names.contains(n, {(a: String, b: String): Bool => a == b }) then names.push(n) end
        end
      end
      for n in names.values() do
        let specs = Array[SExp]
        for sh in r.specs.values() do
          try if _sym_name(_mrec(sh)?.name) == n then specs.push(sh) end end
        end
        let saved_line = g.get_or_else("line", nilv())
        try
          let last = _mrec(specs(specs.size() - 1)?)?
          if not is_nil(last.line) then g("line") = last.line end
        end
        let problem' = _group_mismatch(r, n, specs)
        _ask("method-group-match", recover val [as SExp: problem'] end)
        let keys = Array[SExp]
        for sh in specs.values() do
          try
            let m = _mrec(sh)?
            keys.push(_guard_key(m.guard, m))
          end
        end
        // Those it gets from what it provides that its own don't replace.
        let inherited = Array[SExp]
        for sh in _inherited_specs(r, n).values() do
          try
            let m = _mrec(sh)?
            let k = _guard_key(m.guard, m)
            var dup = false
            for x in keys.values() do if V.equal(x, k) then dup = true end end
            for x in inherited.values() do if V.equal(x, k) then dup = true end end
            if not dup then inherited.push(k) end
          end
        end
        if (keys.size() + inherited.size()) > 1 then
          let ks = V.list(_vals(keys))
          let inh = V.list(_vals(inherited))
          _ask("method-group", recover val [as SExp: ks; inh] end)
        end
        g("line") = saved_line
      end
    end

  fun ref _inherited_specs(r: ERec, name: String): Array[SExp] =>
    """
    shanks-check--inherited-specialisations: those of the method NAME
    that r gets from what it provides, however indirectly, nearest first.
    """
    let seen = Array[String]
    seen.push(r.name())
    let queue = Array[ERec]
    queue.push(r)
    let out = Array[SExp]
    while queue.size() > 0 do
      try
        let e = queue.shift()?
        for p in V.elements(e.part(4))?.values() do
          try
            let pl = p as SList
            if head(pl) != "nom" then continue end
            let n = _sym_name(pl(1)?)
            if seen.contains(n, {(a: String, b: String): Bool => a == b }) then continue end
            let d = _erec(global(n)?)?
            seen.push(n)
            queue.push(d)
            for sh in d.specs.values() do
              if _sym_name(_mrec(sh)?.name) == name then out.push(sh) end
            end
          end
        end
      end
    end
    out

  fun ref _use_ok(uri: String, alias: String, guard: SExp, line: USize) =>
    """shanks-check--use-ok: what is wrong with a use command."""
    g("line") = SInt(1)
    let colon = try uri.find(":")? else -1 end
    let scheme = if colon >= 0 then uri.substring(0, colon + 1) else "package:" end
    let locator: String = if colon >= 0 then uri.substring(colon + 1) else uri end
    let aliased = match scheme
      | "package:" | "test:" => true
      | "lib:" | "path:" | "cincludedir:" | "cdefine:" => false
      else
        report("Use scheme " + scheme + " not found")
        return
      end
    let test = if scheme == "test:" then test_handler else None end
    let may_alias = match test | (let a: Bool, _, _) => a else aliased end
    if (alias != "") and not may_alias then
      report("Use scheme " + scheme + " may not have an alias")
    elseif (not is_nil(guard)) and (match test | (_, let gd: Bool, _) => not gd else false end) then
      report("Use scheme " + scheme + " may not have a guard")
    elseif match test | (_, _, let r: Bool) => not r else false end then
      report("Use scheme " + scheme + " failed for " + locator)
    elseif (scheme == "cincludedir:") and (locator == "") then
      report("cincludedir: requires a path")
    elseif scheme == "cdefine:" then
      let name: String = try locator.substring(0, locator.find("=")?) else locator end
      if name == "" then
        report("cdefine: requires a macro name")
      elseif not _c_identifier(name) then
        report("cdefine: macro name (the text before '=') must be a C identifier")
      end
    end

  fun _c_identifier(s: String): Bool =>
    var first = true
    for c in s.values() do
      let alpha = ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or (c == '_')
      if not (alpha or ((not first) and (c >= '0') and (c <= '9'))) then return false end
      first = false
    end
    s.size() > 0

  fun ref _packages_load(mo: MoRec) =>
    """
    Each package used must load: a directory of Pony source files, and C
    ones only where C FFI is allowed (ponyc's package loading).
    """
    let fs = match files | let f: HostFiles => f else return end
    for (uri, _, _, line) in mo.uses.values() do
      let name: String = if uri.at("package:") then uri.substring(8) else uri end
      if name.contains(":") then continue end
      match fs.package_dir(name, mo.file)
      | let dir: String =>
        let problem' =
          if not fs.has_files(dir, ".pony") then
            "no Pony source files in module '" + dir + "'"
          elseif safe and (name != "builtin") and fs.has_files(dir, ".c") then
            "this module isn't allowed to do C FFI, so its C source files can't be compiled as shims"
          else "" end
        g("line") = SInt(line.i128())
        if problem' != "" then
          report(problem')
          report("can't load module '" + name + "'")
        else
          _c_shim_problems(fs, dir)
        end
      end
    end

  fun ref _c_shim_problems(fs: HostFiles, dir: String) =>
    """
    shanks-check--c-shim-problems: what ponyc's C shim pass would say of
    the C source files in dir: a cross build with no sysroot to find, an
    object path too long, a name a file doesn't declare.
    """
    let cs = fs.files_with(dir, ".c")
    if cs.size() == 0 then return end
    if (triple != "") and not (fs.is_dir("/usr/" + triple) or fs.is_dir("/usr/local/" + triple)) then
      report("cross-compiling for " + triple + " requires --sysroot=<path>")
      return
    end
    var index: USize = 0
    for c in cs.values() do
      let slash = try c.rfind("/")? + 1 else 0 end
      let base: String = c.substring(slash, c.size().isize() - 2)
      let obj = (if output_dir != "" then output_dir else "." end) + "/main-" + base
        + ".shim." + index.string() + ".o"
      index = index + 1
      if obj.size() >= 4096 then
        report("output path for C shim object is too long")
      else
        match CUndeclared(fs.read(c))
        | (let l: USize, let n: String) =>
          let saved_file = g.get_or_else("file", nilv())
          let saved_line = g.get_or_else("line", nilv())
          g("file") = SStr(c)
          g("line") = SInt(l.i128())
          report("use of undeclared identifier '" + n + "'")
          g("file") = saved_file
          g("line") = saved_line
        end
      end
    end

  fun ref _receiver_cap(m: MRec, r: ERec): SExp =>
    """shanks-check-receiver-cap: as written, else fun box, be ref, new by kind."""
    if not is_nil(m.cap) then return m.cap end
    match _sym_name(m.kind)
    | "fun" => SSym("box")
    | "be" => SSym("ref")
    else
      match r.kind()
      | "actor" => SSym("tag")
      | "primitive" => SSym("val")
      else SSym("ref")
      end
    end

  fun ref _check_method(r: ERec, mh: SExp, m: MRec) ? =>
    if debug_reports then
      let msg: String val = "checking " + r.name() + "." + _sym_name(m.name) + "\n"
      @write(I32(2), msg.cpointer(), msg.size())
    end
    """shanks-check-method: the method's scope, then ⊢ᴹ."""
    let saved: Map[String, SExp] = g.clone()
    failed.push(false)
    g("entity") = r.handle
    g("method") = mh
    g("tparams") = _append(_resolve_tparams(r.handle, mh), g.get_or_else("tparams", nilv()))
    if not is_nil(m.guard) then
      try
        match book.ask("guard-refinements", recover val [as SExp: m.guard] end)?
        | let o: Array[SExp] val => g("tparams") = _append(o(0)?, g.get_or_else("tparams", nilv()))
        end
      end
    end
    if not is_nil(m.line) then g("line") = m.line end
    let kind = _sym_name(m.kind)
    let cap = _receiver_cap(m, r)
    let refs = recover trn Array[SExp] end
    try
      for tp in V.elements(r.part(3))?.values() do
        let n = _first(tp)
        let start = try _out1("param-start", recover val [as SExp: n] end)? else nilv() end
        refs.push(SList(recover val [as SExp: SSym("param"); n; start; SSym("nil")] end, None, 0))
      end
    end
    let this_cap: SExp = if r.kind() == "primitive" then SSym("val")
      elseif kind == "fun" then cap else SSym("ref") end
    let rs = V.list(consume refs)
    let ename = r.part(2)
    g("this") = SList(recover val [as SExp: SSym("nom"); ename; rs; this_cap; SSym("nil")] end, None, 0)
    for k in ["env"; "state"; "can-error"; "error-states"; "exits"; "reported"
      "loop-env"; "try-env"; "loop"; "outer-env"].values()
    do
      g(k) = nilv()
    end
    g("recover") = SInt(0)
    g("this-cap") = if kind == "fun" then cap else SSym("ref") end
    g("this-context") = if is_nil(m.bare) then nilv() else SSym("bare") end
    g("outer-method") = mh
    g("result") =
      if (kind == "fun") and not is_nil(m.ret) then
        try _out1("this-viewed", recover val [as SExp: _resolve(m.ret, false); cap] end)?
        else _unknown() end
      else nilv() end
    g("unset") =
      if kind == "new" then
        let out = recover trn Array[SExp] end
        try
          for f in V.elements(r.part(5))?.values() do
            let fl = f as SList
            if is_nil(fl(3)?) then out.push(fl(1)?) end
          end
        end
        V.list(consume out)
      else nilv() end
    let ek = r.part(1)
    _ask("method-form", recover val [as SExp: mh; ek] end)
    if intrinsic then g = saved; try failed.pop()? end; error end
    _ask("special-method", recover val [as SExp: mh; ek; r.part(3)] end)
    if intrinsic then g = saved; try failed.pop()? end; error end
    try
      for tp in V.elements(m.tparams)?.values() do
        let c = try (tp as SList)(1)? else nilv() end
        if not is_nil(c) then _ask("constraint-shape", recover val [as SExp: c] end) end
      end
    end
    let ekn = r.kind()
    let a1 = m.params
    let a2 = m.body
    let a3 = m.kind
    let a4 = g.get_or_else("result", nilv())
    let a5 = m.partial
    let a6 = bool((ekn == "trait") or (ekn == "interface"))
    let a7 = bool(ekn == "actor")
    _ask("method", recover val [as SExp: a1; a2; a3; a4; a5; a6; a7] end)
    try failed.pop()? end
    g = saved

  fun ref _group_mismatch(r: ERec, name: String, specs: Array[SExp]): SExp =>
    """
    shanks-check--group-mismatch: ponyc's first complaint about the
    specialisations of a method against its default, or nil.
    """
    var default: (MRec | None) = None
    for mh in r.methods.values() do
      try
        let m = _mrec(mh)?
        if (_sym_name(m.name) == name) and is_nil(m.guard) then default = m; break end
      end
    end
    match default
    | None =>
      let k = r.kind()
      if (k == "trait") or (k == "interface") or (specs.size() > 1) then return nilv() end
      // One may come from a trait or interface it provides.
      try
        for p in V.elements(r.part(4))?.values() do
          let t = _resolve(p, true)
          if head(t) == "nom" then
            let pe = find_entity((t as SList)(1)?)
            if not is_nil(pe) then
              for mh in _erec(pe)?.methods.values() do
                if _sym_name(_mrec(mh)?.name) == name then return nilv() end
              end
            end
          end
        end
      end
      SStr("'" + name + "' has an iftype specialization but no default method (without a guard)")
    | let d: MRec =>
      for sh in specs.values() do
        try
          let s' = _mrec(sh)?
          let msg =
            if is_nil(d.partial) and not is_nil(s'.partial) then
              "specialization is partial but the default is not"
            elseif _has_symbol(d.annotations, "noalloc") and not _has_symbol(s'.annotations, "noalloc") then
              "specialization is not 'noalloc' but the default is"
            elseif not V.equal(_method_cap(d), _method_cap(s')) then
              "specialization receiver capability does not match the default"
            elseif not V.equal(d.kind, s'.kind) then
              "specialization method kind does not match the default"
            elseif _len(d.tparams) != _len(s'.tparams) then
              "specialization has a different number of type parameters than the default"
            elseif _seconds_differ(d.tparams, s'.tparams) then
              "specialization type parameter constraint does not match the default"
            elseif _len(d.params) != _len(s'.params) then
              "specialization has a different number of parameters than the default"
            // As written: the guard narrows the type's parameters alike.
            elseif _seconds_differ(d.params, s'.params) then
              "specialization parameter type does not match the default"
            elseif _ret_not_sub(d.ret, s'.ret) then
              "specialization return type is not a subtype of the default return type"
            else "" end
          if msg.size() > 0 then return SStr(msg) end
        end
      end
      nilv()
    end

  fun _seconds_differ(a: SExp, b: SExp): Bool =>
    """Whether any pair of a's and b's elements differ in their second part."""
    try
      let xs = V.elements(a)?
      let ys = V.elements(b)?
      var i: USize = 0
      while (i < xs.size()) and (i < ys.size()) do
        let x = try (xs(i)? as SList)(1)? else nilv() end
        let y = try (ys(i)? as SList)(1)? else nilv() end
        if not V.equal(x, y) then return true end
        i = i + 1
      end
    end
    false

  fun ref _ret_not_sub(dr: SExp, sr: SExp): Bool =>
    if is_nil(dr) or is_nil(sr) or V.equal(dr, sr) then return false end
    let dt = _resolve(dr, true)
    let st = _resolve(sr, true)
    if _mentions_unknown(dt) or _mentions_unknown(st) then return false end
    not (try _subtype(st, dt)? else true end)

  fun _mentions_unknown(t: SExp): Bool =>
    match t
    | let l: SList =>
      if head(l) == "unknown" then return true end
      for x in l.items.values() do if _mentions_unknown(x) then return true end end
      false
    else false
    end

  fun _method_cap(m: MRec): SExp =>
    """shanks-check--method-cap: as written, else box for a fun."""
    if not is_nil(m.cap) then m.cap
    elseif _sym_name(m.kind) == "fun" then SSym("box")
    else SSym("nil") end

  fun _len(x: SExp): USize => try V.elements(x)?.size() else 0 end

  fun _has_symbol(x: SExp, n: String): Bool =>
    try
      for a in V.elements(x)?.values() do if _sym_name(a) == n then return true end end
    end
    false

  fun ref _guard_key(guard: SExp, m: MRec): SExp =>
    """
    shanks-check--guard-key: the guard with each subject's capabilities
    written in and the method's own type parameters by position.
    """
    let tps = Array[String]
    try for tp in V.elements(m.tparams)?.values() do tps.push(_sym_name(_first(tp))) end end
    _guard_walk(guard, tps)

  fun ref _guard_walk(x: SExp, tps: Array[String]): SExp =>
    match x
    | let l: SList if head(x) == "sub" =>
      let k = _key(try l(1)? else nilv() end, tps)
      let sup = try l(2)? else SSym("nil") end
      V.list(recover val [as SExp: SSym("sub"); k; sup] end)
    | let l: SList if l.items.size() > 0 =>
      let out = recover trn Array[SExp] end
      out.push(try l(0)? else SSym("nil") end)
      try for y in V.elements(_rest(l))?.values() do out.push(_guard_walk(y, tps)) end end
      V.list(consume out)
    else x
    end

  fun ref _key(t: SExp, tps: Array[String]): SExp =>
    match t
    | let l: SList if (head(t) == "nom") and (l.items.size() == 3) =>
      let n = try l(1)? else nilv() end
      var idx: (USize | None) = None
      var i: USize = 0
      for tp in tps.values() do
        if tp == _sym_name(n) then idx = i; break end
        i = i + 1
      end
      let name: SExp = match idx
        | let k: USize => V.list(recover val [as SExp: SSym("tparam"); SInt(k.i128())] end)
        else n
        end
      let args = recover trn Array[SExp] end
      try for a in V.elements(l(2)?)?.values() do args.push(_key(a, tps)) end end
      let cap: SExp = match _info(l, "cap") | let c: SExp => c else SSym("nil") end
      let as' = V.list(consume args)
      V.list(recover val [as SExp: SSym("nom"); name; as'; cap] end)
    | let l: SList if l.items.size() > 0 =>
      let out = recover trn Array[SExp] end
      out.push(try l(0)? else SSym("nil") end)
      try for y in V.elements(_rest(l))?.values() do out.push(_key(y, tps)) end end
      V.list(consume out)
    else t
    end
