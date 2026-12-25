use "collections"
use "../syntax"

primitive Cap
  """
  Reference capabilities, and the generic capability sets, as small
  numbers.  `none` is used where no capability has been given.
  """
  fun ciso(): U8 => 0
  fun ctrn(): U8 => 1
  fun cref(): U8 => 2
  fun cval(): U8 => 3
  fun cbox(): U8 => 4
  fun ctag(): U8 => 5
  fun read(): U8 => 6     // #read  = {ref, val, box}
  fun send(): U8 => 7     // #send  = {iso, val, tag}
  fun share(): U8 => 8    // #share = {val, tag}
  fun alias(): U8 => 9    // #alias = {ref, val, box, tag}
  fun any(): U8 => 10     // #any   = {iso, trn, ref, val, box, tag}
  fun none(): U8 => 11

  fun from_tk(k: U16): U8 =>
    match k
    | Tk.c_iso() => ciso()
    | Tk.c_trn() => ctrn()
    | Tk.c_ref() => cref()
    | Tk.c_val() => cval()
    | Tk.c_box() => cbox()
    | Tk.c_tag() => ctag()
    | Tk.cap_read() => read()
    | Tk.cap_send() => send()
    | Tk.cap_share() => share()
    | Tk.cap_alias() => alias()
    | Tk.cap_any() => any()
    else none()
    end

  fun name(c: U8): String =>
    match c
    | ciso() => "iso"
    | ctrn() => "trn"
    | cref() => "ref"
    | cval() => "val"
    | cbox() => "box"
    | ctag() => "tag"
    | read() => "#read"
    | send() => "#send"
    | share() => "#share"
    | alias() => "#alias"
    | any() => "#any"
    else ""
    end

  fun seen(c: U8, eph: U8): U8 =>
    """What a capability is once aliased (iso! is tag, trn! is box)."""
    if eph == Eph.aliased() then
      if c == ciso() then return ctag() end
      if c == ctrn() then return cbox() end
    end
    c

  fun members(c: U8): Array[U8] val =>
    """The capabilities a capability set stands for."""
    match c
    | read() => [cref(); cval(); cbox()]
    | send() => [ciso(); cval(); ctag()]
    | share() => [cval(); ctag()]
    | alias() => [cref(); cval(); cbox(); ctag()]
    | any() => [ciso(); ctrn(); cref(); cval(); cbox(); ctag()]
    else [c]
    end

primitive Eph
  fun none(): U8 => 0
  fun ephemeral(): U8 => 1   // ^
  fun aliased(): U8 => 2     // !

// ---- Types ----
//
// Types are objects that are never changed once made: operations on
// them build new ones.  `TLit` is the exception: an unconstrained number
// literal whose type is settled later.

