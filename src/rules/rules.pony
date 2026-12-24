"""
An interpreter of the rule format of spec/pony-0.78.2/pony-0.78.2.rules (format
versions 2 and 3, as its header describes them; Format3 reads version 3
into the forms of version 2): judgments, tried rule by rule,
with patterns, premises (with included: parts of Γ given values through
the host's gamma and set-gamma for some premises, and put back) and the
whole expression vocabulary, functions (fn, function) as values; the
outputs of a judgment flagged cached are remembered.  Values are
s-expressions (src/sexp); `nil` and the empty list are one value, false,
and `t` is true.

Operations (what a judgment's helpers name) and judgments without rules
are the host's: a host gives them through `Host`.  With the default
host, asking for one is an internal error, so the judgments that need
none (the ones pony-0.78.2.goals covers) run as they are.

Plain Pony, compiled by ponyc or by hoof unchecked.
"""
use "collections"
use @write[ISize](fd: I32, buf: Pointer[U8] tag, n: USize)
use "../sexp"

class JTarget
  """
  A judgment as goals name it, looked up once: its own name, the
  judgment (None for a name the rules don't define), whether the host
  wraps it, and its rules once resolved.
  """
  let name: String
  let j: (RJudgment | None)
  let wrapped: Bool
  var rules: (RRules | None) = None
  new create(name': String, j': (RJudgment | None), wrapped': Bool) =>
    name = name'
    j = j'
    wrapped = wrapped'

class val RJudgment
  let name: String
  let modes: Array[Bool] val            // true for an input
  let ascii: String
  let helpers: Map[String, String] val  // short name -> operation
  let rules: Array[SList] val           // (rule NAME (premises ...) (conclusion ...))
  let cached: Bool
  // A goal met again while it is being proved holds.
  let coinductive: Bool

  new val create(name': String, modes': Array[Bool] val, ascii': String,
    helpers': Map[String, String] val, rules': Array[SList] val,
    cached': Bool = false, coinductive': Bool = false)
  =>
    coinductive = coinductive'
    name = name'
    modes = modes'
    ascii = ascii'
    helpers = helpers'
    rules = rules'
    cached = cached'

  fun ins(): USize =>
    var n: USize = 0
    for m in modes.values() do if m then n = n + 1 end end
    n

interface Host
  """
  What the rules ask of their host: operations, rule-less judgments and
  the judgments the host wraps (RuleBook.wrapped), and the errors that
  expect premises report.
  """
  fun ref operation(name: String, args: Array[SExp] val): SExp ?
  fun ref judge(name: String, ins: Array[SExp] val): (Array[SExp] val | None) ?
  fun ref report(message: String) => None

class NoHost is Host
  var asked: String = ""
  new create() => None
  fun ref operation(name: String, args: Array[SExp] val): SExp ? =>
    asked = "operation " + name
    error
  fun ref judge(name: String, ins: Array[SExp] val): (Array[SExp] val | None) ? =>
    asked = "judgment " + name
    error

primitive V
  """Values: nil, t, and the tests on them."""
  fun nodes(x: SExp, limit: USize): USize =>
    """How many nodes x has as a tree (shared parts counted each time), up to limit."""
    match x
    | let l: SList =>
      var n: USize = 1
      for y in l.items.values() do
        n = n + nodes(y, limit)
        if n > limit then return n end
      end
      match l.tail | let tl: SExp => n = n + nodes(tl, limit) end
      n
    else 1
    end

  fun compare(a: SExp, b: SExp): I32 ? =>
    """
    Compare two integers: SInts, or beyond 128 bits a symbol of the
    decimal digits (as RuleAst gives Emacs's bignums).
    """
    match (a, b)
    | (let x: SInt, let y: SInt) =>
      if x.value < y.value then -1 elseif x.value > y.value then 1 else 0 end
    else
      (let an, let ad) = _digits(a)?
      (let bn, let bd) = _digits(b)?
      if an != bn then return if an then -1 else 1 end end
      let mag: I32 =
        if ad.size() != bd.size() then (if ad.size() < bd.size() then -1 else 1 end)
        elseif ad < bd then -1 elseif ad > bd then 1 else 0 end
      if an then -mag else mag end
    end

  fun _digits(x: SExp): (Bool, String) ? =>
    match x
    | let i: SInt =>
      if i.value < 0 then (true, i.value.abs().string()) else (false, i.value.string()) end
    | let s: SSym =>
      let neg = s.name.at("-")
      let d: String = if neg then s.name.substring(1) else s.name end
      if (d.size() == 0) or not _all_digits(d) then error end
      (neg, d)
    else error
    end

  fun _all_digits(s: String): Bool =>
    for c in s.values() do if (c < '0') or (c > '9') then return false end end
    true

  fun nothing(): SExp => SSym("nil")
  fun t(): SExp => SSym("t")
  fun bool(b: Bool): SExp => if b then t() else nothing() end

  fun is_false(v: SExp): Bool =>
    match v
    | let s: SSym => s.nil
    | let l: SList => (l.items.size() == 0) and (l.tail is None)
    else false
    end

  fun list(items: Array[SExp] val): SExp =>
    if items.size() == 0 then nothing() else SList(items, None, 0) end

  fun elements(v: SExp): Array[SExp] val ? =>
    """The elements of a proper list (nil is the empty list)."""
    if is_false(v) then return recover val Array[SExp] end end
    match v
    | let l: SList if l.tail is None => l.items
    | let l: SList =>
      // A dotted list whose tail is a list: flatten.
      let out = recover trn Array[SExp] end
      for x in l.items.values() do out.push(x) end
      match l.tail
      | let tl: SExp => for y in elements(tl)?.values() do out.push(y) end
      end
      consume out
    else error
    end

  fun equal(a: SExp, b: SExp): Bool =>
    if a is b then return true end
    if is_false(a) and is_false(b) then return true end
    match (a, b)
    | (let x: SSym, let y: SSym) => (x.nil == y.nil) and (x.name == y.name)
    | (let x: SInt, let y: SInt) => x.value == y.value
    | (let x: SStr, let y: SStr) => x.value == y.value
    | (let x: SList, let y: SList) =>
      // Pair by pair, so dotted lists ((A . B)) compare too.
      (let xa, let xt) = _flat(x)
      (let ya, let yt) = _flat(y)
      if xa.size() != ya.size() then return false end
      var i: USize = 0
      while i < xa.size() do
        try if not equal(xa(i)?, ya(i)?) then return false end else return false end
        i = i + 1
      end
      match (xt, yt)
      | (None, None) => true
      | (let p: SExp, let q: SExp) => equal(p, q)
      else false
      end
    else false
    end

  fun _flat(l: SList): (Array[SExp] val, (SExp | None)) =>
    """A list's elements, through tails that are lists, and its final atom."""
    let out = recover trn Array[SExp] end
    var cur: SList = l
    while true do
      for x in cur.items.values() do out.push(x) end
      match cur.tail
      | let tl: SList => if is_false(tl) then return (consume out, None) end; cur = tl
      | let ta: SExp => if is_false(ta) then return (consume out, None) end; return (consume out, ta)
      else return (consume out, None)
      end
    end
    (consume out, None)

  fun eq(a: SExp, b: SExp): Bool =>
    """
    Atoms the same; lists only if one list; nil, written as the symbol
    or the empty list, is one value (as in Lisp and, the symbol read as
    the empty list, in Scheme).
    """
    if is_false(a) and is_false(b) then return true end
    match (a, b)
    | (let x: SList, let y: SList) => (x is y) or (is_false(x) and is_false(y))
    | (let x: SList, _) => false
    | (_, let y: SList) => false
    else equal(a, b)
    end

class RuleBook
  """The judgments of a rule file, and running them."""
  let judgments: Map[String, RJudgment] = Map[String, RJudgment]
  let by_ascii: Map[String, String] = Map[String, String]
  let literals: Set[String] = Set[String]
  // Function values: (#closure N) is closures(N), its parameters, body,
  // environment and judgment; (#function NAME) a judgment or helper.
  let closures: Array[Closure] = Array[Closure]
  // Each judgment's rules, resolved the first time it is asked.
  let _targets: Map[String, JTarget] = Map[String, JTarget]
  // The coinductive goals being proved: (NAME, INPUTS).
  let _assumed: Array[(String, Array[SExp] val)] = Array[(String, Array[SExp] val)]
  let _stack: Array[String] = Array[String]
  var counting: Bool = false
  var asked: USize = 0
  let counts: Map[String, USize] = Map[String, USize]
  let _memo: Map[String, (Array[SExp] val | None)] =
    Map[String, (Array[SExp] val | None)]
  let tables: Map[String, SExp] = Map[String, SExp]   // NAME -> rows
  // nil and t, made once.
  let nil_v: SExp = SSym("nil")
  let t_v: SExp = SSym("t")
  let operations: Set[String] = Set[String]
  var format: I64 = 2
  var host: Host = NoHost
  var problem: String = ""
  var expects_failed: USize = 0
  // Judgments the host answers for, around their rules (it asks them
  // with ask_rules).
  let wrapped: Set[String] = Set[String]
  // Judgments (by ASCII name, or "*") whose calls are noted in trace_log.
  let traced: Set[String] = Set[String]
  let trace_log: Array[String] = Array[String]
  var _depth: USize = 0

  new create() => None

  fun ref load(forms0: Array[SExp] val) ? =>
    format = Format3.version(forms0)
    let forms = Format3(forms0)?
    for f in forms.values() do
      match f
      | let l: SList if l.head_is("vocabulary") =>
        // A reader implements every word it is offered.
        var i: USize = 1
        while i < l.size() do
          let w = ((l(i)? as SList)(0)? as SSym).name
          if not _implements(w) then
            problem = "the vocabulary word " + w + " isn't implemented"
            error
          end
          i = i + 1
        end
      | let l: SList if l.head_is("operation") =>
        operations.set((l(1)? as SSym).name)
      | let l: SList if l.head_is("table") => _table(l)?
      | let l: SList if l.head_is("literals") =>
        var i: USize = 1
        while i < l.size() do
          match l(i)? | let s: SSym => literals.set(s.name) end
          i = i + 1
        end
      | let l: SList if l.head_is("judgment") => _judgment(l)?
      end
    end

  fun _implements(w: String): Bool =>
    match w
    | "quote" | "not" | "and" | "or" | "if" | "cond" | "begin" | "eqv?" | "eq?"
    | "equal?" | "memv" | "memq" | "member" | "first" | "rest" | "second"
    | "nth" | "head" | "length" | "null?" | "list" | "cons" | "append" | "map"
    | "remove" | "filter" | "any" | "every" | "delete-duplicates"
    | "concatenate" | "zip" | "fn" | "function" | "<" | "<=" | ">" | "="
    | "dec" | "inc" | "reverse" | "symbol->string" | "string->symbol"
    | "string-prefix?" | "string-downcase" | "string-split" | "string-join"
    | "string->number" | "float?" | "symbol?" | "pair?" | "fail"
    // format 2's spellings
    | "eq" | "equal" | "member-equal" | "null" | "remove-if" | "all"
    | "delete-dups" | "append-all" => true
    else false
    end

  fun ref _table(l: SList) ? =>
    """(table NAME DOC (COLUMN...) ROW...): its rows, a last COLUMN... the rest."""
    let name = (l(1)? as SSym).name
    var i: USize = 2
    match l(i)? | let _: SStr => i = i + 1 end
    let cols = l(i)? as SList
    i = i + 1
    let rows = recover trn Array[SExp] end
    while i < l.size() do
      // Each row is the list of its values; a last column COLUMN...
      // just takes the rest of them.
      rows.push(V.list(V.elements(l(i)?)?))
      i = i + 1
    end
    tables(name) = V.list(consume rows)

  fun ref _judgment(l: SList) ? =>
    let name = (l(1)? as SSym).name
    let modes = recover trn Array[Bool] end
    var ascii: String = name
    let helpers = recover trn Map[String, String] end
    let rules = recover trn Array[SList] end
    var cached = false
    var pure = false
    var coinductive = false
    var i: USize = 2
    while i < l.size() do
      let part = l(i)? as SList
      if part.head_is("modes") then
        var k: USize = 1
        while k < part.size() do
          modes.push((part(k)? as SSym).name == "in")
          k = k + 1
        end
      elseif part.head_is("ascii-name") then
        ascii = (part(1)? as SSym).name
      elseif part.head_is("helpers") then
        var k: USize = 1
        while k < part.size() do
          let h = part(k)? as SList
          helpers((h(0)? as SSym).name) = (h(1)? as SSym).name
          k = k + 1
        end
      elseif part.head_is("rule") then
        rules.push(part)
      elseif part.head_is("flags") then
        var k: USize = 1
        while k < part.size() do
          match part(k)?
          // Only those Shanks caches (its naming's :cached): caching
          // every pure judgment keeps too much for a long check.
          | let f: SSym if f.name == "cached" => cached = true
          | let f: SSym if f.name == "pure" => pure = true
          | let f: SSym if f.name == "coinductive" => coinductive = true
          end
          k = k + 1
        end
      end
      i = i + 1
    end
    if pure and ((ascii == "short-name") or (ascii == "tuple-index")) then cached = true end
    judgments(name) = RJudgment(name, consume modes, ascii, consume helpers,
      consume rules, cached, coinductive)
    by_ascii(ascii) = name

  // ---- Asking a judgment ----

  fun ref forget() =>
    """Forget remembered outputs: for another program."""
    _memo.clear()

  fun ref target(name: String): JTarget =>
    """The judgment a goal names, by its name or its ASCII name."""
    try return _targets(name)? end
    let n = if judgments.contains(name) then name else by_ascii.get_or_else(name, name) end
    let j = try judgments(n)? end
    let w = match j | let rj: RJudgment => wrapped.contains(rj.ascii) else false end
    let t = JTarget(n, j, w)
    _targets(name) = t
    t

  fun ref ask(name: String, ins: Array[SExp] val): (Array[SExp] val | None) ? =>
    """The outputs (none, for a predicate that holds), or None."""
    ask_target(target(name), ins)?

  fun ref ask_target(t: JTarget, ins: Array[SExp] val): (Array[SExp] val | None) ? =>
    """As ask, the judgment looked up already."""
    if traced.size() == 0 then return _dispatch(t, ins)? end
    let a = match t.j | let j: RJudgment => j.ascii else t.name end
    if not (traced.contains(a) or traced.contains("*")) then return _dispatch(t, ins)? end
    let line = String
    var i: USize = 0
    while i < _depth do line.append(" "); i = i + 1 end
    line.append("(" + a)
    for x in ins.values() do line.append(" "); line.append(SPrint(x)) end
    line.append(")")
    _depth = _depth + 1
    let r = try _dispatch(t, ins)? else
        _depth = _depth - 1
        line.append(" => ERROR")
        trace_log.push(line.clone())
        error
      end
    _depth = _depth - 1
    match r
    | let o: Array[SExp] val =>
      line.append(" =>")
      for x in o.values() do line.append(" "); line.append(SPrint(x)) end
    else line.append(" => FAILS")
    end
    trace_log.push(line.clone())
    r

  fun ref _dispatch(t: JTarget, ins: Array[SExp] val): (Array[SExp] val | None) ? =>
    let n = t.name
    // A goal this deep is a recursion the rules don't end: a problem,
    // with the judgments it went round, not a crash.
    if _stack.size() >= 1500 then
      if problem == "" then
        problem = "too deep in judgments:"
        var i = _stack.size() - 24
        while i < _stack.size() do
          problem = problem + " " + try _stack(i)? else "" end
          i = i + 1
        end
      end
      error
    end
    _stack.push(n)
    if counting then
      counts.upsert(n, 1, {(a: USize, b: USize): USize => a + b })
      var nodes: USize = 0
      for x in ins.values() do nodes = nodes + V.nodes(x, 2000000) end
      if nodes > 20000 then
        let l: String val = "big: " + n + " " + nodes.string() + " nodes\n"
        @write(I32(2), l.cpointer(), l.size())
      end
      asked = asked + 1
      if (asked % 5000) == 0 then
        let top = Array[(USize, String)]
        for (k, v) in counts.pairs() do top.push((v, k)) end
        var line: String iso = recover String end
        line.append("asked " + asked.string() + ", depth " + _stack.size().string() + ":")
        var shown: USize = 0
        while shown < 12 do
          var best: USize = 0
          var bi: USize = 0
          var i: USize = 0
          for (v, _) in top.values() do if v > best then best = v; bi = i end; i = i + 1 end
          try line.append(" " + top(bi)?._2 + "=" + best.string()); top(bi)? = (0, "") end
          shown = shown + 1
        end
        line.append("\n")
        let l: String val = consume line
        @write(I32(2), l.cpointer(), l.size())
      end
    end
    let r = try
        match t.j
        | let j: RJudgment if t.wrapped =>
          try
            let o = host.judge(j.ascii, ins)?
            try _stack.pop()? end
            return o
          end
        end
        _rules(t, ins)?
      else
        try _stack.pop()? end
        error
      end
    try _stack.pop()? end
    r

  fun ref ask_rules(name: String, ins: Array[SExp] val)
    : (Array[SExp] val | None) ?
  =>
    """As ask, by the judgment's rules even where the host wraps it."""
    _rules(target(name), ins)?

  fun ref _rules(t: JTarget, ins: Array[SExp] val): (Array[SExp] val | None) ? =>
    let name = t.name
    let j = match t.j | let rj: RJudgment => rj else
        problem = "no judgment " + name
        error
      end
    if j.rules.size() == 0 then return host.judge(j.ascii, ins)? end
    let key: String val = if j.cached then
        let k = recover trn String end
        k.append(name)
        for x in ins.values() do k.append(" "); k.append(SPrint(x)) end
        consume k
      else "" end
    if j.cached then try return _memo(key)? end end
    // A coinductive goal met again, while it is being proved, holds.
    if j.coinductive then
      for (gn, gi) in _assumed.values() do
        if (gn == name) and (gi.size() == ins.size()) then
          var same = true
          var i: USize = 0
          while same and (i < ins.size()) do
            same = try V.equal(gi(i)?, ins(i)?) else false end
            i = i + 1
          end
          if same then return recover val Array[SExp] end end
        end
      end
      _assumed.push((name, ins))
    end
    let rules = match t.rules | let rs: RRules => rs else
        let rs = Resolver(this, j).rules()?
        t.rules = rs
        rs
      end
    var result: (Array[SExp] val | None) = None
    for r in rules.for_input(ins).values() do
      match try r(this, ins)? else
          if j.coinductive then try _assumed.pop()? end end
          error
        end
      | let outs: Array[SExp] val => result = outs; break
      end
    end
    if j.coinductive then try _assumed.pop()? end end
    if j.cached then _memo(key) = result end
    result

  fun _uncons(v: SExp): (SExp, SExp) ? =>
    """A list's first element and the rest (sharing its elements)."""
    match v
    | let l: SList if l.items.size() > 0 =>
      let r: Array[SExp] val = l.items.trim(1)
      let tail_value: SExp =
        if r.size() == 0 then
          match l.tail | let t: SExp => t else nil_v end
        else
          SList(r, l.tail, l.line)
        end
      (l.items(0)?, tail_value)
    else error
    end

  fun uncons(v: SExp): (SExp, SExp) ? => _uncons(v)?

  fun pair(x: SExp, y: SExp): SExp => _pair(x, y)

  // The words resolved rules use most, by their arguments.
  fun w_first(x: SExp): SExp =>
    match x
    | let l: SList if l.items.size() > 0 => try l.items(0)? else nil_v end
    else nil_v
    end

  fun w_rest(x: SExp): SExp =>
    match x
    | let l: SList if l.items.size() > 0 => try _uncons(l)?._2 else nil_v end
    else nil_v
    end

  fun w_second(x: SExp): SExp =>
    try
      let l = x as SList
      if l.items.size() > 1 then l.items(1)? else _uncons(_uncons(l)?._2)?._1 end
    else nil_v end

  fun w_nth(n': SExp, x: SExp): SExp ? =>
    var cur = x
    var n = (n' as SInt).value
    try
      while n > 0 do cur = _uncons(cur)?._2; n = n - 1 end
      _uncons(cur)?._1
    else nil_v end

  fun w_member(x: SExp, l: SExp, by_eq: Bool): SExp ? =>
    let xs = V.elements(l)?
    var i: USize = 0
    while i < xs.size() do
      let hit = if by_eq then V.eq(x, xs(i)?) else V.equal(x, xs(i)?) end
      if hit then return V.list(_from(xs, i)) end
      i = i + 1
    end
    nil_v

  fun ref _closure(f: SExp): (Closure | None) =>
    """The function value f, if it is a closure (once, for a whole list)."""
    try
      let fl = f as SList
      if (fl(0)? as SSym).name == "#closure" then return closures((fl(1)? as SInt).value.usize())? end
    end
    None

  fun ref _call1(c: (Closure | None), f: SExp, x: SExp): SExp ? =>
    match c
    | let cl: Closure => cl.one(this, x)?
    else call_fn(f, [x])?
    end

  fun ref w_map(f: SExp, l: SExp): SExp ? =>
    let c = _closure(f)
    let out = recover trn Array[SExp] end
    for x in V.elements(l)?.values() do out.push(_call1(c, f, x)?) end
    V.list(consume out)

  fun ref w_filter(f: SExp, l: SExp, keep: Bool): SExp ? =>
    let c = _closure(f)
    let out = recover trn Array[SExp] end
    for x in V.elements(l)?.values() do
      if (not V.is_false(_call1(c, f, x)?)) == keep then out.push(x) end
    end
    V.list(consume out)

  fun ref w_any(f: SExp, l: SExp): SExp ? =>
    let c = _closure(f)
    for x in V.elements(l)?.values() do
      let r = _call1(c, f, x)?
      if not V.is_false(r) then return r end
    end
    nil_v

  fun ref w_every(f: SExp, l: SExp): SExp ? =>
    let c = _closure(f)
    for x in V.elements(l)?.values() do
      if V.is_false(_call1(c, f, x)?) then return nil_v end
    end
    t_v

  fun ref call_judgment(name: String, a: Array[SExp] val): SExp ? =>
    """A judgment used as a function: its outputs, t, or nil."""
    match ask(name, a)?
    | let outs: Array[SExp] val => if outs.size() == 0 then t_v else V.list(outs) end
    else nil_v
    end

  fun is_word(op: String): Bool =>
    """A word of the vocabulary that isn't a special form (vocab does them)."""
    match op
    | "not" | "begin" | "eq" | "eq?" | "eqv?" | "equal" | "equal?" | "member"
    | "member-equal" | "memq" | "memv" | "first" | "head" | "rest" | "second"
    | "nth" | "length" | "null" | "null?" | "pair?" | "list" | "cons" | "append"
    | "<" | "<=" | ">" | "=" | "dec" | "symbol?" | "float?" | "inc" | "reverse"
    | "map" | "filter" | "remove-if" | "remove" | "any" | "all" | "every"
    | "delete-dups" | "delete-duplicates" | "append-all" | "concatenate" | "zip"
    | "symbol->string" | "string->symbol" | "string-prefix?" | "string-downcase"
    | "string-split" | "string-join" | "string->number" | "fail" => true
    else false
    end

  fun ref vocab(jname: String, op: String, a: Array[SExp] val): SExp ? =>
    """A word of the vocabulary applied (fail names the judgment jname)."""
    match op
    | "not" => V.bool(V.is_false(a(0)?))
    | "begin" => try a(a.size() - 1)? else V.nothing() end
    | "eq" | "eq?" | "eqv?" => V.bool(V.eq(a(0)?, a(1)?))
    | "equal" | "equal?" => V.bool(V.equal(a(0)?, a(1)?))
    | "member" | "member-equal" | "memq" | "memv" =>
      // Format 2's member is eq; Scheme's (format 3) is equal?.
      let by_eq = (op == "memq") or (op == "memv") or
        ((op == "member") and (format < 3))
      let xs = V.elements(a(1)?)?
      var i: USize = 0
      while i < xs.size() do
        let hit = if by_eq then V.eq(a(0)?, xs(i)?) else V.equal(a(0)?, xs(i)?) end
        if hit then return V.list(_from(xs, i)) end
        i = i + 1
      end
      V.nothing()
    | "first" | "head" => try (a(0)? as SList).items(0)? else V.nothing() end
    | "rest" => try _uncons(a(0)?)?._2 else V.nothing() end
    | "second" =>
      try
        let l = a(0)? as SList
        if l.items.size() > 1 then l.items(1)? else _uncons(_uncons(l)?._2)?._1 end
      else V.nothing() end
    | "nth" =>
      var cur = a(1)?
      var n = (a(0)? as SInt).value
      try
        while n > 0 do cur = _uncons(cur)?._2; n = n - 1 end
        _uncons(cur)?._1
      else V.nothing() end
    | "length" => SInt(V.elements(a(0)?)?.size().i128())
    | "null" | "null?" => V.bool(V.is_false(a(0)?))
    | "pair?" =>
      V.bool(match a(0)? | let l: SList => not V.is_false(l) else false end)
    | "list" => V.list(a)
    | "cons" => _pair(a(0)?, a(1)?)
    | "append" =>
      let out = recover trn Array[SExp] end
      for xs in a.values() do for x in V.elements(xs)?.values() do out.push(x) end end
      V.list(consume out)
    | "<" => V.bool(V.compare(a(0)?, a(1)?)? < 0)
    | "<=" => V.bool(V.compare(a(0)?, a(1)?)? <= 0)
    | ">" => V.bool(V.compare(a(0)?, a(1)?)? > 0)
    | "=" =>
      // Numbers by value; anything else as equal? does.
      match (a(0)?, a(1)?)
      | (let x: SInt, let y: SInt) => V.bool(x.value == y.value)
      else V.bool(V.equal(a(0)?, a(1)?))
      end
    | "dec" => SInt((a(0)? as SInt).value - 1)
    | "symbol?" => V.bool(match a(0)? | let _: SSym => true else V.is_false(a(0)?) end)
    | "float?" =>
      // RuleAst gives a float literal as the symbol of its text.
      V.bool(match a(0)?
        | let f: SSym =>
          (f.name.size() > 0) and (try (f.name(0)? >= '0') and (f.name(0)? <= '9') else false end)
            and (f.name.contains(".") or f.name.contains("e") or f.name.contains("E"))
            and not (f.name.at("0x") or f.name.at("0X"))
        else false
        end)
    | "inc" => SInt((a(0)? as SInt).value + 1)
    | "reverse" =>
      let xs = V.elements(a(0)?)?
      let out = recover trn Array[SExp] end
      var i = xs.size()
      while i > 0 do i = i - 1; out.push(xs(i)?) end
      V.list(consume out)
    | "map" =>
      let out = recover trn Array[SExp] end
      let f = a(0)?
      for x in V.elements(a(1)?)?.values() do out.push(call_fn(f, [x])?) end
      V.list(consume out)
    | "filter" | "remove-if" | "remove" =>
      let keep = op == "filter"
      let out = recover trn Array[SExp] end
      let f = a(0)?
      for x in V.elements(a(1)?)?.values() do
        if (not V.is_false(call_fn(f, [x])?)) == keep then out.push(x) end
      end
      V.list(consume out)
    | "any" =>
      let f = a(0)?
      for x in V.elements(a(1)?)?.values() do
        let r = call_fn(f, [x])?
        if not V.is_false(r) then return r end
      end
      V.nothing()
    | "all" | "every" =>
      let f = a(0)?
      for x in V.elements(a(1)?)?.values() do
        if V.is_false(call_fn(f, [x])?) then return V.nothing() end
      end
      V.t()
    | "delete-dups" | "delete-duplicates" =>
      let out = Array[SExp]
      for x in V.elements(a(0)?)?.values() do
        var seen = false
        for y in out.values() do if V.equal(x, y) then seen = true; break end end
        if not seen then out.push(x) end
      end
      let o = recover trn Array[SExp] end
      for kept in out.values() do o.push(kept) end
      V.list(consume o)
    | "append-all" | "concatenate" =>
      let out = recover trn Array[SExp] end
      for xs in V.elements(a(0)?)?.values() do
        for x in V.elements(xs)?.values() do out.push(x) end
      end
      V.list(consume out)
    | "zip" =>
      let xs = V.elements(a(0)?)?
      let ys = V.elements(a(1)?)?
      let out = recover trn Array[SExp] end
      var i: USize = 0
      while (i < xs.size()) and (i < ys.size()) do
        out.push(_pair(xs(i)?, ys(i)?))
        i = i + 1
      end
      V.list(consume out)
    | "symbol->string" => SStr((a(0)? as SSym).name)
    | "string->symbol" => SSym((a(0)? as SStr).value)
    | "string-prefix?" =>
      V.bool((a(1)? as SStr).value.at((a(0)? as SStr).value, 0))
    | "string-downcase" => SStr((a(0)? as SStr).value.lower())
    | "string-split" =>
      let str = (a(0)? as SStr).value
      let sep = (a(1)? as SStr).value
      let out = recover trn Array[SExp] end
      var from: ISize = 0
      while true do
        let at = try str.find(sep, from)? else -1 end
        if at < 0 then
          out.push(SStr(str.substring(from)))
          break
        end
        out.push(SStr(str.substring(from, at)))
        from = at + sep.size().isize()
      end
      V.list(consume out)
    | "string-join" =>
      let sep = (a(1)? as SStr).value
      let out = recover trn String end
      var first = true
      for x in V.elements(a(0)?)?.values() do
        if not first then out.append(sep) end
        out.append((x as SStr).value)
        first = false
      end
      SStr(consume out)
    | "string->number" =>
      let str = (a(0)? as SStr).value
      if str.size() == 0 then return V.nothing() end
      var num: I128 = 0
      for c in str.values() do
        if (c < '0') or (c > '9') then return V.nothing() end
        num = (num * 10) + (c - '0').i128()
      end
      SInt(num)
    | "fail" =>
      problem = "fail in " + jname
      error
    else error
    end

  fun _pair(x: SExp, y: SExp): SExp =>
    """(X . Y): a list of X whose tail is Y itself, as a cons shares it."""
    // A cons onto a list makes a new flat list: walking it, which the
    // rules do far more than they cons, then makes nothing.
    match y
    | let l: SList =>
      try
        let ys = V.elements(l)?
        let out = recover trn Array[SExp](ys.size() + 1) end
        out.push(x)
        for e in ys.values() do out.push(e) end
        return SList(consume out, None, 0)
      end
      SList(recover val [as SExp: x] end, y, 0)
    else
      if V.is_false(y) then SList(recover val [as SExp: x] end, None, 0)
      else SList(recover val [as SExp: x] end, y, 0)
      end
    end

  fun ref call_fn(f: SExp, args: Array[SExp] val): SExp ? =>
    """Apply a function value: a closure, or a judgment or helper."""
    let fl = f as SList
    match (fl(0)? as SSym).name
    | "#closure" =>
      closures((fl(1)? as SInt).value.usize())?(this, args)?
    | "#function" =>
      let name = (fl(1)? as SSym).name
      if judgments.contains(name) then
        match ask(name, args)?
        | let outs: Array[SExp] val =>
          if outs.size() == 1 then outs(0)?
          elseif outs.size() == 0 then V.t()
          else V.list(outs) end
        else V.nothing()
        end
      elseif operations.contains(name) then
        host.operation(name, args)?
      elseif is_word(name) then
        vocab("vocabulary", name, args)?
      else
        // A helper of some judgment (format 2): the operation it names.
        for jj in judgments.values() do
          try return host.operation(jj.helpers(name)?, args)? end
        end
        error
      end
    else error
    end

  fun _from(xs: Array[SExp] val, i: USize): Array[SExp] val =>
    let out = recover trn Array[SExp] end
    var k = i
    while k < xs.size() do
      try out.push(xs(k)?) end
      k = k + 1
    end
    consume out
