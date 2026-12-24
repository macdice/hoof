"""
replay-trace: Shanks's trace of its host operations (tools/ops-trace.el,
`(call OP (ARG...) RESULT PURE)`), replayed against hoof's own versions
of the operations it has, at the capability level:

    replay-trace < pony-0.78.trace

cap-members, cap-pairs, compatible-caps, view (of a nominal type's
capability), may-be-tag-p and unique-cap-p (of a nominal type).  Calls
on a type parameter's series are skipped: hoof has no series.  Each
disagreement is printed; the exit status is 1 if there is any.
"""
use "collections"
use "../../src/sema"
use "../../src/sexp"
use "../../src/syntax"

class Terms
  """
  Shanks's type terms as hoof's types, with a stand-in class for each
  name (only names, capabilities and structure matter here).  Type
  parameters' series and anything else hoof doesn't have: error.
  """
  let _src: Source = Source("trace", "")
  let _pkg: Package
  let _modl: Module
  let _ents: Map[String, Entity] = Map[String, Entity]

  new create() =>
    let pn = Node(Tk.k_class(), _src, 0, 0)
    _pkg = Package("trace", "trace", pn)
    _modl = Module(_pkg, pn)

  fun ref entity(name: String): Entity =>
    try _ents(name)? else
      let e = Entity(name, Node(Tk.k_class(), _src, 0, 0), _pkg, _modl)
      _ents(name) = e
      e
    end

  fun ref apply(x: SExp): Type ? =>
    let l = x as SList
    let h = (l(0)? as SSym).name
    match h
    | "nom" =>
      let args = Array[Type]
      match l(2)?
      | let al: SList => for a in al.items.values() do args.push(apply(a)?) end
      end
      TNominal(entity((l(1)? as SSym).name), args, Atoms.cap(l(3)?)?,
        Atoms.eph(l(4)?)?)
    | "union" => TUnion(_list(l)?)
    | "isect" => TIsect(_list(l)?)
    | "tuple" => TTuple(_list(l)?)
    else error
    end

  fun ref _list(l: SList): Array[Type] ? =>
    let ts = Array[Type]
    var i: USize = 1
    while i < l.size() do ts.push(apply(l(i)?)?); i = i + 1 end
    ts

primitive Same
  """Structural equality, capabilities and ephemerality included."""
  fun apply(a: Type, b: Type, norm: Bool = false): Bool =>
    match (a, b)
    | (let x: TNominal, let y: TNominal) =>
      if x.ent.name != y.ent.name then return false end
      (let xc, let xe) = if norm then Caps.aliasing(x.cap, x.eph) else (x.cap, x.eph) end
      (let yc, let ye) = if norm then Caps.aliasing(y.cap, y.eph) else (y.cap, y.eph) end
      (xc == yc) and (xe == ye) and _all(x.args, y.args, norm)
    | (let x: TUnion, let y: TUnion) => _all(x.types, y.types, norm)
    | (let x: TIsect, let y: TIsect) => _all(x.types, y.types, norm)
    | (let x: TTuple, let y: TTuple) => _all(x.elems, y.elems, norm)
    else false
    end

  fun _all(a: Array[Type], b: Array[Type], norm: Bool): Bool =>
    if a.size() != b.size() then return false end
    var i: USize = 0
    while i < a.size() do
      try if not apply(a(i)?, b(i)?, norm) then return false end end
      i = i + 1
    end
    true

primitive Atoms
  fun cap(x: SExp): U8 ? =>
    match x
    | let s: SSym =>
      match s.name
      | "iso" => Cap.ciso() | "trn" => Cap.ctrn() | "ref" => Cap.cref()
      | "val" => Cap.cval() | "box" => Cap.cbox() | "tag" => Cap.ctag()
      | ":read" => Cap.read() | ":send" => Cap.send()
      | ":share" => Cap.share() | ":alias" => Cap.alias()
      | ":any" => Cap.any()
      else error
      end
    else error
    end

  fun eph(x: SExp): U8 ? =>
    match x
    | let s: SSym =>
      match s.name
      | "nil" => Eph.none() | "^" => Eph.ephemeral() | "!" => Eph.aliased()
      else error
      end
    | let l: SList if l.size() == 0 => Eph.none()
    else error
    end

  fun truth(x: SExp): Bool =>
    match x
    | let s: SSym => s.name != "nil"
    | let l: SList => l.size() > 0
    else true
    end

  fun nom(x: SExp): (U8, U8) ? =>
    """A nominal type (nom NAME ARGS CAP EPH): its capability."""
    let l = x as SList
    if not l.head_is("nom") then error end
    (cap(l(3)?)?, eph(l(4)?)?)

  fun cap_name(c: U8): String =>
    match c
    | Cap.ciso() => "iso" | Cap.ctrn() => "trn" | Cap.cref() => "ref"
    | Cap.cval() => "val" | Cap.cbox() => "box" | Cap.ctag() => "tag"
    | Cap.read() => ":read" | Cap.send() => ":send" | Cap.share() => ":share"
    | Cap.alias() => ":alias" | Cap.any() => ":any"
    else "?"
    end

  fun eph_name(e: U8): String =>
    match e | Eph.ephemeral() => "^" | Eph.aliased() => "!" else "nil" end