class TNominal
  let ent: Entity
  let args: Array[Type]
  let cap: U8
  let eph: U8

  new create(ent': Entity, args': Array[Type], cap': U8,
    eph': U8 = Eph.none())
  =>
    ent = ent'
    args = args'
    cap = cap'
    eph = eph'

class TUnion
  let types: Array[Type]
  new create(types': Array[Type]) => types = types'

class TIsect
  let types: Array[Type]
  new create(types': Array[Type]) => types = types'

class TTuple
  let elems: Array[Type]
  new create(elems': Array[Type]) => elems = elems'

class TParam
  let param: TypeParam
  let cap: U8
  let eph: U8
  new create(param': TypeParam, cap': U8, eph': U8 = Eph.none()) =>
    param = param'
    cap = cap'
    eph = eph'

class TArrow
  """`left->right`: right as seen through left (viewpoint adaptation)."""
  let left: Type
  let right: Type
  new create(left': Type, right': Type) =>
    left = left'
    right = right'

class TThis
  """`this` in a viewpoint, standing for the receiver's capability."""
  new create() => None

class TCapType
  """A bare capability used as a viewpoint, as in `box->A`."""
  let cap: U8
  new create(cap': U8) => cap = cap'

class TLit
  """
  A number literal not yet given a type.  `resolved` is filled in when
  the context settles it; otherwise it defaults to I64 or F64.
  """
  let is_float: Bool
  var resolved: (Type | None) = None
  new create(is_float': Bool) => is_float = is_float'

class TTypeRef
  """
  The value of a type name used as an expression, e.g. `Foo` in
  `Foo.create()`.
  """
  let ty: TNominal
  new create(ty': TNominal) => ty = ty'

class TPackageRef
  let pkg: Package
  new create(pkg': Package) => pkg = pkg'

class TJump
  """The type of an expression that never completes: return, error..."""
  new create() => None

class TError
  """A type that could not be worked out; errors were already reported."""
  new create() => None

class TAlias
  """
  A recursive type alias where it mentions itself (`type T is (L |
  Array[T])`): expanded one level when looked at (Types.lit), so that
  the type is finite.
  """
  let prog: Program
  let ent: Entity
  let args: Array[Type]
  let cap: U8
  let eph: U8
  var _body: (Type | None) = None
  new create(prog': Program, ent': Entity, args': Array[Type], cap': U8, eph': U8) =>
    prog = prog'
    ent = ent'
    args = args'
    cap = cap'
    eph = eph'

  fun ref expand(): Type =>
    match _body
    | let b: Type => b
    else
      let b = prog.alias_body(ent, args, cap, eph)
      _body = b
      b
    end

  fun key(): String =>
    var s: String = ent.name
    if args.size() > 0 then
      s = s + "["
      var first = true
      for a in args.values() do
        if not first then s = s + "," end
        first = false
        s = s + Types.string(a)
      end
      s = s + "]"
    end
    s

type Type is (TNominal | TUnion | TIsect | TTuple | TParam | TArrow | TThis
  | TCapType | TLit | TTypeRef | TPackageRef | TJump | TError | TAlias)

primitive Types
  fun string(t: Type box): String =>
    match t
    | let a: TAlias box => a.ent.name
    | let n: TNominal box =>
      var s: String = n.ent.name
      if n.args.size() > 0 then
        s = s + "["
        var first = true
        for a in n.args.values() do
          if not first then s = s + ", " end
          first = false
          s = s + string(a)
        end
        s = s + "]"
      end
      if n.cap != Cap.none() then s = s + " " + Cap.name(n.cap) end
      s + eph_string(n.eph)
    | let u: TUnion box => "(" + _join(u.types, " | ") + ")"
    | let i: TIsect box => "(" + _join(i.types, " & ") + ")"
    | let tu: TTuple box => "(" + _join(tu.elems, ", ") + ")"
    | let p: TParam box =>
      p.param.name + (if p.cap != Cap.none() then " " + Cap.name(p.cap)
        else "" end) + eph_string(p.eph)
    | let a: TArrow box => string(a.left) + "->" + string(a.right)
    | let _: TThis box => "this"
    | let c: TCapType box => Cap.name(c.cap)
    | let l: TLit box =>
      match l.resolved
      | let r: Type box => string(r)
      else if l.is_float then "F64" else "I64" end
      end
    | let r: TTypeRef box => string(r.ty)
    | let p: TPackageRef box => "package " + p.pkg.name
    | let _: TJump box => "None"
    | let _: TError box => "<error>"
    end

  fun eph_string(e: U8): String =>
    match e
    | Eph.ephemeral() => "^"
    | Eph.aliased() => "!"
    else ""
    end

  fun _join(ts: Array[Type] box, sep: String): String =>
    var s: String = ""
    var first = true
    for t in ts.values() do
      if not first then s = s + sep end
      first = false
      s = s + string(t)
    end
    s

  fun lit(t: Type): Type =>
    """Look through a settled literal type (and a recursive alias)."""
    match t
    | let a: TAlias => lit(a.expand())
    | let l: TLit =>
      match l.resolved
      | let r: Type => lit(r)
      else t
      end
    else t
    end

  fun through_val(t: Type): (Type | None) =>
    """
    A viewpoint on a type that is val throughout (a val nominal, or a
    union, tuple or intersection of them): that type, as anything sees
    it.  Otherwise None.
    """
    match t
    | let a: TArrow => if all_val(a.right) then lit(a.right) else None end
    else None
    end

  fun all_val(t: Type): Bool =>
    match lit(t)
    | let n: TNominal => n.cap == Cap.cval()
    | let u: TUnion => for m in u.types.values() do if not all_val(m) then return false end end; true
    | let tu: TTuple => for m in tu.elems.values() do if not all_val(m) then return false end end; true
    | let i: TIsect => for m in i.types.values() do if not all_val(m) then return false end end; true
    | let a: TArrow => all_val(a.right)
    else false
    end

  fun cap_of(t: Type): U8 =>
    match t
    | let n: TNominal => n.cap
    | let p: TParam => p.cap
    | let l: TLit => Cap.cval()
    else Cap.none()
    end

  fun with_cap(t: Type, cap: U8, eph: U8 = Eph.none()): Type =>
    match t
    | let n: TNominal => TNominal(n.ent, n.args, cap, eph)
    | let p: TParam => TParam(p.param, cap, eph)
    | let u: TUnion =>
      let ts = Array[Type]
      for m in u.types.values() do ts.push(with_cap(m, cap, eph)) end
      TUnion(ts)
    | let i: TIsect =>
      let ts = Array[Type]
      for m in i.types.values() do ts.push(with_cap(m, cap, eph)) end
      TIsect(ts)
    | let tu: TTuple =>
      let ts = Array[Type]
      for m in tu.elems.values() do ts.push(with_cap(m, cap, eph)) end
      TTuple(ts)
    else t
    end

  fun view_cap(ocap: U8, oeph: U8, t: Type): Type =>
    """Viewpoint adaptation of t as seen through a reference ocap oeph (▷)."""
    match t
    | let n: TNominal =>
      (let c, let e) = Caps.view(ocap, oeph, n.cap, n.eph)
      TNominal(n.ent, n.args, c, e)
    | let p: TParam =>
      (let c, let e) = Caps.view(ocap, oeph, p.cap, p.eph)
      TParam(p.param, c, e)
    | let u: TUnion =>
      let ts = Array[Type]
      for m in u.types.values() do ts.push(view_cap(ocap, oeph, m)) end
      TUnion(ts)
    | let i: TIsect =>
      let ts = Array[Type]
      let shared = _shares(ocap, oeph, i)
      for m in i.types.values() do
        ts.push(if shared then _view_leaf(ocap, oeph, m) else view_cap(ocap, oeph, m) end)
      end
      TIsect(ts)
    | let tu: TTuple =>
      // Two references taken out of an ephemeral iso or trn may be to one
      // object: where two places of a tuple hold references that aren't
      // sendable, those are seen as through a val (as Shanks's view).
      let shared = _shares(ocap, oeph, tu)
      let ts = Array[Type]
      for m in tu.elems.values() do
        ts.push(if shared then _view_leaf(ocap, oeph, m) else view_cap(ocap, oeph, m) end)
      end
      TTuple(ts)
    | let a: TArrow =>
      match a.left
      | let _: TThis => view_cap(ocap, oeph, a.right)
      | let c: TCapType => view_cap(c.cap, Eph.none(), a.right)
      else a.right
      end
    else t
    end

  fun _shares(ocap: U8, oeph: U8, t: Type): Bool =>
    (oeph == Eph.ephemeral()) and ((ocap == Cap.ciso()) or (ocap == Cap.ctrn()))
      and (_aliasing_positions(t) >= 2)

  fun _view_leaf(ocap: U8, oeph: U8, t: Type): Type =>
    match t
    | let tu: TTuple =>
      let ts = Array[Type]
      for m in tu.elems.values() do ts.push(_view_leaf(ocap, oeph, m)) end
      TTuple(ts)
    else
      if _non_sendable(t) then view_cap(Cap.cval(), Eph.none(), t)
      else view_cap(ocap, oeph, t) end
    end

  fun _aliasing_positions(t: Type): USize =>
    """Places of a tuple (or an intersection of tuples) holding non-sendable references."""
    match t
    | let tu: TTuple =>
      var n: USize = 0
      for m in tu.elems.values() do
        n = n + match m
          | let inner: TTuple => _aliasing_positions(inner)
          else if _non_sendable(m) then 1 else 0 end
          end
      end
      n
    | let i: TIsect =>
      var width: USize = 0
      for m in i.types.values() do
        match m
        | let tt: TTuple => width = width.max(tt.elems.size() + 1)
        else return 0
        end
      end
      var count: USize = 0
      var k: USize = 1
      while k < width do
        for m in i.types.values() do
          match m
          | let tt: TTuple =>
            match try tt.elems(k - 1)? end
            | let e: Type if _non_sendable(e) => count = count + 1; break
            end
          end
        end
        k = k + 1
      end
      count
    else 0
    end

  fun _non_sendable(t: Type): Bool =>
    match t
    | let u: TUnion => for m in u.types.values() do if _non_sendable(m) then return true end end; false
    | let i: TIsect => for m in i.types.values() do if _non_sendable(m) then return true end end; false
    | let tu: TTuple => for m in tu.elems.values() do if _non_sendable(m) then return true end end; false
    | let a: TArrow => _non_sendable(a.right)
    | let n: TNominal => _caps_non_sendable(n.cap, n.eph)
    | let p: TParam => _caps_non_sendable(p.cap, p.eph)
    else false
    end

  fun _caps_non_sendable(cap: U8, eph: U8): Bool =>
    (let c, _) = Caps.aliasing(cap, eph)
    for m in Caps.members(c).values() do
      if not ((m == Cap.ciso()) or (m == Cap.cval()) or (m == Cap.ctag())) then
        return true
      end
    end
    false

  fun has_param(t: Type): Bool =>
    """Whether a type parameter appears in t (type arguments included)."""
    match t
    | let _: TParam => true
    | let n: TNominal => for a in n.args.values() do if has_param(a) then return true end end; false
    | let u: TUnion => for m in u.types.values() do if has_param(m) then return true end end; false
    | let i: TIsect => for m in i.types.values() do if has_param(m) then return true end end; false
    | let tu: TTuple => for m in tu.elems.values() do if has_param(m) then return true end end; false
    | let a: TArrow => has_param(a.left) or has_param(a.right)
    else false
    end

  fun with_eph(t: Type, eph: U8): Type =>
    match t
    | let n: TNominal => TNominal(n.ent, n.args, n.cap, eph)
    | let p: TParam => TParam(p.param, p.cap, eph)
    | let u: TUnion =>
      let ts = Array[Type]
      for m in u.types.values() do ts.push(with_eph(m, eph)) end
      TUnion(ts)
    | let i: TIsect =>
      let ts = Array[Type]
      for m in i.types.values() do ts.push(with_eph(m, eph)) end
      TIsect(ts)
    | let tu: TTuple =>
      let ts = Array[Type]
      for m in tu.elems.values() do ts.push(with_eph(m, eph)) end
      TTuple(ts)
    else t
    end

  fun same(a: Type, b: Type, caps: Bool = false): Bool =>
    """Structural equality, optionally ignoring capabilities."""
    match (a, b)
    | (let x: TAlias, let y: TAlias) => return (x.ent is y.ent) and (x.key() == y.key())
    end
    match (lit(a), lit(b))
    | (let x: TNominal, let y: TNominal) =>
      if x.ent isnt y.ent then return false end
      // String iso! is not String iso (as a type argument, say), but is
      // String tag.
      if caps and (Cap.seen(x.cap, x.eph) != Cap.seen(y.cap, y.eph)) then
        return false
      end
      if x.args.size() != y.args.size() then return false end
      var i: USize = 0
      while i < x.args.size() do
        try
          if not same(x.args(i)?, y.args(i)?, true) then return false end
        end
        i = i + 1
      end
      true
    | (let x: TUnion, let y: TUnion) => _same_set(x.types, y.types, caps)
    | (let x: TIsect, let y: TIsect) => _same_set(x.types, y.types, caps)
    | (let x: TTuple, let y: TTuple) => _same_list(x.elems, y.elems, caps)
    | (let x: TParam, let y: TParam) =>
      (x.param is y.param) and ((not caps) or (x.cap == y.cap))
    | (let x: TLit, let y: TLit) => x.is_float == y.is_float
    | (let x: TJump, let y: TJump) => true
    | (let x: TArrow, let y: TArrow) =>
      same(x.left, y.left, caps) and same(x.right, y.right, caps)
    | (let _: TThis, let _: TThis) => true
    | (let x: TCapType, let y: TCapType) => x.cap == y.cap
    else false
    end

  fun _same_set(a: Array[Type], b: Array[Type], caps: Bool): Bool =>
    """The same members, in any order (a union's or an intersection's)."""
    if a.size() != b.size() then return false end
    for x in a.values() do
      var found = false
      for y in b.values() do if same(x, y, caps) then found = true; break end end
      if not found then return false end
    end
    true

  fun _same_list(a: Array[Type], b: Array[Type], caps: Bool): Bool =>
    if a.size() != b.size() then return false end
    var i: USize = 0
    while i < a.size() do
      try if not same(a(i)?, b(i)?, caps) then return false end end
      i = i + 1
    end
    true

  fun join(a: Type, b: Type): Type =>
    """The union of two types, flattening and removing duplicates."""
    match (a, b)
    | (let _: TJump, _) => return b
    | (_, let _: TJump) => return a
    | (let _: TError, _) => return a
    | (_, let _: TError) => return b
    end
    let out = Array[Type]
    _add_members(out, a)
    _add_members(out, b)
    if out.size() == 1 then try return out(0)? end end
    TUnion(out)

  fun _add_members(out: Array[Type], t: Type) =>
    match lit(t)
    | let u: TUnion => for m in u.types.values() do _add_members(out, m) end
    else
      let t' = lit(t)
      var i: USize = 0
      while i < out.size() do
        try
          let o = out(i)?
          if same(o, t', true) then return end
          // As ponyc does, keep only the wider of two capabilities of the
          // same type: String iso^ | String val is String val.
          match (o, t')
          | (let on: TNominal, let tn: TNominal) if same(on, tn, false) =>
            if Caps.sub(tn.cap, tn.eph, on.cap, on.eph) then return end
            if Caps.sub(on.cap, on.eph, tn.cap, tn.eph) then
              out(i)? = t'
              return
            end
          end
        end
        i = i + 1
      end
      out.push(t')
    end

primitive Arr[A: Any ref]
  fun push_all(into: Array[A], from: Array[A]) =>
    for x in from.values() do into.push(x) end
