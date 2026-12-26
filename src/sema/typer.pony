use "collections"
use "../syntax"

class Local
  let name: String
  var ty: Type
  let is_var: Bool
  let id: USize
  let is_param: Bool
  new create(name': String, ty': Type, is_var': Bool, id': USize,
    is_param': Bool = false)
  =>
    name = name'
    ty = ty'
    is_var = is_var'
    id = id'
    is_param = is_param'

primitive TargetKind
  fun call(): U8 => 0          // method on a value (static or dynamic)
  fun ctor(): U8 => 1          // constructor: Foo.create(...)
  fun field_read(): U8 => 2
  fun field_write(): U8 => 3
  fun tuple_elem(): U8 => 4
  fun ffi(): U8 => 5
  fun andop(): U8 => 6          // short-circuit and on Bool
  fun orop(): U8 => 7
  fun isop(): U8 => 8           // identity
  fun isntop(): U8 => 9
  fun local_read(): U8 => 10
  fun local_write(): U8 => 11
  fun prim_value(): U8 => 12   // a primitive used as a value: None
  fun type_value(): U8 => 13   // a type name only used as a receiver
  fun digest(): U8 => 14
  fun dontcare(): U8 => 15
  fun tuple_write(): U8 => 16  // (a, b) = ...
  fun method_address(): U8 => 17  // addressof obj.method: its function

class Target
  """What an expression node does, as worked out by the typer."""
  var kind: U8
  var recv: Type = TError          // receiver's static type
  var meth: (Method | None) = None
  var self_ty: (TNominal | None) = None  // concrete receiver, if known
  var meth_args: Array[Type] = Array[Type]
  var args: Array[Node] = Array[Node]
  var param_types: Array[Type] = Array[Type]
  var result: Type = TError
  var field: (Field | None) = None
  var index: USize = 0
  var name: String = ""
  var local: (Local | None) = None
  var variadic: Bool = false
  var sub: Array[Target] = Array[Target]   // e.g. array literal push calls
  // An FFI call's structs passed or returned by value (\by_value\).
  var byval: Array[Bool] = Array[Bool]
  var byval_result: Bool = false

  new create(kind': U8) => kind = kind'

class MatchBool
  """The value true or false, as an alternative a match must cover."""
  let value: Bool
  new create(value': Bool) => value = value'

class MatchTuple
  """A tuple of alternatives, one combination a match must cover."""
  let elems: Array[MatchAlt]
  new create(elems': Array[MatchAlt]) => elems = elems'

type MatchAlt is (Type | MatchBool | MatchTuple)

class CaseInfo
  """A match case, as typed: what it tests and what it binds."""
  var capture: (Local | None) = None   // `let x: T`
  var test_type: (Type | None) = None  // type the subject must have
  var value: (Node | None) = None      // value pattern, compared with eq
  var eq: (Target | None) = None
  var subs: Array[CaseInfo] = Array[CaseInfo]   // tuple patterns
  var is_tuple: Bool = false
  var subject: Type = TError            // the type matched against
  // A tuple pattern on a subject that isn't a tuple (a union holding
  // boxed tuples): the tuple type to test for and unbox to.
  var boxed: (TTuple | None) = None
  new create() => None

class Inst
  """
  One instantiation of a method: the concrete receiver type it is
  compiled for, the method, and the method's type arguments.
  """
  let self_ty: TNominal
  let meth: Method
  let meth_args: Array[Type]

  new create(self_ty': TNominal, meth': Method, meth_args': Array[Type]) =>
    self_ty = self_ty'
    meth = meth'
    meth_args = meth_args'

class Typer
  """
  Types a method body for one instantiation, recording on the side (so
  that one syntax tree serves every instantiation) the type of each
  expression, what each call or name refers to, and the locals.
  """
  let prog: Program
  let inst: Inst
  let types: MapIs[Node, Type] = MapIs[Node, Type]
  let targets: MapIs[Node, Target] = MapIs[Node, Target]
  let locals: MapIs[Node, Local] = MapIs[Node, Local]
  let cases: MapIs[Node, CaseInfo] = MapIs[Node, CaseInfo]
  // A lambda or object literal: the constructor call it stands for.
  let desugared: MapIs[Node, Node] = MapIs[Node, Node]
  // Expressions already typed, to be taken once more without typing
  // them again (a capture's value, typed to give its field a type).
  let _pretyped: MapIs[Node, Type] = MapIs[Node, Type]
  // An object literal's fields, declared in turn as locals that may
  // shadow outer ones.
  let _shadow_decls: SetIs[Node] = SetIs[Node]
  // In an object literal's field initialisers: the literal's type, and
  // whether `this` was seen there.
  var _lit_this: (TNominal | None) = None
  // Type parameters an enclosing iftype's condition makes Bools.
  let _iftype_bool: Set[String] = Set[String]
  var _lit_this_seen: Bool = false
  let choices: MapIs[Node, Bool] = MapIs[Node, Bool]   // ifdef/iftype
  let exhaustive: MapIs[Node, Bool] = MapIs[Node, Bool]  // matches
  // `x as (_, T)`: the tuple type tested for, and which elements are
  // `_` (left out of the result).
  let as_tuples: MapIs[Node, (TTuple, Array[Bool])] =
    MapIs[Node, (TTuple, Array[Bool])]
  let params: Array[Local] = Array[Local]
  let all_locals: Array[Local] = Array[Local]
  let _scopes: Array[Map[String, Local]] = Array[Map[String, Local]]
  let _tparams: Array[TypeParam] = Array[TypeParam]
  let _targs: Array[Type] = Array[Type]
  var _scope: Scope
  var result_type: Type = TError
  var checking: Bool = false
  // Checking generic code with its type parameters as themselves: where
  // a type parameter is involved, subtyping isn't yet trusted to reject.
  var abstract_params: Bool = false
  var _dead: USize = 0   // inside code after an expression that jumps away
  var _cons_caps: Bool = false   // constraints checked with capabilities
  // Definite assignment (ponyc main's verify, Shanks's ⊢ᴱ and ⊣): a local
  // declared without a value has a companion local that counts as consumed
  // until the local is assigned, so the consumed flow tracks "not yet
  // assigned on some path".
  let _unassigned: MapIs[Local, Local] = MapIs[Local, Local]
  let _decl_at: MapIs[Local, (Node, USize)] = MapIs[Local, (Node, USize)]
  let _left_unassigned: SetIs[Local] = SetIs[Local]
  let _da_reported: SetIs[Local] = SetIs[Local]
  let _loop_depths: Array[USize] = Array[USize]
  let _try_depths: Array[USize] = Array[USize]
  // A constructor's let and embed fields: a companion local that is
  // "consumed" once the field may have been assigned.
  let _field_set: Map[String, Local] = Map[String, Local]
  // Expressions whose value is used (an assignment's old value matters).
  let _used: SetIs[Node] = SetIs[Node]
  let _defaults: SetIs[Node] = SetIs[Node]   // default arguments used
  // The recover expressions being typed: how many locals there were when
  // each began (those from outside it).
  let _recover_marks: Array[USize] = Array[USize]
  var _in_try: USize = 0
  // Field consumes (ponyc's refer and verify passes): the assignments
  // being typed, innermost last; whether each could raise an error; and
  // each consumed field with the assignment that reassigns it.
  let _assign_stack: Array[Node] = Array[Node]
  let _assign_try: Array[USize] = Array[USize]     // _in_try at each
  let _assign_raised: Array[Bool] = Array[Bool]    // an error escapes it
  let _assign_raises: MapIs[Node, Bool] = MapIs[Node, Bool]
  let _field_consumes: Array[FieldConsume] = Array[FieldConsume]
  // Inside the else of a `with`'s try whose body can't raise an error: the
  // else is never reached, so its `error` doesn't make the method partial.
  var _no_raise: USize = 0
  // Locals declared without a value (counted as consumed until they get
  // one), for the message when one is read too early.
  let _undefined: SetIs[Local] = SetIs[Local]
  // For each try body being typed (innermost last): the consumed locals
  // at each point where it may raise an error, where its else starts.
  let _err_points: Array[Array[SetIs[Local]]] = Array[Array[SetIs[Local]]]
  var _loop_types: Array[Type] = Array[Type]
  // The values the breaks of the loops we are in give, innermost last,
  // and what each loop's value is wanted to be.
  let _breaks: Array[Array[Type]] = Array[Array[Type]]
  let _break_wants: Array[(Type | None)] = Array[(Type | None)]
  let _continues: Array[Bool] = Array[Bool]   // whether each loop continues
  // For each loop being typed: what was consumed when its body began, and
  // how many locals there were (those from before the loop).
  let _loop_marks: Array[(SetIs[Local], USize)] = Array[(SetIs[Local], USize)]
  var _as_receiver: Bool = false
  var raises: Bool = false             // the body can raise an error
  var _consumed: SetIs[Local] = SetIs[Local]

  new create(prog': Program, inst': Inst) =>
    prog = prog'
    inst = inst'
    let owner = inst.meth.owner
    _scope = Scope(owner.modl, owner, inst.meth)
    // Type parameters of the method's owner (perhaps a trait the
    // receiver provides) and of the method itself.
    match Lookup.owner_args(prog, inst.self_ty, owner)
    | let oa: Array[Type] =>
      Arr[TypeParam].push_all(_tparams, owner.typeparams)
      Arr[Type].push_all(_targs, oa)
    end
    if not (owner is inst.self_ty.ent) then
      Arr[TypeParam].push_all(_tparams, inst.self_ty.ent.typeparams)
      Arr[Type].push_all(_targs, inst.self_ty.args)
    end
    Arr[TypeParam].push_all(_tparams, inst.meth.typeparams)
    Arr[Type].push_all(_targs, inst.meth_args)

  fun ref resolve(n: Node): Type =>
    """A type written in the body: `this->T` is T seen as this is here."""
    let t = resolve_sig(n)
    if checking and not abstract_params then _constraints(n, t) end
    _adapt_this(t)

  fun ref resolve_arg(n: Node): Type =>
    """
    A type argument written in the body: `this->T` stays, as it does
    inside any type, so `Array[this->A!](n)` in a box method makes the
    same Array[A] whatever the receiver (as ponyc reifies it).
    """
    let t = resolve_sig(n)
    if checking and not abstract_params then _constraints(n, t) end
    t

  fun ref _constraints(at: Node, t: Type) =>
    """
    Each type argument of a nominal type must meet its parameter's
    constraint (for now ignoring capabilities, and not where type
    parameters or lambda types are involved).
    """
    match t
    | let nt: TNominal =>
      for a in nt.args.values() do _constraints(at, a) end
      if (nt.args.size() == 0) or (nt.args.size() != nt.ent.typeparams.size()) then
        return
      end
      var i: USize = 0
      while i < nt.args.size() do
        try
          let tp = nt.ent.typeparams(i)?
          let a = nt.args(i)?
          let cn = tp.node(1)?
          if (not cn.is_none()) and (not Types.has_param(a)) and not _anon_type(a) then
            let before = prog.errors.size()
            let c = Subst(prog.resolve(cn, Scope(nt.ent.modl, nt.ent, None)),
              nt.ent.typeparams, nt.args)
            if prog.errors.size() != before then
              prog.errors.truncate(before)
            elseif (not _anon_type(c)) and not Subtype.is_sub(prog, a, c, _cons_caps) then
              _err(at, "type argument is outside its constraint")
              return
            end
          end
        end
        i = i + 1
      end
    | let u: TUnion => for m in u.types.values() do _constraints(at, m) end
    | let x: TIsect => for m in x.types.values() do _constraints(at, m) end
    | let tu: TTuple => for m in tu.elems.values() do _constraints(at, m) end
    end

  fun _anon_type(t: Type): Bool =>
    match t
    | let n: TNominal =>
      if n.ent.anon_id != 0 then return true end
      for m in n.args.values() do if _anon_type(m) then return true end end
      false
    | let u: TUnion => for m in u.types.values() do if _anon_type(m) then return true end end; false
    | let x: TIsect => for m in x.types.values() do if _anon_type(m) then return true end end; false
    | let tu: TTuple => for m in tu.elems.values() do if _anon_type(m) then return true end end; false
    else false
    end

  fun ref resolve_sig(n: Node): Type =>
    """A type in the signature: `this->T` stays, for each caller to view."""
    Subst(prog.resolve(n, _scope), _tparams, _targs)

  fun ref _adapt_this(t: Type): Type =>
    match t
    | let a: TArrow =>
      match a.left
      | let _: TThis => _view(this_type(), _adapt_this(a.right))
      else t
      end
    | let u: TUnion =>
      let ts = Array[Type]
      for m in u.types.values() do ts.push(_adapt_this(m)) end
      TUnion(ts)
    | let tu: TTuple =>
      let ts = Array[Type]
      for m in tu.elems.values() do ts.push(_adapt_this(m)) end
      TTuple(ts)
    else t
    end

  fun ref _err(n: Node, msg: String) =>
    prog.err(n, msg)

  // ---- Entry ----

  fun ref signature(): (Array[Type], Type) =>
    """Parameter types and result type of the instantiated method."""
    let ps = Array[Type]
    try
      for p in inst.meth.params()?.children.values() do
        if p.id == Tk.param() then ps.push(resolve_sig(p(1)?)) end
      end
    end
    let r = method_result(inst.meth, inst.self_ty, inst.meth.cap)
    (ps, r)

  fun ref method_result(m: Method, self_ty: TNominal, cap: U8): Type =>
    match m.kind
    | Tk.k_new() =>
      TNominal(self_ty.ent, self_ty.args, m.cap, Eph.ephemeral())
    | Tk.k_be() => prog.builtin_type("None")
    else
      try
        let r = m.result()?
        if r.is_none() then prog.builtin_type("None") else resolve_sig(r) end
      else
        TError
      end
    end

  fun ref run(): Bool =>
    let errors_before = prog.errors.size()
    _push_scope()
    (let ps, let r) = signature()
    result_type = r
    try
      var i: USize = 0
      for p in inst.meth.params()?.children.values() do
        if p.id != Tk.param() then continue end
        if checking and not Bindable(ps(i)?) then
          _err(p, "illegal type for parameter")
        end
        let l = _declare(p(0)?.text, ps(i)?, false, true)
        params.push(l)
        locals(p) = l
        i = i + 1
      end
      if inst.meth.has_body() and not inst.meth.is_intrinsic() then
        let body = inst.meth.body()?
        let want: (Type | None) =
          if (inst.meth.kind == Tk.k_fun()) and
            not inst.meth.result()?.is_none() then r
          elseif (inst.meth.kind == Tk.k_new()) and
            inst.self_ty.ent.is_machine_word() then inst.self_ty
          else None end
        if want isnt None then _mark_used(body) end
        let bt = _expr(body, want)
        if checking then _check_field_consumes() end
        if checking and (want isnt None) then
          // `this->T` in the result is T seen as this is here, as the
          // body's own uses of this are (hoof adapts them eagerly; ponyc
          // keeps the arrow, and so is stricter).
          _check_sub(body, bt, _adapt_this(r), "function body isn't the result type")
        end
        if checking and raises and not inst.meth.partial() then
          let at = if inst.meth.result()?.is_none() then inst.meth.node(1)?
            else inst.meth.result()? end
          _err(at, "function signature is not marked as partial but the "
            + "function body can raise an error")
        end
        let ok = inst.meth.owner.kind
        if checking and (not raises) and inst.meth.partial()
          and (ok != Tk.k_trait()) and (ok != Tk.k_interface())
          and (Matchtype._last(body).id != Tk.k_compile_intrinsic())
        then
          _err(try inst.meth.node(5)? else body end, "function signature is "
            + "marked as partial but the function body cannot raise an error")
        end
      end
    end
    _pop_scope()
    prog.errors.size() == errors_before

  // ---- Scopes ----

  fun ref _push_scope() => _scopes.push(Map[String, Local])
  fun ref _pop_scope() => try _scopes.pop()? end

  fun ref _declare(name: String, t: Type, is_var: Bool, is_param: Bool = false)
    : Local
  =>
    let l = Local(name, t, is_var, all_locals.size(), is_param)
    all_locals.push(l)
    try _scopes(_scopes.size() - 1)?(name) = l end
    l

  fun ref _find_local(name: String): (Local | None) =>
    var i = _scopes.size()
    while i > 0 do
      i = i - 1
      try return _scopes(i)?(name)? end
    end
    None

  // ---- Helpers ----

  fun ref _set(n: Node, t: Type): Type =>
    types(n) = t
    t

  fun ref none_type(): Type => prog.builtin_type("None")
  fun ref bool_type(): Type => prog.builtin_type("Bool")

  fun ref settle(t: Type, want: (Type | None)): Type =>
    """Give an unsettled literal the type wanted, if that is a number."""
    match t
    | let l: TLit =>
      if l.resolved is None then
        match want
        | let w: Type =>
          match _number_in(w, l.is_float)
          | let n: TNominal => l.resolved = n
          end
        end
      end
    end
    t

  fun ref _number_in(w: Type, is_float: Bool): (TNominal | None) =>
    match Types.lit(w)
    | let ar: TArrow => return _number_in(ar.right, is_float)
    | let n: TNominal =>
      if n.ent.is_machine_word() and (n.ent.name != "Bool") and
        ((not is_float) or MachineWords.is_float(n.ent.name))
      then
        return TNominal(n.ent, n.args, Cap.cval())
      end
    | let u: TUnion =>
      var found: (TNominal | None) = None
      for m in u.types.values() do
        match _number_in(m, is_float)
        | let n: TNominal =>
          if found isnt None then return None end
          found = n
        end
      end
      return found
    | let i: TIsect =>
      // The one number type among the members.
      for m in i.types.values() do
        match _number_in(m, is_float)
        | let n: TNominal => return n
        end
      end
    | let p: TParam =>
      None
    end
    None

  fun ref default_lit(t: Type): Type =>
    """The type a literal gets if nothing settles it: I64 or F64."""
    match t
    | let l: TLit =>
      match l.resolved
      | let r: Type => default_lit(r)
      else
        let d = prog.builtin_type(if l.is_float then "F64" else "I64" end)
        l.resolved = d
        d
      end
    else t
    end

  fun ref _check_sub(n: Node, a: Type, b: Type, msg: String) =>
    """
    Check that a value of type `a` can be stored as a `b`.  As ponyc
    does, the target is taken as ephemeral: an iso can only be stored
    if nothing else keeps it (it was consumed or is a new value).
    """
    let b' = _target_eph(b)
    if abstract_params and (Types.has_param(a) or Types.has_param(b)) then
      return
    end
    if not Subtype.is_sub(prog, a, b', true) then
      _err(n, msg + ": " + Types.string(a) + " is not a subtype of "
        + Types.string(b))
    end

  fun _target_eph(t: Type): Type =>
    """A target as ephemeral, but one written as aliased (T!) stays so."""
    match t
    | let n: TNominal =>
      if n.eph == Eph.aliased() then n
      else TNominal(n.ent, n.args, n.cap, Eph.ephemeral()) end
    | let p: TParam =>
      if p.eph == Eph.aliased() then p
      else TParam(p.param, p.cap, Eph.ephemeral()) end
    | let u: TUnion =>
      let ts = Array[Type]
      for m in u.types.values() do ts.push(_target_eph(m)) end
      TUnion(ts)
    | let i: TIsect =>
      let ts = Array[Type]
      for m in i.types.values() do ts.push(_target_eph(m)) end
      TIsect(ts)
    | let tu: TTuple =>
      let ts = Array[Type]
      for m in tu.elems.values() do ts.push(_target_eph(m)) end
      TTuple(ts)
    else t
    end

  fun ref _auto_recover(rhs: Node, rt: Type, dest: (Type | None)): Type =>
    """
    A new object, made by a constructor whose arguments are all safe to
    write into an object of the destination's capability, can be that
    capability (ponyc's check_auto_recover_newref): `let a: A iso = A(s)`
    with A's `new ref create(s: String box)` and s a String val.
    """
    match dest
    | let d: Type =>
      match Types.lit(d)
      | let dn: TNominal =>
        var e = rhs
        while (e.id == Tk.seq()) and (e.size() == 1) do
          try e = e(0)? else break end
        end
        // A call, or a type alone (its create, called with nothing).
        if (e.id != Tk.call()) and (e.id != Tk.reference()) and (e.id != Tk.dot())
          and (e.id != Tk.qualify())
        then
          return rt
        end
        let tg = try targets(e)? else return rt end
        if tg.kind != TargetKind.ctor() then return rt end
        match rt
        | let rn: TNominal if rn.eph == Eph.ephemeral() =>
          for a in tg.args.values() do
            let at = try types(a)? else return rt end
            if not _safe_write(dn.cap, at) then return rt end
          end
          return _recovered(rt, dn.cap)
        end
      end
    end
    rt

  fun ref _safe_write(into: U8, t: Type): Bool =>
    """A value of type t may be written into an object reached as `into`."""
    match default_lit(t)
    | let n: TNominal =>
      (let c, _) = Caps.aliasing(n.cap, n.eph)
      Caps.safe_to_move(into, c, Move.write())
    | let u: TUnion =>
      for m in u.types.values() do if not _safe_write(into, m) then return false end end
      true
    | let i: TIsect =>
      for m in i.types.values() do if not _safe_write(into, m) then return false end end
      true
    | let tu: TTuple =>
      for m in tu.elems.values() do if not _safe_write(into, m) then return false end end
      true
    | let p: TParam =>
      // Each capability it may be (Shanks's W-Param).
      for m in Caps.members(p.cap).values() do
        (let c, _) = Caps.aliasing(m, p.eph)
        if not Caps.safe_to_move(into, c, Move.write()) then return false end
      end
      true
    | let a: TArrow =>
      // Each capability the arrow may have (W-Arrow).
      match (a.left, a.right)
      | (let l: TNominal, let r: TParam) => _safe_arrow(into, l.cap, l.eph, r)
      | (let l: TCapType, let r: TParam) => _safe_arrow(into, l.cap, Eph.none(), r)
      | (let l: TParam, let r: TParam) =>
        for lm in Caps.members(l.cap).values() do
          if not _safe_arrow(into, lm, l.eph, r) then return false end
        end
        true
      else _safe_write(into, a.right)
      end
    else
      false
    end

  fun _safe_arrow(into: U8, lc: U8, le: U8, r: TParam): Bool =>
    for m in Caps.members(r.cap).values() do
      (let vc, let ve) = Caps.view(lc, le, m, r.eph)
      (let c, _) = Caps.aliasing(vc, ve)
      if not Caps.safe_to_move(into, c, Move.write()) then return false end
    end
    true

  fun ref _safe_write_as(into: U8, t: Type, aliased: Bool): Bool =>
    """
    Shanks's ◁ κ τ a: a value of type t may be written into an object
    reached as `into`, as the field's new alias (aliased unless
    ephemeral) if `aliased`, else as it is.  Type parameters and arrows
    are given the benefit of the doubt.
    """
    match default_lit(t)
    | let n: TNominal =>
      let e = if aliased then
          if n.eph == Eph.ephemeral() then Eph.none() else Eph.aliased() end
        else n.eph end
      (let c, _) = Caps.aliasing(n.cap, e)
      Caps.safe_to_move(into, c, Move.write())
    | let u: TUnion =>
      for m in u.types.values() do
        if not _safe_write_as(into, m, aliased) then return false end
      end
      true
    | let i: TIsect =>
      for m in i.types.values() do
        if not _safe_write_as(into, m, aliased) then return false end
      end
      true
    | let tu: TTuple =>
      for m in tu.elems.values() do
        if not _safe_write_as(into, m, aliased) then return false end
      end
      true
    else
      true
    end

  fun ref _alias(t: Type): Type =>
    """The type of a new alias of a value of type `t`."""
    match t
    | let n: TNominal =>
      (let c, let e) = Caps.alias(n.cap, n.eph)
      TNominal(n.ent, n.args, c, e)
    | let p: TParam =>
      (let c, let e) = Caps.alias(p.cap, p.eph)
      TParam(p.param, c, e)
    | let u: TUnion =>
      let ts = Array[Type]
      for m in u.types.values() do ts.push(_alias(m)) end
      TUnion(ts)
    | let tu: TTuple =>
      let ts = Array[Type]
      for m in tu.elems.values() do ts.push(_alias(m)) end
      TTuple(ts)
    else t
    end

  fun ref _view(origin: Type, field: Type): Type =>
    """Viewpoint adaptation of a field or result type."""
    let ocap = Types.cap_of(origin)
    let oeph = match origin | let n: TNominal => n.eph else Eph.none() end
    _view_cap(ocap, oeph, field)

  fun ref _view_cap(ocap: U8, oeph: U8, t: Type): Type =>
    Types.view_cap(ocap, oeph, t)

  fun ref this_type(): TNominal =>
    let c = if inst.meth.kind == Tk.k_new() then
        if inst.self_ty.ent.kind == Tk.k_actor() then Cap.cref()
        elseif inst.meth.cap == Cap.cval() then Cap.cval()
        else Cap.cref() end
      elseif inst.meth.kind == Tk.k_be() then Cap.cref()
      else inst.meth.cap end
    TNominal(inst.self_ty.ent, inst.self_ty.args, c)

  fun ref _own_field_assign(at: Node, f: Field, rhs: Node) =>
    """
    A let or embed field of this object is assigned once, in a
    constructor, and not if it has an initialiser (as ponyc's verify).
    """
    if (not checking) or (_dead > 0) then return end
    // A right side that jumps away: the assignment never happens.
    match try types(rhs)? end | let _: TJump => return end
    // A field's initialiser, which constructors begin by assigning.
    if (at.line == f.node.line) and (at.col == f.node.col)
      and (at.source.path == f.node.source.path)
    then return end
    let what = if f.kind == Tk.flet() then "let"
      elseif f.kind == Tk.fembed() then "embed" else return end
    if inst.meth.kind != Tk.k_new() then
      _err(at, "can't assign to " + what + " field '" + f.name
        + "' outside a constructor")
    elseif not (try f.node(2)?.is_none() else true end) then
      _err(at, "can't assign to " + what + " field '" + f.name
        + "' more than once")
    elseif _loop_depths.size() > 0 then
      _err(at, "can't assign to " + what + " field '" + f.name + "' in a loop")
    else
      let g = try _field_set(f.name)? else
          let g' = Local("$set " + f.name, TError, true, all_locals.size())
          _field_set(f.name) = g'
          g'
        end
      if _consumed.contains(g) then
        _err(at, "can't assign to " + what + " field '" + f.name
          + "' more than once")
      else
        _consumed.set(g)
      end
    end

  fun ref _ctor_this(t: TNominal): Type =>
    """A constructor writes its own fields through a ref, whatever its cap."""
    if inst.meth.kind == Tk.k_new() then TNominal(t.ent, t.args, Cap.cref())
    else t end

  // ---- Expressions ----

  fun ref _expr(n: Node, want: (Type | None) = None): Type =>
    try return _pretyped.remove(n)?._2 end
    let as_recv = _as_receiver
    _as_receiver = false
    var t = _expr2(n, want)
    if not as_recv then
      match t
      | let tr: TTypeRef => t = _implicit_create(n, tr)
      end
    end
    _set(n, t)

  fun ref _recv_expr(n: Node): Type =>
    """Type an expression used as a receiver: a type name stays a type."""
    _mark_used(n)
    let r = _recv_expr1(n)
    _has_value(n, r, "a receiver")
    r

  fun ref _recv_expr1(n: Node): Type =>
    _as_receiver = true
    _expr(n)

  fun ref _implicit_create(n: Node, tr: TTypeRef): Type =>
    """A type used as a value is `Type.create()`."""
    let fake = Node(Tk.call(), n.source, n.line, n.col)
    fake.add(n)
    fake.add(Node(Tk.positionalargs(), n.source, n.line, n.col))
    fake.add(Node(Tk.namedargs(), n.source, n.line, n.col))
    fake.add(Node(Tk.none(), n.source, n.line, n.col))
    let t = _method_call(fake, n, tr, "create", Array[Type], None)
    try targets(n) = targets(fake)? end
    t

  fun ref _expr2(n: Node, want: (Type | None)): Type =>
    match n.id
    | Tk.seq() => _seq(n, want)
    | Tk.int() => settle(TLit(false), want)
    | Tk.float() => settle(TLit(true), want)
    | Tk.string() => prog.builtin_type("String", Cap.cval())
    | Tk.k_true() | Tk.k_false() => bool_type()
    | Tk.loc() =>
      match _lit_this
      | let lt: TNominal => prog.loc_override(n) = (lt.ent.name, "create")
      end
      prog.builtin_type("HoofSourceLoc", Cap.cval())
    | Tk.k_this() =>
      match _lit_this
      | let lt: TNominal =>
        prog.literal_this.set(n)
        _lit_this_seen = true
        TNominal(lt.ent, lt.args, Cap.ctag())
      else this_type()
      end
    | Tk.reference() => _reference(n, want)
    | Tk.dot() => _dot(n)
    | Tk.call() => _call(n, want)
    | Tk.assign() if n.flag => _assign(n)   // a moved subexpression (with)
    | Tk.assign() if prog.field_inits.contains(n) =>
      // A field's initialiser is its own scope: the constructor's
      // parameters and locals aren't seen there.
      let saved = Array[Map[String, Local]]
      for sc in _scopes.values() do saved.push(sc) end
      let keep = Map[String, Local]
      match _find_local("this") | let tl: Local => keep("this") = tl end
      _scopes.clear()
      _scopes.push(keep)
      let t = _assign(n)
      _scopes.clear()
      for sc in saved.values() do _scopes.push(sc) end
      t
    | Tk.assign() =>
      _assign_stack.push(n)
      _assign_try.push(_in_try)
      _assign_raised.push(false)
      let t = _assign(n)
      try _assign_stack.pop()? end
      try _assign_try.pop()? end
      _assign_raises(n) = try _assign_raised.pop()? else false end
      t
    | Tk.k_let() | Tk.k_var() => _declare_only(n)
    | Tk.tuple() => _tuple(n, want)
    | Tk.k_if() => _if(n, want)
    | Tk.k_ifdef() => _ifdef(n, want)
    | Tk.k_iftype() => _iftype(n, want)
    | Tk.k_while() => _while(n, want)
    | Tk.k_repeat() => _repeat(n, want)
    | Tk.k_for() => _for(n, want)
    | Tk.k_match() => _match(n, want)
    | Tk.k_try() => _try(n, want)
    | Tk.k_recover() => _recover(n, want)
    | Tk.k_consume() => _consume(n)
    | Tk.k_return() =>
      let rt = _return(n)
      _exit(0)
      rt
    | Tk.k_break() =>
      let bw = try _break_wants(_break_wants.size() - 1)? else None end
      // A break with no value runs the loop's else clause, which gives
      // the value (None without one), as ponyc.
      try
        if not n(0)?.is_none() then
          let bt = _expr(n(0)?, bw)
          try _breaks(_breaks.size() - 1)?.push(bt) end
        else
          try _continues(_continues.size() - 1)? = true end
        end
      end
      if _assign_stack.size() == 0 then _loop_exit(n) end
      _exit(try _loop_depths(_loop_depths.size() - 1)? else 0 end)
      TJump
    | Tk.k_continue() =>
      try _continues(_continues.size() - 1)? = true end
      if _assign_stack.size() == 0 then _loop_exit(n) end
      _exit(try _loop_depths(_loop_depths.size() - 1)? else 0 end)
      TJump
    | Tk.k_error() =>
      _may_raise()
      TJump
    | Tk.k_compile_error() =>
      _err(n, try "compile error: " + n(0)?(0)?.text else "compile error" end)
      TJump
    | Tk.k_compile_intrinsic() => TJump
    | Tk.k_as() => _as(n)
    | Tk.k_not() => _unary(n, "op_not", want)
    | Tk.neg() if try (n(0)?.id == Tk.int()) or (n(0)?.id == Tk.float())
        else false end =>
      // A negative literal is a literal, settled by its context like any.
      try _expr(n(0)?, want) else TError end
    | Tk.neg() => _unary(n, "neg", want)
    | Tk.neg_tilde() => _unary(n, "neg_unsafe", want)
    | Tk.k_digestof() =>
      try _expr(n(0)?) end
      prog.builtin_type("USize")
    | Tk.k_addressof() =>
      // `addressof obj.f`, f a method: the address of its function, which
      // takes the receiver first (for C callbacks).
      try
        var x = n(0)?
        // `addressof m`, m a method of this: `addressof this.m`.
        if (x.id == Tk.reference()) and (_find_local(x.text) is None)
          and (inst.self_ty.ent.field(x.text) is None)
          and (Lookup.method(prog, inst.self_ty.ent, x.text) isnt None)
        then
          let d = Node(Tk.dot(), x.source, x.line, x.col)
          d.add(Node(Tk.k_this(), x.source, x.line, x.col))
          d.add(Node(Tk.id(), x.source, x.line, x.col, x.text))
          n.children(0)? = d
          x = d
        end
        if x.id == Tk.dot() then
          let rt = _expr(x(0)?)
          let name = x(1)?.text
          match Types.lit(_see_through(rt))
          | let rn: TNominal =>
            var is_field = false
            for f in rn.ent.fields.values() do if f.name == name then is_field = true end end
            match Lookup.method(prog, rn.ent, name)
            | let m: Method if not is_field =>
              let tg = Target(TargetKind.method_address())
              tg.recv = rt
              tg.meth = Lookup.select(prog, m, rn, Array[Type])
              tg.self_ty = rn
              targets(n) = tg
              return match want
                | let w: Type => w
                else
                  match prog.builtin_entity("Pointer")
                  | let pe: Entity => TNominal(pe, [none_type()], Cap.ctag())
                  else TError
                  end
                end
            end
          end
        end
      end
      // The address of a local or field, for FFI: a Pointer to it.
      let at = try _expr(n(0)?) else TError end
      match prog.builtin_entity("Pointer")
      | let pe: Entity => TNominal(pe, [at], Cap.cref())
      else TError
      end
    | Tk.fficall() => _ffi(n, want)
    | Tk.array() => _array(n, want)
    | Tk.qualify() => _qualify_value(n)
    | Tk.dontcare() =>
      targets(n) = Target(TargetKind.dontcare())
      if checking and _used.contains(n) then _err(n, "can't read from '_'") end
      TError
    | Tk.lambda() | Tk.barelambda() => _lambda(n, want)
    | Tk.k_object() => _object(n)
    | Tk.k_with() => _with(n, want)
    else
      if Tk.is_binop(n.id) then
        _binop(n, want)
      else
        _err(n, "not supported yet: " + Names(n.id))
        TError
      end
    end


  // ---- Anonymous types: lambdas and object literals ----
  //
  // As ponyc's expr_lambda and expr_object: a lambda is an object literal
  // with a field for each capture and an apply method; an object literal
  // is a new class (a primitive if it has no fields, an actor if it has
  // behaviours), generic over the type parameters in scope, whose
  // constructor takes the fields' values, and which also captures the
  // locals (and fields) its methods use.  As hoof types each instance on
  // its own, the class is made once per literal and instance.

  fun ref _cap_node(c: U8, at: Node): Node =>
    let k = match c
      | Cap.ciso() => Tk.c_iso() | Cap.ctrn() => Tk.c_trn()
      | Cap.cref() => Tk.c_ref() | Cap.cval() => Tk.c_val()
      | Cap.cbox() => Tk.c_box() | Cap.ctag() => Tk.c_tag()
      else Tk.none()
      end
    Node(k, at.source, at.line, at.col)

  fun ref _sanitise(t: Type): Type =>
    """A capture's type as a field's: not ephemeral."""
    match default_lit(t)
    | let tn: TNominal if tn.eph == Eph.ephemeral() =>
      TNominal(tn.ent, tn.args, tn.cap, Eph.none())
    else default_lit(t)
    end

  fun ref _inst_key(): String =>
    var k: String = Types.string(inst.self_ty) + "." + inst.meth.name
    for a in inst.meth_args.values() do k = k + "," + Types.string(a) end
    k

  fun ref _lambda(n: Node, want: (Type | None)): Type =>
    // [cap, name, typeparams, params, captures, return, partial, body,
    //  objcap]
    try
      let src = n.source
      let is_bare = n.id == Tk.barelambda()
      let fn_name = if n(1)?.is_none() then "apply" else n(1)?.text end
      // The lambda type the context expects, if just one: its method
      // gives untyped parameters, the result and the capabilities.
      var w_meth: (Method | None) = None
      var w_ty: (TNominal | None) = None
      var several = false
      match want
      | let wt: Type =>
        let ms = match Types.lit(wt) | let u: TUnion => u.types else [wt] end
        for m in ms.values() do
          match Types.lit(m)
          | let tn: TNominal if tn.ent.kind == Tk.k_interface() =>
            match Lookup.method(prog, tn.ent, fn_name)
            // Among several, only one with as many parameters (ponyc's
            // filter; it also compares capabilities).
            | let am: Method if (ms.size() == 1) or
              (try am.params()?.size() == n(3)?.size() else false end)
            =>
              if w_meth is None then w_meth = am; w_ty = tn else several = true end
            end
          end
        end
      end
      if several then w_meth = None; w_ty = None end
      var wptypes = Array[Type]
      var wresult: (Type | None) = None
      match (w_meth, w_ty)
      | (let am: Method, let tn: TNominal) =>
        wptypes = _param_types(am, tn, Array[Type])
        wresult = _sig_result(am, tn, Array[Type])
      end
      // Captures: fields of the object.
      let fields = Array[(String, Node, Node, U16)]
      if not n(4)?.is_none() then
        for c in n(4)?.children.values() do
          if c.id == Tk.k_this() then
            _err(c, "not supported yet: capturing this")
            return TError
          end
          let name = c(0)?.text
          let arg = if c(2)?.is_none() then
              Node(Tk.reference(), src, c.line, c.col, name)
            else c(2)? end
          let tnode = if name == "_" then Node(Tk.none(), src, c.line, c.col)
            elseif c(1)?.is_none() then
              let at = _expr(arg)
              _pretyped(arg) = at
              prog.resolved_node(_sanitise(at), c)
            else c(1)? end
          // `_ = e`: e is evaluated in turn, and not kept.
          fields.push((name, tnode, arg, Tk.fvar()))
        end
      end
      // The apply method.
      let ps = Node(Tk.params(), src, n.line, n.col)
      var i: USize = 0
      for p in n(3)?.children.values() do
        let np = Node(Tk.param(), src, p.line, p.col)
        np.add(p(0)?)
        if p(1)?.is_none() then
          match try wptypes(i)? end
          | let t: Type => np.add(prog.resolved_node(t, p))
          else
            _err(p, "a lambda parameter must specify a type or be inferable "
              + "from context")
            return TError
          end
        else
          np.add(p(1)?)
        end
        np.add(p(2)?)
        ps.add(np)
        i = i + 1
      end
      let ret = if n(5)?.is_none() then
          match wresult
          | let r: Type => prog.resolved_node(r, n)
          else n(5)?
          end
        else n(5)? end
      let rcap = if is_bare then Node(Tk.none(), src, n.line, n.col)
        elseif n(0)?.is_none() then
          match w_meth | let am: Method => _cap_node(am.cap, n) else n(0)? end
        else n(0)? end
      let ocap = if n(8)?.is_none() then
          match w_ty | let tn: TNominal => _cap_node(tn.cap, n) else n(8)? end
        else n(8)? end
      let f = Node(Tk.k_fun(), src, n.line, n.col)
      f.flag = is_bare
      f.add(rcap)
      f.add(Node(Tk.id(), src, n.line, n.col, fn_name))
      f.add(n(2)?)
      f.add(ps)
      f.add(ret)
      f.add(n(6)?)
      f.add(n(7)?)
      f.add(Node(Tk.none(), src, n.line, n.col))
      // ponyc's name for it: {(U8, String): Bool ?}.
      var nice: String = if is_bare then "@{(" else "{(" end
      var first = true
      for p in ps.children.values() do
        if not first then nice = nice + ", " end
        first = false
        nice = nice + Types.string(resolve(p(1)?))
      end
      nice = nice + ")"
      if not ret.is_none() then nice = nice + ": " + Types.string(resolve(ret)) end
      if not n(6)?.is_none() then nice = nice + " ?" end
      nice = nice + "}"
      let lt = _anon(n, if is_bare then Node(Tk.none(), src, n.line, n.col) else ocap end,
        Node(Tk.none(), src, n.line, n.col), fields, [f], nice)
      if is_bare then
        match Types.lit(lt) | let tn: TNominal => tn.ent.bare = true end
      end
      lt
    else
      TError
    end


  fun ref _partial_app(n: Node, f: Node, tas: (Node | None),
    want: (Type | None)): Type
  =>
    """
    `recv~m[T](a)` is, as ponyc's partial_application, the lambda
    `{(b: B = default)($0 = recv, a = a): R ? => $0.m[T](a, consume b)}`:
    the receiver and the arguments given are captured, those left out
    are its parameters.
    """
    try
      let src = n.source
      let recv = f(0)?
      let name = f(1)?.text
      let rt = _recv_expr(recv)
      let is_type = match rt | let _: TTypeRef => true else false end
      if not is_type then _pretyped(recv) = rt end
      let targs = Array[Type]
      match tas
      | let tn: Node => for a in tn.children.values() do targs.push(resolve_arg(a)) end
      end
      (let m, let sig_self) = match _find_method(n, _see_through(default_lit(rt)), name)
        | (let m': Method, let s': TNominal) => (m', s')
        else return TError
        end
      let ptypes = _param_types(m, sig_self, targs)
      let pnodes = Array[Node]
      for p in m.params()?.children.values() do
        if p.id == Tk.param() then pnodes.push(p) end
      end
      // The arguments given, by position (named ones put in place).
      let given = Array[(Node | None)].init(None, pnodes.size())
      var i: USize = 0
      if not n(1)?.is_none() then
        for a in n(1)?.children.values() do
          if i >= pnodes.size() then
            _err(a, "too many arguments")
            return TError
          end
          given(i)? = a
          i = i + 1
        end
      end
      if not n(2)?.is_none() then
        for na in n(2)?.children.values() do
          var found = false
          var k: USize = 0
          for p in pnodes.values() do
            if p(0)?.text == na(0)?.text then given(k)? = na(1)?; found = true end
            k = k + 1
          end
          if not found then _err(na, "not a parameter name"); return TError end
        end
      end
      // A bare method: a bare lambda calling it through its type (it has
      // no receiver to keep); the receiver is made for its effects.
      var none_given = true
      for gv in given.values() do if gv isnt None then none_given = false end end
      // `f~apply()` of a bare lambda: the bare lambda itself.
      if sig_self.ent.bare and none_given and (not is_type) then
        desugared(n) = recv
        return _expr(recv, want)
      end
      if m.is_bare() and none_given and (m.typeparams.size() == 0) then
        let blps = Node(Tk.params(), src, n.line, n.col)
        let bargs = Node(Tk.positionalargs(), src, n.line, n.col)
        var bi: USize = 0
        for p in pnodes.values() do
          let bp = Node(Tk.param(), src, p.line, p.col)
          bp.add(p(0)?)
          bp.add(prog.resolved_node(_sanitise(try ptypes(bi)? else TError end), p))
          bp.add(Node(Tk.none(), src, p.line, p.col))
          blps.add(bp)
          bargs.add(Node(Tk.reference(), src, p.line, p.col, p(0)?.text))
          bi = bi + 1
        end
        let bd = Node(Tk.dot(), src, n.line, n.col)
        bd.add(Node(Tk.reference(), src, n.line, n.col, sig_self.ent.name))
        bd.add(Node(Tk.id(), src, n.line, n.col, name))
        let bc = Node(Tk.call(), src, n.line, n.col)
        bc.add(bd)
        bc.add(if bargs.size() > 0 then bargs else Node(Tk.none(), src, n.line, n.col) end)
        bc.add(Node(Tk.none(), src, n.line, n.col))
        bc.add(if m.partial() then Node(Tk.question_mark(), src, n.line, n.col)
          else Node(Tk.none(), src, n.line, n.col) end)
        let bbody = Node(Tk.seq(), src, n.line, n.col)
        bbody.add(bc)
        let bl = Node(Tk.barelambda(), src, n.line, n.col)
        bl.add(Node(Tk.none(), src, n.line, n.col))
        bl.add(Node(Tk.none(), src, n.line, n.col))
        bl.add(Node(Tk.none(), src, n.line, n.col))
        bl.add(blps)
        bl.add(Node(Tk.none(), src, n.line, n.col))
        bl.add(prog.resolved_node(_sanitise(_sig_result(m, sig_self, targs)), n))
        bl.add(if m.partial() then Node(Tk.question_mark(), src, n.line, n.col)
          else Node(Tk.none(), src, n.line, n.col) end)
        bl.add(bbody)
        bl.add(Node(Tk.none(), src, n.line, n.col))
        if is_type then
          let bt = _lambda(bl, want)
          try desugared(n) = desugared(bl)? end
          return bt
        end
        let bs = Node(Tk.seq(), src, n.line, n.col)
        bs.add(recv)
        bs.add(bl)
        let bt = _expr(bs, want)
        desugared(n) = bs
        return bt
      end
      let rname = "$recv"
      let caps = Node(Tk.lambdacaptures(), src, n.line, n.col)
      let given_caps = MapIs[Node, Node]
      var recv_cap: (Node | None) = None
      if not is_type then
        let c = Node(Tk.lambdacapture(), src, n.line, n.col)
        c.add(Node(Tk.id(), src, n.line, n.col, rname))
        c.add(Node(Tk.none(), src, n.line, n.col))
        c.add(recv)
        recv_cap = c
      end
      let lps = Node(Tk.params(), src, n.line, n.col)
      let cargs = Node(Tk.positionalargs(), src, n.line, n.col)
      var any_ref = false
      i = 0
      for p in pnodes.values() do
        let pname = p(0)?.text
        match given(i)?
        | let a: Node =>
          // Typed as the parameter (ponyc checks the arguments first).
          // Named apart from the caller's locals, which later arguments
          // may read.
          let cname: String = "$p" + i.string() + "_" + pname
          let c = Node(Tk.lambdacapture(), src, a.line, a.col)
          c.add(Node(Tk.id(), src, a.line, a.col, cname))
          c.add(prog.resolved_node(_sanitise(try ptypes(i)? else TError end), a))
          c.add(a)
          given_caps(a) = c
          cargs.add(Node(Tk.reference(), src, a.line, a.col, cname))
        else
          let lp = Node(Tk.param(), src, p.line, p.col)
          lp.add(Node(Tk.id(), src, p.line, p.col, pname))
          lp.add(prog.resolved_node(_sanitise(try ptypes(i)? else TError end), p))
          lp.add(p(2)?)
          lps.add(lp)
          let cons = Node(Tk.k_consume(), src, p.line, p.col)
          cons.add(Node(Tk.none(), src, p.line, p.col))
          cons.add(Node(Tk.reference(), src, p.line, p.col, pname))
          cargs.add(cons)
        end
        i = i + 1
      end
      // The captures: the arguments given, in the order written, then the
      // receiver (as ponyc evaluates them).
      let ordered = Array[Node]
      if not n(1)?.is_none() then for a in n(1)?.children.values() do ordered.push(a) end end
      if not n(2)?.is_none() then for na in n(2)?.children.values() do ordered.push(na(1)?) end end
      for a in ordered.values() do
        try caps.add(given_caps(a)?) end
      end
      match recv_cap | let rc: Node => caps.add(rc) end
      // The apply method needs a ref receiver if the receiver or an
      // argument given can't be used through box.
      if (not is_type) and (m.kind != Tk.k_new()) then
        match Types.lit(default_lit(rt))
        | let tn: TNominal =>
          (let vc, _) = Caps.view(Cap.cbox(), Eph.none(), tn.cap, Eph.none())
          if not Caps.sub(vc, Eph.none(), m.cap, Eph.none()) then any_ref = true end
        end
      end
      // The call in the body.
      var callee: Node = if is_type then
          let d = Node(Tk.dot(), src, n.line, n.col)
          d.add(recv)
          d.add(Node(Tk.id(), src, n.line, n.col, name))
          d
        else
          let d = Node(Tk.dot(), src, n.line, n.col)
          d.add(Node(Tk.reference(), src, n.line, n.col, rname))
          d.add(Node(Tk.id(), src, n.line, n.col, name))
          d
        end
      match tas
      | let tn: Node =>
        let q = Node(Tk.qualify(), src, n.line, n.col)
        q.add(callee)
        q.add(tn)
        callee = q
      end
      let partial = if m.partial() then Node(Tk.question_mark(), src, n.line, n.col)
        else Node(Tk.none(), src, n.line, n.col) end
      let call = Node(Tk.call(), src, n.line, n.col)
      call.add(callee)
      call.add(if cargs.size() > 0 then cargs else Node(Tk.none(), src, n.line, n.col) end)
      call.add(Node(Tk.none(), src, n.line, n.col))
      call.add(partial)
      let body = Node(Tk.seq(), src, n.line, n.col)
      body.add(call)
      let l = Node(Tk.lambda(), src, n.line, n.col)
      l.add(_cap_node(if any_ref then Cap.cref() else Cap.cbox() end, n))
      l.add(Node(Tk.none(), src, n.line, n.col))
      l.add(Node(Tk.none(), src, n.line, n.col))
      l.add(lps)
      l.add(caps)
      l.add(prog.resolved_node(_sanitise(_sig_result(m, sig_self, targs)), n))
      l.add(partial)
      l.add(body)
      l.add(Node(Tk.none(), src, n.line, n.col))
      let t = _lambda(l, want)
      try desugared(n) = desugared(l)? end
      t
    else
      TError
    end


  fun ref _with(n: Node, want: (Type | None)): Type =>
    """
    `with x = e do body end` is, as ponyc's sugar_with (a disposing
    block), `let $w = e; try (let x = $w; body) else error
    then $w.dispose() end`: dispose runs however the body ends (a return
    inside it excepted, for now), in the reverse order of the bindings.
    The bindings' initialisers run last first, as ponyc 0.78.2's do.
    """
    try
      let src = n.source
      let seq = Node(Tk.seq(), src, n.line, n.col)
      let inner = Node(Tk.seq(), src, n.line, n.col)
      let temps = Array[String]
      var k: USize = 0
      for w in n(0)?.children.values() do
        k = k + 1
        let id = w(0)?
        if (id.id != Tk.id()) and (id.id != Tk.dontcare()) then
          _err(id, "not supported yet: destructuring in 'with'")
          return TError
        end
        let tmp: String = "$with" + n.line.string() + "_" + n.col.string() + "_" + k.string()
        temps.push(tmp)
        let a = Node(Tk.assign(), src, w.line, w.col)
        a.flag = true   // a moved subexpression: not one a field consume pairs with
        let d = Node(Tk.k_let(), src, w.line, w.col)
        d.add(Node(Tk.id(), src, w.line, w.col, tmp))
        d.add(Node(Tk.none(), src, w.line, w.col))
        a.add(d)
        a.add(w(1)?)
        // Last first, as ponyc 0.78.2's sugar_with (ast_add puts each in
        // front): `with b = .., c = ..` makes c, then b.
        seq.children.unshift(a)
        if id.id == Tk.id() then
          let b = Node(Tk.assign(), src, w.line, w.col)
          let bd = Node(Tk.k_let(), src, w.line, w.col)
          bd.add(Node(Tk.id(), src, w.line, w.col, id.text))
          bd.add(Node(Tk.none(), src, w.line, w.col))
          b.add(bd)
          b.add(Node(Tk.reference(), src, w.line, w.col, tmp))
          inner.add(b)
        end
      end
      inner.add(n(1)?)
      let disposes = {(at: Node): Node =>
        let ds = Node(Tk.seq(), at.source, at.line, at.col)
        var i = temps.size()
        while i > 0 do
          i = i - 1
          let c = Node(Tk.call(), at.source, at.line, at.col)
          let dot = Node(Tk.dot(), at.source, at.line, at.col)
          dot.add(Node(Tk.reference(), at.source, at.line, at.col, try temps(i)? else "" end))
          dot.add(Node(Tk.id(), at.source, at.line, at.col, "dispose"))
          c.add(dot)
          c.add(Node(Tk.none(), at.source, at.line, at.col))
          c.add(Node(Tk.none(), at.source, at.line, at.col))
          c.add(Node(Tk.none(), at.source, at.line, at.col))
          ds.add(c)
        end
        ds } ref
      // An error: the then clause disposes as it leaves.
      let els = Node(Tk.seq(), src, n.line, n.col)
      els.add(Node(Tk.k_error(), src, n.line, n.col))
      let t = Node(Tk.k_try(), src, n.line, n.col)
      t.flag = true
      t.add(inner)
      t.add(els)
      t.add(disposes(n))
      seq.add(t)
      desugared(n) = seq
      return _expr(seq, want)
    end
    TError



  fun ref _dwant(lhs: Node): TTuple =>
    """The types a destructuring's targets expect (TError: nothing)."""
    let ts = Array[Type]
    for el in lhs.children.values() do
      var inner = el
      try
        while (inner.id == Tk.seq()) and (inner.size() == 1) do inner = inner(0)? end
      end
      let t: Type = try
          match inner.id
          | Tk.k_let() | Tk.k_var() =>
            if inner(1)?.is_none() then TError else resolve(inner(1)?) end
          | Tk.reference() =>
            match _find_local(inner.text)
            | let l: Local => l.ty
            else
              match inst.self_ty.ent.field(inner.text)
              | let f: Field =>
                Subst(prog.resolve(f.node(1)?, Scope(inst.self_ty.ent.modl,
                  inst.self_ty.ent, None)), inst.self_ty.ent.typeparams,
                  inst.self_ty.args)
              else TError
              end
            end
          | Tk.dot() =>
            match Types.lit(_see_through(default_lit(_peek(inner(0)?))))
            | let tn: TNominal =>
              match tn.ent.field(inner(1)?.text)
              | let f: Field =>
                Subst(prog.resolve(f.node(1)?, Scope(tn.ent.modl, tn.ent, None)),
                  tn.ent.typeparams, tn.args)
              else TError
              end
            else TError
            end
          | Tk.tuple() => _dwant(inner)
          else TError
          end
        else TError end
      ts.push(t)
    end
    TTuple(ts)

  fun ref _peek(n: Node): Type =>
    """The type of a target's receiver, without typing it (a local's)."""
    match n.id
    | Tk.reference() =>
      match _find_local(n.text) | let l: Local => return l.ty end
    | Tk.k_this() => return this_type()
    end
    TError

  fun ref _dtargets(lhs: Node, tt: TTuple) =>
    """The targets of a destructuring assignment, element by element."""
    var i: USize = 0
    for el in lhs.children.values() do
      try _dtarget(el, tt.elems(i)?)? end
      i = i + 1
    end

  fun ref _dtarget(t: Node, et: Type) ? =>
    """
    One target: a new local, a local, a field of this or of another
    object, `_`, or a nested tuple of targets (in parentheses or not).
    """
    var inner = t
    while (inner.id == Tk.seq()) and (inner.size() == 1) do inner = inner(0)? end
    match inner.id
    | Tk.k_let() | Tk.k_var() =>
      let decl: Type = if inner(1)?.is_none() then default_lit(et)
        else resolve(inner(1)?) end
      let l = _declare(inner(0)?.text, decl, inner.id == Tk.k_var())
      locals(inner) = l
      types(inner) = decl
    | Tk.reference() =>
      match _find_local(inner.text)
      | let l: Local =>
        locals(inner) = l
        _assigned(l)
      else
        // A field of this object.
        match inst.self_ty.ent.field(inner.text)
        | let f: Field =>
          let ftg = Target(TargetKind.field_write())
          ftg.self_ty = inst.self_ty
          ftg.field = f
          ftg.result = try
              Subst(prog.resolve(f.node(1)?, Scope(inst.self_ty.ent.modl,
                inst.self_ty.ent, None)), inst.self_ty.ent.typeparams,
                inst.self_ty.args)
            else TError end
          targets(inner) = ftg
        else _err(inner, "can only destructure into locals and fields")
        end
      end
    | Tk.dot() =>
      // A field of another object: `(p.a, n) = ...`.
      let recv_t = _expr(inner(0)?)
      match Types.lit(_see_through(default_lit(recv_t)))
      | let tn: TNominal =>
        match tn.ent.field(inner(1)?.text)
        | let f: Field =>
          let ftg = Target(TargetKind.field_write())
          ftg.self_ty = tn
          ftg.recv = recv_t
          ftg.field = f
          ftg.result = try
              Subst(prog.resolve(f.node(1)?, Scope(tn.ent.modl, tn.ent, None)),
                tn.ent.typeparams, tn.args)
            else TError end
          targets(inner) = ftg
          if checking then
            _check_sub(inner, et, ftg.result,
              "right side must be a subtype of left side")
          end
        else _err(inner, "can't find field '" + inner(1)?.text + "'")
        end
      else _err(inner, "can only destructure into locals and fields")
      end
    | Tk.dontcare() => None
    | Tk.tuple() =>
      match tuple_view(et, inner.size())
      | let nt: TTuple => _dtargets(inner, nt)
      else _err(inner, "right side isn't a tuple")
      end
    else _err(inner, "can only destructure into locals and fields")
    end

  fun ref _object(n: Node): Type =>
    // [cap, provides, members]
    if checking then
      try
        if not n(1)?.is_none() then
          for pn in n(1)?.children.values() do
            let before = prog.errors.size()
            let pt = resolve(pn)
            if prog.errors.size() != before then continue end
            if not SyntaxChecks._provides_ok(pt) then
              _err(pn, "invalid provides type. Can only be interfaces, traits "
                + "and intersects of those.")
            end
          end
        end
      end
    end
    try
      let fields = Array[(String, Node, Node, U16)]
      let methods = Array[Node]
      for m in n(2)?.children.values() do
        match m.id
        | Tk.fvar() | Tk.flet() | Tk.fembed() =>
          if m(2)?.is_none() then
            _err(m, "object literal fields must be initialised")
            return TError
          end
          fields.push((m(0)?.text, m(1)?, m(2)?, m.id))
        else
          methods.push(m)
        end
      end
      _anon(n, n(0)?, n(1)?, fields, methods, "object literal")
    else
      TError
    end

  fun ref _declared_names(n: Node, out: Set[String]) =>
    """Names a method declares: parameters and locals, anywhere in it."""
    match n.id
    | Tk.k_let() | Tk.k_var() | Tk.param() | Tk.lambdacapture() =>
      try out.set(n(0)?.text) end
    end
    for c in n.children.values() do _declared_names(c, out) end

  fun ref _free_names(n: Node, out: Array[Node]) =>
    if n.id == Tk.reference() then out.push(n) end
    for c in n.children.values() do _free_names(c, out) end

  fun ref _anon(n: Node, ocap: Node, provides: Node,
    fields: Array[(String, Node, Node, U16)], methods: Array[Node],
    nice: String): Type
  =>
    let src = n.source
    let nexplicit = fields.size()
    // Free variables of the methods become fields too.
    let own = Set[String]
    for (fname, _, _, _) in fields.values() do own.set(fname) end
    // The literal's own methods, and those it inherits, are not captured
    // (a call names the method, not a local of the same name).
    for m in methods.values() do try own.set(m(1)?.text) end end
    if not provides.is_none() then
      try
        let pts = match Types.lit(resolve(provides(0)?))
          | let pi: TIsect => pi.types
          | let pt: Type => [pt]
          end
        for pt in pts.values() do
          match Types.lit(pt)
          | let pn: TNominal =>
            for pm in Lookup.all_methods(prog, pn.ent).values() do own.set(pm.name) end
          end
        end
      end
    end
    for m in methods.values() do
      let declared = Set[String]
      _declared_names(m, declared)
      let refs = Array[Node]
      try _free_names(m(6)?, refs) end
      for r in refs.values() do
        let name = r.text
        if own.contains(name) or declared.contains(name) then continue end
        let outer = (_find_local(name) isnt None) or
          ((inst.self_ty.ent.field(name) isnt None) and
            (inst.meth.kind != Tk.k_new()))
        if not outer then continue end
        own.set(name)
        let arg = Node(Tk.reference(), src, r.line, r.col, name)
        let at = _expr(arg)
        _pretyped(arg) = at
        fields.push((name, prog.resolved_node(_sanitise(at), r), arg,
          Tk.fvar()))
      end
    end
    var has_be = false
    for m in methods.values() do if m.id == Tk.k_be() then has_be = true end end
    let oc = Cap.from_tk(ocap.id)
    let kind = if has_be then Tk.k_actor()
      elseif (fields.size() == 0) and ((oc == Cap.none()) or (oc == Cap.ctag())
        or (oc == Cap.cbox()) or (oc == Cap.cval())) then Tk.k_primitive()
      else Tk.k_class() end
    let cap = if kind == Tk.k_actor() then
        if (oc != Cap.none()) and (oc != Cap.ctag()) then
          _err(ocap, "object literals with behaviours are actors and so "
            + "must have tag capability")
        end
        Cap.ctag()
      elseif kind == Tk.k_primitive() then Cap.cval()
      else oc end
    let key: String = n.pos() + "@" + _inst_key()
    let e = try prog.anon_cache(key)? else
        let def = Node(kind, src, n.line, n.col)
        def.add(Node(Tk.id(), src, n.line, n.col, nice))
        def.add(if kind == Tk.k_class() then _cap_node(cap, n)
          else Node(Tk.none(), src, n.line, n.col) end)
        def.add(prog.typeparams_node(_tparams, n))
        def.add(provides)
        let ms = Node(Tk.members(), src, n.line, n.col)
        let ctor = Node(Tk.k_new(), src, n.line, n.col)
        ctor.add(if kind == Tk.k_actor() then Node(Tk.none(), src, n.line, n.col)
          else _cap_node(cap, n) end)
        ctor.add(Node(Tk.id(), src, n.line, n.col, "create"))
        ctor.add(Node(Tk.none(), src, n.line, n.col))
        let cps = Node(Tk.params(), src, n.line, n.col)
        let body = Node(Tk.seq(), src, n.line, n.col)
        var k: USize = 0
        for (fname, tnode, _, fkind) in fields.values() do
          if fname == "_" then continue end
          k = k + 1
          let fd = Node(fkind, src, n.line, n.col)
          fd.add(Node(Tk.id(), src, n.line, n.col, fname))
          fd.add(tnode)
          fd.add(Node(Tk.none(), src, n.line, n.col))
          ms.add(fd)
          let pname: String = "$" + k.string()
          let cp = Node(Tk.param(), src, n.line, n.col)
          cp.add(Node(Tk.id(), src, n.line, n.col, pname))
          cp.add(tnode)
          cp.add(Node(Tk.none(), src, n.line, n.col))
          cps.add(cp)
          let asg = Node(Tk.assign(), src, n.line, n.col)
          asg.add(Node(Tk.reference(), src, n.line, n.col, fname))
          let cons = Node(Tk.k_consume(), src, n.line, n.col)
          cons.add(Node(Tk.none(), src, n.line, n.col))
          cons.add(Node(Tk.reference(), src, n.line, n.col, pname))
          asg.add(cons)
          body.add(asg)
        end
        body.add(Node(Tk.k_true(), src, n.line, n.col))
        ctor.add(cps)
        ctor.add(Node(Tk.none(), src, n.line, n.col))
        ctor.add(Node(Tk.none(), src, n.line, n.col))
        ctor.add(body)
        ctor.add(Node(Tk.none(), src, n.line, n.col))
        for m in methods.values() do ms.add(m) end
        ms.add(ctor)
        def.add(ms)
        let made = prog.anon_entity(def, inst.meth.owner.modl)
        prog.anon_cache(key) = made
        if checking then
          let self_ty = TNominal(made, _targs.clone(), made.defcap)
          for m in made.method_order.values() do
            if (m.typeparams.size() > 0) or not m.has_body() then continue end
            let t = Typer(prog, Inst(self_ty, m, Array[Type]))
            t.checking = true
            t.run()
          end
        end
        made
      end
    // `Anon[A...].create(field values...)`.
    let ty = TNominal(e, _targs.clone(), e.defcap)
    let recv = Node(Tk.reference(), src, n.line, n.col)
    types(recv) = TTypeRef(ty)
    let call = Node(Tk.call(), src, n.line, n.col)
    call.add(recv)
    let args = Node(Tk.positionalargs(), src, n.line, n.col)
    // The literal's own fields are set in turn, each initialiser seeing
    // the fields before it (and outer locals the rest): locals of the
    // fields' names, in a scope of their own, passed to the constructor.
    let seqn = Node(Tk.seq(), src, n.line, n.col)
    // An actor literal's initialisers run in its constructor (a class
    // literal's where it is): an outer local one assigns is the actor's
    // copy of it (captured, in ponyc), so a local copy comes first; and
    // `this` is the new actor, `__loc` in its `create`.
    let in_ctor = e.kind == Tk.k_actor()
    let fnames = Set[String]
    for (fname, _, _, _) in fields.values() do fnames.set(fname) end
    let assigned = Array[Node]
    var ai: USize = 0
    for (_, _, arg, _) in fields.values() do
      if in_ctor and (ai < nexplicit) then _assigned_names(arg, assigned) end
      ai = ai + 1
    end
    let copied = Set[String]
    for r in assigned.values() do
      let name = r.text
      if fnames.contains(name) or copied.contains(name) then continue end
      match _find_local(name)
      | let l: Local =>
        match Types.lit(l.ty)
        | let ln: TNominal if (ln.cap == Cap.ciso()) or (ln.cap == Cap.ctrn()) => continue
        end
        copied.set(name)
        let decl = Node(Tk.k_var(), src, r.line, r.col)
        decl.add(Node(Tk.id(), src, r.line, r.col, name))
        decl.add(prog.resolved_node(_sanitise(l.ty), r))
        let asg = Node(Tk.assign(), src, r.line, r.col)
        asg.add(decl)
        asg.add(Node(Tk.reference(), src, r.line, r.col, name))
        _shadow_decls.set(asg)
        seqn.add(asg)
      end
    end
    var fi: USize = 0
    for (fname, tnode, arg, fkind) in fields.values() do
      _shadow_ok(arg)
      if fname == "_" then
        let ud = Node(Tk.k_let(), src, arg.line, arg.col)
        ud.add(Node(Tk.id(), src, arg.line, arg.col, "_"))
        ud.add(Node(Tk.none(), src, arg.line, arg.col))
        let ua = Node(Tk.assign(), src, arg.line, arg.col)
        ua.add(ud)
        ua.add(arg)
        ua.flag = true
        seqn.add(ua)
      elseif fi < nexplicit then
        let decl = Node(if fkind == Tk.fvar() then Tk.k_var() else Tk.k_let() end,
          src, arg.line, arg.col)
        decl.add(Node(Tk.id(), src, arg.line, arg.col, fname))
        decl.add(tnode)
        let asg = Node(Tk.assign(), src, arg.line, arg.col)
        asg.add(decl)
        asg.add(arg)
        // Typed as part of the enclosing expression (an assignment's
        // consume of a field it sets reaches through).
        asg.flag = true
        _shadow_decls.set(asg)
        seqn.add(asg)
        let cons = Node(Tk.k_consume(), src, n.line, n.col)
        cons.add(Node(Tk.none(), src, n.line, n.col))
        cons.add(Node(Tk.reference(), src, n.line, n.col, fname))
        args.add(cons)
      else
        args.add(arg)
      end
      fi = fi + 1
    end
    call.add(args)
    call.add(Node(Tk.namedargs(), src, n.line, n.col))
    call.add(Node(Tk.none(), src, n.line, n.col))
    if seqn.size() == 0 then
      let t = _method_call(call, recv, TTypeRef(ty), "create", Array[Type], None)
      types(call) = t
      desugared(n) = call
      return t
    end
    // The call is typed in the sequence's scope, its receiver the type.
    _pretyped(recv) = TTypeRef(ty)
    seqn.add(call)
    desugared(n) = seqn
    let saved_lit = (_lit_this = if in_ctor then ty else None end)
    let saved_seen = (_lit_this_seen = false)
    let t = _expr(seqn, None)
    if _lit_this_seen then prog.literal_seqns(seqn) = call end
    _lit_this = saved_lit
    _lit_this_seen = saved_seen
    if checking then
      for (_, _, arg, fkind) in fields.values() do
        if (fkind == Tk.fembed()) and not _ctor_leaves(arg) then
          _err(arg, "an embedded field must be assigned using a constructor")
        end
      end
    end
    t

  fun ref _infer_targs(n: Node, m: Method): (Array[Type] | None) =>
    _infer_from(n, m, m.typeparams, Scope(m.owner.modl, m.owner, m))

  fun ref _infer_type_ref(n: Node, name: String, cname: String = "create")
    : (TTypeRef | None)
  =>
    try
      let e = match prog.lookup_type(inst.meth.owner.modl, name)
        | let e': Entity => e'
        else return None
        end
      if (e.kind == Tk.k_type()) or (e.typeparams.size() == 0) then return None end
      // Only where no default would do.
      if not e.typeparams(e.typeparams.size() - 1)?.node(2)?.is_none() then return None end
      let ctor = match Lookup.method(prog, e, cname)
        | let c: Method if c.kind == Tk.k_new() => c
        else return None
        end
      match _infer_from(n, ctor, e.typeparams, Scope(e.modl, e, ctor))
      | let out: Array[Type] => TTypeRef(TNominal(e, out, e.defcap))
      end
    end

  fun ref _infer_from(n: Node, m: Method, tps: Array[TypeParam] box, sc: Scope)
    : (Array[Type] | None)
  =>
    """
    Type arguments from a call's arguments: each parameter's type is
    matched against its argument's, through type arguments and what the
    argument's type provides (`Base[T]` against an Impl that is a
    Middle, which is a Base[String], gives T = String).
    """
    try
      let pos = n(1)?
      let named = n(2)?
      let out = Array[(Type | None)].init(None, tps.size())
      var i: USize = 0
      for p in m.params()?.children.values() do
        if p.id != Tk.param() then continue end
        var arg: (Node | None) = if (pos.id == Tk.positionalargs()) and (i < pos.size())
          then pos(i)? else None end
        if named.id == Tk.namedargs() then
          for na in named.children.values() do
            if na(0)?.text == p(0)?.text then arg = na(1)? end
          end
        end
        i = i + 1
        let pt = prog.resolve(p(1)?, sc)
        match arg
        | let a: Node if Types.has_param(pt) =>
          let at = try _pretyped(a)? else
              let t' = _expr(a)
              _pretyped(a) = t'
              t'
            end
          match at | let _: TError => return None | let _: TJump => return None end
          _unify(pt, default_lit(at), tps, out)
        end
      end
      let r = Array[Type]
      for t in out.values() do
        match t | let t': Type => r.push(t') else return None end
      end
      r
    end

  fun ref _unify(p: Type, a: Type, tps: Array[TypeParam] box,
    out: Array[(Type | None)])
  =>
    match p
    | let tp: TParam =>
      var k: USize = 0
      for q in tps.values() do
        if q is tp.param then
          try if out(k)? is None then out(k)? = Types.with_eph(a, Eph.none()) end end
          return
        end
        k = k + 1
      end
    | let pn: TNominal if pn.args.size() > 0 =>
      match _as_nominal(Types.lit(a), pn.ent)
      | let an: TNominal =>
        var k: USize = 0
        for pa in pn.args.values() do
          try _unify(pa, an.args(k)?, tps, out) end
          k = k + 1
        end
      end
    end

  fun ref _as_nominal(a: Type, e: Entity, depth: USize = 0): (TNominal | None) =>
    """a, or the type it provides, as a type of e."""
    if depth > 16 then return None end
    match a
    | let an: TNominal =>
      if an.ent is e then return an end
      for pr in prog.provides(an.ent).values() do
        let st = Subst(pr, an.ent.typeparams, an.args)
        match _as_nominal(Types.lit(st), e, depth + 1)
        | let r: TNominal => return r
        end
      end
    | let ai: TIsect =>
      for m in ai.types.values() do
        match _as_nominal(Types.lit(m), e, depth + 1)
        | let r: TNominal => return r
        end
      end
    end
    None

  fun ref _generic_operand(l: Node): Bool =>
    """
    Whether, in generic code, an `and`/`or`'s left side is of a type
    parameter not constrained to be a Bool: ponyc types generic code once,
    so it calls the operator method there (no short circuit) whatever the
    reification.  Seen in the declarations, for a parameter `x: T` and a
    call of a parameter `f: {(...): T}`.
    """
    if _tparams.size() == 0 then return false end
    try
      let tn = match l.id
        | Tk.reference() => _param_type_node(l.text)?
        | Tk.call() =>
          let f = l(0)?
          if f.id != Tk.reference() then return false end
          let lt = _param_type_node(f.text)?
          if lt.id != Tk.lambdatype() then return false end
          lt(4)?
        else return false
        end
      if (tn.id != Tk.nominal()) or (not tn(0)?.is_none()) then return false end
      let name = tn(1)?.text
      if _iftype_bool.contains(name) then return false end
      for tp in _tparams.values() do
        if tp.name == name then
          let cn = tp.node(1)?
          if cn.is_none() then return true end
          let before = prog.errors.size()
          let c = prog.resolve(cn, _scope)
          prog.errors.truncate(before)
          return not Subtype.is_sub(prog, c, bool_type(), false)
        end
      end
    end
    false

  fun ref _param_type_node(name: String): Node ? =>
    """The declared type of the current method's parameter of that name."""
    for p in inst.meth.params()?.children.values() do
      if (p.id == Tk.param()) and (p(0)?.text == name) then return p(1)? end
    end
    error

  fun ref _assigned_names(n: Node, out: Array[Node]) =>
    """Locals an expression assigns (not in nested literals and lambdas)."""
    if (n.id == Tk.k_object()) or (n.id == Tk.lambda()) then return end
    if n.id == Tk.assign() then
      try if n(0)?.id == Tk.reference() then out.push(n(0)?) end end
    end
    for c in n.children.values() do _assigned_names(c, out) end

  fun ref _shadow_ok(n: Node) =>
    """Locals declared in an object literal's initialiser may shadow."""
    if n.id == Tk.assign() then
      try
        if (n(0)?.id == Tk.k_let()) or (n(0)?.id == Tk.k_var()) then
          _shadow_decls.set(n)
        end
      end
    end
    // Not into nested object literals and lambdas: their own business.
    if (n.id == Tk.k_object()) or (n.id == Tk.lambda()) then return end
    for c in n.children.values() do _shadow_ok(c) end

  fun ref _assigned(l: Local) =>
    try _consumed.unset(_unassigned(l)?) end

  fun ref _exit(target_depth: USize) =>
    """
    A jump (or a possible error) leaving the scopes deeper than
    target_depth: a local declared without a value in one of them, and
    not yet assigned here, is left unassigned.  Not in dead code.
    """
    if _dead > 0 then return end
    for (l, g) in _unassigned.pairs() do
      if _consumed.contains(g) then
        try
          (_, let d) = _decl_at(l)?
          if d > target_depth then _left_unassigned.set(l) end
        end
      end
    end

  fun ref _scope_end(jumps: Bool) =>
    """
    The end of a block's scope: its locals declared without a value must
    be assigned at its end if it finishes, and on every jump leaving it.
    """
    let depth = _scopes.size()
    let done = Array[Local]
    for (l, g) in _unassigned.pairs() do
      try
        (let at, let d) = _decl_at(l)?
        if d != depth then continue end
        done.push(l)
        let bad = if jumps then _left_unassigned.contains(l)
          else _consumed.contains(g) end
        if checking and bad and not _da_reported.contains(l) then
          _da_reported.set(l)
          _err(at, "Local variable " + l.name
            + " is not assigned a value in all code paths")
        end
      end
    end
    for l in done.values() do
      try _unassigned.remove(l)? end
      try _decl_at.remove(l)? end
      _left_unassigned.unset(l)
    end

  fun ref _seq(n: Node, want: (Type | None)): Type =>
    var t: Type = none_type()
    var i: USize = 0
    let last = n.size()
    // An if's or while's condition (flagged) declares into the construct.
    let open = n.flag
    if not open then _push_scope() end
    var dead: USize = 0
    for e in n.children.values() do
      i = i + 1
      t = _expr(e, if i == last then want else None end)
      if i < last then default_lit(t) end
      // What follows an expression that always jumps away is dead code.
      match t
      | let _: TJump if i < last => dead = dead + 1; _dead = _dead + 1
      end
    end
    _dead = _dead - dead
    if not open then
      _scope_end((dead > 0) or (match t | let _: TJump => true else false end))
      _pop_scope()
    end
    t

  fun ref _declare_only(n: Node): Type =>
    """
    `var x: T` with no value: x has none until it is assigned, which the
    flow of consumed locals tracks (it starts as consumed).
    """
    try
      if n(1)?.is_none() then
        _err(n, "locals must specify a type or be assigned a value")
        return TError
      end
      let l = _declare(n(0)?.text, resolve(n(1)?), n.id == Tk.k_var())
      locals(n) = l
      _consumed.set(l)
      _undefined.set(l)
      if l.name != "_" then
        let g = Local("$unassigned " + l.name, l.ty, true, all_locals.size())
        _unassigned(l) = g
        _decl_at(l) = (n, _scopes.size())
        _consumed.set(g)
      end
      return none_type()
    end
    TError

  fun ref _reference(n: Node, want: (Type | None)): Type =>
    let name = n.text
    match _find_local(name)
    | let l: Local =>
      if checking and _consumed.contains(l) then
        if _undefined.contains(l) then
          _err(n, "can't use an undefined variable in an expression")
        else
          _err(n, "can't use a consumed local or field in an expression")
        end
      end
      let tg = Target(TargetKind.local_read())
      tg.local = l
      targets(n) = tg
      locals(n) = l
      return l.ty
    end
    match inst.self_ty.ent.field(name)
    | let f: Field =>
      let ft = _field_read(n, this_type(), inst.self_ty, f)
      _recover_field(n, None, this_type(), ft)
      return ft
    end
    match prog.lookup_type(_scope.modl, name)
    | let e: Entity => return _type_value(n, e, Array[Type])
    | let p: Package => return TPackageRef(p)
    end
    match _scope.typeparam(name)
    | let tp: TypeParam =>
      // A type parameter used as a value: its argument's type.
      let t = Subst(TParam(tp, Cap.none()), _tparams, _targs)
      match t
      | let tn: TNominal => return _type_value_nominal(n, tn)
      end
      if abstract_params then
        // In generic code itself: a new value of the parameter's type.
        return TParam(tp, prog.tp_cap(tp, _scope), Eph.ephemeral())
      end
    end
    _err(n, "can't find declaration of '" + name + "'")
    TError

  fun ref _type_value(n: Node, e: Entity, args: Array[Type]): Type =>
    if (e.kind == Tk.k_type()) and (args.size() > 0) then
      // A generic alias: substitute, then it must name a nominal type.
      match prog._alias(e, args, Cap.none(), Eph.none(), n)
      | let tn: TNominal => return _type_value_nominal(n, tn)
      end
      _err(n, "type aliases can't be used as values")
      return TError
    end
    // A type that takes no type arguments is itself, wherever it is (a
    // package alias's `m.Foo` is not visible here by name).
    let direct: (TNominal | None) =
      if (e.kind != Tk.k_type()) and (e.typeparams.size() == 0) then
        TNominal(e, Array[Type], e.defcap)
      else None end
    let t = match direct
      | let dn: TNominal => dn
      else match prog.resolve(_type_node(n, e.name), _scope)
      | let tn: TNominal => tn
      else
        if e.kind == Tk.k_type() then
          _err(n, "type aliases can't be used as values")
        end
        return TError
      end
      end
    _type_value_nominal(n, if args.size() > 0 then
      TNominal(t.ent, args, t.cap) else t end)

  fun ref _type_value_nominal(n: Node, t: TNominal): Type =>
    if t.ent.kind == Tk.k_primitive() then
      // A primitive is a value: its one instance.
      let tg = Target(TargetKind.prim_value())
      tg.self_ty = t
      targets(n) = tg
      TNominal(t.ent, t.args, Cap.cval())
    else
      let tg = Target(TargetKind.type_value())
      tg.self_ty = t
      targets(n) = tg
      TTypeRef(t)
    end

  fun ref _type_node(n: Node, name: String): Node =>
    let t = Node(Tk.nominal(), n.source, n.line, n.col)
    t.add(Node(Tk.none(), n.source, n.line, n.col))
    t.add(Node(Tk.id(), n.source, n.line, n.col, name))
    t.add(Node(Tk.none(), n.source, n.line, n.col))
    t.add(Node(Tk.none(), n.source, n.line, n.col))
    t.add(Node(Tk.none(), n.source, n.line, n.col))
    t

  fun ref _qualify_value(n: Node): Type =>
    """`Foo[A]` used as a value (a type with arguments)."""
    try
      let recv = n(0)?
      let args = Array[Type]
      for a in n(1)?.children.values() do args.push(resolve_arg(a)) end
      // `pkg.Foo[A]`: a type of another package.
      let found = if recv.id == Tk.reference() then
          prog.lookup_type(_scope.modl, recv.text)
        elseif (recv.id == Tk.dot()) and (recv(0)?.id == Tk.reference()) then
          match prog.lookup_type(_scope.modl, recv(0)?.text)
          | let pk: Package =>
            types(recv(0)?) = TPackageRef(pk)
            try pk.types(recv(1)?.text)? end
          end
        end
      if found isnt None then
        match found
        | let e: Entity =>
          if e.kind == Tk.k_type() then return _type_value(n, e, args) end
          let tn = TNominal(e, args, e.defcap)
          if checking and not abstract_params then _constraints(n, tn) end
          return _type_value_nominal(n, tn)
        end
      end
    end
    _err(n, "not supported yet: qualified value")
    TError

  fun ref _recover_field(n: Node, recv: (Node | None), rt: Type, ft: Type) =>
    """
    In a recover expression, a field of an object from outside it (this,
    an outer local, or any other expression) may be read only if the field
    or the object is sendable (ponyc's expr_fieldref).
    """
    if (not checking) or (_recover_marks.size() == 0) then return end
    let mark = try _recover_marks(_recover_marks.size() - 1)? else return end
    match recv
    | let r: Node =>
      // Defined inside this recover: a local of its own.
      var x = r
      while true do
        if (x.id == Tk.dot()) or ((x.id == Tk.seq()) and (x.size() == 1)) then
          x = try x(0)? else break end
        else break
        end
      end
      match try locals(x)? end
      | let l: Local if l.id >= mark => return
      end
    end
    if Checker._sendable(ft) or Checker._sendable(rt) then return end
    _err(n, "can't access non-sendable field of non-sendable object inside "
      + "of a recover expression")

  fun ref _field_read(n: Node, recv: Type, self_ty: TNominal, f: Field): Type =>
    let ft = try
        Subst(prog.resolve(f.node(1)?, Scope(self_ty.ent.modl, self_ty.ent,
          None)), self_ty.ent.typeparams, self_ty.args)
      else TError end
    let tg = Target(TargetKind.field_read())
    tg.recv = recv
    tg.self_ty = self_ty
    tg.field = f
    tg.result = ft
    targets(n) = tg
    _view(recv, ft)

  fun ref _dot(n: Node): Type =>
    try
      let recv = n(0)?
      let name = n(1)?.text
      var rt = _recv_expr(recv)
      // `Foo.x`, a field: of Foo's default object (Foo.create()).
      match rt
      | let tr: TTypeRef if (tr.ty.ent.kind != Tk.k_primitive())
        and (tr.ty.ent.field(name) isnt None) =>
        let v = _implicit_create(recv, tr)
        types(recv) = v
        rt = v
      end
      // A type parameter or arrow is seen through (its constraint, its view).
      let st = match Types.lit(rt)
        | let _: TParam => Types.lit(_see_through(rt))
        | let _: TArrow => Types.lit(_see_through(rt))
        else Types.lit(rt)
        end
      match st
      | let p: TPackageRef =>
        try
          let e = p.pkg.types(name)?
          return _type_value(n, e, Array[Type])
        end
        _err(n, "can't find '" + name + "' in package " + p.pkg.name)
        return TError
      | let tt: TTuple =>
        if (name.size() > 1) and (try name(0)? == '_' else false end) then
          let idx = name.substring(1).usize()? - 1
          let tg = Target(TargetKind.tuple_elem())
          tg.index = idx
          tg.recv = tt
          targets(n) = tg
          return _alias(tt.elems(idx)?)
        end
      | let tn: TNominal =>
        match tn.ent.field(name)
        | let f: Field =>
          let ft = _field_read(n, rt, tn, f)
          _recover_field(n, recv, rt, ft)
          return ft
        end
      end
      _err(n, "can't find field '" + name + "' on " + Types.string(rt)
        + " (methods must be called)")
    end
    TError

  // ---- Calls ----

  fun ref _value_of_type(recv: Node, rt: Type, name: String): Type =>
    """
    `Foo.f()`, where f isn't a constructor of the class or actor Foo, is
    `Foo.create().f()`: a type used as a value is its default object.
    (A primitive's methods are called on its one instance already.)
    """
    match rt
    | let tr: TTypeRef =>
      if tr.ty.ent.kind == Tk.k_primitive() then return rt end
      match Lookup.method(prog, tr.ty.ent, name)
      | let m: Method if m.is_bare() => return rt   // no object made
      | let m: Method if m.kind != Tk.k_new() =>
        let v = _implicit_create(recv, tr)
        types(recv) = v
        return v
      end
    end
    rt

  fun ref _call(n: Node, want: (Type | None)): Type =>
    try
      let f = n(0)?
      // `Foo(args)` for a generic Foo with its type arguments left out:
      // inferred from the constructor's arguments.
      if (f.id == Tk.reference()) and (_find_local(f.text) is None) then
        match _infer_type_ref(n, f.text)
        | let tr: TTypeRef =>
          types(f) = tr
          _pretyped(f) = tr
          return _type_call(n, f, tr, want)
        end
      end
      // `Foo.make(args)`, likewise.
      if (f.id == Tk.dot()) and (f(0)?.id == Tk.reference()) and
        (_find_local(f(0)?.text) is None)
      then
        match _infer_type_ref(n, f(0)?.text, f(1)?.text)
        | let tr: TTypeRef =>
          types(f(0)?) = tr
          _pretyped(f(0)?) = tr
        end
      end
      match f.id
      | Tk.chain() =>
        // `a.>f(args)`: call a.f(args); the value is a.
        let recv = f(0)?
        var rt = _recv_expr(recv)
        match rt
        | let _: TLit if checking =>
          _err(f, "can't do method chaining on a literal number")
        end
        match rt
        | let tr: TTypeRef =>
          // `Foo .> f()`: a new Foo, then f.
          rt = _implicit_create(recv, tr)
          types(recv) = rt
        end
        _method_call(n, recv, rt, f(1)?.text, Array[Type], None)
        // The value is the receiver: an ephemeral one stays so if the
        // call couldn't have kept it (its arguments are safe to write
        // into it; its result isn't used), as ponyc's auto-recovery.
        let members = match default_lit(rt)
          | let u: TUnion => u.types
          else [default_lit(rt)]
          end
        // Only a call that recovers its receiver (of a ref or box method)
        // keeps it unique: an iso or trn method could keep `this`.
        let recovering = try
            match targets(n)?.meth
            | let cm: Method => (cm.cap == Cap.cref()) or (cm.cap == Cap.cbox())
            else false
            end
          else false end
        var safe = recovering and (members.size() > 0)
        for m in members.values() do
          match m
          | let rn: TNominal if rn.eph == Eph.ephemeral() =>
            try
              for a in targets(n)?.args.values() do
                if not _safe_write(rn.cap, try types(a)? else TError end) then
                  safe = false
                end
              end
            else
              safe = false
            end
          else
            safe = false
          end
        end
        if safe then return rt end
        return _alias(rt)
      | Tk.dot() =>
        let recv = f(0)?
        let name = f(1)?.text
        let rt0 = _recv_expr(recv)
        // `pkg.Foo(args)`: a type of another package, called.
        match rt0
        | let pr: TPackageRef =>
          // A type without type parameters: called as itself, without
          // first making it a value.
          match try pr.pkg.types(name)? end
          | let e: Entity if (e.kind != Tk.k_type()) and (e.typeparams.size() == 0) =>
            types(f) = TTypeRef(TNominal(e, Array[Type], e.defcap))
            return _type_call(n, f, TTypeRef(TNominal(e, Array[Type], e.defcap)), want)
          end
          match _expr(f)
          | let tr: TTypeRef => return _type_call(n, f, tr, want)
          end
          match targets.get_or_else(f, Target(255)).kind
          | TargetKind.prim_value() =>
            match targets.get_or_else(f, Target(255)).self_ty
            | let st: TNominal => return _type_call(n, f, TTypeRef(st), want)
            end
          end
        end
        let rt = _value_of_type(recv, rt0, name)
        // `a.f(args)` with a field f is `a.f.apply(args)`.
        match Types.lit(_see_through(default_lit(rt)))
        | let tn: TNominal =>
          if (Lookup.method(prog, tn.ent, name) is None) and
            (tn.ent.field(name) isnt None)
          then
            let ft = _expr(f)
            return _method_call(n, f, ft, "apply", Array[Type], want)
          end
        end
        return _method_call(n, recv, rt, name, Array[Type], want)
      | Tk.tilde() => return _partial_app(n, f, None, want)
      | Tk.qualify() if f(0)?.id == Tk.tilde() =>
        return _partial_app(n, f(0)?, f(1)?, want)
      | Tk.qualify() =>
        let inner = f(0)?
        let targs = Array[Type]
        for a in f(1)?.children.values() do targs.push(resolve_arg(a)) end
        if inner.id == Tk.dot() then
          let rt0 = _recv_expr(inner(0)?)
          // `pkg.Foo[T](args)`: another package's generic type, called.
          match rt0
          | let _: TPackageRef =>
            let qt = _qualify_value(f)
            _set(f, qt)
            match qt
            | let tr: TTypeRef => return _type_call(n, f, tr, want)
            end
            return _method_call(n, f, qt, "create", Array[Type], want)
          end
          let rt = _value_of_type(inner(0)?, rt0, inner(1)?.text)
          return _method_call(n, inner(0)?, rt, inner(1)?.text, targs, want)
        elseif (inner.id == Tk.reference()) and (_find_local(inner.text) isnt None) then
          // `c[T](args)`, c a value: c.apply[T](args).
          let vt = _recv_expr(inner)
          return _method_call(n, inner, vt, "apply", targs, want)
        elseif inner.id == Tk.reference() then
          if (_find_local(inner.text) is None) and
            (Lookup.method(prog, inst.self_ty.ent, inner.text) isnt None)
          then
            return _method_call(n, None, this_type(), inner.text, targs, want)
          end
          // Foo[T](x), Foo taking no type arguments: Foo.apply[T](x).
          match prog.lookup_type(_scope.modl, inner.text)
          | let te: Entity if (te.typeparams.size() == 0) and (targs.size() > 0)
            and (te.kind != Tk.k_type()) =>
            let vt = _implicit_create(inner, TTypeRef(TNominal(te, Array[Type], te.defcap)))
            types(inner) = vt
            return _method_call(n, inner, vt, "apply", targs, want)
          end
          let rt = _qualify_value(f)
          _set(f, rt)
          match rt
          | let tr: TTypeRef => return _type_call(n, f, tr, want)
          end
          // Foo[A](x), Foo a primitive: its value's apply.
          match targets.get_or_else(f, Target(255)).kind
          | TargetKind.prim_value() =>
            match targets.get_or_else(f, Target(255)).self_ty
            | let st: TNominal => return _type_call(n, f, TTypeRef(st), want)
            end
          end
          return _method_call(n, f, rt, "create", Array[Type], want)
        end
      | Tk.reference() =>
        let name = f.text
        if (_find_local(name) is None) and
          (Lookup.method(prog, inst.self_ty.ent, name) isnt None) and
          (inst.self_ty.ent.field(name) is None)
        then
          return _method_call(n, None, this_type(), name, Array[Type], want)
        end
        let rt = _recv_expr(f)
        match rt
        | let tr: TTypeRef =>
          return _type_call(n, f, tr, want)
        end
        match targets.get_or_else(f, Target(255)).kind
        | TargetKind.prim_value() =>
          match targets.get_or_else(f, Target(255)).self_ty
          | let st: TNominal => return _type_call(n, f, TTypeRef(st), want)
          end
        end
        return _method_call(n, f, rt, "apply", Array[Type], want)
      else
        let rt = _expr(f)
        return _method_call(n, f, rt, "apply", Array[Type], want)
      end
    end
    TError

  fun ref _type_call(n: Node, f: Node, tr: TTypeRef, want: (Type | None))
    : Type
  =>
    """
    `Foo(args)` is `Foo.create(args)`, unless create is a constructor
    with no parameters: then it is `Foo.create().apply(args)`, whatever
    the arguments (as ponyc's expr_typeref: `Foo()` with no apply is an
    error).
    """
    match Lookup.method(prog, tr.ty.ent, "create")
    | let c: Method =>
      let takes_args = try c.params()?.size() > 0 else false end
      if (c.kind == Tk.k_new()) and (not takes_args) then
        let rt = _implicit_create(f, tr)
        types(f) = rt
        return _method_call(n, f, rt, "apply", Array[Type], want)
      end
    end
    _method_call(n, f, tr, "create", Array[Type], want)

  fun ref _see_through(t: Type): Type =>
    """A receiver seen through its viewpoint: box->String val is String val."""
    match t
    | let a: TArrow =>
      match a.left
      | let _: TThis => _view(this_type(), _see_through(a.right))
      | let c: TCapType => _view_cap(c.cap, Eph.none(), _see_through(a.right))
      | let p: TParam => _view_cap(p.cap, p.eph, _see_through(a.right))
      | let n': TNominal => _view_cap(n'.cap, n'.eph, _see_through(a.right))
      else _see_through(a.right)
      end
    | let p: TParam =>
      // Generic code: a type parameter has its constraint's methods.
      match p.param.constraint
      | let c: Type => _see_through(Types.with_cap(c, p.cap, p.eph))
      else t
      end
    else t
    end

  fun ref _method_call(n: Node, recv: (Node | None), rt: Type, name: String,
    targs: Array[Type], want: (Type | None), chosen: (Method | None) = None)
    : Type
  =>
    var recv_ty = _see_through(default_lit(rt))
    var ctor = false
    var self_ty: (TNominal | None) = None
    match recv_ty
    | let tr: TTypeRef =>
      self_ty = tr.ty
      ctor = true
    end
    // Find the method and the entity whose signature to use.
    let found = _find_method(n, recv_ty, name)
    (let m, let sig_self) = match found
      | (let m': Method, let s': TNominal) =>
        match chosen | let c: Method => (c, s') else (m', s') end
      else return TError
      end
    // Through a union, the call is partial if any member's method is.
    if (chosen is None) and not m.partial() then
      match Types.lit(recv_ty)
      | let u: TUnion =>
        for mt in u.types.values() do
          match Types.lit(mt)
          | let mn: TNominal =>
            match Lookup.method(prog, mn.ent, name)
            | let pm: Method if pm.partial() =>
              return _method_call(n, recv, rt, name, targs, want, pm)
            end
          end
        end
      end
    end
    if (not ctor) then
      match recv_ty
      | let tn: TNominal => if tn.ent.is_concrete() then self_ty = tn end
      end
    end
    let is_prim_ctor_call = ctor and (m.kind != Tk.k_new())
    if ctor and (m.kind != Tk.k_new()) then
      // Foo.method() for a primitive calls it on the instance.
      match self_ty
      | let st: TNominal if st.ent.kind == Tk.k_primitive() => None
      | let _: TNominal if m.is_bare() => None    // a bare function: no object
      else
        _err(n, "can't call method '" + name + "' on a type; it needs an "
          + "object")
        return TError
      end
    end
    // Default type arguments (`fun chop[B: ... = A]`).
    if targs.size() < m.typeparams.size() then
      try
        let filled = targs.clone()
        var k = targs.size()
        while k < m.typeparams.size() do
          let tpn = m.typeparams(k)?.node
          if tpn(2)?.is_none() then break end
          (let tps, let tas) = _sig_subst(m, sig_self, filled)
          filled.push(Subst(prog.resolve(tpn(2)?, Scope(m.owner.modl, m.owner, m)),
            tps, tas))
          k = k + 1
        end
        if filled.size() == m.typeparams.size() then
          return _method_call(n, recv, rt, name, filled, want)
        end
      end
    end
    // Type arguments not given: inferred from the arguments for the
    // parameters whose type is just a type parameter.
    if (targs.size() == 0) and (m.typeparams.size() > 0) then
      match _infer_targs(n, m)
      | let inferred: Array[Type] =>
        return _method_call(n, recv, rt, name, inferred, want)
      end
    end
    if (m.typeparams.size() != targs.size()) then
      if (targs.size() == 0) then
        _err(n, "method '" + name + "' needs type arguments; hoof does not "
          + "infer them yet")
      else
        _err(n, "wrong number of type arguments to '" + name + "'")
      end
      return TError
    end
    // A method with specializations: the one these type arguments pick.
    if (m.specs.size() > 0) or ((m.spec_index == 0) and (m.guard() isnt None)) then
      let pick = Lookup.select(prog, m, sig_self, targs)
      if pick isnt m then
        return _method_call(n, recv, rt, name, targs, want, pick)
      end
    end
    // A constructor called through a value (`a.create()`) makes a new
    // object of the value's type, as through the type.
    let tg = Target(if m.kind == Tk.k_new() then TargetKind.ctor()
      else TargetKind.call() end)
    tg.recv = if is_prim_ctor_call then
        match self_ty | let st: TNominal => st else recv_ty end
      else recv_ty end
    tg.meth = m
    tg.self_ty = self_ty
    tg.meth_args = targs
    tg.name = name
    // Parameter types, in the context of the receiver's type arguments.
    let ptypes = _param_types(m, sig_self, targs)
    tg.param_types = ptypes
    if abstract_params then
      match Types.lit(rt)
      | let _: TParam => prog.tparam_calls(n) = m
      | let ar: TArrow =>
        match Types.lit(ar.right) | let _: TParam => prog.tparam_calls(n) = m end
      end
    end
    try
      _args(n, m, ptypes, tg)?
    else
      return TError
    end
    var r = _sig_result(m, sig_self, targs)
    // Through a union, members may pick different specializations: the
    // result is any of theirs.
    match Types.lit(recv_ty)
    | let u: TUnion if (m.specs.size() > 0) or (m.spec_index > 0) =>
      for mt in u.types.values() do
        match Types.lit(mt)
        | let mn: TNominal =>
          match Lookup.method(prog, mn.ent, name)
          | let pm: Method =>
            let pick = Lookup.select(prog, pm, mn, targs)
            if pick.typeparams.size() == targs.size() then
              r = Types.join(r, _sig_result(pick, mn, targs))
            end
          end
        end
      end
    end
    tg.result = r
    targets(n) = tg
    if m.partial() then _may_raise() end
    if checking then
      try
        if m.partial() and n(3)?.is_none() then
          _err(n, "call is not partial but the method is - a question "
            + "mark is required after this call")
        elseif (not m.partial()) and (n(3)?.id == Tk.question_mark()) then
          _err(n(3)?, "call is partial but the method is not - this question "
            + "mark should be removed")
        end
      end
      if not (abstract_params and Types.has_param(rt)) then
        _check_receiver(n, recv_ty, m, ctor)
      end
    end
    // The result is seen through the receiver (for `fun box` and the
    // like), wherever it says this-> (in a tuple too: a map's this->V
    // with V (USize, USize)).
    if m.kind == Tk.k_new() then r
    else
      match r
      | let a: TArrow => _view(recv_ty, a)
      else _view_this(recv_ty, r)
      end
    end

  fun ref _view_this(origin: Type, t: Type): Type =>
    """Each this->X in t, type arguments included, seen through origin."""
    match t
    | let a: TArrow =>
      match a.left | let _: TThis => _view(origin, a) else t end
    | let n: TNominal =>
      if n.args.size() == 0 then return t end
      let as' = Array[Type]
      var changed = false
      for x in n.args.values() do
        let x' = _view_this(origin, x)
        if x' isnt x then changed = true end
        as'.push(x')
      end
      if changed then TNominal(n.ent, as', n.cap, n.eph) else t end
    | let u: TUnion =>
      let ts = Array[Type]
      for m in u.types.values() do ts.push(_view_this(origin, m)) end
      TUnion(ts)
    | let tu: TTuple =>
      let ts = Array[Type]
      for m in tu.elems.values() do ts.push(_view_this(origin, m)) end
      TTuple(ts)
    | let i: TIsect =>
      let ts = Array[Type]
      for m in i.types.values() do ts.push(_view_this(origin, m)) end
      TIsect(ts)
    else t
    end

  fun ref _check_receiver(n: Node, recv_ty: Type, m: Method, ctor: Bool) =>
    """
    A method can be called only through a receiver whose capability is
    a subcapability of the method's.  (iso and trn receivers may call
    others when the call can be recovered; they get the benefit of the
    doubt.)
    """
    if ctor or (m.kind != Tk.k_fun()) or m.is_bare() then return end
    let at = n
    match recv_ty
    | let tn: TNominal =>
      if (tn.cap == Cap.ciso()) or (tn.cap == Cap.ctrn()) then return end
      if not Caps.sub(tn.cap, tn.eph, m.cap, Eph.none()) then
        _err(at, "receiver type is not a subtype of target type")
      end
    end

  fun ref _find_method(n: Node, t: Type, name: String)
    : ((Method, TNominal) | None)
  =>
    match t
    | let tr: TTypeRef =>
      match Lookup.method(prog, tr.ty.ent, name)
      | let m: Method => return (m, tr.ty)
      end
      _err(try if n(0)?.id == Tk.dot() then n(0)? else n end else n end,
        "couldn't find '" + name + "' in '" + tr.ty.ent.name + "'")
    | let tn: TNominal =>
      match Lookup.method(prog, tn.ent, name)
      | let m: Method => return (m, tn)
      end
      _err(try if n(0)?.id == Tk.dot() then n(0)? else n end else n end,
        "couldn't find '" + name + "' in '" + tn.ent.name + "'")
    | let u: TUnion =>
      // Every member must have the method; take the signature from the
      // first.
      var first: ((Method, TNominal) | None) = None
      for mt in u.types.values() do
        match _find_method(n, Types.lit(mt), name)
        | (let m: Method, let s: TNominal) =>
          if first is None then first = (m, s) end
        else
          return None
        end
      end
      return first
    | let i: TIsect =>
      match _isect_method(i, name)
      | (let m: Method, let tn: TNominal) => return (m, tn)
      end
      _err(n, "couldn't find '" + name + "' in " + Types.string(t))
    | let tu: TTuple =>
      _err(n, "can't call '" + name + "' on a tuple")
    | let a: TArrow =>
      // Seen through a viewpoint (this->USize val): the type's methods.
      _find_method(n, Types.lit(a.right), name)
    | let _: TError => None
    else
      _err(n, "can't call '" + name + "' on " + Types.string(t))
    end
    None

  fun ref _param_types(m: Method, self_ty: TNominal, targs: Array[Type])
    : Array[Type]
  =>
    let out = Array[Type]
    (let tps, let tas) = _sig_subst(m, self_ty, targs)
    try
      for p in m.params()?.children.values() do
        if p.id == Tk.param() then
          out.push(Subst(prog.resolve(p(1)?, Scope(m.owner.modl, m.owner, m)),
            tps, tas))
        end
      end
    end
    out

  fun ref _sig_subst(m: Method, self_ty: TNominal, targs: Array[Type])
    : (Array[TypeParam], Array[Type])
  =>
    let tps = Array[TypeParam]
    let tas = Array[Type]
    match Lookup.owner_args(prog, self_ty, m.owner)
    | let oa: Array[Type] =>
      Arr[TypeParam].push_all(tps, m.owner.typeparams)
      Arr[Type].push_all(tas, oa)
    end
    Arr[TypeParam].push_all(tps, m.typeparams)
    Arr[Type].push_all(tas, targs)
    (tps, tas)

  fun ref _sig_result(m: Method, self_ty: TNominal, targs: Array[Type]): Type =>
    match m.kind
    | Tk.k_new() =>
      let c = if self_ty.ent.kind == Tk.k_actor() then Cap.ctag()
        else m.cap end
      TNominal(self_ty.ent, self_ty.args, c, Eph.ephemeral())
    | Tk.k_be() => none_type()
    else
      try
        let r = m.result()?
        if r.is_none() then return none_type() end
        (let tps, let tas) = _sig_subst(m, self_ty, targs)
        Subst(prog.resolve(r, Scope(m.owner.modl, m.owner, m)), tps, tas)
      else
        TError
      end
    end

  fun ref _args(n: Node, m: Method, ptypes: Array[Type], tg: Target) ? =>
    """Match positional, named and default arguments to parameters."""
    let pnodes = Array[Node]
    for p in m.params()?.children.values() do
      if p.id == Tk.param() then pnodes.push(p) end
    end
    let slots = Array[(Node | None)].init(None, pnodes.size())
    let positional = n(1)?
    let named = n(2)?
    var i: USize = 0
    for a in positional.children.values() do
      _mark_used(a)
      if i >= pnodes.size() then
        _err(a, "too many arguments")
        error
      end
      slots(i)? = a
      i = i + 1
    end
    for na in named.children.values() do
      let pname = na(0)?.text
      var found = false
      var j: USize = 0
      while j < pnodes.size() do
        if pnodes(j)?(0)?.text == pname then
          slots(j)? = na(1)?
          found = true
        end
        j = j + 1
      end
      if not found then
        _err(na, "not a parameter name: " + pname)
        error
      end
    end
    // Generic code's call on a type parameter: the constraint's defaults.
    var missing = false
    for sl in slots.values() do if sl is None then missing = true end end
    let dm = if abstract_params or not missing then None
      else try prog.tparam_calls(n)? else _tparam_method(m, tg) end end
    let dpnodes = Array[Node]
    match dm
    | let gm: Method if gm isnt m =>
      try
        for p in gm.params()?.children.values() do
          if p.id == Tk.param() then dpnodes.push(p) end
        end
      end
    end
    let from_dm = SetIs[Node]
    var k: USize = 0
    while k < pnodes.size() do
      match slots(k)?
      | None =>
        var d = pnodes(k)?(2)?
        // (The generic code's default, where it has one, as ponyc.)
        if k < dpnodes.size() then
          let gd = dpnodes(k)?(2)?
          if not gd.is_none() then
            d = gd
            let dc = d.deep_copy()
            slots(k)? = dc
            _defaults.set(dc)
            from_dm.set(dc)
            k = k + 1
            continue
          end
        end
        if d.is_none() then
          _err(n, "not enough arguments")
          error
        end
        // A default __loc is where the call is.
        // Each use is typed (and declares its locals) on its own.
        let d' = if d.id == Tk.loc() then Node(Tk.loc(), n.source, n.line, n.col)
          else d.deep_copy() end
        slots(k)? = d'
        _defaults.set(d')
      end
      k = k + 1
    end
    var si: USize = 0
    for s in slots.values() do
      match s
      | let arg: Node =>
        let pt = ptypes(si)?
        // A default argument is the callee's: the caller's locals are not
        // in its scope.
        let raw = if _defaults.contains(arg) then
            let saved = _scopes.clone()
            _scopes.clear()
            _push_scope()
            // Its types are the callee's, with the callee's type arguments.
            let saved_scope = _scope
            let saved_tps = _tparams.clone()
            let saved_tas = _targs.clone()
            let dmeth = match dm
              | let gm: Method if from_dm.contains(arg) => gm
              else m
              end
            let owner = dmeth.owner
            _scope = Scope(owner.modl, owner, dmeth)
            let rself = match tg.self_ty | let st: TNominal => st
              else match Types.lit(_see_through(tg.recv))
                | let rn: TNominal => rn
                | let tr: TTypeRef => tr.ty
                else None end
              end
            match rself
            | let st: TNominal =>
              _tparams.clear()
              _targs.clear()
              match Lookup.owner_args(prog, st, owner)
              | let oa: Array[Type] =>
                Arr[TypeParam].push_all(_tparams, owner.typeparams)
                Arr[Type].push_all(_targs, oa)
              end
              if not (owner is st.ent) then
                Arr[TypeParam].push_all(_tparams, st.ent.typeparams)
                Arr[Type].push_all(_targs, st.args)
              end
              Arr[TypeParam].push_all(_tparams, m.typeparams)
              Arr[Type].push_all(_targs, tg.meth_args)
            end
            let r = _expr(arg, pt)
            _scope = saved_scope
            _tparams.clear()
            _targs.clear()
            Arr[TypeParam].push_all(_tparams, saved_tps)
            Arr[Type].push_all(_targs, saved_tas)
            _scopes.clear()
            for sc in saved.values() do _scopes.push(sc) end
            r
          else _expr(arg, pt) end
        _has_value(arg, raw, if _defaults.contains(arg) then "a default argument"
          else "an argument" end)
        let at = _auto_recover(arg, raw, pt)
        // A bare function's Pointer[None] takes any Pointer, as C's void*.
        let void_ok = m.is_bare() and _is_void_pointer(pt) and
          match Types.lit(at) | let an: TNominal =>
            (an.ent.name == "Pointer") and an.ent.pkg.is_builtin else false end
        if checking and not void_ok then
          _check_sub(arg, at, pt, "argument not assignable to parameter")
        end
        tg.args.push(arg)
      end
      si = si + 1
    end

  fun ref _tparam_method(m: Method, tg: Target): (Method | None) =>
    """
    In a reification, a call whose receiver is what a type parameter
    stands for: the method of the parameter's constraint (which gives
    the generic code's default arguments), when it has defaults m lacks.
    """
    let recv = Types.lit(_see_through(tg.recv))
    var i: USize = 0
    while i < _tparams.size() do
      try
        let tp = _tparams(i)?
        let ta = _targs(i)?
        if Types.same(Types.lit(ta), recv, false) then
          let cn = tp.node(1)?
          if not cn.is_none() then
            let before = prog.errors.size()
            let c = Subst(prog.resolve(cn, _scope), _tparams, _targs)
            prog.errors.truncate(before)
            match Types.lit(c)
            | let ct: TNominal if ct.ent isnt m.owner =>
              match Lookup.method(prog, ct.ent, m.name)
              | let cm: Method => return cm
              end
            end
          end
        end
      end
      i = i + 1
    end
    None

  fun _is_void_pointer(t: Type): Bool =>
    match Types.lit(t)
    | let n: TNominal if (n.ent.name == "Pointer") and n.ent.pkg.is_builtin =>
      match try Types.lit(n.args(0)?) end
      | let a: TNominal => (a.ent.name == "None") and a.ent.pkg.is_builtin
      else false
      end
    else false
    end

  // ---- Operators ----

  fun ref _binop(n: Node, want: (Type | None)): Type =>
    try
      let l = n(0)?
      let r = n(1)?
      match n.id
      | Tk.k_is() | Tk.k_isnt() =>
        let lt0 = _expr(l)
        _has_value(l, lt0, "an operand of an identity comparison")
        let lt = default_lit(lt0)
        let rt0 = _expr(r, lt)
        _has_value(r, rt0, "an operand of an identity comparison")
        let rt = default_lit(rt0)
        match (Types.lit(lt), Types.lit(rt))
        | (let a: TNominal, let b: TNominal) if checking and (a.ent isnt b.ent)
          and a.ent.is_concrete() and b.ent.is_concrete() =>
          _err(n, "identity comparison between disjoint concrete types "
            + Types.string(lt) + " and " + Types.string(rt)
            + " will always be false")
        end
        let tg = Target(if n.id == Tk.k_is() then TargetKind.isop()
          else TargetKind.isntop() end)
        tg.recv = lt
        targets(n) = tg
        return bool_type()
      | Tk.k_and() | Tk.k_or() =>
        let lt = _expr(l, want)
        // Short-circuiting for a Bool, or anything that is one (a
        // (Bool & T), a union of those).
        let is_bool = if _generic_operand(l) then false else
          match Types.lit(lt)
          | let tn: TNominal => (tn.ent.name == "Bool") and tn.ent.pkg.is_builtin
          | let _: TJump => false
          | let _: TError => false
          | let _: TLit => false
          else Subtype.is_sub(prog, lt, bool_type(), false)
          end
        end
        if is_bool then
          let rt = _expr(r, lt)
          if checking then _check_sub(r, rt, bool_type(), "operand") end
          targets(n) = Target(if n.id == Tk.k_and() then TargetKind.andop()
            else TargetKind.orop() end)
          return bool_type()
        end
      end
      let name = _op_name(n.id, n.flag)
      var lt = _expr(l, if _is_compare(n.id) then None else want end)
      match lt
      | let lit: TLit if lit.resolved is None =>
        // `1 + x`: the literal takes the type of the other side.
        let rt = _expr(r, None)
        match Types.lit(rt)
        | let rn: TNominal if rn.ent.is_machine_word() => lit.resolved = rn
        end
        lt = default_lit(lt)
        settle(rt, lt)
        types(r) = rt
        let fake = _binop_target(n, l, lt, name, r)?
        return fake
      end
      match _binop_as_call(n, l, default_lit(lt), name, r)
      | let ct: Type => return ct
      end
      let t = _binop_target(n, l, default_lit(lt), name, r)?
      if checking then _shift_width(n, default_lit(lt), r) end
      t
    else
      TError
    end

  fun ref _binop_as_call(n: Node, l: Node, lt: Type, name: String, r: Node)
    : (Type | None)
  =>
    """
    `a + b` on an object whose `add` isn't a plain one-argument method (it
    has more parameters, with defaults or given by a tuple on the right,
    or `add` is a field to apply): the call `a.add(b)`, a tuple's elements
    its arguments.
    """
    match Types.lit(_see_through(lt))
    | let tn: TNominal if not tn.ent.is_machine_word() =>
      let plain = match Lookup.method(prog, tn.ent, name)
        | let m: Method =>
          var np: USize = 0
          try
            for p in m.params()?.children.values() do
              if p.id == Tk.param() then np = np + 1 end
            end
          end
          // (A method group with specializations: the call picks one.)
          (np == 1) and (r.id != Tk.tuple()) and (m.specs.size() == 0)
            and (m.guard() is None)
        else false
        end
      if plain then return None end
      let src = n.source
      let d = Node(Tk.dot(), src, n.line, n.col)
      d.add(l)
      d.add(Node(Tk.id(), src, n.line, n.col, name))
      let c = Node(Tk.call(), src, n.line, n.col)
      c.add(d)
      let args = Node(Tk.positionalargs(), src, r.line, r.col)
      if r.id == Tk.tuple() then
        for e in r.children.values() do args.add(e) end
      else
        args.add(r)
      end
      c.add(args)
      c.add(Node(Tk.namedargs(), src, n.line, n.col))
      c.add(if n.flag then Node(Tk.question_mark(), src, n.line, n.col)
        else Node(Tk.none(), src, n.line, n.col) end)
      _pretyped(l) = lt
      prog.infix_calls.set(c)
      let t = _expr(c, None)
      desugared(n) = c
      return t
    end
    None

  fun ref _binop_target(n: Node, l: Node, lt': Type, name: String, r: Node)
    : Type ?
  =>
    let lt = _see_through(lt')
    match _find_method(n, lt, name)
    | (let m: Method, let s: TNominal) =>
      let tg = Target(TargetKind.call())
      tg.recv = lt
      tg.meth = m
      match lt | let tn: TNominal => if tn.ent.is_concrete() then
        tg.self_ty = tn end end
      tg.name = name
      tg.param_types = _param_types(m, s, Array[Type])
      let pt = tg.param_types(0)?
      if not types.contains(r) then
        let rt = _expr(r, pt)
        if checking then
          _check_sub(r, rt, pt, "argument not assignable to parameter")
        end
      else
        settle(types(r)?, pt)
      end
      tg.args.push(r)
      tg.result = _sig_result(m, s, Array[Type])
      targets(n) = tg
      if m.partial() then _may_raise() end   // `+?` and the like
      tg.result
    else
      TError
    end

  fun ref _is_compare(k: U16): Bool =>
    match k
    | Tk.op_eq() | Tk.op_ne() | Tk.op_lt() | Tk.op_le() | Tk.op_gt()
    | Tk.op_ge() | Tk.eq_tilde() | Tk.ne_tilde() | Tk.lt_tilde()
    | Tk.le_tilde() | Tk.gt_tilde() | Tk.ge_tilde() => true
    else false
    end

  fun ref _shift_width(n: Node, lt: Type, r: Node) =>
    """A machine word shifted by a literal of its width or more (ponyc's
    code generation rejects it)."""
    if not ((n.id == Tk.lshift()) or (n.id == Tk.rshift())
      or (n.id == Tk.lshift_tilde()) or (n.id == Tk.rshift_tilde()))
    then return end
    match Types.lit(lt)
    | let tn: TNominal if tn.ent.is_machine_word() and tn.ent.pkg.is_builtin =>
      let bits = MachineWords.bits(tn.ent.name)
      if (r.id == Tk.int()) and (bits > 0) then
        try
          if _int_text(r.text)? >= bits.u128() then
            _err(r, "shift amount greater than type width")
          end
        end
      end
    end

  fun _int_text(t: String): U128 ? =>
    """A non-negative integer literal's value (decimal, 0x, 0b, with _)."""
    let s: String ref = t.clone()
    s.remove("_")
    if s.at("0x") or s.at("0X") then s.substring(2).u128(16)?
    elseif s.at("0b") or s.at("0B") then s.substring(2).u128(2)?
    else s.u128()?
    end

  fun ref _op_name(k: U16, partial: Bool): String =>
    let base = match k
      | Tk.plus() => "add"
      | Tk.minus() => "sub"
      | Tk.multiply() => "mul"
      | Tk.divide() => "div"
      | Tk.rem() => "rem"
      | Tk.mod() => "mod"
      | Tk.plus_tilde() => "add_unsafe"
      | Tk.minus_tilde() => "sub_unsafe"
      | Tk.multiply_tilde() => "mul_unsafe"
      | Tk.divide_tilde() => "div_unsafe"
      | Tk.rem_tilde() => "rem_unsafe"
      | Tk.mod_tilde() => "mod_unsafe"
      | Tk.lshift() => "shl"
      | Tk.rshift() => "shr"
      | Tk.lshift_tilde() => "shl_unsafe"
      | Tk.rshift_tilde() => "shr_unsafe"
      | Tk.op_eq() => "eq"
      | Tk.op_ne() => "ne"
      | Tk.op_lt() => "lt"
      | Tk.op_le() => "le"
      | Tk.op_gt() => "gt"
      | Tk.op_ge() => "ge"
      | Tk.eq_tilde() => "eq_unsafe"
      | Tk.ne_tilde() => "ne_unsafe"
      | Tk.lt_tilde() => "lt_unsafe"
      | Tk.le_tilde() => "le_unsafe"
      | Tk.gt_tilde() => "gt_unsafe"
      | Tk.ge_tilde() => "ge_unsafe"
      | Tk.k_and() => "op_and"
      | Tk.k_or() => "op_or"
      | Tk.k_xor() => "op_xor"
      else "?"
      end
    if partial then base + "_partial" else base end

  fun ref _unary(n: Node, name: String, want: (Type | None)): Type =>
    try
      let e = n(0)?
      // (Seen through a viewpoint: `not f` for an f of this->Bool val.)
      let t = _see_through(default_lit(_expr(e, want)))
      match _find_method(n, t, name)
      | (let m: Method, let s: TNominal) =>
        let tg = Target(TargetKind.call())
        tg.recv = t
        tg.meth = m
        match t | let tn: TNominal => if tn.ent.is_concrete() then
          tg.self_ty = tn end end
        tg.name = name
        tg.result = _sig_result(m, s, Array[Type])
        targets(n) = tg
        if m.partial() then _may_raise() end
        return tg.result
      end
    end
    TError

  // ---- Assignment ----

  fun _unresolved_lit(t: Type): Bool =>
    match t
    | let l: TLit => l.resolved is None
    | let tu: TTuple =>
      for e in tu.elems.values() do if _unresolved_lit(e) then return true end end
      false
    else false
    end

  fun ref _has_value(n: Node, t: Type, what: String) =>
    """Some expressions must have a value (Shanks's ⊢ʲ)."""
    match t
    | let _: TJump if checking =>
      _err(n, what + " can't be an expression that jumps away with no value")
    end

  fun ref _mark_used(n: Node) =>
    """n's value is used: through parentheses and sequences, their last."""
    _used.set(n)
    if n.id == Tk.k_recover() then try _mark_used(n(1)?) end end
    if (n.id == Tk.tuple()) and (n.size() > 1) then
      for c in n.children.values() do _mark_used(c) end
    end
    if ((n.id == Tk.seq()) or ((n.id == Tk.tuple()) and (n.size() == 1)))
      and (n.size() > 0)
    then
      try _mark_used(n(n.size() - 1)?) end
    end

  fun ref _lhs_undefined(l: Node): Bool =>
    """The left side of an assignment has no value before it."""
    match l.id
    | Tk.k_let() | Tk.k_var() => true
    | Tk.reference() =>
      match _find_local(l.text)
      | let lo: Local => _undefined.contains(lo) and _consumed.contains(lo)
      else false
      end
    | Tk.tuple() | Tk.seq() =>
      for c in l.children.values() do if _lhs_undefined(c) then return true end end
      false
    else false
    end

  fun ref _assign(n: Node): Type =>
    try
      // `((x)) = e` is `x = e`.
      var lhs0 = n(0)?
      while (lhs0.id == Tk.seq()) and (lhs0.size() == 1) do
        lhs0 = lhs0(0)?
      end
      n.children(0)? = lhs0
      let lhs = n(0)?
      let rhs = n(1)?
      if checking and _used.contains(n) and _lhs_undefined(lhs) then
        _err(n, "the left side is undefined but its value is used")
      end
      if checking and _used.contains(n) and (lhs.id == Tk.dontcare()) then
        _err(n, "can't read from '_'")
      end
      _mark_used(rhs)
      match lhs.id
      | Tk.k_let() | Tk.k_var() =>
        let name = lhs(0)?.text
        if name == "_" then
          // `let _ = e`: e's value is dropped.
          let rt = _expr(rhs, if lhs(1)?.is_none() then None else resolve(lhs(1)?) end)
          _has_value(rhs, rt, "the right side of an assignment")
          return rt
        end
        if (_find_local(name) isnt None) and not _shadow_decls.contains(n) then
          _err(lhs, "can't shadow '" + name + "'")
        end
        let decl: (Type | None) =
          if lhs(1)?.is_none() then None else resolve(lhs(1)?) end
        // With its type given, the local is in scope on the right, where
        // only a constructor can use it (`var x: T = x.create()`).
        // (An object literal's field: the right side sees the outer one.)
        let early = match decl
          | let d: Type if not _shadow_decls.contains(n) =>
            _declare(name, d, lhs.id == Tk.k_var())
          end
        let rt = _auto_recover(rhs, _expr(rhs, decl), decl)
        let jumps = match rt | let _: TJump => true else false end
        let lt = match decl
          | let d: Type =>
            if checking then
              _check_sub(n, rt, d, "right side must be a subtype of left side")
            end
            d
          else
            // A right side that always jumps away: the local is never
            // set, and what follows is dead (an iftype taken this way).
            if jumps then TError else
            // ponyc main gives a literal no default type: with no declared
            // type, nothing tells what it is.
            if checking and _unresolved_lit(rt) then
              _err(rhs, "could not infer literal type, no valid types found")
            end
            Types.with_eph(_alias(default_lit(rt)), Eph.none())
            end
          end
        let l = match early | let e: Local => e
          else _declare(name, lt, lhs.id == Tk.k_var()) end
        locals(lhs) = l
        let tg = Target(TargetKind.local_write())
        tg.local = l
        targets(n) = tg
        types(lhs) = lt
        if jumps then return TJump end
        return lt
      | Tk.reference() =>
        match _find_local(lhs.text)
        | let l: Local =>
          if checking and not l.is_var and
            not (_undefined.contains(l) and _consumed.contains(l))
          then
            _err(lhs, "can't reassign to a let local")
          end
          let rt = _auto_recover(rhs, _expr(rhs, l.ty), l.ty)
          if checking then
            _check_sub(n, rt, l.ty, "right side must be a subtype of left side")
          end
          _consumed.unset(l)
          _assigned(l)
          let tg = Target(TargetKind.local_write())
          tg.local = l
          targets(n) = tg
          locals(lhs) = l
          // The local's old value, which nothing else holds now.
          return Types.with_eph(l.ty, Eph.ephemeral())
        end
        match inst.self_ty.ent.field(lhs.text)
        | let f: Field =>
          let r = _field_write(n, _ctor_this(this_type()), inst.self_ty, f, rhs)
          _own_field_assign(lhs, f, rhs)
          return r
        end
        _err(lhs, "can't find declaration of '" + lhs.text + "'")
      | Tk.dot() =>
        // (Seen through a viewpoint: a tuple element taken from a
        // ref->(C, USize) is a C ref.)
        let rt = _see_through(_expr(lhs(0)?))
        match Types.lit(rt)
        | let tn: TNominal =>
          match tn.ent.field(lhs(1)?.text)
          | let f: Field =>
            let own = lhs(0)?.id == Tk.k_this()
            let rt' = if own then _ctor_this(tn) else rt end
            let r = _field_write(n, rt', tn, f, rhs)
            if own then _own_field_assign(lhs, f, rhs) end
            return r
          end
        end
        _err(lhs, "can't assign to " + lhs(1)?.text)
      | Tk.call() =>
        // a(i) = v  is  a.update(i where value = v)
        let recv = lhs(0)?
        let rt = _expr(recv)
        let fake = Node(Tk.call(), n.source, n.line, n.col)
        fake.add(recv)
        fake.add(lhs(1)?)
        let named = Node(Tk.namedargs(), n.source, n.line, n.col)
        for old in lhs(2)?.children.values() do named.add(old) end
        let na = Node(Tk.namedarg(), n.source, n.line, n.col)
        na.add(Node(Tk.id(), n.source, n.line, n.col, "value"))
        na.add(rhs)
        named.add(na)
        fake.add(named)
        fake.add(lhs(3)?)
        let t = _method_call(fake, recv, rt, "update", Array[Type], None)
        try targets(n) = targets(fake)? end
        return t
      | Tk.tuple() =>
        // What the targets expect gives number literals their types.
        let rt = _expr(rhs, _dwant(lhs))
        let tg = Target(TargetKind.tuple_write())
        targets(n) = tg
        match tuple_view(rt, lhs.size())
        | let tt: TTuple =>
          _dtargets(lhs, tt)
          return rt
        end
        _err(n, "right side isn't a tuple")
      | Tk.dontcare() =>
        let rt = _expr(rhs)
        default_lit(rt)
        targets(n) = Target(TargetKind.dontcare())
        return rt
      else
        _err(lhs, "left side must be something that can be assigned to")
      end
    end
    TError

  fun ref _ctor_leaves(e: Node, breaks: Bool = false): Bool =>
    """
    Every value e can give is a new object from a constructor (or an
    array literal): through sequences, branches, loops' break values and
    elses; jumps give none.  An embed field needs that.
    """
    try
      match e.id
      | Tk.seq() =>
        if e.size() == 0 then return false end
        // A jump before the end: the rest is never reached.
        var i: USize = 0
        while i < e.size() do
          let c = e(i)?
          if (i + 1) < e.size() then
            match try types(c)? end | let _: TJump => return _ctor_leaves(c) end
          end
          i = i + 1
        end
        _ctor_leaves(e(e.size() - 1)?)
      | Tk.k_return() | Tk.k_error() | Tk.k_continue() | Tk.k_compile_error() => true
      | Tk.k_break() => true
      | Tk.k_if() | Tk.k_ifdef() =>
        if e(2)?.is_none() then return false end
        _ctor_leaves(e(1)?) and _ctor_leaves(e(2)?)
      | Tk.k_iftype() =>
        if e(3)?.is_none() then return false end
        _ctor_leaves(e(2)?) and _ctor_leaves(e(3)?)
      | Tk.k_match() =>
        for c in e(1)?.children.values() do
          if not _ctor_leaves(c(2)?) then return false end
        end
        e(2)?.is_none() or _ctor_leaves(e(2)?)
      | Tk.k_try() =>
        _ctor_leaves(e(0)?) and (e(1)?.is_none() or _ctor_leaves(e(1)?))
      | Tk.k_recover() => _ctor_leaves(e(1)?)
      | Tk.k_while() =>
        _breaks_ctor(e(1)?) and _ctor_leaves(e(1)?)
          and (e(2)?.is_none() or _ctor_leaves(e(2)?))
      | Tk.k_repeat() =>
        let body_jumps = match try types(e(0)?)? end | let _: TJump => true else false end
        _breaks_ctor(e(0)?) and _ctor_leaves(e(0)?)
          and (body_jumps or _breaks_ctor(e(1)?))
          and (e(2)?.is_none() or _ctor_leaves(e(2)?))
      | Tk.array() => true
      | Tk.tuple() =>
        for c in e.children.values() do if not _ctor_leaves(c) then return false end end
        true
      else
        match try targets(e)? end
        | let tg: Target => tg.kind == TargetKind.ctor()
        else
          // A type name used as a value: its create.
          match try types(e)? end
          | let _: TTypeRef => true
          else false
          end
        end
      end
    else false
    end

  fun ref _breaks_ctor(n: Node): Bool =>
    """The values of the breaks in a loop's body (not nested loops')."""
    match n.id
    | Tk.k_while() | Tk.k_repeat() | Tk.k_for() | Tk.lambda() | Tk.k_object() =>
      return true
    | Tk.k_break() =>
      return try n(0)?.is_none() or _ctor_leaves(n(0)?) else true end
    end
    for c in n.children.values() do if not _breaks_ctor(c) then return false end end
    true

  fun ref _field_write(n: Node, recv: Type, self_ty: TNominal, f: Field,
    rhs: Node): Type
  =>
    let ft = try
        Subst(prog.resolve(f.node(1)?, Scope(self_ty.ent.modl, self_ty.ent,
          None)), self_ty.ent.typeparams, self_ty.args)
      else TError end
    let rt = _auto_recover(rhs, _expr(rhs, ft), ft)
    // (An object literal's constructor sets its fields from parameters
    // named `$N`: the initialisers were checked where they were written.)
    let from_literal = try
        (rhs.id == Tk.k_consume()) and rhs(1)?.text.at("$")
      else false end
    if checking and (f.kind == Tk.fembed()) and (not from_literal)
      and not _ctor_leaves(rhs)
    then
      _err(n, "an embedded field must be assigned using a constructor")
    end
    if checking then
      _check_sub(n, rt, ft, "right side must be a subtype of left side")
      match recv
      | let rn: TNominal =>
        if (rn.cap == Cap.cbox()) or (rn.cap == Cap.cval()) or
          (rn.cap == Cap.ctag())
        then
          _err(n, "left side is immutable")
        elseif not (_safe_write_as(rn.cap, rt, true)
          or _safe_write_as(rn.cap, ft, false))
        then
          _err(n, "not safe to write right side to left side")
        end
      end
    end
    let tg = Target(TargetKind.field_write())
    tg.recv = recv
    tg.self_ty = self_ty
    tg.field = f
    tg.result = ft
    targets(n) = tg
    // The field's old value, which nothing else holds now.
    Types.with_eph(ft, Eph.ephemeral())

  // ---- Compound expressions ----

  fun ref _tuple(n: Node, want': (Type | None)): Type =>
    // A union expected: the tuples in it of this size give what each
    // element should be.
    let want: (Type | None) = match want'
      | let wt: Type =>
        match Types.lit(wt)
        | let u: TUnion =>
          let cands = Array[TTuple]
          for m in u.types.values() do
            match Types.lit(m)
            | let tt: TTuple if tt.elems.size() == n.children.size() => cands.push(tt)
            end
          end
          if cands.size() == 1 then try cands(0)? else None end
          elseif cands.size() > 1 then
            let es = Array[Type]
            var k: USize = 0
            while k < n.children.size() do
              let alts = Array[Type]
              for c in cands.values() do
                try
                  let et = c.elems(k)?
                  var dup = false
                  for a in alts.values() do if Types.same(a, et) then dup = true end end
                  if not dup then alts.push(et) end
                end
              end
              es.push(if alts.size() == 1 then try alts(0)? else TError end else TUnion(alts) end)
              k = k + 1
            end
            TTuple(es)
          else None
          end
        else wt
        end
      else None
      end
    let ts = Array[Type]
    var i: USize = 0
    for e in n.children.values() do
      let w: (Type | None) = match want
        | let tt: TTuple =>
          match try tt.elems(i)? end
          | let _: TError => None   // nothing expected of this element
          | let x: Type => x
          end
        else None
        end
      let et = _expr(e, w)
      match et
      | let _: TJump if checking =>
        _err(e, "a tuple can't contain an expression that jumps away with no value")
      end
      ts.push(default_lit(et))
      i = i + 1
    end
    TTuple(ts)

  fun ref _cond(n: Node, what: String = "a condition") =>
    let t = _expr(n, bool_type())
    _has_value(n, t, what)
    if checking then _check_sub(n, t, bool_type(), "condition must be a Bool") end

  fun ref _if(n: Node, want: (Type | None)): Type =>
    try
      // Locals declared in the condition are seen to the if's end, its
      // else (and elseif) branches too.
      _push_scope()
      _cond(n(0)?)
      let before = _consumed.clone()
      _push_scope()
      let a = _expr(n(1)?, want)
      _pop_scope()
      let after_a = _consumed = before.clone()
      _push_scope()
      let b = if n(2)?.is_none() then none_type() else _expr(n(2)?, _else_want(a, want)) end
      _pop_scope()
      _pop_scope()
      _join_consumed([(a, after_a); (b, _consumed.clone())])
      return _branches(a, b, want)
    end
    TError

  fun ref _join_consumed(branches: Array[(Type, SetIs[Local])]) =>
    """
    After branches, a local is consumed if any branch that doesn't jump
    away consumed it (as Shanks's shanks-check--join does).
    """
    let out = SetIs[Local]
    var any = false
    for (t, cs) in branches.values() do
      match t
      | let _: TJump => None
      else
        any = true
        for l in cs.values() do out.set(l) end
      end
    end
    if any then _consumed = out end

  fun ref _with_breaks(t: Type, bs: Array[Type], want: (Type | None)): Type =>
    """A loop's value: its body's or else clause's, or a break's."""
    var r = t
    for bt in bs.values() do r = _branches(r, bt, want) end
    r

  fun ref _branches(a: Type, b: Type, want: (Type | None)): Type =>
    settle(a, want)
    settle(b, want)
    // With nothing wanted, a literal in one branch takes the number type
    // of the other (`if c then x else -1 end`).
    match (Types.lit(a), Types.lit(b))
    | (let _: TLit, let tb: TNominal) => settle(a, tb)
    | (let ta: TNominal, let _: TLit) => settle(b, ta)
    end
    Types.join(default_lit(a), default_lit(b))

  fun ref _ifdef(n: Node, want: (Type | None)): Type =>
    try
      let c = _platform(n(0)?)
      choices(n) = c
      if c then return _expr(n(1)?, want)
      elseif n(2)?.is_none() then return none_type()
      else return _expr(n(2)?, want) end
    end
    TError

  fun ref _platform(n: Node): Bool => prog.platform(n)

  fun ref _iftype(n: Node, want: (Type | None)): Type =>
    try
      let sub = resolve(n(0)?)
      let sup = resolve(n(1)?)
      match sub
      | let sp: TParam if abstract_params =>
        // Generic code: either branch may be taken.  In the then branch
        // the parameter is also what the condition says.
        choices(n) = true
        let saved = sp.param.constraint
        sp.param.constraint = match saved
          | let c: Type => TIsect([c; sup])
          else sup
          end
        let a = _expr(n(2)?, want)
        sp.param.constraint = saved
        let b = if n(3)?.is_none() then none_type() else _expr(n(3)?, want) end
        return _branches(a, b, want)
      end
      let c = Subtype.is_sub_constraint(prog, sub, sup)
      choices(n) = c
      // The branch not taken is typed too (and not lowered): ponyc types
      // the generic code, so the iftype's type, and its loop's breaks,
      // have both branches' values.
      // Where a type is wanted (a parameter's default, say), each branch
      // is checked on its own, and the taken one's type is the iftype's.
      if c then
        // (`iftype T <: Bool`: T is a Bool in the generic code too.)
        var refined: String = ""
        try
          let sn = n(0)?
          if (sn.id == Tk.nominal()) and sn(0)?.is_none()
            and Subtype.is_sub(prog, sup, bool_type(), false)
            and not _iftype_bool.contains(sn(1)?.text)
          then
            refined = sn(1)?.text
            _iftype_bool.set(refined)
          end
        end
        let a = _expr(n(2)?, want)
        if refined.size() > 0 then _iftype_bool.unset(refined) end
        let b = if n(3)?.is_none() then none_type() else _dead_branch(n, 3, sup, _else_want(a, want)) end
        if want isnt None then return a end
        return _branches(a, b, want)
      else
        let a = _dead_branch(n, 2, sup, want)
        let b = if n(3)?.is_none() then none_type() else _expr(n(3)?, _else_want(a, want)) end
        if want isnt None then return b end
        return _branches(a, b, want)
      end
    end
    TError

  fun ref _else_want(a: Type, want: (Type | None)): (Type | None) =>
    """
    With nothing wanted, an else branch's literals take the then branch's
    number type, as the branches' types unify (`250 + 10` too).
    """
    match want
    | let w: Type if not _unknown(w) => w
    else _number_shape(a)
    end

  fun _unknown(w: Type): Bool =>
    """
    Wanting nothing known: a destructuring let with no types gives a tuple
    of unknowns.
    """
    match w
    | let _: TError => true
    | let tu: TTuple =>
      for e in tu.elems.values() do if not _unknown(e) then return false end end
      true
    else false
    end

  fun ref _number_shape(a: Type): (Type | None) =>
    """
    A then branch's number type, through a viewpoint (this->USize val) and
    into a tuple ((0, 0) against a map's (USize, USize)).
    """
    match Types.lit(a)
    | let n: TNominal if n.ent.is_machine_word() and (n.ent.name != "Bool") => n
    | let ar: TArrow => _number_shape(ar.right)
    | let tu: TTuple =>
      let es = Array[Type]
      var any = false
      for e in tu.elems.values() do
        match _number_shape(e)
        | let n: Type => es.push(n); any = true
        else es.push(e)
        end
      end
      if any then TTuple(es) else None end
    else None
    end

  fun ref _alike(a: Type, b: Type): Bool =>
    Subtype.is_sub(prog, a, b, false) and Subtype.is_sub(prog, b, a, false)

  fun ref _dead_branch(n: Node, idx: USize, sup: Type, want: (Type | None)): Type =>
    """
    The type of an iftype's branch that isn't taken; in the then branch,
    a value of the type parameter is what the condition says it is.
    """
    var swap: (USize | None) = None
    if idx == 2 then
      try
        let nn = n(0)?
        if (nn.id == Tk.nominal()) and nn(0)?.is_none() then
          let name = nn(1)?.text
          var i: USize = 0
          while i < _tparams.size() do
            if _tparams(i)?.name == name then swap = i; break end
            i = i + 1
          end
        end
      end
    end
    let saved: Type = match swap | let i: USize => try _targs(i)? else TError end else TError end
    let ne = prog.errors.size()
    let ck = checking
    checking = false
    let top = try _breaks(_breaks.size() - 1)? else Array[Type] end
    let nb = top.size()
    var t: Type = try _expr(n(idx)?, want) else TError end
    match swap
    | let _: USize =>
      if _alike(t, saved) then t = sup end
      var j = nb
      while j < top.size() do
        try if _alike(top(j)?, saved) then top(j)? = sup end end
        j = j + 1
      end
    end
    checking = ck
    prog.errors.truncate(ne)
    // A branch that can't be taken doesn't make the iftype jump.
    match t | let _: TJump => TJump else t end

  fun ref _loop_begin() =>
    _loop_marks.push((_consumed.clone(), all_locals.size()))
    _loop_depths.push(_scopes.size())

  fun ref _loop_end(at: Node, body_t: Type) =>
    match body_t | let _: TJump => None else _loop_exit(at) end
    try _loop_marks.pop()? end
    try _loop_depths.pop()? end

  fun ref _loop_exit(at: Node) =>
    """
    Leaving a loop's body (its end, a break or a continue): a local from
    before the loop that the body consumed must have a value again, as the
    body may run again (Shanks's ⊢ᴸ).
    """
    if not checking then return end
    (let before, let count) = try _loop_marks(_loop_marks.size() - 1)? else return end
    for l in _consumed.values() do
      if (l.id < count) and not before.contains(l) and (l.name != "this")
        and (try l.name(0)? != '$' else true end)
      then
        _err(at, "identifier '" + l.name + "' is consumed when the loop exits")
        return
      end
    end

  fun ref _while(n: Node, want: (Type | None)): Type =>
    try
      _push_scope()
      // A break or continue in the condition is this loop's.
      _breaks.push(Array[Type])
      _break_wants.push(want)
      _continues.push(false)
      _cond(n(0)?)
      _loop_types.push(none_type())
      _loop_begin()
      _push_scope()
      let b = _expr(n(1)?, want)
      _pop_scope()
      _loop_end(n(1)?, b)
      try _loop_types.pop()? end
      let bs = try _breaks.pop()? else Array[Type] end
      try _break_wants.pop()? end
      try _continues.pop()? end
      let e = if n(2)?.is_none() then none_type() else _expr(n(2)?, want) end
      _pop_scope()
      return _with_breaks(_branches(b, e, want), bs, want)
    end
    TError

  fun ref _repeat(n: Node, want: (Type | None)): Type =>
    try
      _push_scope()
      _loop_begin()
      _breaks.push(Array[Type])
      _break_wants.push(want)
      _continues.push(false)
      let b = _expr(n(0)?, want)
      _loop_end(n(0)?, b)
      // A body that always jumps away: the condition and else are dead.
      let dead_after = match b | let _: TJump => true else false end
      if dead_after then _dead = _dead + 1 end
      _cond(n(1)?)
      let bs = try _breaks.pop()? else Array[Type] end
      try _break_wants.pop()? end
      let continued = try _continues.pop()? else true end
      _pop_scope()
      // The else clause runs only after a continue (ponyc's gen_repeat):
      // with none, the loop's value is its body's.
      if n(2)?.is_none() and not continued then
        if dead_after then _dead = _dead - 1 end
        return _with_breaks(b, bs, want)
      end
      let e = if n(2)?.is_none() then none_type() else _expr(n(2)?, want) end
      if dead_after then _dead = _dead - 1 end
      return _with_breaks(_branches(b, e, want), bs, want)
    end
    TError

  fun ref _for(n: Node, want: (Type | None)): Type =>
    """
    `for x in it do body end` is
    `let i = it; while i.has_next() do let x = i.next()?; body end`.
    """
    try
      if (n(1)?.size() == 1) and (n(1)?(0)?.id == Tk.tuple()) then
        return _for_multi(n, want)
      end
      let it = n(1)?
      let itt = default_lit(_expr(it))
      let hn = Node(Tk.call(), n.source, n.line, n.col)
      hn.add(Node(Tk.none(), n.source, n.line, n.col))
      hn.add(Node(Tk.none(), n.source, n.line, n.col))
      hn.add(Node(Tk.none(), n.source, n.line, n.col))
      hn.add(Node(Tk.none(), n.source, n.line, n.col))
      let nx = Node(Tk.call(), n.source, n.line, n.col)
      nx.add(Node(Tk.none(), n.source, n.line, n.col))
      nx.add(Node(Tk.none(), n.source, n.line, n.col))
      nx.add(Node(Tk.none(), n.source, n.line, n.col))
      nx.add(Node(Tk.question_mark(), n.source, n.line, n.col))
      let saved = checking
      let saved_raises = raises
      checking = false
      _method_call(hn, None, itt, "has_next", Array[Type], None)
      // The loop catches next()'s error itself: it raises nothing outside.
      _no_raise = _no_raise + 1
      let et = _method_call(nx, None, itt, "next", Array[Type], None)
      _no_raise = _no_raise - 1
      checking = saved
      raises = saved_raises
      let info = Target(TargetKind.call())
      try info.sub.push(targets(hn)?) end
      try info.sub.push(targets(nx)?) end
      targets(n) = info
      _push_scope()
      _loop_begin()
      _bind_ids(n(0)?, et)
      let b = _expr(n(2)?, want)
      _loop_end(n(2)?, b)
      _pop_scope()
      let e = if n(3)?.is_none() then none_type() else _expr(n(3)?, want) end
      return _branches(b, e, want)
    end
    TError

  fun ref _for_multi(n: Node, want: (Type | None)): Type =>
    """
    `for (a, b) in (ia, ib) do body else e end` is, as ponyc 0.78.2's
    sugar_for, `let $1 = ia; let $2 = ib; while $1.has_next() and
    $2.has_next() do (let a, let b) = try ($1.next()?, $2.next()?) else
    break end; body else e end`: the shortest iterator ends the loop.
    """
    try
      let src = n.source
      let at = {(id: U16, text: String = ""): Node =>
        Node(id, src, n.line, n.col, text) } ref
      let call = {(tmp: String, meth: String, partial: Bool): Node =>
        let c = at(Tk.call())
        let d = at(Tk.dot())
        d.add(at(Tk.reference(), tmp))
        d.add(at(Tk.id(), meth))
        c.add(d)
        c.add(at(Tk.none()))
        c.add(at(Tk.none()))
        c.add(if partial then at(Tk.question_mark()) else at(Tk.none()) end)
        c } ref
      let seq = at(Tk.seq())
      let nexts = at(Tk.tuple())
      var cond: (Node | None) = None
      var k: USize = 0
      for e in n(1)?(0)?.children.values() do
        k = k + 1
        let tmp: String = "$for" + n.line.string() + "_" + n.col.string() + "_" + k.string()
        let a = at(Tk.assign())
        let d = at(Tk.k_let())
        d.add(at(Tk.id(), tmp))
        d.add(at(Tk.none()))
        a.add(d)
        a.add(e)
        seq.add(a)
        let hn = call(tmp, "has_next", false)
        cond = match cond
          | let c: Node =>
            let both = at(Tk.k_and())
            both.add(c)
            both.add(hn)
            both
          else hn end
        let ns = at(Tk.seq())
        ns.add(call(tmp, "next", true))
        nexts.add(ns)
      end
      let tbody = at(Tk.seq())
      tbody.add(nexts)
      let tels = at(Tk.seq())
      let brk = at(Tk.k_break())
      brk.add(at(Tk.none()))
      tels.add(brk)
      let t = at(Tk.k_try())
      t.add(tbody)
      t.add(tels)
      t.add(at(Tk.none()))
      let bind = at(Tk.assign())
      bind.add(_for_targets(n(0)?))
      bind.add(t)
      let body = at(Tk.seq())
      body.add(bind)
      body.add(n(2)?)
      let c = at(Tk.seq())
      c.add(cond as Node)
      let w = at(Tk.k_while())
      w.add(c)
      w.add(body)
      w.add(n(3)?)
      seq.add(w)
      desugared(n) = seq
      return _expr(seq, want)
    end
    TError

  fun ref _for_targets(ids: Node): Node =>
    """A for's names as the left side of an assignment of new locals."""
    match ids.id
    | Tk.idseq() =>
      let t = Node(Tk.tuple(), ids.source, ids.line, ids.col)
      for c in ids.children.values() do t.add(_for_targets(c)) end
      t
    | Tk.id() =>
      let d = Node(Tk.k_let(), ids.source, ids.line, ids.col)
      d.add(Node(Tk.id(), ids.source, ids.line, ids.col, ids.text))
      d.add(Node(Tk.none(), ids.source, ids.line, ids.col))
      d
    else ids
    end

  fun ref _isect_method(i: TIsect, name: String): ((Method, TNominal) | None) =>
    """The first member of an intersection, nested ones too, with the method."""
    for mt in i.types.values() do
      match Types.lit(mt)
      | let tn: TNominal =>
        match Lookup.method(prog, tn.ent, name)
        | let m: Method => return (m, tn)
        end
      | let ni: TIsect =>
        match _isect_method(ni, name)
        | (let m: Method, let tn: TNominal) => return (m, tn)
        end
      end
    end
    None

  fun ref tuple_view(t: Type, arity: USize): (TTuple | None) =>
    """
    A tuple type to destructure t as: t itself, or for a union of tuples
    of that size, the tuple of the unions of their elements.
    """
    match Types.lit(t)
    | let tt: TTuple => tt
    | let a: TArrow => tuple_view(a.right, arity)
    | let u: TUnion =>
      let es = Array[Type]
      var k: USize = 0
      while k < arity do es.push(TJump); k = k + 1 end
      for m in u.types.values() do
        match tuple_view(m, arity)
        | let mt: TTuple if mt.elems.size() == arity =>
          var i: USize = 0
          while i < arity do
            try es(i)? = Types.join(es(i)?, mt.elems(i)?) end
            i = i + 1
          end
        else return None
        end
      end
      TTuple(es)
    else None
    end

  fun ref _bind_ids(ids: Node, t: Type) =>
    match ids.id
    | Tk.id() =>
      let l = _declare(ids.text, t, false)
      locals(ids) = l
    | Tk.idseq() =>
      match tuple_view(t, ids.size())
      | let tt: TTuple =>
        var i: USize = 0
        for c in ids.children.values() do
          try _bind_ids(c, tt.elems(i)?) end
          i = i + 1
        end
      else
        _err(ids, "can't destructure a value that isn't a tuple")
      end
    end

  fun ref _match(n: Node, want: (Type | None)): Type =>
    try
      let st0 = _expr(n(0)?)
      _has_value(n(0)?, st0, "a match operand")
      let st = default_lit(st0)
      var result: Type = TJump
      let before = _consumed.clone()
      let joins = Array[(Type, SetIs[Local])]
      var all_jump = n(1)?.size() > 0
      for c in n(1)?.children.values() do
        _consumed = before.clone()
        _push_scope()
        // `(_)` is an expression in parentheses, not the `_` pattern.
        if checking and (c(0)?.id == Tk.seq()) and (c(0)?.size() == 1)
          and (c(0)?(0)?.id == Tk.dontcare())
        then
          _err(c(0)?, "can't read from '_'")
        end
        let info = _pattern(c(0)?, st)
        if checking then _check_pattern(c(0)?, st, info) end
        cases(c) = info
        if not c(1)?.is_none() then _cond(c(1)?, "a match guard") end
        if not c(2)?.is_none() then
          let bt = _expr(c(2)?, want)
          match bt | let _: TJump => None else all_jump = false end
          settle(bt, want)
          result = Types.join(result, default_lit(bt))
          joins.push((bt, _consumed.clone()))
        end
        _pop_scope()
      end
      _consumed = before.clone()
      // Exhaustiveness, as ponyc's expr_match: a match whose cases all
      // jump away isn't counted as exhaustive.
      let at = if all_jump then None else _exhaustive_at(st, n(1)?) end
      if checking then
        match at
        | let k: USize if k < n(1)?.size() =>
          _err(n, "match contains unreachable cases")
        | let k: USize if not n(2)?.is_none() =>
          _err(n, "match is exhaustive, the else clause is unreachable")
        | None if n(2)?.is_none() and n.has_annotation("exhaustive") =>
          _err(n, "match marked \\exhaustive\\ is not exhaustive")
        end
      end
      if n(2)?.is_none() and (at isnt None) then
        exhaustive(n) = true
        _join_consumed(joins)
        return result
      end
      let e = if n(2)?.is_none() then none_type() else _expr(n(2)?, want) end
      joins.push((e, _consumed.clone()))
      _join_consumed(joins)
      settle(e, want)
      return Types.join(result, default_lit(e))
    end
    TError


  fun ref _pattern_type(info: CaseInfo): Type =>
    """
    The type a pattern tests, for Matchtype: a capture's type, a tuple of
    its elements'; TError (anything) for `_`, untyped captures and values
    (which ponyc types by their eq).
    """
    if info.is_tuple then
      let es = Array[Type]
      for sub in info.subs.values() do es.push(_pattern_type(sub)) end
      return TTuple(es)
    end
    if info.value isnt None then
      // ponyc's pattern type for a value: its eq's parameter, or the
      // value's own type when compared by identity.
      match info.eq
      | let tg: Target => return try tg.param_types(0)? else TError end
      end
      return match info.test_type | let t: Type => t else TError end
    end
    match info.test_type
    | let t: Type => t
    else TError
    end

  fun ref _check_pattern(p: Node, st: Type, info: CaseInfo) =>
    """A case's pattern against the operand, as ponyc's expr_case."""
    let pt = _pattern_type(info)
    match pt | let _: TError => return end
    match Matchtype(prog, default_lit(st), pt)
    | MatchResult.reject() => _err(p, "this pattern can never match")
    | MatchResult.deny() =>
      _err(p, "this capture violates capabilities, because the match would "
        + "need to differentiate by capability at runtime instead of "
        + "matching on type alone")
    else
      if not Matchtype.sound(prog, default_lit(st), pt) then
        _err(p, "this capture is unsound: the capture type can grant "
          + "capabilities that require an ephemeral match operand")
      elseif (not info.is_tuple)
        and not TupleLayout.ok(prog, default_lit(st), pt)
      then
        _err(p, "the compiler can't yet match a whole tuple against a type "
          + "that the tuple isn't a subtype of for every type argument; "
          + "match the tuple's elements")
      end
    end

  fun ref _exhaustive_at(st: Type, cs: Node): (USize | None) =>
    """
    How many cases it takes to cover every value of the subject, if they
    do (cases with guards don't count; a bare `_` covers everything).
    """
    let infos = Array[CaseInfo]
    let alts = _alternatives(st)
    var k: USize = 0
    for c in cs.children.values() do
      k = k + 1
      try
        if c(0)?.id == Tk.dontcare() then return k end
        if not c(1)?.is_none() then continue end
        infos.push(cases(c)?)
        if _covers(alts, infos) then return k end
      end
    end
    None

  fun ref _covers(alts: Array[MatchAlt], infos: Array[CaseInfo]): Bool =>
    """
    Do the cases cover every alternative of the subject (union members,
    Bool's true and false, tuples' combinations of their elements'
    alternatives), each matched whole by some case?
    """
    for alt in alts.values() do
      var ok = false
      for info in infos.values() do
        if _matches_whole(info, alt) then ok = true; break end
      end
      if not ok then return false end
    end
    true

  fun ref _alternatives(t: Type): Array[MatchAlt] =>
    let out = Array[MatchAlt]
    match Types.lit(t)
    | let u: TUnion =>
      for m in u.types.values() do
        for a in _alternatives(m).values() do out.push(a) end
      end
    | let tt: TTuple =>
      var combos = Array[Array[MatchAlt]]
      combos.push(Array[MatchAlt])
      for e in tt.elems.values() do
        let next = Array[Array[MatchAlt]]
        let ea = _alternatives(e)
        for c in combos.values() do
          for a in ea.values() do
            let c2 = c.clone()
            c2.push(a)
            next.push(c2)
          end
        end
        combos = next
        if combos.size() > 1024 then out.push(t); return out end
      end
      for c in combos.values() do out.push(MatchTuple(c)) end
    | let n: TNominal if n.ent.name == "Bool" =>
      out.push(MatchBool(true))
      out.push(MatchBool(false))
    else
      out.push(t)
    end
    out

  fun ref _alt_type(a: MatchAlt): Type =>
    match a
    | let t: Type => t
    | let b: MatchBool => bool_type()
    | let mt: MatchTuple =>
      let es = Array[Type]
      for e in mt.elems.values() do es.push(_alt_type(e)) end
      TTuple(es)
    end

  fun ref _matches_whole(info: CaseInfo, a: MatchAlt): Bool =>
    """Does the pattern match every value of the alternative a?"""
    if info.is_tuple then
      match a
      | let mt: MatchTuple =>
        if mt.elems.size() != info.subs.size() then return false end
        var i: USize = 0
        for sub in info.subs.values() do
          try
            if not _matches_whole(sub, mt.elems(i)?) then return false end
          end
          i = i + 1
        end
        return true
      else
        match _covered(info)
        | let ct: Type => return Subtype.is_sub(prog, _alt_type(a), ct, false)
        end
        return false
      end
    end
    match info.value
    | let v: Node =>
      match a
      | let b: MatchBool =>
        // A sequence's value is its last element's.
        var lv = v
        while (lv.id == Tk.seq()) and (lv.size() > 0) do
          lv = try lv(lv.size() - 1)? else break end
        end
        return ((lv.id == Tk.k_true()) and b.value) or
          ((lv.id == Tk.k_false()) and not b.value)
      end
      match info.test_type
      | let tt: Type if _identity_primitive(tt) =>
        return Subtype.is_sub(prog, _alt_type(a), tt, false)
      end
      return false
    end
    match info.test_type
    | let tt: Type => Subtype.is_sub(prog, _alt_type(a), tt, false)
    else true   // `let x` or `_`
    end

  fun ref _covered(info: CaseInfo): (Type | None) =>
    """
    The type a pattern matches all of, if any: a capture's type, a
    primitive's value, or a tuple of such (a `_` or untyped capture
    standing for its element's whole type).
    """
    if info.is_tuple then
      let es = Array[Type]
      for sub in info.subs.values() do
        match _covered(sub)
        | let t: Type => es.push(t)
        else return None
        end
      end
      return TTuple(es)
    end
    match info.test_type
    | let tt: Type =>
      if (info.value is None) or _identity_primitive(tt) then tt else None end
    else
      if info.value is None then info.subject else None end
    end

  fun ref _identity_primitive(t: Type): Bool =>
    """
    A primitive whose values match by identity: not a machine word, and
    its eq (if any) is the default `this is that`, so a value pattern of
    it matches on type alone.
    """
    if not _is_primitive(t) then return false end
    match t
    | let n: TNominal =>
      match Lookup.method(prog, n.ent, "eq")
      | let m: Method =>
        try
          let that = m.params()?(0)?(0)?.text
          let b = m.body()?
          let e = if (b.id == Tk.seq()) and (b.size() == 1) then b(0)? else b end
          (e.id == Tk.k_is()) and (e(0)?.id == Tk.k_this()) and
            (e(1)?.id == Tk.reference()) and (e(1)?.text == that)
        else false end
      else true
      end
    else false
    end

  fun _is_primitive(t: Type): Bool =>
    match t
    | let n: TNominal => (n.ent.kind == Tk.k_primitive()) and
        not n.ent.is_machine_word()
    else false
    end

  fun ref _pattern(p: Node, st: Type): CaseInfo =>
    let info = CaseInfo
    info.subject = st
    try
      match p.id
      | Tk.none() | Tk.dontcare() => None
      | Tk.k_let() | Tk.k_var() =>
        let t = if p(1)?.is_none() then st else resolve(p(1)?) end
        let l = _declare(p(0)?.text, t, p.id == Tk.k_var())
        locals(p) = l
        info.capture = l
        if not p(1)?.is_none() then info.test_type = t end
      | Tk.seq() if p.size() == 1 => return _pattern(p(0)?, st)
      | Tk.tuple() =>
        info.is_tuple = true
        let elems = match Types.lit(st)
          | let tt: TTuple => tt.elems
          else
            // A union holding tuples: those of this size, joined.
            match _tuple_member(st, p.size())
            | let bt: TTuple =>
              info.boxed = bt
              bt.elems
            else
              // Another abstract type (Any val, an interface): a boxed
              // tuple of the pattern's shape, as its elements say.
              match _pattern_tuple(p)
              | let pt: TTuple =>
                info.boxed = pt
                pt.elems
              else Array[Type]
              end
            end
          end
        var i: USize = 0
        for e in p.children.values() do
          let et = try elems(i)? else TError end
          info.subs.push(_pattern(e, et))
          i = i + 1
        end
      else
        // A value: compare with `eq`.
        let vt = default_lit(_expr(p, _value_want(st)))
        info.value = p
        // A value that jumps away is still worked out (no type to test).
        match vt | let _: TJump => return info end
        info.test_type = vt
        match Types.lit(vt)
        | let tn: TNominal =>
          if (tn.ent.kind == Tk.k_primitive()) and not tn.ent.is_machine_word()
            and (Lookup.method(prog, tn.ent, "eq") is None)
          then
            None   // compared by identity
          else
            match Lookup.method(prog, tn.ent, "eq")
            | let m: Method =>
              let tg = Target(TargetKind.call())
              tg.recv = vt
              tg.meth = m
              tg.self_ty = if tn.ent.is_concrete() then tn else None end
              tg.name = "eq"
              tg.param_types = _param_types(m, tn, Array[Type])
              tg.result = bool_type()
              info.eq = tg
            end
          end
        end
      end
    end
    info

  fun ref _pattern_tuple(p: Node): (TTuple | None) =>
    """
    The tuple a tuple pattern asks for, from its elements: a capture's
    type, a nested tuple's, else Any.
    """
    let es = Array[Type]
    for e in p.children.values() do
      var x = e
      while (x.id == Tk.seq()) and (x.size() == 1) do x = try x(0)? else break end end
      let t: Type = try
          match x.id
          | Tk.k_let() | Tk.k_var() if not x(1)?.is_none() => resolve(x(1)?)
          | Tk.tuple() => _pattern_tuple(x) as TTuple
          else prog.builtin_type("Any")
          end
        else prog.builtin_type("Any") end
      es.push(t)
    end
    TTuple(es)

  fun ref _tuple_member(st: Type, size: USize): (TTuple | None) =>
    """The tuples of `size` elements in a union, joined element by element."""
    var found: (TTuple | None) = None
    match Types.lit(st)
    | let u: TUnion =>
      for m in u.types.values() do
        match Types.lit(m)
        | let tt: TTuple if tt.elems.size() == size =>
          found = match found
            | let f: TTuple =>
              let es = Array[Type]
              var i: USize = 0
              while i < size do
                try es.push(Types.join(f.elems(i)?, tt.elems(i)?)) end
                i = i + 1
              end
              TTuple(es)
            else tt
            end
        end
      end
    end
    found

  fun ref _value_want(st: Type): (Type | None) =>
    match Types.lit(st)
    | let tn: TNominal => tn
    | let u: TUnion => u
    else None
    end

  fun ref _may_raise() =>
    """An error may be raised here: by the method, or to a try's else."""
    if _no_raise > 0 then return end
    // An error that no try within an assignment catches escapes it.
    var k: USize = 0
    while k < _assign_try.size() do
      try if _assign_try(k)? == _in_try then _assign_raised(k)? = true end end
      k = k + 1
    end
    if _in_try == 0 then
      raises = true
    else
      try _err_points(_err_points.size() - 1)?.push(_consumed.clone()) end
    end
    _exit(try _try_depths(_try_depths.size() - 1)? else 0 end)

  fun ref _try(n: Node, want: (Type | None)): Type =>
    """
    A try's else starts where its body may have raised an error: a local
    is consumed there if it was at any of those points.
    """
    try
      let before = _consumed.clone()
      _err_points.push(Array[SetIs[Local]])
      _in_try = _in_try + 1
      _try_depths.push(_scopes.size())
      let b = _expr(n(0)?, want)
      try _try_depths.pop()? end
      _in_try = _in_try - 1
      let points = try _err_points.pop()? else Array[SetIs[Local]] end
      let after_body = _consumed.clone()
      // The else starts at one of the points where the body may raise.
      let start = if points.size() == 0 then before.clone() else SetIs[Local] end
      for pt in points.values() do for l in pt.values() do start.set(l) end end
      _consumed = start
      // A `with`'s try (flagged): its else, which disposes and raises the
      // error again, is never reached if the body can't raise one.
      let unreached = n.flag and (points.size() == 0)
      if unreached then _no_raise = _no_raise + 1 end
      // A body that can't raise never reaches the else: it is dead code,
      // and what it does to the locals doesn't flow on.
      let no_points = points.size() == 0
      if no_points then _dead = _dead + 1 end
      let e = if n(1)?.is_none() then none_type() else _expr(n(1)?, _else_want(b, want)) end
      if no_points then _dead = _dead - 1 end
      if unreached then _no_raise = _no_raise - 1 end
      if no_points then
        _consumed = after_body
      else
        let joins = Array[(Type, SetIs[Local])]
        joins.push((b, after_body))
        joins.push((e, _consumed.clone()))
        _join_consumed(joins)
      end
      if not n(2)?.is_none() then _expr(n(2)?) end
      // A body that can't raise and always jumps away: so does the try.
      match b
      | let _: TJump if points.size() == 0 => return b
      end
      return _branches(b, e, want)
    end
    TError

  fun ref _recover(n: Node, want: (Type | None)): Type =>
    try
      let to = if n(0)?.is_none() then Cap.ciso() else Cap.from_tk(n(0)?.id) end
      let w: (Type | None) = match want
        | let wt: Type => Types.with_cap(wt, Cap.cref())
        else None
        end
      _recover_marks.push(all_locals.size())
      let t0 = _expr(n(1)?, w)
      try _recover_marks.pop()? end
      _has_value(n(1)?, t0, "a recover operand")
      let t = default_lit(t0)
      if checking and not Recovery.ok(t,
        if n(0)?.is_none() then Cap.none() else to end)
      then
        _err(n, "can't recover to this capability")
      end
      return _recovered(t, to)
    end
    TError

  fun ref _recovered(t: Type, to: U8): Type =>
    match t
    | let tn: TNominal =>
      TNominal(tn.ent, tn.args, Caps.recover_cap(tn.cap, to), Eph.ephemeral())
    | let u: TUnion =>
      let ts = Array[Type]
      for m in u.types.values() do ts.push(_recovered(m, to)) end
      TUnion(ts)
    | let tt: TTuple =>
      let ts = Array[Type]
      for m in tt.elems.values() do ts.push(_recovered(m, to)) end
      TTuple(ts)
    | let it: TIsect =>
      let ts = Array[Type]
      for m in it.types.values() do ts.push(_recovered(m, to)) end
      TIsect(ts)
    else t
    end

  fun ref _fpath(e: Node): (Array[String] val | None) =>
    """A field path as ponyc names it: the root (a local or this), fields."""
    try
      match e.id
      | Tk.seq() if e.size() == 1 => _fpath(e(0)?)
      | Tk.k_this() => recover val ["this"] end
      | Tk.reference() =>
        if _find_local(e.text) isnt None then
          let s: String = e.text
          recover val [s] end
        elseif inst.self_ty.ent.field(e.text) isnt None then
          let s: String = e.text
          recover val ["this"; s] end
        end
      | Tk.dot() =>
        match _fpath(e(0)?)
        | let p: Array[String] val =>
          let s: String = e(1)?.text
          let out = recover iso Array[String] end
          for x in p.values() do out.push(x) end
          out.push(s)
          consume out
        end
      end
    end

  fun ref _lhs_has(lhs: Node, path: Array[String] val): Bool =>
    var l = lhs
    try
      while (l.id == Tk.seq()) and (l.size() == 1) do l = l(0)? end
    end
    if l.id == Tk.tuple() then
      for c in l.children.values() do if _lhs_has(c, path) then return true end end
      return false
    end
    match _fpath(l)
    | let p: Array[String] val =>
      if p.size() != path.size() then return false end
      var i: USize = 0
      while i < p.size() do
        try if p(i)? != path(i)? then return false end end
        i = i + 1
      end
      true
    else false
    end

  fun ref _field_consume(n: Node, e: Node) =>
    """
    Consuming a field (ponyc's refer pass): not a let or embed field, and
    only where the innermost assignment reassigns it.
    """
    let tg = try targets(e)? else return end
    if tg.kind != TargetKind.field_read() then return end
    let f = match tg.field | let f': Field => f' else return end
    let path = match _fpath(e)
      | let p: Array[String] val => p
      else
        _err(n, "Cannot consume a field not reached from a local, parameter, "
          + "or 'this'.")
        return
      end
    if (f.kind == Tk.flet()) or (f.kind == Tk.fembed()) then
      let own = (path.size() == 2) and (try path(0)? == "this" else false end)
      _err(n, if own then "can't consume a let or embed field"
        else "can't consume let or embed fields" end)
      return
    end
    let a = try _assign_stack(_assign_stack.size() - 1)? else
        _err(n, "consuming a field is only allowed if it is reassigned in the "
          + "same expression")
        return
      end
    if not (try _lhs_has(a(0)?, path) else false end) then
      _err(n, "consuming a field is only allowed if it is reassigned in the "
        + "same expression")
      return
    end
    let owner = match tg.self_ty | let st: TNominal => st.ent else None end
    // The fields on the way to it, each with the type it is a field of.
    let parents = Array[(String, (Entity | None))]
    var p = try e(0)? else e end
    while true do
      try
        while (p.id == Tk.seq()) and (p.size() == 1) do p = p(0)? end
      end
      match try targets(p)? end
      | let ptg: Target if ptg.kind == TargetKind.field_read() =>
        match ptg.field
        | let pf: Field =>
          parents.push((pf.name, match ptg.self_ty
            | let st: TNominal => st.ent else None end))
        end
      end
      if p.id == Tk.dot() then p = try p(0)? else break end else break end
    end
    let fcr = FieldConsume(a, n, path, owner)
    for pp in parents.values() do fcr.parents.push(pp) end
    _field_consumes.push(fcr)

  fun ref _check_field_consumes() =>
    """Each consumed field, as ponyc's verify pass checks it."""
    for fc in _field_consumes.values() do
      if try _assign_raises(fc.assign)? else false end then
        _err(fc.assign, "can't reassign to a consumed field in an expression "
          + "if there is a partial call involved")
        continue
      end
      try
        let chk = FieldConsumeCheck(prog, fc)
        chk.walk(fc.assign(1)?, this, false)
        chk.tuple_lhs(fc.assign(0)?, this)
      end
    end

  fun ref _consume(n: Node): Type =>
    try
      let e = n(1)?
      let t = _expr(e)
      if checking then _field_consume(n, e) end
      // A consumed value is ephemeral: no alias of it remains.
      let base = match targets.get_or_else(e, Target(255)).local
        | let l: Local =>
          _consumed.set(l)
          l.ty
        else t
        end
      // `consume val x`: the value with that capability.
      let ccap = Cap.from_tk(n(0)?.id)
      let based = if (ccap != Cap.none()) then Types.with_cap(base, ccap) else base end
      return Types.with_eph(based, Eph.ephemeral())
    end
    TError

  fun ref _return(n: Node): Type =>
    try
      if not n(0)?.is_none() then
        let t = _expr(n(0)?, result_type)
        if checking then
          _check_sub(n(0)?, t, result_type, "returned value isn't the result type")
        end
      end
    end
    TJump

  fun ref _as(n: Node): Type =>
    try
      let ot = _expr(n(0)?)
      _has_value(n(0)?, ot, "a cast operand")
      _may_raise()   // after the operand: it is evaluated first
      let tn = n(1)?
      if checking then _check_as(n, ot, tn) end
      if tn.id == Tk.tupletype() then
        var any_skip = false
        for c in tn.children.values() do
          if _is_dontcare_type(c) then any_skip = true end
        end
        if any_skip then
          let full = Array[Type]
          let skip = Array[Bool]
          let kept = Array[Type]
          for c in tn.children.values() do
            if _is_dontcare_type(c) then
              full.push(prog.builtin_type("Any"))
              skip.push(true)
            else
              let ct = resolve(c)
              full.push(ct)
              kept.push(ct)
              skip.push(false)
            end
          end
          as_tuples(n) = (TTuple(full), skip)
          return if kept.size() == 1 then kept(0)? else TTuple(kept) end
        end
      end
      return resolve(tn)
    end
    TError

  fun ref _check_as(n: Node, ot: Type, tn: Node) =>
    """As ponyc's expr_as: no cast to a supertype; none by capability."""
    match ot | let _: TLit => return | let _: TError => return end
    if tn.id == Tk.tupletype() then
      for c in tn.children.values() do
        if _is_dontcare_type(c) then return end
      end
    end
    let t = resolve(tn)
    match t | let _: TError => return end
    if Subtype.is_sub(prog, ot, t) then
      if Subtype.is_sub(prog, t, ot) then
        _err(n, "Cannot cast to same type")
      else
        _err(n, "Cannot cast to subtype")
      end
    elseif Matchtype(prog, ot, t) == MatchResult.deny() then
      _err(n, "this capture violates capabilities")
    end

  fun _is_dontcare_type(c: Node): Bool =>
    try (c.id == Tk.nominal()) and c(0)?.is_none() and (c(1)?.text == "_")
    else false end

  fun ref _ffi(n: Node, want: (Type | None)): Type =>
    try
      let name = n(0)?.text
      let tg = Target(TargetKind.ffi())
      tg.name = name
      var ret: Type = TError
      var decl_params: (Node | None) = None
      match try _scope.modl.ffi(name)? end
      | let d: Node =>
        ret = resolve(d(1)?(0)?)
        tg.byval_result = d(1)?(0)?.has_annotation("by_value")
        decl_params = d(2)?
      else
        // Declarations may also be in another module of the package.
        for modl in _scope.modl.pkg.modules.values() do
          try
            let d = modl.ffi(name)?
            ret = resolve(d(1)?(0)?)
            tg.byval_result = d(1)?(0)?.has_annotation("by_value")
            decl_params = d(2)?
            break
          end
        end
      end
      if not n(1)?.is_none() then ret = resolve(n(1)?(0)?) end
      match ret
      | let _: TError =>
        _err(n, "FFI call to '" + name + "' needs a return type")
        return TError
      end
      let pts = Array[Type]
      match decl_params
      | let dp: Node =>
        for p in dp.children.values() do
          if p.id == Tk.param() then
            pts.push(resolve(p(1)?))
            tg.byval.push(p(1)?.has_annotation("by_value"))
          elseif p.id == Tk.ellipsis() then
            tg.variadic = true
          end
        end
      end
      tg.index = pts.size()
      var i: USize = 0
      for a in n(2)?.children.values() do
        let pt: (Type | None) = try pts(i)? else None end
        let at = default_lit(_expr(a, pt))
        if i >= pts.size() then pts.push(at) end
        tg.args.push(a)
        i = i + 1
      end
      tg.param_types = pts
      tg.result = ret
      targets(n) = tg
      return ret
    end
    TError

  fun ref _array_elem(want: Type, elems: Array[Node]): (Type | None) =>
    """
    The element type of an array literal from what is wanted, as ponyc's
    infer_element_type: an Array's, or an interface's that Array matches
    (by `apply(USize): E ?` or `values(): Iterator[E]`), the most
    specific one, and failing that the one all elements fit.
    """
    let cands = Array[Type]
    _array_elems(want, cands)
    // Equivalent ones once.
    var ts = Array[Type]
    for c in cands.values() do
      var dup = false
      for d in ts.values() do
        if Subtype.is_sub(prog, c, d, true) and Subtype.is_sub(prog, d, c, true) then
          dup = true
        end
      end
      if not dup then ts.push(c) end
    end
    // The most specific.
    if ts.size() > 1 then
      let r = Array[Type]
      for sup in ts.values() do
        var above = false
        for sub in ts.values() do
          if (sub isnt sup) and Subtype.is_sub(prog, sub, sup, true) then above = true end
        end
        if not above then r.push(sup) end
      end
      ts = r
    end
    // The ones every element fits.
    if ts.size() > 1 then
      let r = Array[Type]
      for c in ts.values() do
        var all = true
        for el in elems.values() do
          let elt = try _pretyped(el)? else
              let t' = _expr(el)
              _pretyped(el) = t'
              t'
            end
          match Types.lit(elt) | let _: TLit => break | let _: TError => break end
          if not Subtype.is_sub(prog, elt, Types.with_eph(c, Eph.none()), true) then
            all = false
          end
        end
        if all then r.push(c) end
      end
      ts = r
    end
    try if ts.size() == 1 then return ts(0)? end end
    None

  fun ref _array_elems(want: Type, out: Array[Type]) =>
    match Types.lit(want)
    | let w: TNominal =>
      if w.ent.name == "Array" then
        try out.push(w.args(0)?) end
        return
      end
      if w.ent.kind != Tk.k_interface() then return end
      let found = try _apply_elem(w)? else try _values_elem(w)? end end
      match found
      | let e: Type =>
        try
          let arr = prog.builtin_entity("Array") as Entity
          let guess = TNominal(arr, [e], Cap.ciso(), Eph.ephemeral())
          if Subtype.is_sub(prog, guess, w, true) then out.push(e) end
        end
      end
    | let a: TArrow => _array_elems(a.right, out)
    | let p: TParam =>
      match p.param.constraint | let c: Type => _array_elems(c, out) end
    | let u: TUnion => for m in u.types.values() do _array_elems(m, out) end
    | let i: TIsect => for m in i.types.values() do _array_elems(m, out) end
    end

  fun ref _apply_elem(w: TNominal): Type ? =>
    let m = Lookup.method(prog, w.ent, "apply") as Method
    if (m.cap != Cap.cbox()) or (m.typeparams.size() > 0) or not m.partial() then error end
    let ps = m.params()?
    if ps.size() != 1 then error end
    let pt = prog.resolve(ps(0)?(1)?, Scope(w.ent.modl, w.ent, m))
    match pt
    | let n: TNominal if n.ent.name == "USize" => None
    else error
    end
    _strip_this(Subst(prog.resolve(m.result()?, Scope(w.ent.modl, w.ent, m)),
      w.ent.typeparams, w.args))

  fun ref _values_elem(w: TNominal): Type ? =>
    let m = Lookup.method(prog, w.ent, "values") as Method
    if (m.cap != Cap.cbox()) or (m.typeparams.size() > 0) or m.partial()
      or (m.params()?.size() != 0)
    then
      error
    end
    match prog.resolve(m.result()?, Scope(w.ent.modl, w.ent, m))
    | let it: TNominal if (it.ent.name == "Iterator") and (it.args.size() == 1) =>
      _strip_this(Subst(it.args(0)?, w.ent.typeparams, w.args))
    else error
    end

  fun _strip_this(t: Type): Type =>
    """Without `this->` viewpoints, distributed ones included."""
    match t
    | let a: TArrow =>
      match a.left | let _: TThis => a.right else t end
    | let u: TUnion =>
      let ts = Array[Type]
      for m in u.types.values() do ts.push(_strip_this(m)) end
      TUnion(ts)
    | let i: TIsect =>
      let ts = Array[Type]
      for m in i.types.values() do ts.push(_strip_this(m)) end
      TIsect(ts)
    | let tu: TTuple =>
      let ts = Array[Type]
      for m in tu.elems.values() do ts.push(_strip_this(m)) end
      TTuple(ts)
    | let al: TAlias => _strip_this(al.expand())
    else t
    end

  fun ref _array(n: Node, want: (Type | None)): Type =>
    try
      var et: (Type | None) = None
      if not n(0)?.is_none() then
        et = resolve(n(0)?)
      end
      let elems = Array[Node]
      if not n(1)?.is_none() then
        for e in n(1)?.children.values() do elems.push(e) end
      end
      match want
      | let w: Type if n(0)?.is_none() => et = _array_elem(w, elems)
      end
      var joined: Type = TJump
      let elts = Array[Type]
      for el in elems.values() do
        let elt = _expr(el, et)
        elts.push(default_lit(elt))
        joined = Types.join(joined, default_lit(elt))
      end
      let elem_t: Type = match et
        | let t: Type => t
        else match joined | let _: TJump => none_type() else joined end
        end
      let arr_e = match prog.builtin_entity("Array")
        | let e: Entity => e
        else
          _err(n, "Array is not defined")
          return TError
        end
      let at = TNominal(arr_e, [elem_t], Cap.cref())
      // Array.create(size) then push each element.
      let tg = Target(TargetKind.ctor())
      tg.self_ty = at
      tg.recv = TTypeRef(at)
      tg.meth = Lookup.method(prog, arr_e, "create")
      tg.name = "create"
      tg.result = at
      tg.param_types = [prog.builtin_type("USize")]
      let push = Target(TargetKind.call())
      push.self_ty = at
      push.recv = at
      push.meth = Lookup.method(prog, arr_e, "push")
      push.name = "push"
      push.param_types = [elem_t]
      push.result = none_type()
      tg.sub.push(push)
      tg.args = elems
      targets(n) = tg
      // Recovered, as ponyc does, to what is wanted when every element
      // is safe to write into it.
      var cap = Cap.cref()
      match want
      | let w: TNominal if (w.ent is arr_e) and
        ((w.cap == Cap.cval()) or (w.cap == Cap.ciso()) or (w.cap == Cap.ctrn())) =>
        var safe = true
        for t in elts.values() do if not _safe_write(w.cap, t) then safe = false end end
        if safe then cap = w.cap end
      | let w: Type =>
        // Another type (an interface Array matches) that only a
        // recovered array is: recovered to iso, as ponyc does.
        let r = TNominal(arr_e, [elem_t], Cap.cref(), Eph.ephemeral())
        let i = TNominal(arr_e, [elem_t], Cap.ciso(), Eph.ephemeral())
        if not Subtype.is_sub(prog, r, w, true) and Subtype.is_sub(prog, i, w, true) then
          var safe = true
          for t in elts.values() do if not _safe_write(Cap.ciso(), t) then safe = false end end
          if safe then cap = Cap.ciso() end
        end
      end
      return TNominal(arr_e, [elem_t], cap, Eph.ephemeral())
    end
    TError