actor Main
  let _env: Env
  var _bad: USize = 0
  var _ok: USize = 0
  var _skipped: USize = 0
  let _terms: Terms = Terms

  new create(env: Env) =>
    _env = env
    env.input(recover Collect(this) end, 65536)

  be text(src: String val) =>
    let r = SReader(src)
    let calls = try r.read_all()? else
      _env.err.print("can't read the trace: " + r.error_message)
      _env.exitcode(2)
      return
    end
    for c in calls.values() do
      try
        let l = c as SList
        if not l.head_is("call") then continue end
        let op = (l(1)? as SSym).name
        let args = l(2)? as SList
        let res = l(3)?
        match _replay(op, args, res)
        | true => _ok = _ok + 1
        | false =>
          _bad = _bad + 1
          _env.out.print("differs: " + SPrint(c))
        | None => _skipped = _skipped + 1
        end
      else
        _skipped = _skipped + 1
      end
    end
    _env.out.print("replayed " + (_ok + _bad).string() + " calls: "
      + _ok.string() + " agree, " + _bad.string() + " differ ("
      + _skipped.string() + " skipped)")
    if _bad > 0 then _env.exitcode(1) end

  fun ref _replay(op: String, a: SList, res: SExp): (Bool | None) =>
    try
      match op
      | "cap-members" =>
        let ms = Caps.members(Atoms.cap(a(0)?)?)
        // Traced as an operation, its result; as a judgment, (RESULT).
        var want = res as SList
        match try want(0)? else None end
        | let inner: SList => want = inner
        end
        if want.size() != ms.size() then return false end
        var i: USize = 0
        while i < ms.size() do
          if Atoms.cap(want(i)?)? != ms(i)? then return false end
          i = i + 1
        end
        true
      | "cap-pairs" =>
        let c = Atoms.cap(a(0)?)?
        let e = Atoms.eph(a(1)?)?
        let want = res as SList
        let ms = Caps.members(c)
        if want.size() != ms.size() then return false end
        var i: USize = 0
        while i < ms.size() do
          (let mc, let me) = Caps.aliasing(ms(i)?, e)
          let p = want(i)? as SList
          // (CAP . EPH): the reader gives a list with a tail, or (CAP).
          if Atoms.cap(p(0)?)? != mc then return false end
          let pe = match p.tail | let t: SExp => Atoms.eph(t)? else Eph.none() end
          if pe != me then return false end
          i = i + 1
        end
        true
      | "compatible-caps" =>
        Caps.compatible(Atoms.cap(a(0)?)?, Atoms.eph(a(1)?)?,
          Atoms.cap(a(2)?)?, Atoms.eph(a(3)?)?) == Atoms.truth(res)
      | "view" =>
        let t = _terms(a(2)?)?
        let want = _terms(res)?
        Same(Types.view_cap(Atoms.cap(a(0)?)?, Atoms.eph(a(1)?)?, t), want)
      | "with-cap" =>
        let t = _terms(a(0)?)?
        let want = _terms((res as SList)(0)?)?
        Same(Types.with_cap(t, Atoms.cap(a(1)?)?, Atoms.eph(a(2)?)?), want)
      | "consume-type" =>
        let t = _terms(a(0)?)?
        if _aliased(t) then return None end
        let want = _terms((res as SList)(0)?)?
        Same(Types.with_eph(t, Eph.ephemeral()), want, true)
      | "may-be-tag-p" =>
        (let c, let e) = Atoms.nom(a(0)?)?
        Caps.can_be_tag(c, e) == Atoms.truth(res)
      | "unique-cap-p" =>
        (let c, let e) = Atoms.nom(a(0)?)?
        Caps.can_be_unique(c, e) == Atoms.truth(res)
      else None
      end
    else
      None
    end

  fun _aliased(t: Type): Bool =>
    match t
    | let n: TNominal => n.eph == Eph.aliased()
    | let u: TUnion => for m in u.types.values() do if _aliased(m) then return true end end; false
    | let i: TIsect => for m in i.types.values() do if _aliased(m) then return true end end; false
    | let tu: TTuple => for m in tu.elems.values() do if _aliased(m) then return true end end; false
    else false
    end

class Collect is InputNotify
  let _main: Main
  var _buf: String iso = recover String end
  new create(main: Main) => _main = main
  fun ref apply(data: Array[U8] iso) => _buf.append(consume data)
  fun ref dispose() =>
    let s: String val = _buf = recover String end
    _main.text(s)
