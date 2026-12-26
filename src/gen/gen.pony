use "collections"
use "files"
use "../syntax"
use "../sema"
use "../ir"

class TypeInfo
  """A concrete type the program uses, with its object layout."""
  let ty: TNominal
  let key: String
  let id: USize
  let fields: Array[(Field, Type)] = Array[(Field, Type)]
  let offsets: Array[USize] = Array[USize]   // byte offset of each field
  var size: USize = 8
  var box_off: USize = 8                     // where a boxed word lives
  var layout: String = "{}"                  // its members, for embedding
  let vtable: Map[USize, String] = Map[USize, String]

  new create(ty': TNominal, key': String, id': USize) =>
    ty = ty'
    key = key'
    id = id'

  fun ref ent(): Entity => ty.ent
  fun is_actor(): Bool => ty.ent.kind == Tk.k_actor()
  fun is_primitive(): Bool => ty.ent.kind == Tk.k_primitive()
  fun is_struct(): Bool => ty.ent.kind == Tk.k_struct()

  fun desc(): String => key + ".$desc"
  fun inst(): String => key + ".$inst"

class TupleBox
  """
  A tuple type whose values are boxed, to go into a union or another
  abstract type.  The box is a descriptor, then each element in a
  16-byte slot (at 16, 32, ...), so where an element is doesn't depend
  on the others; elements that are tuples are themselves boxed.
  """
  let ty: TTuple
  let key: String
  let id: USize

  new create(ty': TTuple, key': String, id': USize) =>
    ty = ty'
    key = key'
    id = id'

  fun desc(): String => "$tuple" + key + ".$desc"
  fun size(): USize => 16 + (16 * ty.elems.size())

primitive TupleSlot
  """Where element i of a boxed tuple is."""
  fun apply(i: USize): USize => 16 + (16 * i)

class Gen
  """
  Lowers a whole program to hoof IR (doc/ir.md).  Methods are lowered as
  they are found to be reachable, starting from Main.create and
  Env._create, once for each set of type arguments they are used with.
  """
  let prog: Program
  let m: IrModule = IrModule
  let types: Map[String, TypeInfo] = Map[String, TypeInfo]
  let type_order: Array[TypeInfo] = Array[TypeInfo]
  let _queue: Array[(Inst, String, U8)] = Array[(Inst, String, U8)]
  let _done: Set[String] = Set[String]
  let selectors: Map[String, USize] = Map[String, USize]
  let dyn_selectors: Set[String] = Set[String]
  // A generic method's selectors name its type arguments: f[U8,U16]/0.
  let dyn_targs: Map[String, Array[Type]] = Map[String, Array[Type]]
  let type_tests: Map[String, Type] = Map[String, Type]
  // Abstract types whose values may be boxed tuples, and the walks over
  // a box's elements written for each (holder_walk).
  let walk_holders: Map[String, Type] = Map[String, Type]
  // Tuple members of a holder taken to hold a box (a run-time check said
  // so) while its walk is written.
  var _assume: SetIs[Type] = SetIs[Type]
  let dyn_holders: Map[String, Type] = Map[String, Type]
  let box_walks: Map[String, (TupleBox, Type)] =
    Map[String, (TupleBox, Type)]
  let tuple_boxes: Map[String, TupleBox] = Map[String, TupleBox]
  let tuple_order: Array[TupleBox] = Array[TupleBox]
  // Readers of a boxed tuple as a tuple type whose elements may be kept
  // differently from the box's (an abstract element where the box holds
  // a number), by the box's descriptor; written once every box is known.
  let unbox_convs: Map[String, (TTuple, Inst)] = Map[String, (TTuple, Inst)]
  // C headers for \c_api\ exports, by file name.
  let exported_headers: Map[String, String] = Map[String, String]
  // C files the program needs compiled with it (by-value FFI wrappers).
  let c_sources: Map[String, String] = Map[String, String]
  let tuple_ignore: Map[String, Array[Bool]] = Map[String, Array[Bool]]
  let tuple_tests: Map[String, (TTuple, Array[Bool])] =
    Map[String, (TTuple, Array[Bool])]
  let _strings: Map[String, String] = Map[String, String]
  var _next_global: USize = 0
  let behaviours: Map[String, Array[(Method, String, Array[Type])]] =
    Map[String, Array[(Method, String, Array[Type])]]
  let partial_fns: Set[String] = Set[String]
  var optimise: Bool = true
  var verify_passes: Bool = false
  var defer_passes: Bool = false
  // The C library is linked too, so hoof's runtime defines only the
  // runtime interface (pony*, hoof_*): every other external function
  // is the C library's.
  var _state: String = ""
  let _defined: Set[String] = Set[String]   // runtime functions defined here

  new create(prog': Program) =>
    prog = prog'

  fun ref err(n: Node, msg: String) => prog.err(n, msg)

  // ---- Names ----

  fun ref key(t: Type): String =>
    """A type's name in the output, without capabilities."""
    match t
    | let a: TArrow => return key(a.right)
    | let al: TAlias => return al.key()
    end
    match Types.lit(t)
    | let n: TNominal =>
      // builtin's and the main package's types by name alone, unless
      // the main package has a private type of a builtin one's name.
      let bare = n.ent.pkg.is_builtin or ((try prog.main as Package
        is n.ent.pkg else false end) and not (n.ent.name.at("_")
        and (try (prog.builtin as Package).types.contains(n.ent.name)
          else false end)))
      var s: String = if bare then n.ent.name
        else n.ent.pkg.name + "." + n.ent.name end
      if n.ent.anon_id > 0 then s = s + "$" + n.ent.anon_id.string() end
      if n.args.size() > 0 then
        // Type arguments with their capabilities, as ponyc reifies:
        // G[String iso] and G[String iso!] are two types.
        var as': String = ""
        var first = true
        for a in n.args.values() do
          if not first then as' = as' + "," end
          first = false
          as' = as' + _arg_key(a)
        end
        s = s + "[" + as' + "]"
      end
      s
    | let u: TUnion => "(" + _keys(u.types, "|", true) + ")"
    | let i: TIsect => "(" + _keys(i.types, "&", true) + ")"
    | let tu: TTuple => "(" + _keys(tu.elems, ",") + ")"
    | let l: TLit => if l.is_float then "F64" else "I64" end
    else "?"
    end

  fun ref _arg_key(t: Type): String =>
    match t | let al: TAlias => return al.key() end
    match Types.lit(t)
    | let n: TNominal =>
      let sc = Cap.seen(n.cap, n.eph)
      let c = Cap.name(sc)
      key(n) + (if (c == "") or (sc == n.ent.defcap) then "" else " " + c end)
    | let u: TUnion =>
      let ks = Array[String]
      for mt in u.types.values() do ks.push(_arg_key(mt)) end
      "(" + "|".join(Sort[Array[String], String](ks).values()) + ")"
    | let tu: TTuple =>
      let ks = Array[String]
      for mt in tu.elems.values() do ks.push(_arg_key(mt)) end
      "(" + ",".join(ks.values()) + ")"
    else key(t)
    end

  fun ref _keys(ts: Array[Type], sep: String, sorted: Bool = false): String =>
    """Members' keys; a union's or intersection's in order, as a set."""
    let ks = Array[String]
    for t in ts.values() do ks.push(key(t)) end
    let ordered = if sorted then Sort[Array[String], String](ks) else ks end
    var s: String = ""
    var first = true
    for k in ordered.values() do
      if not first then s = s + sep end
      first = false
      s = s + k
    end
    s

  fun ref fn_name(self_ty: TNominal, meth: Method, margs: Array[Type],
    suffix: String = ""): String
  =>
    var s: String = key(self_ty) + "." + meth.name
    if meth.spec_index > 0 then s = s + ".s" + meth.spec_index.string() end
    if margs.size() > 0 then
      let ks = Array[String]
      for a in margs.values() do ks.push(_arg_key(a)) end
      s = s + "[" + ",".join(ks.values()) + "]"
    end
    s + suffix

  fun ref global_name(prefix: String): String =>
    _next_global = _next_global + 1
    prefix + "." + _next_global.string()

  // ---- Representations ----

  fun ref repr(t: Type): String =>
    """The IR type of values of a Pony type."""
    match t
    | let a: TArrow => return repr(a.right)
    end
    match Types.lit(t)
    | let n: TNominal =>
      if n.ent.is_machine_word() then MachineWords.ir(n.ent.name) else "ptr" end
    | let tu: TTuple =>
      var s: String = "{"
      var first = true
      for e in tu.elems.values() do
        if not first then s = s + ", " end
        first = false
        s = s + repr(e)
      end
      s + "}"
    | let l: TLit => if l.is_float then "f64" else "i64" end
    | let u: TUnion =>
      // A union of one machine word with itself is that word.
      try
        let first = repr(u.types(0)?)
        var all_same = (first != "ptr") and not first.at("{")
        let fe = match Types.lit(u.types(0)?) | let n: TNominal => n.ent else None end
        for mt in u.types.values() do
          // The same word type: I32 and U32 together are boxed, so that
          // which one a value is can be told.
          match (Types.lit(mt), fe)
          | (let n: TNominal, let e: Entity) if n.ent is e => None
          else all_same = false
          end
        end
        if all_same then return first end
      end
      "ptr"
    else "ptr"
    end

  fun ref is_word(t: Type): Bool =>
    let r = repr(t)
    (r != "ptr") and not r.at("{")

  fun ref is_pointer_type(t: Type): Bool =>
    match Types.lit(t)
    | let n: TNominal => n.ent.pkg.is_builtin and (n.ent.name == "Pointer")
    else false
    end

  // ---- Types ----

  fun ref need_type(t: TNominal): TypeInfo =>
    let k = key(t)
    try return types(k)? end
    let info = TypeInfo(TNominal(t.ent, t.args, t.ent.defcap), k,
      type_order.size() + 1)
    types(k) = info
    type_order.push(info)
    for f in t.ent.fields.values() do
      let ft = try
          Subst(prog.resolve(f.node(1)?, Scope(t.ent.modl, t.ent, None)),
            t.ent.typeparams, t.args)
        else TError end
      info.fields.push((f, ft))
    end
    // Layout: descriptor, the runtime's part of an actor, then fields.
    let members = Array[String]
    if not info.is_struct() then members.push("ptr") end
    if info.is_actor() then members.push("[312 x i8]") end
    if t.ent.is_machine_word() then members.push(MachineWords.ir(t.ent.name)) end
    let first_field = members.size()
    for (f, ft) in info.fields.values() do
      // An embedded object is laid out in place.
      match (f.kind, Types.lit(ft))
      | (Tk.fembed(), let en: TNominal) => members.push(need_type(en).layout)
      else members.push(repr(ft))
      end
    end
    (let offs, let size) = Layout.struct_layout(members)
    // As an embedded field: that many bytes, aligned as its members.
    var al: USize = 1
    for mm in members.values() do al = al.max(Layout.align(mm)) end
    info.layout = "[" + (size / al).string() + " x i" + (al * 8).string() + "]"
    var i = first_field
    while i < offs.size() do
      try info.offsets.push(offs(i)?) end
      i = i + 1
    end
    if t.ent.is_machine_word() then try info.box_off = offs(1)? end end
    info.size = if info.is_primitive() and not t.ent.is_machine_word() then 8
      else size end
    info

  fun ref field_offset(info: TypeInfo, f: Field): USize =>
    try info.offsets(f.index)? else 0 end

  fun ref field_named(info: TypeInfo, name: String): USize =>
    match info.ent().field(name)
    | let f: Field => field_offset(info, f)
    else 0
    end

  fun ref selector(name: String): USize =>
    try return selectors(name)? end
    let i = selectors.size()
    selectors(name) = i
    i

  // ---- Functions to lower ----

  fun ref need_method(self_ty: TNominal, meth: Method, margs: Array[Type])
    : String
  =>
    let name = fn_name(self_ty, meth, margs)
    if not _done.contains(name) then
      _done.set(name)
      if meth.partial() then partial_fns.set(name) end
      _queue.push((Inst(self_ty, meth, margs), name, 0))
      need_type(self_ty)
    end
    name

  fun ref need_send(self_ty: TNominal, meth: Method, margs: Array[Type])
    : String
  =>
    """The function that sends a behaviour (or actor constructor) message."""
    need_method(self_ty, meth, margs)
    let name = fn_name(self_ty, meth, margs, ".send")
    if not _done.contains(name) then
      _done.set(name)
      _queue.push((Inst(self_ty, meth, margs), name, 1))
    end
    name

  fun ref need_dyn(info: TypeInfo, meth: Method,
    targs: Array[Type] = Array[Type], sig: String = ""): String
  =>
    """
    A vtable entry: everything boxed, but for the machine words the
    slot's signature names (DynSig).
    """
    let name = fn_name(info.ty, meth, targs, ".dyn" + sig)
    if not _done.contains(name) then
      _done.set(name)
      if meth.partial() then partial_fns.set(name) end
      _queue.push((Inst(info.ty, meth, targs), name, 2))
      if meth.kind == Tk.k_be() then need_send(info.ty, meth, targs)
      else need_method(info.ty, meth, targs) end
    end
    name

  fun ref rt_state(): String =>
    """The block hoof's runtime keeps its state in (zeroed, writable)."""
    if _state == "" then
      _state = "hoof.rt.state"
      let g = Global(_state)
      g.constant = false
      var z = String(4096)
      var k: USize = 0
      while k < 4096 do z.push(0); k = k + 1 end
      g.add("bytes", z.clone())
      m.globals.push(g)
    end
    _state

  fun ref rt(name: String): String =>
    """Declare a runtime function and give its name."""
    (let ps, let r) = match name
      | "pony_ctx" => (Array[String], "ptr")
      | "pony_alloc" => (["ptr"; "i64"], "ptr")
      | "pony_alloc_final" => (["ptr"; "i64"], "ptr")
      | "pony_realloc" => (["ptr"; "ptr"; "i64"; "i64"], "ptr")
      | "pony_create" => (["ptr"; "ptr"; "i1"], "ptr")
      | "pony_alloc_msg" => (["i32"; "i32"], "ptr")
      | "pony_sendv" => (["ptr"; "ptr"; "ptr"; "ptr"; "i1"], "")
      | "pony_sendv_single" => (["ptr"; "ptr"; "ptr"; "ptr"; "i1"], "")
      | "pony_gc_send" => (["ptr"; "ptr"], "")
      | "pony_gc_recv" => (["ptr"], "")
      | "pony_send_done" => (["ptr"], "")
      | "pony_recv_done" => (["ptr"], "")
      | "pony_trace" => (["ptr"; "ptr"], "")
      | "pony_traceknown" => (["ptr"; "ptr"; "ptr"; "i32"], "")
      | "pony_traceunknown" => (["ptr"; "ptr"; "i32"], "")
      | "ponyint_trace_tuple" => (["ptr"; "ptr"; "ptr"], "")
      | "ponyint_gc_poll" => (["ptr"; "ptr"], "ptr")
      | "ponyint_gc_finish" => (["ptr"], "i1")
      | "hoof_unfinal" => (["ptr"], "")
      | "pony_init" => (["i32"; "ptr"], "i32")
      | "pony_start" => (["i1"; "ptr"; "ptr"], "i1")
      | "ponyint_become" => (["ptr"; "ptr"], "")
      | "pony_get_exitcode" => (Array[String], "i32")
      | "puts" => (["ptr"], "i32")
      | "hoof_worker_main" => (["ptr"], "ptr")
      | "hoof_signal_handler" => (["i32"], "")
      | "hoof_io_lock" | "hoof_io_unlock" | "hoof_finalise_rest" => (Array[String], "")
      else (Array[String], "")
      end
    if not _defined.contains(name) then m.add_extern(Extern(name, ps, r)) end
    name

  fun ref string_const(s: String): String =>
    """A String object for a literal, as a constant global."""
    try return _strings(s)? end
    match prog.builtin_entity("String")
    | let e: Entity => need_type(TNominal(e, Array[Type], Cap.cval()))
    end
    let bytes = global_name("bytes")
    let obj = global_name("str")
    m.globals.push(Global(bytes).add("bytes", s + "\x00").in_section(2))
    m.globals.push(Global(obj).in_section(2).add("ptr", "@String.$desc")
      .add("i64", s.size().string()).add("i64", (s.size() + 1).string())
      .add("ptr", "@" + bytes))
    _strings(s) = obj
    obj

  fun ref cstring_const(s: String): String =>
    let bytes = global_name("cstr")
    m.globals.push(Global(bytes).add("bytes", s + "\x00").in_section(2))
    bytes

  // ---- Boxed tuples ----

  fun ref need_tuple_box(tt: TTuple): TupleBox =>
    let k = key(tt)
    try return tuple_boxes(k)? end
    let tb = TupleBox(tt, k, 1_000_000 + tuple_order.size())
    tuple_boxes(k) = tb
    tuple_order.push(tb)
    for e in tt.elems.values() do
      match Types.lit(e) | let et: TTuple => need_tuple_box(et) end
    end
    tb

  fun ref _exports() =>
    """
    The functions of types marked \c_api\ (or aliases so marked), for C
    to call as PREFIX_Type_method, and the header that declares them,
    PREFIX_export.h, one for each package.  Public, total `fun`s without
    type parameters, bare methods or tuples are exported; a primitive's
    take no receiver.
    """
    for e in prog.entities.values() do
      if not e.node.has_annotation("c_api") then continue end
      prog.provides(e)   // an alias's type
      let st = match e.alias_of
        | let a: Type =>
          match Types.lit(a) | let n: TNominal => n else continue end
        else
          if e.typeparams.size() > 0 then continue end
          TNominal(e, Array[Type], e.defcap)
        end
      let pkg = e.pkg
      let is_main = match prog.main | let mp: Package => mp is pkg else false end
      let hname: String = if is_main then Path.base(pkg.path)
        elseif pkg.export_name != "" then pkg.export_name else pkg.name end
      let prefix: String = (if is_main then "" else hname + "_" end) + e.name + "_"
      var h: String ref = try exported_headers(hname + "_export.h")?.clone()
        else
          let s = String
          s.append("/* Generated by hoof: what " + hname + " exports to C. */\n")
          s.append("#include <stdint.h>\n#include <stdbool.h>\n\n")
          s
        end
      let seen = Set[String]
      let prim = st.ent.kind == Tk.k_primitive()
      for m0 in Lookup.all_methods(prog, st.ent).values() do
        let mname = m0.name
        if seen.contains(mname) then continue end
        if (m0.kind != Tk.k_fun()) or mname.at("_") then continue end
        let mt = Lookup.select(prog, m0, st, Array[Type])
        if mt.partial() or mt.is_bare() or (mt.typeparams.size() > 0)
          or not mt.has_body()
        then continue end
        try
          let pts = Subtype.sig_params(prog, mt, st)?
          let res_t = Subtype.sig_result(prog, mt, st)?
          var tuple = false
          for p in pts.values() do
            match Types.lit(p) | let _: TTuple => tuple = true end
          end
          match res_t | let r: Type => match Types.lit(r) | let _: TTuple => tuple = true end end
          if tuple then continue end
          seen.set(mname)
          let target = need_method(st, mt, Array[Type])
          let none_result = match res_t
            | let r: Type => match Types.lit(r)
              | let n: TNominal => (n.ent.name == "None") and n.ent.pkg.is_builtin
              else false end
            else true end
          let cparams = Array[String]
          if not prim then cparams.push("ptr") end
          for p in pts.values() do cparams.push(repr(p)) end
          let rrepr = match res_t | let r: Type => repr(r) else "ptr" end
          let f = Func(prefix + mname, cparams, if none_result then "" else rrepr end)
          f.export = true
          let fb = Builder(f)
          let args = Array[Operand]
          var k: USize = 0
          if prim then
            args.push(fb.sym(need_type(st).inst()))
          else
            args.push(f.param(0))
            k = 1
          end
          while k < cparams.size() do args.push(f.param(k)); k = k + 1 end
          let r = fb.call(rrepr, target, args)
          if none_result then fb.ret() else fb.ret(r) end
          m.funcs.push(f)
          // Its declaration.
          let pnames = Array[String]
          for p in mt.params()?.children.values() do
            if p.id == Tk.param() then
              let pn = p(0)?.text.clone()
              pn.replace("'", "_")
              pnames.push(consume pn)
            end
          end
          h.append(if none_result then "void" else _ctype(res_t) end)
          h.append(" " + prefix + mname + "(")
          var first = true
          if not prim then h.append("void* self"); first = false end
          var j: USize = 0
          for p in pts.values() do
            if not first then h.append(", ") end
            first = false
            h.append(_ctype(p) + " " + try pnames(j)? else "a" + j.string() end)
            j = j + 1
          end
          if first then h.append("void") end
          h.append(");\n")
        end
      end
      exported_headers(hname + "_export.h") = h.clone()
    end

  fun ref byval_wrapper(name: String, params: Array[Type], byval: Array[Bool],
    result: Type, byval_result: Bool, none_result: Bool): String
  =>
    """
    A C function that calls `name`, which takes or returns structs by
    value, with the structs by reference: hoof_byval_NAME([out,] ...).
    The C compiler does the platform's calling convention for structs.
    """
    let w: String = "hoofc_byval_" + name
    if c_sources.contains(w) then return w end
    let s = String
    s.append("#include <stdint.h>\n#include <stdbool.h>\n\n")
    let defined = Set[String]
    let ret_c: String = if none_result then "void" else _bv_ctype(result, byval_result, s, defined) end
    let pts = Array[String]
    var i: USize = 0
    for p in params.values() do
      pts.push(_bv_ctype(p, try byval(i)? else false end, s, defined))
      i = i + 1
    end
    // The real function, then the wrapper.
    s.append(ret_c + " " + name + "(")
    i = 0
    for p in pts.values() do
      if i > 0 then s.append(", ") end
      s.append(p)
      i = i + 1
    end
    if pts.size() == 0 then s.append("void") end
    s.append(");\n")
    s.append((if byval_result then "void" else ret_c end) + " " + w + "(")
    var first = true
    if byval_result then s.append("void* out"); first = false end
    i = 0
    for p in pts.values() do
      if not first then s.append(", ") end
      first = false
      let bv = try byval(i)? else false end
      s.append((if bv then "void*" else p end) + " a" + i.string())
      i = i + 1
    end
    if first then s.append("void") end
    s.append(") {\n  ")
    if byval_result then s.append("*(" + ret_c + "*)out = ")
    elseif not none_result then s.append("return ") end
    s.append(name + "(")
    i = 0
    for p in pts.values() do
      if i > 0 then s.append(", ") end
      let bv = try byval(i)? else false end
      s.append(if bv then "*(" + p + "*)a" + i.string() else "a" + i.string() end)
      i = i + 1
    end
    s.append(");\n}\n")
    c_sources(w) = s.clone()
    w

  fun ref _bv_ctype(t: Type, bv: Bool, s: String ref, defined: Set[String] ref)
    : String
  =>
    """A C type; a struct by value is defined in s the first time."""
    if not bv then return _ctype(t) end
    match Types.lit(t)
    | let st: TNominal =>
      let info = need_type(st)
      let sn: String = "hoof_s" + info.id.string()
      if not defined.contains(sn) then
        defined.set(sn)
        s.append("struct " + sn + " {")
        for (f, ft) in info.fields.values() do
          s.append(" " + _ctype(ft) + " f" + f.index.string() + ";")
        end
        s.append(" };\n")
      end
      "struct " + sn
    else "void*"
    end

  fun _ctype(t: (Type | None)): String =>
    match t
    | let t': Type =>
      match Types.lit(t')
      | let n: TNominal if n.ent.pkg.is_builtin =>
        match n.ent.name
        | "I8" => "int8_t" | "I16" => "int16_t" | "I32" => "int32_t"
        | "I64" => "int64_t" | "I128" => "__int128_t"
        | "U8" => "uint8_t" | "U16" => "uint16_t" | "U32" => "uint32_t"
        | "U64" => "uint64_t" | "U128" => "__uint128_t"
        | "ILong" => "long" | "ULong" => "unsigned long"
        | "ISize" => "intptr_t" | "USize" => "uintptr_t"
        | "F32" => "float" | "F64" => "double" | "Bool" => "bool"
        else "void*"
        end
      else "void*"
      end
    else "void"
    end

  fun ref need_unbox_conv(tt: TTuple, at: Inst): String =>
    let k: String = "$unbox" + key(tt)
    if not unbox_convs.contains(k) then unbox_convs(k) = (tt, at) end
    k

  fun ref _unbox_conv_fn(name: String, tt: TTuple, at: Inst) =>
    let fg = FnGen(this, at, name)
    let f = Func(name, ["ptr"], repr(tt))
    fg.b = Builder(f)
    let bb = fg.b
    let p = f.param(0)
    let d = bb.load("ptr", p)
    for tb in tuple_order.values() do
      if tb.ty.elems.size() != tt.elems.size() then continue end
      var fits = true
      var i: USize = 0
      while i < tt.elems.size() do
        try
          // Wider than wanted, or narrower: a test may have passed that
          // tells the element (an abstract one) is what is wanted.
          let have = tb.ty.elems(i)?
          let want = tt.elems(i)?
          if not (Subtype.is_sub(prog, have, want, false) or
            Subtype.is_sub(prog, want, have, false))
          then fits = false end
        end
        i = i + 1
      end
      if not fits then continue end
      let yes = bb.block("box")
      let no = bb.block("next")
      bb.cbr(bb.cmp("icmp", "eq", d, bb.sym(tb.desc())), yes, no)
      bb.position(yes)
      var acc = bb.c(repr(tt), "undef")
      i = 0
      for e in tb.ty.elems.values() do
        try
          let raw = bb.load(box_repr(e), p, TupleSlot(i))
          let ev = match Types.lit(e) | let _: TTuple => Val(raw, TError) else Val(raw, e) end
          let cv = fg.coerce(ev, tt.elems(i)?)
          acc = bb.ins("insert", repr(tt), [acc; cv.v], i.string())
        end
        i = i + 1
      end
      bb.ret(acc)
      bb.position(no)
    end
    bb.unreachable()
    m.funcs.push(f)

  fun ref box_repr(t: Type): String =>
    """How an element is kept in a tuple's box."""
    match Types.lit(t) | let _: TTuple => "ptr" else repr(t) end

  fun ref tuple_test(tt: TTuple, skip: Array[Bool],
    ignore: Array[Bool] = Array[Bool]): String
  =>
    """
    A function telling whether an object is a boxed tuple that matches
    `tt`, ignoring the elements `skip` marks; written once every type is
    known.  Elements must be kept the same way (so the box can be read
    as `tt`), and be subtypes, checked at run time where they are
    objects.
    """
    var k: String = "$istuple("
    var i: USize = 0
    for e in tt.elems.values() do
      if i > 0 then k = k + "," end
      k = k + (if try ignore(i)? else false end then "?"
        elseif try skip(i)? else false end then "_" + key(e) else key(e) end)
      i = i + 1
    end
    k = k + ")"
    if not tuple_tests.contains(k) then
      tuple_tests(k) = (tt, skip)
      if ignore.size() > 0 then tuple_ignore(k) = ignore end
    end
    k

  fun ref _tuple_test_fn(name: String, tt: TTuple, skip: Array[Bool]) =>
    let f = Func(name, ["ptr"], "i1")
    let b = Builder(f)
    let obj = f.param(0)
    let d = b.load("ptr", obj)
    let n = tt.elems.size()
    // (Elements ignored: anything at all, not even checked for being
    // possible.)
    let ignore = try tuple_ignore(name)? else Array[Bool] end
    for tb in tuple_order.values() do
      if tb.ty.elems.size() != n then continue end
      // Each element: statically fine, never, or checked at run time.
      var possible = true
      var i: USize = 0
      while possible and (i < n) do
        try
          // An element that is neither under nor over what is wanted can
          // never match, skipped or not.
          let have0 = tb.ty.elems(i)?
          let want0 = tt.elems(i)?
          if not (try ignore(i)? else false end) and
            not (Subtype.is_sub(prog, have0, want0, false) or
            Subtype.is_sub(prog, want0, have0, false))
          then
            possible = false
          end
          if possible and not skip(i)? then
            let have = tb.ty.elems(i)?
            let want = tt.elems(i)?
            // A number kept in the box can still match an abstract element
            // (it is boxed as it is read out).
            if (box_repr(have) != box_repr(want)) and
              not ((box_repr(want) == "ptr") and Subtype.is_sub(prog, have, want, false))
            then possible = false
            elseif (not Subtype.is_sub(prog, have, want, false))
              and (box_repr(want) != "ptr") then possible = false
            end
          end
        end
        i = i + 1
      end
      if not possible then continue end
      let yes = b.block("is")
      let no = b.block("not")
      b.cbr(b.cmp("icmp", "eq", d, b.sym(tb.desc())), yes, no)
      b.position(yes)
      var ok = b.c("i1", "1")
      i = 0
      while i < n do
        try
          if not skip(i)? then
            let have = tb.ty.elems(i)?
            let want = tt.elems(i)?
            if not Subtype.is_sub(prog, have, want, false) then
              let e = b.load("ptr", obj, TupleSlot(i))
              let t = match Types.lit(want)
                | let wt: TTuple =>
                  b.call("i1", tuple_test(wt, Array[Bool]), [e])
                else
                  b.call("i1", type_test(want), [b.load("ptr", e)])
                end
              ok = b.bin("and", "i1", ok, t)
            end
          end
        end
        i = i + 1
      end
      b.ret(ok)
      b.position(no)
    end
    b.ret(b.c("i1", "0"))
    m.funcs.push(f)

  fun ref _tuple_desc(tb: TupleBox, nsel: USize) =>
    // A trace function for the elements that need it.
    var trace: String = "null"
    var any = false
    for e in tb.ty.elems.values() do
      if needs_trace(e) or is_pointer_type(e) then any = true end
    end
    if any then
      let name: String = "$tuple" + tb.key + ".$trace"
      let f = Func(name, ["ptr"; "ptr"], "")
      let b = Builder(f)
      var i: USize = 0
      for e in tb.ty.elems.values() do
        if needs_trace(e) or is_pointer_type(e) then
          let v = b.load(box_repr(e), f.param(1), TupleSlot(i))
          match Types.lit(e)
          | let et: TTuple =>
            // A nested tuple's own box: kept alive, and its elements
            // traced as their types say.
            let nb = need_tuple_box(et)
            b.call("", rt("pony_trace"), [f.param(0); v])
            if needs_trace(et) then
              b.call("", "$tuple" + nb.key + ".$trace", [f.param(0); v])
            end
          else trace_value(b, f.param(0), v, e)
          end
        end
        i = i + 1
      end
      b.ret()
      m.funcs.push(f)
      trace = "@" + name
    end
    let g = Global(tb.desc()).in_section(1)
    g.add("i32", tb.id.string()).add("i32", tb.size().string())
      .add("i64", "0").add("i32", "0").add("i32", "16")
      .add("ptr", "null").add("ptr", trace)
    var k: USize = 0
    while k < 5 do g.add("ptr", "null"); k = k + 1 end
    g.add("ptr", "null").add("ptr", "null").add("i32", "-1")
      .add("i8", "1").add("i8", "0").add("i8", "2")
      .add("ptr", "null").add("ptr", "null")
    k = 0
    while k < nsel do g.add("ptr", "null"); k = k + 1 end
    m.globals.push(g)

  fun ref type_test(t: Type): String =>
    """
    A function telling whether a descriptor is that of a subtype of `t`;
    written once every type is known.
    """
    let k = key(t)
    type_tests(k) = t
    "$is." + k

  // ---- Driver ----

  fun ref run(): Bool =>
    let errors_before = prog.errors.size()
    let main_pkg = match prog.main | let p: Package => p else return false end
    let main_e = try main_pkg.types("Main")? else
        prog.errors.push(main_pkg.path + ": no Main actor")
        return false
      end
    let env_e = match prog.builtin_entity("Env") | let e: Entity => e else
        prog.errors.push("builtin has no Env")
        return false
      end
    let main_t = TNominal(main_e, Array[Type], Cap.ctag())
    let env_t = TNominal(env_e, Array[Type], Cap.cval())
    let main_create = try main_e.methods("create")? else
        prog.errors.push("Main has no create constructor")
        return false
      end
    let env_create = try env_e.methods("_create")? else
        prog.errors.push("Env has no _create constructor")
        return false
      end
    need_send(main_t, main_create, Array[Type])
    need_method(env_t, env_create, Array[Type])
    // Everything lowering may call later, so that the runtime's
    // definitions are lowered with the rest.
    for n in ["pony_ctx"; "pony_alloc"; "pony_realloc"; "pony_create"
      "pony_alloc_msg"; "pony_sendv"; "pony_sendv_single"; "pony_gc_send"
      "pony_gc_recv"; "pony_send_done"; "pony_recv_done"; "pony_trace"
      "pony_traceknown"; "pony_traceunknown"; "ponyint_trace_tuple"; "hoof_unfinal"; "pony_init"; "pony_start"
      "ponyint_gc_poll"; "ponyint_gc_finish"
      "ponyint_become"; "pony_get_exitcode"; "puts"; "hoof_finalise_rest"].values()
    do
      rt(n)
    end
    for n in ["None"; "String"].values() do
      match prog.builtin_entity(n)
      | let e: Entity => need_type(TNominal(e, Array[Type], Cap.cval()))
      end
    end
    _exports()
    // As ponyc's reach: every primitive with _init or _final is reached,
    // used or not.
    for e in prog.entities.values() do
      if (e.kind == Tk.k_primitive()) and (e.typeparams.size() == 0)
        and not e.is_machine_word()
        and ((Lookup.method(prog, e, "_init") isnt None)
          or (Lookup.method(prog, e, "_final") isnt None))
      then
        need_type(TNominal(e, Array[Type], Cap.cval()))
      end
    end
    // Lower until nothing new is reachable, including the methods that
    // dynamic calls may reach.
    while true do
      while _queue.size() > 0 do
        try
          (let inst, let name, let what) = _queue.shift()?
          match what
          | 0 => FnGen(this, inst, name).method()
          | 1 => FnGen(this, inst, name).send()
          | 2 => FnGen(this, inst, name).dyn()
          end
        end
        if prog.errors.size() > 100 then return false end
      end
      var added = false
      for info in type_order.values() do
        // Main's runtime_override_defaults, which the runtime calls.
        if info.is_actor() and (info.ent().name == "Main") and (info.ent().pkg.name == "main") then
          match Lookup.method(prog, info.ent(), "runtime_override_defaults")
          | let rod: Method =>
            let rn = fn_name(info.ty, rod, Array[Type])
            if not _done.contains(rn) then
              need_method(info.ty, rod, Array[Type])
              added = true
            end
          end
        end
        // Finalisers, and primitives' _init, which the runtime and main
        // call.
        if not (info.is_struct() or info.ent().is_machine_word()) then
          for special in ["_final"; "_init"].values() do
            if (special == "_init") and not info.is_primitive() then continue end
            match Lookup.method(prog, info.ent(), special)
            | let sm: Method if (sm.kind == Tk.k_fun()) and sm.has_body() =>
              let sn = fn_name(info.ty, sm, Array[Type])
              if not _done.contains(sn) then
                need_method(info.ty, sm, Array[Type])
                added = true
              end
            end
          end
        end
        // The runtime sends I/O events to `_event_notify` (the
        // descriptor names it), though no Pony code does.
        if info.is_actor() then
          match Lookup.method(prog, info.ent(), "_event_notify")
          | let en: Method =>
            let enn = fn_name(info.ty, en, Array[Type], ".send")
            if not _done.contains(enn) then
              need_send(info.ty, en, Array[Type])
              added = true
            end
          end
        end
        for sel in Sorted.set(dyn_selectors).values() do
          let targs = try dyn_targs(sel)? else Array[Type] end
          let mend = try
              let sl = sel.find("/")?
              try (let lb = sel.find("[")?; if lb < sl then lb else sl end) else sl end
            else sel.size().isize() end
          let mname: String val = sel.substring(0, mend)
          let sigat = try sel.find("|")? else sel.size().isize() end
          let sig: String val = sel.substring(sigat)
          let arity = try sel.substring(sel.rfind("/")? + 1, sigat).usize()? else 0 end
          match Lookup.method(prog, info.ent(), mname)
          | let meth0: Method =>
            let meth = Lookup.select(prog, meth0, info.ty, targs)
            // Same name and number of arguments (defaults included).
            var nparams: USize = 0
            try
              for p in meth.params()?.children.values() do
                if p.id == Tk.param() then nparams = nparams + 1 end
              end
            end
            if (meth.typeparams.size() == targs.size()) and meth.has_body()
              and (nparams == arity)
            then
              let idx = selector(sel)
              if not info.vtable.contains(idx) then
                info.vtable(idx) = need_dyn(info, meth, targs, sig)
                added = true
              end
            end
          end
        end
      end
      if not added and (_queue.size() == 0) then
        // With hoof's runtime, the external functions are the runtime's.
        if _runtime_wrappers() then continue end
        if _runtime_wrappers("_LlvmShim", "hoof.llvm.") then continue end
        break
      end
    end
    if prog.errors.size() > errors_before then return false end
    _finish(main_t, env_t, main_create, env_create)
    m.os = prog.os
    // (The verifier after every pass only when HOOF_VERIFY is set: it costs
    // as much as the passes; it runs once at the end regardless.)
    // With defer_passes, the caller runs them (PassSteps) and verifies.
    if defer_passes then return true end
    for e in Passes.run(m, verify_passes, optimise).values() do prog.errors.push("IR: " + e) end
    let errs = Verifier(m)
    for e in errs.values() do prog.errors.push("IR: " + e) end
    errs.size() == 0

  // ---- Identity and digests, as ponyc's genident and gen_digestof ----

  fun ref may_box(t: Type): Bool =>
    """A pointer that may be to a box: a value of an abstract type."""
    match Types.lit(t)
    | let n: TNominal => not (n.ent.is_concrete() or n.ent.bare)
    // (box->A: as A.  Concrete classes and primitives, one of which a
    // union's value is, unless a number or tuple, boxed then.)
    | let ar: TArrow => may_box(ar.right)
    | let u: TUnion =>
      for um in u.types.values() do
        var mm = Types.lit(um)
        while true do
          match mm | let ar: TArrow => mm = Types.lit(ar.right) else break end
        end
        match mm
        | let n: TNominal if n.ent.is_machine_word() => return true
        | let _: TTuple => return true
        end
        if may_box(um) then return true end
      end
      false
    else true
    end

  fun ref digest_of(b: Builder, v: Operand, t: Type): Operand =>
    """
    digestof a value: a number's bits (the halves of 128 xored), a
    tuple's elements' digests xored, an object's address, a boxed
    value's contents ($digestof.box).
    """
    let r = repr(t)
    match r
    | "ptr" =>
      if may_box(t) then b.call("i64", "$digestof.box", [v])
      else b.conv("ptrtoint", "i64", v) end
    | "f32" => b.conv("zext", "i64", b.conv("bitcast", "i32", v))
    | "f64" => b.conv("bitcast", "i64", v)
    | "i64" => v
    | "i128" =>
      b.bin("xor", "i64", b.conv("trunc", "i64", v),
        b.conv("trunc", "i64", b.bin("lshr", "i128", v, b.c("i128", "64"))))
    else
      match Types.lit(t)
      | let tt: TTuple =>
        var acc = b.c("i64", "0")
        var i: USize = 0
        for e in tt.elems.values() do
          let x = b.ins("extract", repr(e), [v], i.string())
          acc = b.bin("xor", "i64", acc, digest_of(b, x, e))
          i = i + 1
        end
        acc
      else
        if r.at("{") then b.c("i64", "0") else b.conv("zext", "i64", v) end
      end
    end

  fun ref identical(b: Builder, x: Operand, y: Operand, t: Type): Operand =>
    """x is y, both of type t (after any boxing)."""
    let r = repr(t)
    match r
    | "ptr" =>
      if may_box(t) then b.call("i1", "$is.box", [x; y])
      else b.cmp("icmp", "eq", x, y) end
    | "f32" | "f64" =>
      // By their bits, as ponyc: 0 is not -0, and a NaN is itself.
      let it = if r == "f32" then "i32" else "i64" end
      b.cmp("icmp", "eq", b.conv("bitcast", it, x), b.conv("bitcast", it, y))
    else
      match Types.lit(t)
      | let tt: TTuple =>
        var acc = b.c("i1", "1")
        var i: USize = 0
        for e in tt.elems.values() do
          let xe = b.ins("extract", repr(e), [x], i.string())
          let ye = b.ins("extract", repr(e), [y], i.string())
          acc = b.bin("and", "i1", acc, identical(b, xe, ye, e))
          i = i + 1
        end
        acc
      else b.cmp("icmp", "eq", x, y)
      end
    end

  fun ref _box_fns() =>
    """
    $digestof.box and $is.box: by the descriptor, a boxed number's or
    tuple's contents, else the address.
    """
    let df = Func("$digestof.box", ["ptr"], "i64")
    let db = Builder(df)
    let isf = Func("$is.box", ["ptr"; "ptr"], "i1")
    let ib = Builder(isf)
    let p = df.param(0)
    let d = db.load("ptr", p)
    // Not a box (byte 102 of its descriptor): its address.
    let dbox = db.block("box")
    let dno = db.block("plain")
    db.cbr(db.cmp("icmp", "ne", db.load("i8", d, 102), db.c("i8", "0")), dbox, dno)
    db.position(dno)
    db.ret(db.conv("ptrtoint", "i64", p))
    db.position(dbox)
    // $is.box: the same object, or the same kind of box with the same
    // contents.
    let x = isf.param(0)
    let y = isf.param(1)
    let same = ib.block("same")
    let differ = ib.block("differ")
    let look = ib.block("look")
    ib.cbr(ib.cmp("icmp", "eq", x, y), same, look)
    ib.position(look)
    let dx = ib.load("ptr", x)
    let look2 = ib.block("look")
    let cross = ib.block("cross")
    let dy = ib.load("ptr", y)
    // Two objects (not boxes, by byte 102 of the descriptor): different.
    let look1 = ib.block("look")
    ib.cbr(ib.cmp("icmp", "ne", ib.load("i8", dx, 102), ib.c("i8", "0")), look1, differ)
    ib.position(look1)
    ib.cbr(ib.cmp("icmp", "eq", dx, dy), look2, cross)
    // Boxes of two tuple types that differ only in which bare function
    // types their elements have (a bare lambda literal's own type, or a
    // bare lambda type): compared element by element.
    ib.position(cross)
    let shapes = Map[String, Array[TupleBox]]
    for tbk in Sorted.keys[TupleBox](tuple_boxes).values() do
      let tb = try tuple_boxes(tbk)? else continue end
      var sk: String = ""
      for e in tb.ty.elems.values() do
        sk = sk + (match Types.lit(e)
          | let bn: TNominal if bn.ent.bare => "bare"
          else key(e) end) + ";"
      end
      let l = try shapes(sk)? else
          let nl = Array[TupleBox]
          shapes(sk) = nl
          nl
        end
      l.push(tb)
    end
    for sk in Sorted.keys[Array[TupleBox]](shapes).values() do
      let group = try shapes(sk)? else continue end
      if group.size() < 2 then continue end
      for t1 in group.values() do
        for t2 in group.values() do
          if t1 is t2 then continue end
          let c1 = ib.block("cross.x")
          let c2 = ib.block("cross.y")
          let nxt = ib.block("cross.next")
          ib.cbr(ib.cmp("icmp", "eq", dx, ib.sym(t1.desc())), c1, nxt)
          ib.position(c1)
          let c3 = ib.block("cross.cmp")
          ib.cbr(ib.cmp("icmp", "eq", dy, ib.sym(t2.desc())), c3, nxt)
          ib.position(c3)
          var cacc = ib.c("i1", "1")
          var ci: USize = 0
          for e in t1.ty.elems.values() do
            let br = box_repr(e)
            let et: Type = match Types.lit(e) | let _: TTuple =>
                prog.builtin_type("Any")
              else e end
            cacc = ib.bin("and", "i1", cacc, identical(ib, ib.load(br, x, TupleSlot(ci)),
              ib.load(br, y, TupleSlot(ci)), et))
            ci = ci + 1
          end
          ib.ret(cacc)
          ib.position(nxt)
        end
      end
    end
    ib.br(differ)
    ib.position(look2)
    for info in type_order.values() do
      if not info.ent().is_machine_word() then continue end
      let r = MachineWords.ir(info.ent().name)
      let yes = db.block("box")
      let no = db.block("next")
      db.cbr(db.cmp("icmp", "eq", d, db.sym(info.desc())), yes, no)
      db.position(yes)
      db.ret(digest_of(db, db.load(r, p, info.box_off), info.ty))
      db.position(no)
      let iyes = ib.block("box")
      let ino = ib.block("next")
      ib.cbr(ib.cmp("icmp", "eq", dx, ib.sym(info.desc())), iyes, ino)
      ib.position(iyes)
      ib.ret(identical(ib, ib.load(r, x, info.box_off), ib.load(r, y, info.box_off), info.ty))
      ib.position(ino)
    end
    for tbk in Sorted.keys[TupleBox](tuple_boxes).values() do
      let tb = try tuple_boxes(tbk)? else continue end
      let yes = db.block("tuple")
      let no = db.block("next")
      db.cbr(db.cmp("icmp", "eq", d, db.sym(tb.desc())), yes, no)
      db.position(yes)
      var acc = db.c("i64", "0")
      let iyes = ib.block("tuple")
      let ino = ib.block("next")
      ib.cbr(ib.cmp("icmp", "eq", dx, ib.sym(tb.desc())), iyes, ino)
      ib.position(iyes)
      var iacc = ib.c("i1", "1")
      var i: USize = 0
      for e in tb.ty.elems.values() do
        let br = box_repr(e)
        // An element that is a tuple is itself boxed.
        let et: Type = match Types.lit(e) | let _: TTuple =>
            prog.builtin_type("Any")
          else e end
        acc = db.bin("xor", "i64", acc,
          digest_of(db, db.load(br, p, TupleSlot(i)), et))
        iacc = ib.bin("and", "i1", iacc, identical(ib, ib.load(br, x, TupleSlot(i)),
          ib.load(br, y, TupleSlot(i)), et))
        i = i + 1
      end
      db.ret(acc)
      db.position(no)
      ib.ret(iacc)
      ib.position(ino)
    end
    db.ret(db.conv("ptrtoint", "i64", p))
    m.funcs.push(df)
    ib.br(differ)
    ib.position(same)
    ib.ret(ib.c("i1", "1"))
    ib.position(differ)
    ib.ret(ib.c("i1", "0"))
    m.funcs.push(isf)

  fun ref special_fn(info: TypeInfo, name: String): (String | None) =>
    """The lowered name of a type's _final or _init, if it has one."""
    if info.is_struct() or info.ent().is_machine_word() then return None end
    match Lookup.method(prog, info.ent(), name)
    | let sm: Method if (sm.kind == Tk.k_fun()) and sm.has_body() =>
      fn_name(info.ty, sm, Array[Type])
    else None
    end

  fun ref has_final(info: TypeInfo): Bool =>
    """Whether an object of the type needs finalising: its own _final, or an embedded field's."""
    if special_fn(info, "_final") isnt None then return true end
    for (f, ft) in info.fields.values() do
      if f.kind == Tk.fembed() then
        match Types.lit(ft)
        | let en: TNominal => if has_final(need_type(en)) then return true end
        end
      end
    end
    false

  fun ref _final_fn(info: TypeInfo): String =>
    """
    The descriptor's finaliser: a function of the object calling _final,
    then its embedded fields' finalisers (as ponyc's).
    """
    if not has_final(info) then return "null" end
    // (A type first needed here, after lowering, has its _final lowered
    // now.)
    if not (info.is_struct() or info.ent().is_machine_word()) then
      match Lookup.method(prog, info.ent(), "_final")
      | let sm: Method if (sm.kind == Tk.k_fun()) and sm.has_body() =>
        if not _done.contains(fn_name(info.ty, sm, Array[Type])) then
          need_method(info.ty, sm, Array[Type])
          while _queue.size() > 0 do
            try
              (let inst, let name, let what) = _queue.shift()?
              match what
              | 0 => FnGen(this, inst, name).method()
              | 1 => FnGen(this, inst, name).send()
              | 2 => FnGen(this, inst, name).dyn()
              end
            end
          end
        end
      end
    end
    let f = Func(info.key + ".$final", ["ptr"], "")
    let b = Builder(f)
    match special_fn(info, "_final")
    | let fin: String => b.call("", fin, [f.param(0)])
    end
    for (fld, ft) in info.fields.values() do
      if fld.kind == Tk.fembed() then
        match Types.lit(ft)
        | let en: TNominal =>
          let ei = need_type(en)
          if has_final(ei) then
            b.call("", ei.key + ".$final",
              [b.ptradd(f.param(0), b.c("i64", field_offset(info, fld).string()))])
          end
        end
      end
    end
    b.ret()
    m.funcs.push(f)
    "@" + f.name

  fun ref _finish(main_t: TNominal, env_t: TNominal, main_create: Method,
    env_create: Method)
  =>
    let nsel = selectors.size()
    let emitted = Set[String]
    for info in type_order.values() do
      emitted.set(info.key)
      _desc_global(info, nsel)
    end
    _finish_rest(main_t, env_t, main_create, env_create, nsel)
    // Types the conversions and tests above came to need (a number boxed
    // only as a tuple's element is read): their descriptors too.
    for info in type_order.clone().values() do
      if not emitted.contains(info.key) then
        emitted.set(info.key)
        _desc_global(info, nsel)
      end
    end

  fun ref _desc_global(info: TypeInfo, nsel: USize) =>
      let trace = _trace_fn(info)
      let dispatch = if info.is_actor() then _dispatch_fn(info) else "null" end
      let inst = if info.is_primitive() and not info.ent().is_machine_word()
        then
          m.globals.push(Global(info.inst()).in_section(2).add("ptr", "@" + info.desc()))
          "@" + info.inst()
        else "null" end
      // ponyc's pony_type_t, then the vtable at byte 120.
      let g = Global(info.desc()).in_section(1)
      g.add("i32", info.id.string()).add("i32", info.size.string())
        .add("i64", "0").add("i32", "0")
        .add("i32", (if info.is_actor() then USize(320) else USize(8) end).string())
        .add("ptr", inst).add("ptr", trace)
      var k: USize = 0
      while k < 5 do g.add("ptr", "null"); k = k + 1 end
      var notify: String = "-1"
      if info.is_actor() then
        match Lookup.method(prog, info.ent(), "_event_notify")
        | let en: Method =>
          notify = behaviour_id(info, fn_name(info.ty, en, Array[Type])).string()
        end
      end
      // Byte 101: whether an object of the type has embedded fields
      // (their addresses are inside it).
      var embeds = false
      for (ef, _) in info.fields.values() do if ef.kind == Tk.fembed() then embeds = true end end
      g.add("ptr", dispatch).add("ptr", _final_fn(info)).add("i32", notify)
        .add("i8", "1").add("i8", if embeds then "1" else "0" end)
        // Byte 102: what kind of box it is: 1 a number's, 2 a tuple's.
        .add("i8", if info.ent().is_machine_word() then "1" else "0" end)
        .add("ptr", "null").add("ptr", "null")
      var i: USize = 0
      while i < nsel do
        g.add("ptr", try "@" + info.vtable(i)? else "null" end)
        i = i + 1
      end
      m.globals.push(g)

  fun ref _finish_rest(main_t: TNominal, env_t: TNominal, main_create: Method,
    env_create: Method, nsel: USize)
  =>
    // Tuple tests can ask for more tuple and type tests.
    let tdone = Set[String]
    var more = true
    while more do
      more = false
      for k in Sorted.keys[(TTuple, Array[Bool])](tuple_tests).values() do
        if not tdone.contains(k) then
          tdone.set(k)
          (let tt, let skip) = try tuple_tests(k)? else continue end
          _tuple_test_fn(k, tt, skip)
          more = true
        end
      end
    end
    let udone = Set[String]
    var umore = true
    while umore do
      umore = false
      for k in Sorted.keys[(TTuple, Inst)](unbox_convs).values() do
        if not udone.contains(k) then
          udone.set(k)
          (let tt, let ui) = try unbox_convs(k)? else continue end
          _unbox_conv_fn(k, tt, ui)
          umore = true
        end
      end
    end
    for tb in tuple_order.values() do _tuple_desc(tb, nsel) end
    let wdone = Set[String]
    var wmore = true
    while wmore do
      wmore = false
      for k in Sorted.keys[Type](walk_holders).values() do
        if not wdone.contains(k) then
          wdone.set(k)
          try _walk_fn(k, walk_holders(k)?) end
          wmore = true
        end
      end
      for k in Sorted.keys[Type](dyn_holders).values() do
        if not wdone.contains("$tdyn" + k) then
          wdone.set("$tdyn" + k)
          try _dyn_fn(k, dyn_holders(k)?) end
          wmore = true
        end
      end
      for k in Sorted.keys[(TupleBox, Type)](box_walks).values() do
        if not wdone.contains(k) then
          wdone.set(k)
          (let wtb, let wh) = try box_walks(k)? else continue end
          _box_walk_fn(k, wtb, wh)
          wmore = true
        end
      end
    end
    for k in Sorted.keys[Type](type_tests).values() do
      try _type_test_fn(k, type_tests(k)?) end
    end
    _box_fns()
    _main(main_t, env_t, main_create, env_create)

  fun _gc_hook(name: String): Bool =>
    """
    What ponyc's full-program tests ask of the garbage collector through
    C helpers that read libponyrt's structures: hoof's runtime answers
    from its own (hoof_hooks.pony).
    """
    match name
    | "raw_cast" | "gc_local" | "gc_foreign" | "gc_heap_next_gc" | "objectmap_size"
    | "objectmap_has_object" | "objectmap_has_object_rc" | "objectmap_is_immutable"
    | "gc_local_snapshot" | "gc_local_snapshot_destroy" | "gc_foreign_has_object"
    | "actormap_has_actor" | "actormap_actor_rc" => true
    else false
    end

  fun ref _runtime_wrappers(ent_name: String = "_Rt", prefix: String = "")
    : Bool
  =>
    """
    Give each external function a definition from hoof's runtime: an
    exported function of that name calling `_Rt`'s method.  Pointers
    the runtime handles as USize.  True if any were added.  With a
    prefix, only the externals named with it, from another primitive
    (the shims for libponyrt's raising functions).
    """
    let rt_e = match prog.builtin_entity(ent_name) | let e: Entity => e else
        prog.errors.push("hoof's runtime (" + ent_name
          + ") is not in the builtin package")
        return false
      end
    let rt_t = TNominal(rt_e, Array[Type], Cap.cval())
    // The backend's helpers, too.
    for (n, ps, r) in [
      ("memmove", ["ptr"; "ptr"; "i64"], "ptr"); ("fmod", ["f64"; "f64"], "f64")
      ("fmodf", ["f32"; "f32"], "f32")
      ("pony_ctx", Array[String], "ptr")].values()
    do
      if m.func(n) is None then m.add_extern(Extern(n, ps, r)) end
    end
    // What hoof's pony.h offers C code linked with the program.
    if prefix.size() == 0 then
      for (n, ps, r) in [
        ("pony_alloc", ["ptr"; "i64"], "ptr"); ("pony_alloc_final", ["ptr"; "i64"], "ptr")
        ("pony_realloc", ["ptr"; "ptr"; "i64"; "i64"], "ptr")
        ("pony_alloc_msg", ["i32"; "i32"], "ptr"); ("pony_create", ["ptr"; "ptr"; "i1"], "ptr")
        ("pony_sendv", ["ptr"; "ptr"; "ptr"; "ptr"; "i1"], "")
        ("pony_sendv_single", ["ptr"; "ptr"; "ptr"; "ptr"; "i1"], "")
        ("pony_gc_send", ["ptr"], ""); ("pony_gc_recv", ["ptr"], "")
        ("pony_send_done", ["ptr"], ""); ("pony_recv_done", ["ptr"], "")
        ("pony_trace", ["ptr"; "ptr"], ""); ("pony_traceknown", ["ptr"; "ptr"; "ptr"; "i32"], "")
        ("pony_traceunknown", ["ptr"; "ptr"; "i32"], "")
        ("pony_triggergc", ["ptr"], ""); ("pony_get_exitcode", Array[String], "i32")
        ("pony_exitcode", ["i32"], ""); ("pony_scheduler_index", Array[String], "i32")
        ("pony_schedulers", Array[String], "i32"); ("pony_os_errno", Array[String], "i32")
      ].values()
      do
        if m.func(n) is None then m.add_extern(Extern(n, ps, r)) end
      end
    end
    var added = false
    for ext in m.extern_order.clone().values() do
      if m.func(ext.name) isnt None then continue end
      if not ext.name.at(prefix) then continue end
      if (prefix.size() == 0)
        and not (ext.name.at("pony") or ext.name.at("hoof_")
          or (ext.name == "ponyint_trace_tuple") or _gc_hook(ext.name))
      then
        continue
      end
      let mname0: String = ext.name.substring(prefix.size().isize())
      // One declared with another number of parameters than the
      // runtime's usual one (ponyc 0.78's pony_asio_event_create has no
      // owner) may have a method of its own: NAME_N.
      let alt: String = mname0 + "_" + ext.params.size().string()
      let mname = if Lookup.method(prog, rt_e, alt) isnt None then alt else mname0 end
      let meth = match Lookup.method(prog, rt_e, mname) | let mm: Method => mm
        else
          prog.errors.push("hoof's runtime has no " + ext.name)
          continue
        end
      let target = need_method(rt_t, meth, Array[Type])
      let info = need_type(rt_t)
      // The method's own parameter types.
      let mtypes = Array[String]
      try
        for p in meth.params()?.children.values() do
          if p.id == Tk.param() then
            mtypes.push(repr(prog.resolve(p(1)?, Scope(rt_e.modl, rt_e, meth))))
          end
        end
      end
      let ps = Array[String]
      var i: USize = 0
      while i < mtypes.size() do
        ps.push(try ext.params(i)? else try mtypes(i)? else "i64" end end)
        i = i + 1
      end
      let mret = try
          let r = meth.result()?
          if r.is_none() then "ptr" else
            repr(prog.resolve(r, Scope(rt_e.modl, rt_e, meth))) end
        else "ptr" end
      let f = Func(ext.name, ps, ext.ret)
      f.export = true
      let b = Builder(f)
      let args = Array[Operand]
      args.push(b.sym(info.inst()))
      i = 0
      while i < ps.size() do
        let pt = try ps(i)? else "" end
        let mt = try mtypes(i)? else "" end
        let a = f.param(i)
        args.push(if (pt == "ptr") and (mt == "i64") then b.conv("ptrtoint", "i64", a)
          else a end)
        i = i + 1
      end
      // With threads, the event layer and the sockets it manages are
      // used under the runtime's I/O lock.  Reading and writing a
      // socket are the owner's alone, and need no lock.
      let locked = (prefix.size() == 0)
        and (ext.name.at("pony_asio_") or ext.name.at("pony_os_"))
        and not _IOUnlocked(ext.name)
      if locked then b.call("", rt("hoof_io_lock"), Array[Operand]) end
      // A runtime function that can raise (as libponyrt's call
      // pony_error()) raises from its wrapper too.
      let r = if meth.partial() then
          partial_fns.set(ext.name)
          f.partial = true
          let fail = b.block("raise")
          let rr = b.call(mret, target, args, fail)
          let here = b.bb
          b.bb = fail
          if locked then b.call("", rt("hoof_io_unlock"), Array[Operand]) end
          b.raise_error()
          b.bb = here
          rr
        else b.call(mret, target, args) end
      if locked then b.call("", rt("hoof_io_unlock"), Array[Operand]) end
      if ext.ret == "" then b.ret()
      elseif (ext.ret == "ptr") and (mret == "i64") then
        b.ret(b.conv("inttoptr", "ptr", r))
      else b.ret(r) end
      m.funcs.push(f)
      _defined.set(ext.name)
      added = true
    end
    if added then
      // They are defined now.
      let keep = Array[Extern]
      for ext in m.extern_order.values() do
        if m.func(ext.name) is None then keep.push(ext) end
      end
      m.extern_order.clear()
      m.externs.clear()
      for ext in keep.values() do m.add_extern(ext) end
    end
    added

  fun ref _type_test_fn(k: String, t: Type) =>
    let f = Func("$is." + k, ["ptr"], "i1")
    let b = Builder(f)
    var r = b.c("i1", "0")
    for info in type_order.values() do
      if info.is_struct() then continue end
      if Subtype.is_sub(prog, info.ty, t, false) then
        let c = b.cmp("icmp", "eq", f.param(0), b.sym(info.desc()))
        r = b.bin("or", "i1", r, c)
      end
    end
    for tb in tuple_order.values() do
      if Subtype.is_sub(prog, tb.ty, t, false) then
        let c = b.cmp("icmp", "eq", f.param(0), b.sym(tb.desc()))
        r = b.bin("or", "i1", r, c)
      end
    end
    b.ret(r)
    m.funcs.push(f)

  // ---- Tracing ----

  fun ref needs_trace(t: Type): Bool =>
    match Types.lit(t)
    | let n: TNominal =>
      not (n.ent.is_machine_word() or (n.ent.kind == Tk.k_primitive())
        or n.ent.bare or is_pointer_type(n))
    | let tu: TTuple =>
      // A pointer in a tuple keeps what it points into alive, as ponyc
      // traces it (TCPConnection's pending writes are only pointers).
      for e in tu.elems.values() do
        if needs_trace(e) or is_pointer_type(e) then return true end
      end
      false
    else repr(t) == "ptr"
    end

  fun ref trace_value(b: Builder, ctx: Operand, v: Operand, t: Type) =>
    """Trace a value of type `t` for the GC, as ponyc's gentrace."""
    // A viewpoint left in a type (`this->A` in a type argument, from a
    // local's type): traced as its right side, as trace_kind takes it.
    match Types.lit(t)
    | let ar: TArrow =>
      trace_value(b, ctx, v, ar.right)
      return
    end
    match Types.lit(t)
    | let u: TUnion =>
      if repr(t) == "ptr" then
        match _simplify(t)
        | let su: TUnion =>
          if su.types.size() < u.types.size() then
            trace_value(b, ctx, v, su)
            return
          end
        | let other: Type =>
          if repr(other) == "ptr" then
            trace_value(b, ctx, v, other)
            return
          end
        end
      end
    end
    match Types.lit(t)
    | let tu: TTuple =>
      var i: USize = 0
      for e in tu.elems.values() do
        if needs_trace(e) or is_pointer_type(e) then
          let x = b.ins("extract", repr(e), [v], i.string())
          trace_value(b, ctx, x, e)
        end
        i = i + 1
      end
      return
    end
    if is_pointer_type(t) then
      b.call("", rt("pony_trace"), [ctx; v])
      return
    end
    if repr(t) != "ptr" then return end
    let tk = trace_kind(t)
    var walked: (Block | None) = None
    if ((tk == 5) or (tk == 7) or (tk == 9) or (tk == 10)) and may_hold_tuple(t) then
      // A boxed tuple is walked, its elements traced as the holder's type
      // lets code extract them; anything else is traced as below.
      let r = b.call("i1", holder_walk(t), [ctx; v])
      let other = b.block("trace.notbox")
      let after = b.block("trace.walked")
      b.cbr(r, after, other)
      b.position(other)
      walked = after
    end
    match tk
    | 1 =>   // NullablePointer[A]: its target, if any
      match Types.lit(t)
      | let n: TNominal =>
        try
          // Its target, seen through the NullablePointer's capability.
          let nc = Cap.seen(n.cap, n.eph)
          let target = if nc == Cap.ctag() then _recap(n.args(0)?, 2)
            elseif nc == Cap.cval() then _recap(n.args(0)?, 1)
            else n.args(0)? end
          let yes = b.block("trace.np")
          let no = b.block("trace.np.end")
          b.cbr(b.cmp("icmp", "eq", v, b.c("ptr", "null")), no, yes)
          b.position(yes)
          trace_value(b, ctx, v, target)
          b.br(no)
          b.position(no)
        end
      end
    | 4 => _trace_known(b, ctx, v, t, "1")
    | 6 => _trace_known(b, ctx, v, t, "0")
    | 8 => _trace_known(b, ctx, v, t, "2")
    | 5 => b.call("", rt("pony_traceunknown"), [ctx; v; b.c("i32", "1")])
    | 7 => b.call("", rt("pony_traceunknown"), [ctx; v; b.c("i32", "0")])
    | 9 => b.call("", rt("pony_traceunknown"), [ctx; v; b.c("i32", "2")])
    | 10 => _trace_dynamic(b, ctx, v, t)
    end
    match walked
    | let after: Block =>
      b.br(after)
      b.position(after)
    end

  fun ref may_hold_tuple(t: Type): Bool =>
    """Whether a value of the abstract type `t` can be a boxed tuple."""
    match Types.lit(t)
    | let ar: TArrow => may_hold_tuple(ar.right)
    | let _: TTuple => true
    | let u: TUnion =>
      for x in u.types.values() do if may_hold_tuple(x) then return true end end
      false
    | let i: TIsect =>
      for x in i.types.values() do if not may_hold_tuple(x) then return false end end
      true
    | let n: TNominal =>
      (n.ent.kind == Tk.k_interface()) and (n.ent.methods.size() == 0)
    else false
    end

  fun ref _cap_key(t: Type): String =>
    """A type's key with its capabilities (for the walks)."""
    key(t) + "@" + Types.string(t).clone().>replace(" ", "_")

  fun ref holder_walk(t: Type): String =>
    """
    A function (ctx, object) -> Bool walking the object's elements if it is
    a boxed tuple a value of `t` can be; written once every type is known.
    """
    // (With capabilities: an Any val holder walks otherwise than Any iso.)
    let k = _cap_key(t)
    walk_holders(k) = t
    "$walk." + k

  fun ref _cap_mode(e: Type): U8 =>
    """The trace mode (0 mutable, 1 immutable, 2 opaque, 3 none) of a type."""
    match trace_kind(e)
    | 4 | 5 => 1
    | 6 | 7 | 10 | 11 | 1 => 0
    | 8 | 9 => 2
    else 3
    end

  fun ref _elem_modes(tb: TupleBox, h: Type): (Array[U8] | None) =>
    """
    How each element of a boxed tuple of type `tb` is traced when the box
    is held as `h`: per element, the weakest mode any member of `h` that
    can hold the box lets code extract it with (as ponyc's extractability
    probes); None if no member can hold it.
    """
    let n = tb.ty.elems.size()
    match Types.lit(_simplify(h))
    | let ar: TArrow => _elem_modes(tb, ar.right)
    | let u: TUnion =>
      // Code that takes the whole value out as a unique (iso or trn)
      // member can write every element, so such a member decides.
      for x in u.types.values() do
        match Types.lit(x)
        | let un: TNominal =>
          let uc = Cap.seen(un.cap, un.eph)
          if (uc == Cap.ciso()) or (uc == Cap.ctrn()) then
            match _elem_modes(tb, un) | let r: Array[U8] => return r end
          end
        end
      end
      var res: (Array[U8] | None) = None
      for x in u.types.values() do
        match _elem_modes(tb, x)
        | let r: Array[U8] =>
          match res
          | let acc: Array[U8] =>
            var i: USize = 0
            while i < n do
              try acc(i)? = _combine(acc(i)?, r(i)?) end
              i = i + 1
            end
          else res = r
          end
        end
      end
      res
    | let it: TIsect =>
      var res: (Array[U8] | None) = None
      for x in it.types.values() do
        match _elem_modes(tb, x)
        | let r: Array[U8] =>
          match res
          | let acc: Array[U8] =>
            var i: USize = 0
            while i < n do
              try if r(i)? < acc(i)? then acc(i)? = r(i)? end end
              i = i + 1
            end
          else res = r
          end
        else return None
        end
      end
      res
    | let tm: TTuple =>
      if (tm.elems.size() != n) or not (Subtype.is_sub(prog, tb.ty, tm, false)
        or _assume.contains(tm))
      then
        return None
      end
      let r = Array[U8]
      for e in tm.elems.values() do r.push(_cap_mode(e)) end
      r
    | let nm: TNominal =>
      if not ((nm.ent.kind == Tk.k_interface()) or (nm.ent.kind == Tk.k_trait())) then
        return None
      end
      if not Subtype.is_sub(prog, tb.ty, nm, false) then return None end
      let hc = Cap.seen(nm.cap, nm.eph)
      let r = Array[U8]
      for e in tb.ty.elems.values() do
        let sm = _cap_mode(e)
        // Through tag nothing is read, but everything is kept: opaque.
        // Through iso, trn or ref, code can write what isn't tag (a box
        // doesn't keep its elements' capabilities): mutable.
        r.push(if hc == Cap.ctag() then (if sm >= 3 then sm else 2 end)
          elseif hc == Cap.cval() then (if sm >= 2 then sm else 1 end)
          elseif (hc == Cap.ciso()) or (hc == Cap.ctrn()) or (hc == Cap.cref()) then
            (if sm >= 2 then sm else 0 end)
          else sm end)
      end
      r
    else None
    end

  fun _combine(a: U8, b: U8): U8 =>
    """
    Two members' trace modes (0 mutable, 1 immutable, 2 opaque, 3 none)
    for one value, as ponyc's probes come out: a tag member keeps code from
    reading it any other way, so opaque; else the strongest, since a
    member that reads it as box (mutable) can (a val one is read as box).
    """
    if a == 3 then return b end
    if b == 3 then return a end
    if (a == 2) or (b == 2) then return 2 end
    a.min(b)

  fun ref _recap(t: Type, mode: U8): Type =>
    """`t` seen through a holder traced with `mode` (0: as written)."""
    if mode == 0 then return t end
    match Types.lit(t)
    | let ar: TArrow => _recap(ar.right, mode)
    | let u: TUnion =>
      let ts = Array[Type]
      for x in u.types.values() do ts.push(_recap(x, mode)) end
      TUnion(ts)
    | let it: TIsect =>
      let ts = Array[Type]
      for x in it.types.values() do ts.push(_recap(x, mode)) end
      TIsect(ts)
    | let tt: TTuple =>
      let ts = Array[Type]
      for x in tt.elems.values() do ts.push(_recap(x, mode)) end
      TTuple(ts)
    | let n: TNominal =>
      if (n.ent.kind == Tk.k_primitive()) or n.ent.is_machine_word() then return n end
      let c = if mode == 2 then Cap.ctag()
        elseif Cap.seen(n.cap, n.eph) == Cap.ctag() then Cap.ctag()
        else Cap.cval() end
      TNominal(n.ent, n.args, c)
    else t
    end

  fun ref _simplify(t: Type): Type =>
    """
    A union without the members that are subtypes of others: a value has
    only one member's type, so (B iso | Any tag) is Any tag.
    """
    match Types.lit(t)
    | let ar: TArrow => _simplify(ar.right)
    | let u: TUnion =>
      let keep = Array[Type]
      var i: USize = 0
      for x in u.types.values() do
        var drop = false
        var j: USize = 0
        for y in u.types.values() do
          let alike = match (Types.lit(x), Types.lit(y))
            | (let xn: TNominal, let yn: TNominal) => Matchtype.eph_args_differ(xn, yn)
            else false
            end
          if (i != j) and (not alike) and Subtype.is_sub(prog, x, y, true) then
            // Of two members that are subtypes of each other, the first stays.
            if not (Subtype.is_sub(prog, y, x, true) and (i < j)) then drop = true end
          end
          j = j + 1
        end
        if not drop then keep.push(x) end
        i = i + 1
      end
      if keep.size() == 1 then try keep(0)? else t end else TUnion(keep) end
    else t
    end

  fun ref _may_hold(tt: TTuple, tm: TTuple): Bool =>
    """
    Whether a tuple of tt's static type can be one of tm at run time:
    each element is one of tm's, or abstract and could hold one (an Any
    val element can be a boxed tuple).
    """
    var i: USize = 0
    for e in tt.elems.values() do
      let p = try tm.elems(i)? else return false end
      if not _overlap(e, p) then return false end
      i = i + 1
    end
    true

  fun ref _overlap(e: Type, p: Type): Bool =>
    """Whether some value can be both an e and a p (capabilities aside)."""
    if Subtype.is_sub(prog, e, p, false) or Subtype.is_sub(prog, p, e, false) then
      return true
    end
    match (Types.lit(e), Types.lit(p))
    | (_, let pu: TUnion) =>
      for x in pu.types.values() do if _overlap(e, x) then return true end end
      false
    | (let eu: TUnion, _) =>
      for x in eu.types.values() do if _overlap(x, p) then return true end end
      false
    | (let et: TTuple, let pt: TTuple) =>
      if et.elems.size() != pt.elems.size() then return false end
      var i: USize = 0
      for x in et.elems.values() do
        if not _overlap(x, try pt.elems(i)? else return false end) then return false end
        i = i + 1
      end
      true
    | (let en: TNominal, _) =>
      // An interface or trait value may be of many types.
      (en.ent.kind == Tk.k_interface()) or (en.ent.kind == Tk.k_trait())
    else false
    end

  fun ref _elem_holder(tb: TupleBox, h: Type, i: USize): (Type | None) =>
    """
    The types element i of a box of type `tb` is held as when the box is
    held as `h`: what a nested box's elements are walked by.
    """
    match Types.lit(_simplify(h))
    | let u: TUnion =>
      let ts = Array[Type]
      for x in u.types.values() do
        match _elem_holder(tb, x, i) | let r: Type => ts.push(r) end
      end
      if ts.size() == 0 then None
      elseif ts.size() == 1 then try ts(0)? end
      else TUnion(ts) end
    | let it: TIsect =>
      for x in it.types.values() do
        match _elem_holder(tb, x, i) | let r: Type => return r end
      end
      None
    | let tm: TTuple =>
      if _elem_modes(tb, tm) is None then return None end
      try tm.elems(i)? end
    | let nm: TNominal =>
      if _elem_modes(tb, nm) is None then return None end
      let hc = Cap.seen(nm.cap, nm.eph)
      let e = try tb.ty.elems(i)? else return None end
      if hc == Cap.ctag() then _recap(e, 2)
      elseif hc == Cap.cval() then _recap(e, 1)
      elseif (hc == Cap.cref()) or (hc == Cap.cbox()) or (hc == Cap.ctrn()) then
        // Code reading the box as ref reads its elements so too.
        _mutable(e)
      else e end
    else None
    end

  fun ref _mutable(t: Type): Type =>
    """`t` traced as mutable: what isn't tag, as ref."""
    match Types.lit(t)
    | let ar: TArrow => _mutable(ar.right)
    | let tt: TTuple =>
      let ts = Array[Type]
      for x in tt.elems.values() do ts.push(_mutable(x)) end
      TTuple(ts)
    | let u: TUnion =>
      let ts = Array[Type]
      for x in u.types.values() do ts.push(_mutable(x)) end
      TUnion(ts)
    | let n: TNominal =>
      if (n.ent.kind == Tk.k_primitive()) or n.ent.is_machine_word()
        or (Cap.seen(n.cap, n.eph) == Cap.ctag())
      then return n end
      TNominal(n.ent, n.args, Cap.cref())
    else t
    end

  fun ref _walk_elems(b: Builder, ctx: Operand, bx: Operand, tb: TupleBox,
    h: Type)
  =>
    """
    A box's elements traced as `h` lets code extract them.  A tuple member
    of `h` that only some values of the box's type are (an abstract element
    that may be the member's: an Any val that is a Foo, or a boxed tuple of
    the member's element type) holds the box when a run-time check of those
    elements says so, as ponyc's extractability probes: each combination of
    such members is a walk of its own.
    """
    let members = Array[Type]
    _flat_members(_simplify(h), members)
    let static = Array[Type]
    let cond = Array[TTuple]
    for x in members.values() do
      match Types.lit(x)
      | let tm: TTuple if (tm.elems.size() == tb.ty.elems.size())
        and (not Subtype.is_sub(prog, tb.ty, tm, false))
        and _may_hold(tb.ty, tm)
      =>
        cond.push(tm)
      else static.push(x)
      end
    end
    if (cond.size() == 0) or (cond.size() > 3) then
      _walk_elems_as(b, ctx, bx, tb, h)
      return
    end
    // Which of them hold, as a mask.
    var mask = b.c("i64", "0")
    var j: USize = 0
    for tm in cond.values() do
      var ok = b.c("i1", "1")
      var i: USize = 0
      for e in tb.ty.elems.values() do
        let pe = try tm.elems(i)? else TError end
        if not Subtype.is_sub(prog, e, pe, false) then
          let v = b.load(box_repr(e), bx, TupleSlot(i))
          ok = b.bin("and", "i1", ok, _holds(b, v, e, pe))
        end
        i = i + 1
      end
      let bit = b.bin("shl", "i64", b.conv("zext", "i64", ok), b.c("i64", j.string()))
      mask = b.bin("or", "i64", mask, bit)
      j = j + 1
    end
    let done = b.block("walk.done")
    var sub: USize = 0
    let nsub = USize(1) << cond.size()
    while sub < nsub do
      let yes = b.block("walk.as")
      let next = b.block("walk.next")
      b.cbr(b.cmp("icmp", "eq", mask, b.c("i64", sub.string())), yes, next)
      b.position(yes)
      let hs = Array[Type]
      for x in static.values() do hs.push(x) end
      let saved = _assume = SetIs[Type]
      var k: USize = 0
      for tm in cond.values() do
        if ((sub >> k) and 1) == 1 then hs.push(tm); _assume.set(tm) end
        k = k + 1
      end
      if hs.size() > 0 then
        _walk_elems_as(b, ctx, bx, tb, if hs.size() == 1 then try hs(0)? else h end
          else TUnion(hs) end)
      end
      _assume = saved
      b.br(done)
      b.position(next)
      sub = sub + 1
    end
    b.br(done)
    b.position(done)

  fun ref _flat_members(t: Type, out: Array[Type]) =>
    """A union's members, unions in it opened up."""
    match Types.lit(t)
    | let u: TUnion => for x in u.types.values() do _flat_members(x, out) end
    | let ar: TArrow => _flat_members(ar.right, out)
    else out.push(t)
    end

  fun ref _holds(b: Builder, v: Operand, e: Type, p: Type): Operand =>
    """
    Whether the element v, of static type e, is at run time a p (an i1):
    for an abstract e, its descriptor is one of a type that is a p; a
    (boxed) tuple element element by element.
    """
    if Subtype.is_sub(prog, e, p, false) then return b.c("i1", "1") end
    match (Types.lit(e), Types.lit(p))
    | (let et: TTuple, let pu: TUnion) =>
      var any = b.c("i1", "0")
      for x in pu.types.values() do
        match Types.lit(x)
        | let pt: TTuple if pt.elems.size() == et.elems.size() =>
          any = b.bin("or", "i1", any, _holds(b, v, e, pt))
        end
      end
      return any
    | (let et: TTuple, let pt: TTuple) =>
      if et.elems.size() != pt.elems.size() then return b.c("i1", "0") end
      var all = b.c("i1", "1")
      var i: USize = 0
      for x in et.elems.values() do
        let px = try pt.elems(i)? else TError end
        if not Subtype.is_sub(prog, x, px, false) then
          let xv = b.load(box_repr(x), v, TupleSlot(i))
          all = b.bin("and", "i1", all, _holds(b, xv, x, px))
        end
        i = i + 1
      end
      return all
    | (let _: TTuple, _) => return b.c("i1", "0")
    end
    if repr(e) != "ptr" then return b.c("i1", "0") end
    // An object or a box: its descriptor.
    let r = b.slot("i1")
    b.store(b.c("i1", "0"), r)
    let look = b.block("holds.look")
    let out = b.block("holds.out")
    let vi = b.conv("ptrtoint", "i64", v)
    b.cbr(b.cmp("icmp", "slt", vi, b.c("i64", "1")), out, look)
    b.position(look)
    let d = b.load("ptr", v)
    var any = b.c("i1", "0")
    for info in type_order.values() do
      match info.ty
      | let n: TNominal =>
        if (n.ent.kind == Tk.k_interface()) or (n.ent.kind == Tk.k_trait()) then continue end
        if Subtype.is_sub(prog, n, p, false) then
          any = b.bin("or", "i1", any, b.cmp("icmp", "eq", d, b.sym(info.desc())))
        end
      end
    end
    for tb in tuple_order.values() do
      if Subtype.is_sub(prog, tb.ty, p, false) then
        any = b.bin("or", "i1", any, b.cmp("icmp", "eq", d, b.sym(tb.desc())))
      end
    end
    b.store(any, r)
    b.br(out)
    b.position(out)
    b.load("i1", r)

  fun ref _walk_elems_as(b: Builder, ctx: Operand, bx: Operand, tb: TupleBox,
    h: Type)
  =>
    let modes = match _elem_modes(tb, h) | let r: Array[U8] => r else return end
    var i: USize = 0
    for e in tb.ty.elems.values() do
      let md = try modes(i)? else 3 end
      if (md < 3) and (needs_trace(e) or is_pointer_type(e)) then
        let v = b.load(box_repr(e), bx, TupleSlot(i))
        match Types.lit(e)
        | let et: TTuple =>
          match _elem_holder(tb, h, i)
          | let nh: Type =>
            _trace_tuple(b, ctx, v, box_walk(need_tuple_box(et), nh))
          end
        else
          // An abstract element that may be a boxed tuple is held as the
          // members hold it (a (Foo tag, U8) member makes it one).
          let as_held = if (repr(e) == "ptr") and may_hold_tuple(e) and (_assume.size() > 0)
            then _elem_holder(tb, h, i) else None end
          match as_held
          | let eh: Type => trace_value(b, ctx, v, eh)
          else trace_value(b, ctx, v, if md == 0 then _mutable(e) else _recap(e, md) end)
          end
        end
      end
      i = i + 1
    end

  fun ref _trace_tuple(b: Builder, ctx: Operand, v: Operand, walk: String) =>
    // A box whose elements hold nothing to trace (a map's (U64, U64)):
    // no walk, so the runtime only marks the box, without visiting it.
    let empty = try
        (let tb, _) = box_walks(walk)?
        var none = true
        for e in tb.ty.elems.values() do
          if needs_trace(e) or is_pointer_type(e) then none = false end
        end
        none
      else false end
    b.call("", rt("ponyint_trace_tuple"),
      [ctx; v; if empty then b.c("ptr", "null") else b.sym(walk) end])

  fun ref box_walk(tb: TupleBox, h: Type): String =>
    """The walk over a box's elements held as `h` (ctx, box)."""
    let k: String = "$wbox" + tb.key + "|" + _cap_key(h)
    box_walks(k) = (tb, h)
    k

  fun ref _box_walk_fn(k: String, tb: TupleBox, h: Type) =>
    let f = Func(k, ["ptr"; "ptr"], "")
    let b = Builder(f)
    _walk_elems(b, f.param(0), f.param(1), tb, h)
    b.ret()
    m.funcs.push(f)

  fun ref _walk_fn(k: String, h: Type) =>
    let f = Func("$walk." + k, ["ptr"; "ptr"], "i1")
    let b = Builder(f)
    let ctx = f.param(0)
    let v = f.param(1)
    let no = b.block("walk.no")
    let look = b.block("walk.look")
    let vi = b.conv("ptrtoint", "i64", v)
    let tagged = b.cmp("icmp", "slt", vi, b.c("i64", "1"))
    b.cbr(tagged, no, look)
    b.position(look)
    let d = b.load("ptr", v)
    // Not a tuple's box (byte 102 of its descriptor): nothing to walk.
    let look2 = b.block("walk.look")
    b.cbr(b.cmp("icmp", "eq", b.load("i8", d, 102), b.c("i8", "2")), look2, no)
    b.position(look2)
    for tb in tuple_order.clone().values() do
      match _elem_modes(tb, h)
      | let _: Array[U8] =>
        let yes = b.block("walk.is")
        let next = b.block("walk.next")
        b.cbr(b.cmp("icmp", "eq", d, b.sym(tb.desc())), yes, next)
        b.position(yes)
        _trace_tuple(b, ctx, v, box_walk(tb, h))
        b.ret(b.c("i1", "1"))
        b.position(next)
      end
    end
    b.br(no)
    b.position(no)
    b.ret(b.c("i1", "0"))
    m.funcs.push(f)

  fun ref _trace_known(b: Builder, ctx: Operand, v: Operand, t: Type, mode: String) =>
    match Types.lit(t)
    | let n: TNominal =>
      let info = need_type(n)
      b.call("", rt("pony_traceknown"), [ctx; v; b.sym(info.desc())
        b.c("i32", if n.ent.kind == Tk.k_actor() then "2" else mode end)])
    end

  fun ref _trace_dynamic(b: Builder, ctx: Operand, v: Operand, t: Type) =>
    """
    A union (or intersection) of mixed capabilities: the object's run-time
    type decides, traced the way code can extract it from `t` (see
    _dyn_mode); written once every type is known.
    """
    let k = _cap_key(t)
    dyn_holders(k) = t
    b.call("", "$tdyn." + k, [ctx; v])

  fun ref _dyn_mode(ty: TNominal, h: Type, strict: Bool = true): (U8 | None) =>
    """
    How an object of the concrete type `ty` held as `h` is traced: the
    weakest mode of the members that can hold it (a value has one member's
    type, so a member that only lets code take it out as tag decides),
    unless a unique (iso or trn) member holds it.
    """
    match Types.lit(h)
    | let ar: TArrow => _dyn_mode(ty, ar.right)
    | let u: TUnion =>
      var res: (U8 | None) = None
      for x in u.types.values() do
        match Types.lit(x)
        | let un: TNominal =>
          let uc = Cap.seen(un.cap, un.eph)
          if ((uc == Cap.ciso()) or (uc == Cap.ctrn()))
            and Subtype.is_sub(prog, ty, un, false)
          then
            return _dyn_mode(ty, un)
          end
        end
      end
      // Members whose type arguments differ only in ephemerality are one
      // type at run time, though a match tells them apart: which one holds
      // it isn't known, and the strongest decides (its fields are kept).
      var alike = false
      for x in u.types.values() do
        for y in u.types.values() do
          match (Types.lit(x), Types.lit(y))
          | (let xn: TNominal, let yn: TNominal) =>
            if Matchtype.eph_args_differ(xn, yn) then alike = true end
          end
        end
      end
      for x in u.types.values() do
        match _dyn_mode(ty, x, not alike)
        | let r: U8 =>
          match res
          | let acc: U8 =>
            res = if alike then r.min(acc) else _combine(acc, r) end
          else res = r
          end
        end
      end
      res
    | let it: TIsect =>
      var res: (U8 | None) = None
      for x in it.types.values() do
        match _dyn_mode(ty, x)
        | let r: U8 =>
          match res | let acc: U8 => if r < acc then res = r end else res = r end
        else return None
        end
      end
      res
    | let n: TNominal =>
      if (n.ent.kind == Tk.k_primitive()) or n.ent.is_machine_word() then
        if Subtype.is_sub(prog, ty, n, false) then return U8(1) end
        return None
      end
      if not Subtype.is_sub(prog, ty, n, false) then return None end
      // (Type arguments differing in ephemerality are another type, as a
      // match tells them apart.)
      if strict and Matchtype.eph_args_differ(n, Matchtype.as_entity(prog, ty, n.ent))
      then return None end
      if ty.ent.kind == Tk.k_actor() then return U8(2) end
      let sc = Cap.seen(n.cap, n.eph)
      if sc == Cap.cval() then U8(1) elseif sc == Cap.ctag() then U8(2) else U8(0) end
    else None
    end

  fun ref _dyn_fn(k: String, h: Type) =>
    let f = Func("$tdyn." + k, ["ptr"; "ptr"], "")
    let b = Builder(f)
    let ctx = f.param(0)
    let v = f.param(1)
    let st = _simplify(h)
    let done = b.block("tdyn.done")
    let look = b.block("tdyn.look")
    let vi = b.conv("ptrtoint", "i64", v)
    b.cbr(b.cmp("icmp", "slt", vi, b.c("i64", "1")), done, look)
    b.position(look)
    let d = b.load("ptr", v)
    for info in type_order.clone().values() do
      if info.is_struct() then continue end
      match _dyn_mode(info.ty, st)
      | let md: U8 =>
        let yes = b.block("tdyn.is")
        let next = b.block("tdyn.next")
        b.cbr(b.cmp("icmp", "eq", d, b.sym(info.desc())), yes, next)
        b.position(yes)
        b.call("", rt("pony_traceknown"), [ctx; v; d; b.c("i32", md.string())])
        b.br(done)
        b.position(next)
      end
    end
    // Anything else (as a boxed tuple a walk didn't take): kept alive.
    b.call("", rt("pony_trace"), [ctx; v])
    b.br(done)
    b.position(done)
    b.ret()
    m.funcs.push(f)

  fun ref trace_kind(t: Type): U8 =>
    """
    ponyc's trace_type: 0 none, 1 NullablePointer, 2 machine word,
    3 primitive, 4/5 val known/unknown, 6/7 mutable, 8/9 tag, 10 dynamic,
    11 tuple.
    """
    match Types.lit(t)
    | let ar: TArrow => trace_kind(ar.right)
    | let n: TNominal =>
      if n.ent.is_machine_word() then return 2 end
      if n.ent.bare then return 3 end
      let sc = Cap.seen(n.cap, n.eph)
      match n.ent.kind
      | Tk.k_primitive() => 3
      | Tk.k_actor() => 8
      | Tk.k_interface() | Tk.k_trait() =>
        if sc == Cap.cval() then 5 elseif sc == Cap.ctag() then 9 else 7 end
      else
        if n.ent.pkg.is_builtin and (n.ent.name == "NullablePointer") then return 1 end
        if sc == Cap.cval() then 4 elseif sc == Cap.ctag() then 8 else 6 end
      end
    | let _: TTuple => 11
    | let u: TUnion =>
      var tr: U8 = 0
      for um in u.types.values() do
        let k = trace_kind(um)
        tr = match tr
          | 0 => k
          | 2 => match k | 2 | 3 | 4 | 5 => 5 | 6 | 7 => 7 | 8 | 9 => 9 else 10 end
          | 3 => match k | 3 => 3 | 2 | 4 | 5 => 5 | 6 | 7 => 7 | 8 | 9 => 9 else 10 end
          | 6 | 7 => match k | 2 | 3 | 6 | 7 => 7 else 10 end
          | 4 | 5 => match k | 2 | 3 | 4 | 5 => 5 else 10 end
          | 8 | 9 => match k | 2 | 3 | 8 | 9 => 9 else 10 end
          else 10
          end
        if tr == 10 then return 10 end
      end
      tr
    | let i: TIsect =>
      var dynamic = false
      var is_val = false
      var is_tag = true
      for im in i.types.values() do
        match trace_kind(im)
        | 3 => return 3
        | 10 | 11 => dynamic = true
        | 2 | 4 | 5 => is_val = true; is_tag = false
        | 6 | 7 => is_tag = false
        end
      end
      if dynamic then 10 elseif is_val then 5 elseif is_tag then 9 else 7 end
    else 7
    end

  fun ref has_trace(info: TypeInfo): Bool =>
    for (f, ft) in info.fields.values() do
      if needs_trace(ft) or is_pointer_type(ft) then return true end
    end
    info.ent().pkg.is_builtin and (info.ent().name == "Array")

  fun ref _trace_fn(info: TypeInfo): String =>
    let is_array = info.ent().pkg.is_builtin and (info.ent().name == "Array")
    if not has_trace(info) then return "null" end
    let name: String = info.key + ".$trace"
    let f = Func(name, ["ptr"; "ptr"], "")
    let b = Builder(f)
    let ctx = f.param(0)
    let obj = f.param(1)
    for (fld, ft) in info.fields.values() do
      if not (needs_trace(ft) or is_pointer_type(ft)) then continue end
      if fld.kind == Tk.fembed() then
        // Traced in place, by its own type's trace.
        match Types.lit(ft)
        | let en: TNominal =>
          let ei = need_type(en)
          if has_trace(ei) then
            b.call("", ei.key + ".$trace",
              [ctx; b.ptradd(obj, b.c("i64", field_offset(info, fld).string()))])
          end
        end
        continue
      end
      let v = b.load(repr(ft), obj, field_offset(info, fld))
      trace_value(b, ctx, v, ft)
    end
    if is_array then
      // Trace each element of an array's buffer.
      try
        let et = info.ty.args(0)?
        if needs_trace(et) or is_pointer_type(et) then
          let er = repr(et)
          let esize = Layout.size(er)
          let size = b.load("i64", obj, field_named(info, "_size"))
          let buf = b.load("ptr", obj, field_named(info, "_ptr"))
          let i = b.slot("i64")
          b.store(b.c("i64", "0"), i)
          let loop = b.block("loop")
          let body = b.block("body")
          let done = b.block("done")
          b.position(loop)
          let iv = b.load("i64", i)
          b.cbr(b.cmp("icmp", "ult", iv, size), body, done)
          b.position(body)
          let off = b.bin("mul", "i64", iv, b.c("i64", esize.string()))
          let e = b.load(er, b.ptradd(buf, off))
          trace_value(b, ctx, e, et)
          b.store(b.bin("add", "i64", iv, b.c("i64", "1")), i)
          b.br(loop)
          b.position(done)
        end
      end
    end
    b.ret()
    m.funcs.push(f)
    "@" + name

  // ---- Actors ----

  fun ref msg_type(ptypes: Array[Type]): Array[String] =>
    let out = ["i32"; "i32"; "ptr"]
    for p in ptypes.values() do out.push(repr(p)) end
    out

  fun ref pool_index(size: USize): USize =>
    if size <= 32 then return 0 end
    var bits: USize = 0
    var s = size - 1
    while s > 0 do
      bits = bits + 1
      s = s >> 1
    end
    bits - 5

  fun ref behaviour_id(info: TypeInfo, fname: String): USize =>
    """Message ids are per actor type: the order behaviours were found."""
    let list = try behaviours(info.key)? else
        let l = Array[(Method, String, Array[Type])]
        behaviours(info.key) = l
        l
      end
    var i: USize = 0
    for (meth, n, p) in list.values() do
      if n == fname then return i end
      i = i + 1
    end
    i

  fun ref add_behaviour(info: TypeInfo, meth: Method, fname: String,
    ptypes: Array[Type]): USize
  =>
    let id = behaviour_id(info, fname)
    try
      let list = behaviours(info.key)?
      if id == list.size() then list.push((meth, fname, ptypes)) end
    end
    id

  fun ref _dispatch_fn(info: TypeInfo): String =>
    let name: String = info.key + ".$dispatch"
    let f = Func(name, ["ptr"; "ptr"; "ptr"], "")
    let b = Builder(f)
    let ctx = f.param(0)
    let this' = f.param(1)
    let msg = f.param(2)
    let id = b.load("i32", msg, 4)
    let list = try behaviours(info.key)? else Array[(Method, String,
      Array[Type])] end
    let done = b.block("done")
    let cases = Array[(String, Block)]
    let blocks = Array[Block]
    var i: USize = 0
    while i < list.size() do
      let blk = b.block("b" + i.string())
      cases.push((i.string(), blk))
      blocks.push(blk)
      i = i + 1
    end
    b.switch(id, done, cases)
    i = 0
    for (meth, fname, ptypes) in list.values() do
      try b.bb = blocks(i)? end
      (let offs, let _) = Layout.struct_layout(msg_type(ptypes))
      let args = Array[Operand]
      args.push(this')
      var j: USize = 0
      for p in ptypes.values() do
        args.push(b.load(repr(p), msg, try offs(j + 3)? else 0 end))
        j = j + 1
      end
      var traced = false
      j = 0
      for p in ptypes.values() do
        if needs_trace(p) then
          if not traced then
            b.call("", rt("pony_gc_recv"), [ctx])
            traced = true
          end
          try trace_value(b, ctx, args(j + 1)?, p) end
        end
        j = j + 1
      end
      if traced then b.call("", rt("pony_recv_done"), [ctx]) end
      b.call("", fname, args)
      b.ret()
      i = i + 1
    end
    b.bb = done
    b.ret()
    m.funcs.push(f)
    "@" + name

  fun ref _main(main_t: TNominal, env_t: TNominal, main_create: Method,
    env_create: Method)
  =>
    let main_info = need_type(main_t)
    let env_info = need_type(env_t)
    let env_fn = fn_name(env_t, env_create, Array[Type])
    let create_fn = fn_name(main_t, main_create, Array[Type])
    let ptypes: Array[Type] = [env_t]
    let id = behaviour_id(main_info, create_fn)
    let mt = msg_type(ptypes)
    (let offs, let msize) = Layout.struct_layout(mt)
    // The runtime asks Main whether it wants other defaults: its bare
    // runtime_override_defaults, given the options (RuntimeOptions).
    let o = Func("Main_runtime_override_defaults_oo", ["ptr"], "")
    o.export = true
    let ob = Builder(o)
    match Lookup.method(prog, main_t.ent, "runtime_override_defaults")
    | let rod: Method =>
      // A bare method: no receiver.
      let oargs = Array[Operand]
      if not rod.is_bare() then oargs.push(ob.c("ptr", "null")) end
      oargs.push(o.param(0))
      ob.call("", fn_name(main_t, rod, Array[Type]), oargs)
    end
    ob.ret()
    m.funcs.push(o)
    let f = Func("main", ["i32"; "ptr"; "ptr"], "i32")
    f.export = true
    let b = Builder(f)
    let argc = b.call("i32", rt("pony_init"), [f.param(0); f.param(1)])
    let ctx = b.call("ptr", rt("pony_ctx"), Array[Operand])
    let main = b.call("ptr", rt("pony_create"), [ctx; b.sym(main_info.desc())
      b.c("i1", "0")])
    b.call("", rt("ponyint_become"), [ctx; main])
    let env = b.call("ptr", rt("pony_alloc"), [ctx
      b.c("i64", env_info.size.string())])
    b.store(b.sym(env_info.desc()), env)
    b.call("ptr", env_fn, [env; argc; f.param(1); f.param(2)])
    let msg = b.call("ptr", rt("pony_alloc_msg"), [
      b.c("i32", pool_index(msize).string()); b.c("i32", id.string())])
    b.store(env, msg, try offs(3)? else 16 end)
    b.call("", rt("pony_gc_send"), [ctx; main])
    b.call("", rt("pony_traceknown"), [ctx; env; b.sym(env_info.desc())
      b.c("i32", "1")])
    b.call("", rt("pony_send_done"), [ctx])
    b.call("", rt("pony_sendv_single"), [ctx; main; msg; msg; b.c("i1", "1")])
    b.call("", rt("ponyint_become"), [ctx; b.c("ptr", "null")])
    // Primitives' _init before the actors run, their _final after.
    for info in type_order.values() do
      if info.is_primitive() then
        match special_fn(info, "_init")
        | let fi: String => b.call("", fi, [b.sym(info.inst())])
        end
      end
    end
    let ok = b.call("i1", rt("pony_start"), [b.c("i1", "0"); b.c("ptr", "null")
      b.c("ptr", "null")])
    for info in type_order.values() do
      if info.is_primitive() then
        match special_fn(info, "_final")
        | let ff: String => b.call("", ff, [b.sym(info.inst())])
        end
      end
    end
    b.call("", rt("hoof_finalise_rest"), Array[Operand])
    let fail = b.block("fail")
    let post = b.block("post")
    b.cbr(ok, post, fail)
    b.bb = fail
    let text = cstring_const("Error: couldn't start runtime!")
    b.call("i32", rt("puts"), [b.sym(text)])
    b.br(post)
    b.bb = post
    let rc = b.call("i32", rt("pony_get_exitcode"), Array[Operand])
    b.ret(b.ins("select", "i32", [ok; rc; b.c("i32", "-1")]))
    m.funcs.push(f)

primitive _IOUnlocked
  """Runtime functions that need no I/O lock around them."""
  fun apply(name: String): Bool =>
    match name
    | "pony_os_recv" | "pony_os_recv_4" | "pony_os_writev" | "pony_os_writev_4"
    | "pony_os_sendv_4" => true
    else false
    end
