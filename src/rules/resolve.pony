// The rules resolved: each rule, the first time its judgment is asked,
// becomes a tree of nodes that run it.  A rule's variables are slots of an
// array (Slots), not names in a map; a pattern, premise or expression is
// an object that does its part, chosen once, not a list whose head is
// looked at each time.  What they do is what the RuleBook's reading of
// the rules says (doc/rules-format.md): patterns bind on first use and
// compare after; a trial (¬, ∀, ∃, expect, an `or` pattern) works on a
// copy of the slots, kept only where the rules keep it.

use "collections"
use "../sexp"

type Slots is Array[(SExp | None)]

class RRules
  """
  A judgment's rules, and for each head its first input may have (as a
  list starting with that symbol), those that could apply to it: those
  that ask for that head, or for none.
  """
  let all: Array[RRule]
  let _by_head: Map[String, Array[RRule]] = Map[String, Array[RRule]]

  new create(all': Array[RRule]) => all = all'

  fun ref for_input(ins: Array[SExp] val): Array[RRule] =>
    let h = match try ins(0)? end
      | let l: SList =>
        match try l.items(0)? end | let y: SSym => y.name else return all end
      else return all
      end
    if _by_head.contains(h) then try return _by_head(h)? end end
    try _by_head(h)? else
      let some = Array[RRule]
      for r in all.values() do
        match r.head
        | let rh: String => if rh == h then some.push(r) end
        else some.push(r)
        end
      end
      _by_head(h) = some
      some
    end

class RRule
  """A rule: its input patterns, premises and output expressions."""
  let ins: Array[RPat] = Array[RPat]
  let premises: Array[RPrem] = Array[RPrem]
  let outs: Array[RExpr] = Array[RExpr]
  var slots: USize = 0
  // The symbol its first input must start with, if it asks for one.
  var head: (String | None) = None

  fun ref apply(b: RuleBook, args: Array[SExp] val): (Array[SExp] val | None) ? =>
    let env = Slots.init(None, slots)
    var k: USize = 0
    while k < ins.size() do
      if not ins(k)?.m(b, env, args(k)?)? then return None end
      k = k + 1
    end
    for p in premises.values() do
      if not p.run(b, env)? then return None end
    end
    if outs.size() == 0 then return recover val Array[SExp] end end
    let n = outs.size()
    let o = recover trn Array[SExp](n) end
    for e in outs.values() do o.push(e.ev(b, env)?) end
    consume o

primitive Premises
  fun all(ps: Array[RPrem] ref, b: RuleBook, env: Slots): Bool ? =>
    for p in ps.values() do if not p.run(b, env)? then return false end end
    true

  fun merge(env: Slots, trial: Slots box) =>
    var i: USize = 0
    while i < trial.size() do
      try env(i)? = trial(i)? end
      i = i + 1
    end

// ---- Patterns ----

trait RPat
  fun ref m(b: RuleBook, env: Slots, v: SExp): Bool ?

class PAny is RPat
  fun ref m(b: RuleBook, env: Slots, v: SExp): Bool => true

class PConst is RPat
  let c: SExp
  new create(c': SExp) => c = c'
  fun ref m(b: RuleBook, env: Slots, v: SExp): Bool => V.equal(c, v)

class PVar is RPat
  """A variable: bound by its first match, compared by the rest."""
  let at: USize
  new create(at': USize) => at = at'
  fun ref m(b: RuleBook, env: Slots, v: SExp): Bool ? =>
    match env(at)?
    | let x: SExp => V.equal(x, v)
    else
      env(at)? = v
      true
    end

class PList is RPat
  """Each element against the next of the value's, then the tail."""
  let items: Array[RPat]
  let tail: (RPat | None)
  new create(items': Array[RPat], tail': (RPat | None)) =>
    items = items'
    tail = tail'
  fun ref m(b: RuleBook, env: Slots, v: SExp): Bool ? =>
    var cur = v
    for p in items.values() do
      (let first, let rest) = try b.uncons(cur)? else return false end
      if not p.m(b, env, first)? then return false end
      cur = rest
    end
    match tail
    | let t: RPat => t.m(b, env, cur)?
    else V.is_false(cur)
    end

class POr is RPat
  """The first alternative that matches, on a copy of the slots."""
  let alts: Array[RPat]
  new create(alts': Array[RPat]) => alts = alts'
  fun ref m(b: RuleBook, env: Slots, v: SExp): Bool ? =>
    for a in alts.values() do
      let trial: Slots = env.clone()
      if a.m(b, trial, v)? then
        Premises.merge(env, trial)
        return true
      end
    end
    false

class PBoth is RPat
  """(@ NAME PATTERN): the pattern, then the name."""
  let name: RPat
  let pat: RPat
  new create(name': RPat, pat': RPat) =>
    name = name'
    pat = pat'
  fun ref m(b: RuleBook, env: Slots, v: SExp): Bool ? =>
    pat.m(b, env, v)? and name.m(b, env, v)?

// ---- Premises ----

trait RPrem
  fun ref run(b: RuleBook, env: Slots): Bool ?

class PrWhen is RPrem
  let e: RExpr
  new create(e': RExpr) => e = e'
  fun ref run(b: RuleBook, env: Slots): Bool ? => not V.is_false(e.ev(b, env)?)

class PrMatch is RPrem
  """(≡ PATTERN EXPR)"""
  let p: RPat
  let e: RExpr
  new create(p': RPat, e': RExpr) =>
    p = p'
    e = e'
  fun ref run(b: RuleBook, env: Slots): Bool ? => p.m(b, env, e.ev(b, env)?)?

class PrNot is RPrem
  """(¬ PREMISE...): they don't all hold (on a copy of the slots)."""
  let ps: Array[RPrem]
  new create(ps': Array[RPrem]) => ps = ps'
  fun ref run(b: RuleBook, env: Slots): Bool ? => not Premises.all(ps, b, env.clone())?

class PrEach is RPrem
  """(∀ x ∈ LIST PREMISE...) or, with some, (∃ ...): each element (one) on a copy."""
  let some: Bool
  let at: USize
  let list: RExpr
  let ps: Array[RPrem]
  new create(some': Bool, at': USize, list': RExpr, ps': Array[RPrem]) =>
    some = some'
    at = at'
    list = list'
    ps = ps'
  fun ref run(b: RuleBook, env: Slots): Bool ? =>
    for item in V.elements(list.ev(b, env)?)?.values() do
      let trial: Slots = env.clone()
      trial(at)? = item
      let ok = Premises.all(ps, b, trial)?
      if some and ok then
        Premises.merge(env, trial)
        return true
      end
      if (not some) and (not ok) then return false end
    end
    not some

class PrDo is RPrem
  let es: Array[RExpr]
  new create(es': Array[RExpr]) => es = es'
  fun ref run(b: RuleBook, env: Slots): Bool ? =>
    for e in es.values() do e.ev(b, env)? end
    true

class PrExpect is RPrem
  """
  (expect PREMISE FORMAT ARG...): if the premise fails (tried on a copy),
  report FORMAT, each %s the next ARG's value; then go on.
  """
  let p: RPrem
  let fmt: (RExpr | None)
  let args: Array[RExpr]
  new create(p': RPrem, fmt': (RExpr | None), args': Array[RExpr]) =>
    p = p'
    fmt = fmt'
    args = args'
  fun ref run(b: RuleBook, env: Slots): Bool ? =>
    if p.run(b, env.clone())? then return true end
    b.expects_failed = b.expects_failed + 1
    match fmt
    | let fe: RExpr =>
      let f = match fe.ev(b, env)? | let t: SStr => t.value else "" end
      let out = recover trn String end
      var a: USize = 0
      var i: USize = 0
      while i < f.size() do
        let c = f(i)?
        if (c == '%') and (try f(i + 1)? == 's' else false end) then
          if a < args.size() then
            match args(a)?.ev(b, env)?
            | let t: SStr => out.append(t.value)
            | let x: SExp => out.append(SPrint(x))
            end
          end
          a = a + 1
          i = i + 2
        else
          out.push(c)
          i = i + 1
        end
      end
      b.host.report(consume out)
    end
    true

class PrWith is RPrem
  """(with ((KEY EXPR)...) PREMISE...): parts of Γ set for the premises, then put back."""
  let keys: Array[SExp] val
  let vals: Array[RExpr]
  let ps: Array[RPrem]
  new create(keys': Array[SExp] val, vals': Array[RExpr], ps': Array[RPrem]) =>
    keys = keys'
    vals = vals'
    ps = ps'
  fun ref run(b: RuleBook, env: Slots): Bool ? =>
    let values = Array[SExp]
    for e in vals.values() do values.push(e.ev(b, env)?) end
    let saved = Array[SExp]
    var k: USize = 0
    while k < keys.size() do
      let kk = keys(k)?
      saved.push(b.host.operation("gamma", [kk])?)
      let v = values(k)?
      b.host.operation("set-gamma", [kk; v])?
      k = k + 1
    end
    var failed = false
    let ok = try Premises.all(ps, b, env)? else failed = true; false end
    k = 0
    while k < keys.size() do
      try
        let kk = keys(k)?
        let sv = saved(k)?
        b.host.operation("set-gamma", [kk; sv])?
      end
      k = k + 1
    end
    if failed then error end
    ok

class PrJudge is RPrem
  """A judgment: its inputs computed, its outputs matched."""
  let name: String
  let ins: Array[RExpr]
  let outs: Array[RPat]
  var target: (JTarget | None) = None
  new create(name': String, ins': Array[RExpr], outs': Array[RPat]) =>
    name = name'
    ins = ins'
    outs = outs'
  fun ref run(b: RuleBook, env: Slots): Bool ? =>
    let n = ins.size()
    let a = recover trn Array[SExp](n) end
    for e in ins.values() do a.push(e.ev(b, env)?) end
    let t = match target | let jt: JTarget => jt else
        let jt = b.target(name)
        target = jt
        jt
      end
    match b.ask_target(t, consume a)?
    | let o: Array[SExp] val =>
      var k: USize = 0
      while k < outs.size() do
        if not outs(k)?.m(b, env, o(k)?)? then return false end
        k = k + 1
      end
      true
    else false
    end

class PrFail is RPrem
  """A premise naming no judgment: a problem with the rules."""
  let message: String
  new create(message': String) => message = message'
  fun ref run(b: RuleBook, env: Slots): Bool ? =>
    b.problem = message
    error

// ---- Expressions ----

trait RExpr
  fun ref ev(b: RuleBook, env: Slots): SExp ?

class EConst is RExpr
  let c: SExp
  new create(c': SExp) => c = c'
  fun ref ev(b: RuleBook, env: Slots): SExp => c

class EVar is RExpr
  let at: USize
  let name: String
  let judgment: String
  new create(at': USize, name': String, judgment': String) =>
    at = at'
    name = name'
    judgment = judgment'
  fun ref ev(b: RuleBook, env: Slots): SExp ? =>
    match env(at)?
    | let x: SExp => x
    else
      b.problem = "unbound " + name + " in " + judgment
      error
    end

class EAndOr is RExpr
  """and (the last value, or the first false) or or (the first true, else nil)."""
  let conj: Bool
  let args: Array[RExpr]
  new create(conj': Bool, args': Array[RExpr]) =>
    conj = conj'
    args = args'
  fun ref ev(b: RuleBook, env: Slots): SExp ? =>
    var last: SExp = b.t_v
    for e in args.values() do
      last = e.ev(b, env)?
      if V.is_false(last) == conj then return if conj then last else last end end
    end
    if conj then last else b.nil_v end

class EIf is RExpr
  let c: RExpr
  let yes: RExpr
  let no: (RExpr | None)
  new create(c': RExpr, yes': RExpr, no': (RExpr | None)) =>
    c = c'
    yes = yes'
    no = no'
  fun ref ev(b: RuleBook, env: Slots): SExp ? =>
    if not V.is_false(c.ev(b, env)?) then yes.ev(b, env)?
    else match no | let n: RExpr => n.ev(b, env)? else b.nil_v end
    end

class ECond is RExpr
  """(cond (TEST EXPR...)...): the first clause whose test holds (else: always)."""
  let clauses: Array[((RExpr | None), Array[RExpr])]
  new create(clauses': Array[((RExpr | None), Array[RExpr])]) => clauses = clauses'
  fun ref ev(b: RuleBook, env: Slots): SExp ? =>
    for (test, body) in clauses.values() do
      let t = match test | let e: RExpr => e.ev(b, env)? else b.t_v end
      if not V.is_false(t) then
        var last = t
        for e in body.values() do last = e.ev(b, env)? end
        return last
      end
    end
    b.nil_v

class EFn is RExpr
  """(fn (PARAM...) BODY...): a function value over a copy of the slots."""
  let params: Array[USize] val
  let body: Array[RExpr]
  new create(params': Array[USize] val, body': Array[RExpr]) =>
    params = params'
    body = body'
  fun ref ev(b: RuleBook, env: Slots): SExp =>
    b.closures.push(Closure(this, env.clone()))
    let at: SExp = SInt((b.closures.size() - 1).i128())
    SList(recover val [as SExp: SSym("#closure"); at] end, None, 0)
  fun ref call1(b: RuleBook, env: Slots, x: SExp): SExp ? =>
    var i: USize = 0
    while i < params.size() do
      env(params(i)?)? = if i == 0 then x else b.nil_v end
      i = i + 1
    end
    var last: SExp = b.nil_v
    for e in body.values() do last = e.ev(b, env)? end
    last

  fun ref call(b: RuleBook, env: Slots, args: Array[SExp] val): SExp ? =>
    """The body, the parameters set in env (the closure's own slots)."""
    var i: USize = 0
    while i < params.size() do
      env(params(i)?)? = try args(i)? else b.nil_v end
      i = i + 1
    end
    var last: SExp = b.nil_v
    for e in body.values() do last = e.ev(b, env)? end
    last

class Closure
  """
  A function value: its body and its own copy of the slots.  The body
  only reads them but for its parameters, so a call writes those in
  place; a call within a call of the same one works on a copy.
  """
  let fn: EFn
  let env: Slots
  var busy: Bool = false

  new create(fn': EFn, env': Slots) =>
    fn = fn'
    env = env'

  fun ref one(b: RuleBook, x: SExp): SExp ? =>
    """A call with one argument, as map and filter make."""
    let e = if busy then env.clone() else env end
    let was = busy
    busy = true
    let r = try fn.call1(b, e, x)? else busy = was; error end
    busy = was
    r

  fun ref apply(b: RuleBook, args: Array[SExp] val): SExp ? =>
    if busy then return fn.call(b, env.clone(), args)? end
    busy = true
    let r = try fn.call(b, env, args)? else busy = false; error end
    busy = false
    r

primitive Args
  fun apply(args: Array[RExpr] ref, b: RuleBook, env: Slots): Array[SExp] val ? =>
    let n = args.size()
    let a = recover trn Array[SExp](n) end
    for e in args.values() do a.push(e.ev(b, env)?) end
    consume a

class EWord is RExpr
  """A word of the vocabulary; the commonest by a number, the rest by name."""
  let code: U8
  let op: String
  let judgment: String
  let args: Array[RExpr]
  new create(code': U8, op': String, judgment': String, args': Array[RExpr]) =>
    code = code'
    op = op'
    judgment = judgment'
    args = args'
  fun ref ev(b: RuleBook, env: Slots): SExp ? =>
    match code
    | 1 => b.w_first(args(0)?.ev(b, env)?)
    | 2 => b.w_rest(args(0)?.ev(b, env)?)
    | 3 => b.w_second(args(0)?.ev(b, env)?)
    | 4 => if V.is_false(args(0)?.ev(b, env)?) then b.t_v else b.nil_v end
    | 5 =>
      let x = args(0)?.ev(b, env)?
      if V.equal(x, args(1)?.ev(b, env)?) then b.t_v else b.nil_v end
    | 6 =>
      let x = args(0)?.ev(b, env)?
      if V.eq(x, args(1)?.ev(b, env)?) then b.t_v else b.nil_v end
    | 7 =>
      let x = args(0)?.ev(b, env)?
      b.pair(x, args(1)?.ev(b, env)?)
    | 8 =>
      let n = args(0)?.ev(b, env)?
      b.w_nth(n, args(1)?.ev(b, env)?)?
    | 9 | 10 =>
      let x = args(0)?.ev(b, env)?
      b.w_member(x, args(1)?.ev(b, env)?, code == 10)?
    | 11 => SInt(V.elements(args(0)?.ev(b, env)?)?.size().i128())
    | 12 => V.list(Args(args, b, env)?)
    | 13 =>
      let f = args(0)?.ev(b, env)?
      b.w_map(f, args(1)?.ev(b, env)?)?
    | 14 | 15 =>
      let f = args(0)?.ev(b, env)?
      b.w_filter(f, args(1)?.ev(b, env)?, code == 14)?
    | 16 =>
      let f = args(0)?.ev(b, env)?
      b.w_any(f, args(1)?.ev(b, env)?)?
    | 17 =>
      let f = args(0)?.ev(b, env)?
      b.w_every(f, args(1)?.ev(b, env)?)?
    else b.vocab(judgment, op, Args(args, b, env)?)?
    end

class EKeyed is RExpr
  """The elements of a list whose first is eq? to a key, or the first such."""
  let key: RExpr
  let list: RExpr
  let first: Bool
  new create(key': RExpr, list': RExpr, first': Bool) =>
    key = key'
    list = list'
    first = first'
  fun ref ev(b: RuleBook, env: Slots): SExp ? =>
    let out = recover trn Array[SExp] end
    var k: (SExp | None) = None
    for x in V.elements(list.ev(b, env)?)?.values() do
      let kv = match k | let kk: SExp => kk else
          let kk = key.ev(b, env)?
          k = kk
          kk
        end
      if V.eq(b.w_first(x), kv) then
        if first then return x end
        out.push(x)
      end
    end
    if first then b.nil_v else V.list(consume out) end

class ECall is RExpr
  """A judgment used as a function, a host operation, or a datum."""
  let kind: U8   // 0 judgment, 1 operation, 2 datum, 3 table-rows
  let name: String
  let head: SExp
  let args: Array[RExpr]
  var target: (JTarget | None) = None
  new create(kind': U8, name': String, head': SExp, args': Array[RExpr]) =>
    kind = kind'
    name = name'
    head = head'
    args = args'
  fun ref ev(b: RuleBook, env: Slots): SExp ? =>
    let a = Args(args, b, env)?
    match kind
    | 0 =>
      let t = match target | let jt: JTarget => jt else
          let jt = b.target(name)
          target = jt
          jt
        end
      match b.ask_target(t, a)?
      | let outs: Array[SExp] val => if outs.size() == 0 then b.t_v else V.list(outs) end
      else b.nil_v
      end
    | 1 => b.host.operation(name, a)?
    | 3 =>
      match try a(0)? end
      | let t: SSym if b.tables.contains(t.name) => b.tables(t.name)?
      else
        if name != "" then b.host.operation(name, a)? else _datum(a) end
      end
    else _datum(a)
    end
  fun _datum(a: Array[SExp] val): SExp =>
    let n = a.size() + 1
    let out = recover trn Array[SExp](n) end
    out.push(head)
    for x in a.values() do out.push(x) end
    SList(consume out, None, 0)

// ---- Resolving ----

class Resolver
  """A judgment's rules made into nodes, its variables numbered rule by rule."""
  let _b: RuleBook
  let _j: RJudgment
  let _slots: Map[String, USize] = Map[String, USize]

  new create(b: RuleBook, j: RJudgment) =>
    _b = b
    _j = j

  fun _keyed(code: U8, args: Array[RExpr]): (RExpr | None) =>
    """
    (filter (fn (v) (eq? (first v) X)) L), and first of it (find's form):
    a scan of L with X computed once, not a function called for each
    element.  The rules look facts up by their local this way, through
    lists that grow with the method.  X must be a variable, a constant
    or first/rest/second of one, and not v.
    """
    try
      match code
      | 14 =>
        let f = args(0)? as EFn
        if (f.params.size() != 1) or (f.body.size() != 1) then return None end
        let v = f.params(0)?
        let t = f.body(0)? as EWord
        if t.code != 6 then return None end
        let key = match (_first_of(t.args(0)?, v), _first_of(t.args(1)?, v))
          | (true, _) => t.args(1)?
          | (_, true) => t.args(0)?
          else return None
          end
        if not _simple(key, v) then return None end
        EKeyed(key, args(1)?, false)
      | 1 =>
        let k = args(0)? as EKeyed
        EKeyed(k.key, k.list, true)
      end
    end

  fun _first_of(e: RExpr, v: USize): Bool =>
    match e
    | let w: EWord if (w.code == 1) and (w.args.size() == 1) =>
      match try w.args(0)? end | let x: EVar => x.at == v else false end
    else false
    end

  fun _simple(e: RExpr, v: USize): Bool =>
    match e
    | let x: EVar => x.at != v
    | let _: EConst => true
    | let w: EWord if (w.code >= 1) and (w.code <= 3) and (w.args.size() == 1) =>
      try _simple(w.args(0)?, v) else false end
    else false
    end

  fun ref rules(): RRules ? =>
    let out = Array[RRule]
    for r in _j.rules.values() do out.push(rule(r)?) end
    RRules(out)

  fun ref rule(r: SList): RRule ? =>
    _slots.clear()
    let rr: RRule ref = RRule
    let premises = r(2)? as SList
    let concl = (r(3)? as SList)(1)? as SList
    var k: USize = 0
    while k < _j.modes.size() do
      if _j.modes(k)? then
        let pk = concl(k + 1)?
        // A first input pattern (SYMBOL ...), SYMBOL a literal: its head.
        if rr.ins.size() == 0 then
          match pk
          | let pl: SList if pl.items.size() > 0 =>
            match pl.items(0)?
            | let hs: SSym if _self_matching(hs.name) and not pl.head_is("or") and not pl.head_is("@") =>
              rr.head = hs.name
            end
          end
        end
        rr.ins.push(pat(pk)?)
      end
      k = k + 1
    end
    var p: USize = 1
    while p < premises.size() do
      rr.premises.push(prem(premises(p)?)?)
      p = p + 1
    end
    k = 0
    while k < _j.modes.size() do
      if not _j.modes(k)? then rr.outs.push(expr(concl(k + 1)?)?) end
      k = k + 1
    end
    rr.slots = _slots.size()
    rr

  fun ref _slot(name: String): USize =>
    try _slots(name)? else
      let at = _slots.size()
      _slots(name) = at
      at
    end

  fun _self_matching(name: String): Bool =>
    _b.literals.contains(name) or (name == "nil") or (name == "t")

  fun ref pat(p: SExp): RPat ? =>
    match p
    | let s: SSym =>
      if s.name == "_" then PAny
      elseif _self_matching(s.name) then PConst(s)
      else PVar(_slot(s.name))
      end
    | let l: SList =>
      if l.head_is("or") then
        let alts = Array[RPat]
        var i: USize = 1
        while i < l.size() do alts.push(pat(l(i)?)?); i = i + 1 end
        POr(alts)
      elseif l.head_is("@") then
        PBoth(pat(l(1)?)?, pat(l(2)?)?)
      else
        let items = Array[RPat]
        for x in l.items.values() do items.push(pat(x)?) end
        PList(items, match l.tail | let t: SExp => pat(t)? else None end)
      end
    else PConst(p)
    end

  fun ref _prems(l: SList, from: USize): Array[RPrem] ? =>
    let out = Array[RPrem]
    var i = from
    while i < l.size() do out.push(prem(l(i)?)?); i = i + 1 end
    out

  fun ref prem(p: SExp): RPrem ? =>
    let l = p as SList
    let head = (l(0)? as SSym).name
    match head
    | "when" | "if" => PrWhen(expr(l(1)?)?)
    | "≡" => PrMatch(pat(l(1)?)?, expr(l(2)?)?)
    | "¬" => PrNot(_prems(l, 1)?)
    | "∀" | "∃" =>
      let at = _slot((l(1)? as SSym).name)
      PrEach(head == "∃", at, expr(l(3)?)?, _prems(l, 4)?)
    | "do" =>
      let es = Array[RExpr]
      var i: USize = 1
      while i < l.size() do es.push(expr(l(i)?)?); i = i + 1 end
      PrDo(es)
    | "expect" =>
      let args = Array[RExpr]
      var i: USize = 3
      while i < l.size() do args.push(expr(l(i)?)?); i = i + 1 end
      PrExpect(prem(l(1)?)?, if l.size() > 2 then expr(l(2)?)? else None end, args)
    | "with" =>
      let keys = recover trn Array[SExp] end
      let vals = Array[RExpr]
      for bnd in (l(1)? as SList).items.values() do
        let bl = bnd as SList
        keys.push(bl(0)?)
        vals.push(expr(bl(1)?)?)
      end
      PrWith(consume keys, vals, _prems(l, 2)?)
    else
      let jj = try _b.judgments(head)? else return PrFail("no judgment " + head) end
      let ins = Array[RExpr]
      let outs = Array[RPat]
      var k: USize = 0
      while k < jj.modes.size() do
        if jj.modes(k)? then ins.push(expr(l(k + 1)?)?) else outs.push(pat(l(k + 1)?)?) end
        k = k + 1
      end
      PrJudge(head, ins, outs)
    end

  fun ref expr(e: SExp): RExpr ? =>
    match e
    | let s: SSym =>
      if _self_matching(s.name) then EConst(s) else EVar(_slot(s.name), s.name, _j.name) end
    | let l: SList =>
      if V.is_false(l) then return EConst(_b.nil_v) end
      let op = match l(0)? | let s: SSym => s.name else "" end
      match op
      | "quote" => EConst(l(1)?)
      | "function" => EConst(SList(recover val [as SExp: SSym("#function"); l(1)?] end, None, 0))
      | "and" | "or" => EAndOr(op == "and", _exprs(l, 1)?)
      | "if" => EIf(expr(l(1)?)?, expr(l(2)?)?, if l.size() > 3 then expr(l(3)?)? else None end)
      | "cond" =>
        let clauses = Array[((RExpr | None), Array[RExpr])]
        var i: USize = 1
        while i < l.size() do
          let c = l(i)? as SList
          let test: (RExpr | None) = match c(0)?
            | let els: SSym if els.name == "else" => None
            else expr(c(0)?)?
            end
          clauses.push((test, _exprs(c, 1)?))
          i = i + 1
        end
        ECond(clauses)
      | "fn" =>
        let ps = recover trn Array[USize] end
        for x in V.elements(l(1)?)?.values() do ps.push(_slot((x as SSym).name)) end
        EFn(consume ps, _exprs(l, 2)?)
      else
        let args = _exprs(l, 1)?
        if RuleBook.is_word(op) then
          let code: U8 = match op
            | "first" | "head" if args.size() == 1 => 1
            | "rest" if args.size() == 1 => 2
            | "second" if args.size() == 1 => 3
            | "not" | "null" | "null?" if args.size() == 1 => 4
            | "equal?" | "equal" if args.size() == 2 => 5
            | "eq?" | "eqv?" | "eq" if args.size() == 2 => 6
            | "cons" if args.size() == 2 => 7
            | "nth" if args.size() == 2 => 8
            | "member" | "member-equal" if (args.size() == 2) and
              not ((op == "member") and (_b.format < 3)) => 9
            | "memq" | "memv" | "member" if args.size() == 2 => 10
            | "length" if args.size() == 1 => 11
            | "list" => 12
            | "map" if args.size() == 2 => 13
            | "filter" if args.size() == 2 => 14
            | "remove" | "remove-if" if args.size() == 2 => 15
            | "any" if args.size() == 2 => 16
            | "every" | "all" if args.size() == 2 => 17
            else 0
            end
          match _keyed(code, args)
          | let k: RExpr => k
          else EWord(code, op, _j.name, args)
          end
        elseif _b.judgments.contains(op) then ECall(0, op, l(0)?, args)
        elseif op == "table-rows" then
          let host_op = if _j.helpers.contains(op) or _b.operations.contains(op) then
              try _j.helpers(op)? else op end
            else "" end
          ECall(3, host_op, l(0)?, args)
        elseif _j.helpers.contains(op) or _b.operations.contains(op) then
          ECall(1, try _j.helpers(op)? else op end, l(0)?, args)
        else ECall(2, op, l(0)?, args)
        end
      end
    else EConst(e)
    end

  fun ref _exprs(l: SList, from: USize): Array[RExpr] ? =>
    let out = Array[RExpr]
    var i = from
    while i < l.size() do out.push(expr(l(i)?)?); i = i + 1 end
    out
