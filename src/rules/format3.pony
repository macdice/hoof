use "collections"
use "../sexp"

primitive Format3
  """
  Format 3 of the rule file, as the forms the interpreter and rules2pony
  read: `(FLAG... judgment [ASCII] (NAME IN... → OUT...) [DOC]
  [(notation TEXT)] RULE...)` as `(judgment NAME (modes ...) (ascii-name
  A) (doc D) (notation T) (flags FLAG...) (helpers (OP OP)...) RULE...)`,
  the helpers being the operations its rules call by name, and each
  `(rule NAME PREMISE... ─── CONCLUSION)` as `(rule NAME (premises
  PREMISE...) (conclusion CONCLUSION))`.  Other forms are kept.  A file
  of format 2 is returned as it is.
  """
  fun version(forms: Array[SExp] val): I64 =>
    for f in forms.values() do
      match f
      | let l: SList if l.head_is("format") =>
        try return (l(1)? as SInt).value.i64() end
      end
    end
    0

  fun apply(forms0: Array[SExp] val): Array[SExp] val ? =>
    if version(forms0) < 3 then return forms0 end
    // Format 4 abbreviates format 3: written out first.
    let forms = Format4.down(name_first(forms0)?)?
    let ops = Set[String]
    for f in forms.values() do
      match f
      | let l: SList if l.head_is("operation") => ops.set((l(1)? as SSym).name)
      end
    end
    let out = recover trn Array[SExp] end
    for f in forms.values() do
      match f
      | let l: SList if _is_judgment(l) => out.push(_judgment(l, ops)?)
      else out.push(f)
      end
    end
    consume out

  fun _is_judgment(l: SList): Bool =>
    for x in l.items.values() do
      match x
      | let s: SSym => if s.name == "judgment" then return true end
      else return false
      end
    end
    false

  fun _judgment(l: SList, ops: Set[String] box): SExp ? =>
    let flags = recover trn Array[SExp] end
    flags.push(SSym("flags"))
    var i: USize = 0
    while (l(i)? as SSym).name != "judgment" do
      flags.push(l(i)?)
      i = i + 1
    end
    i = i + 1
    var ascii: (String | None) = None
    match l(i)?
    | let s: SSym => ascii = s.name; i = i + 1
    end
    let sig = l(i)? as SList
    i = i + 1
    let name = sig(0)? as SSym
    let modes = recover trn Array[SExp] end
    modes.push(SSym("modes"))
    var outs = false
    var k: USize = 1
    while k < sig.size() do
      match sig(k)?
      | let s: SSym if s.name == "→" => outs = true
      else modes.push(SSym(if outs then "out" else "in" end))
      end
      k = k + 1
    end
    let parts = recover trn Array[SExp] end
    parts.push(SSym("judgment"))
    parts.push(name)
    parts.push(SList(consume modes, None, l.line))
    match ascii
    | let a: String =>
      parts.push(SList(recover val [as SExp: SSym("ascii-name"); SSym(a)] end, None, l.line))
    end
    parts.push(SList(consume flags, None, l.line))
    let used = Set[String]
    let rules = Array[SExp]
    while i < l.size() do
      match l(i)?
      | let d: SStr =>
        let dn: SExp = SStr(doc(d.value))
        parts.push(SList(recover val [as SExp: SSym("doc"); dn] end, None, l.line))
      | let r: SList if r.head_is("rule") =>
        rules.push(_rule(r)?)
        _calls(r, ops, used)
      | let r: SList => parts.push(r)   // (notation TEXT)
      end
      i = i + 1
    end
    let hs = recover trn Array[SExp] end
    hs.push(SSym("helpers"))
    for op in used.values() do
      hs.push(SList(recover val [as SExp: SSym(op); SSym(op)] end, None, l.line))
    end
    parts.push(SList(consume hs, None, l.line))
    for r in rules.values() do parts.push(r) end
    SList(consume parts, None, l.line)

  fun doc(text: String): String =>
    """
    A DOC's line breaks, with the spaces around them, read as one space;
    a blank line separates paragraphs (kept as two line breaks).
    """
    let out = recover trn String end
    var newlines: USize = 0
    let run = String   // the whitespace since the last other character
    for c in text.values() do
      if c == '\n' then
        newlines = newlines + 1
        run.push(c)
      elseif (c == ' ') or (c == '\t') then
        run.push(c)
      else
        if out.size() > 0 then
          if newlines >= 2 then out.append("\n\n")
          elseif newlines == 1 then out.push(' ')
          else for ch in run.values() do out.push(ch) end
          end
        end
        newlines = 0
        run.clear()
        out.push(c)
      end
    end
    consume out

  fun _rule(r: SList): SExp ? =>
    """(rule NAME P... ─── C) or the axiom (rule NAME C)."""
    let prem = recover trn Array[SExp] end
    prem.push(SSym("premises"))
    var i: USize = 2
    while i < (r.size() - 1) do
      match r(i)?
      | let s: SSym if _is_line(s.name) => None
      else prem.push(r(i)?)
      end
      i = i + 1
    end
    let concl = r(r.size() - 1)?
    let name = r(1)?
    let ps: SExp = SList(consume prem, None, r.line)
    let cs: SExp = SList(recover val [as SExp: SSym("conclusion"); concl] end, None, r.line)
    SList(recover val [as SExp: SSym("rule"); name; ps; cs] end, None, r.line)

  fun _is_line(s: String): Bool =>
    """─ (U+2500) alone, or three or more hyphens."""
    if s.size() == 0 then return false end
    if s.at("---") then
      for c in s.values() do if c != '-' then return false end end
      return true
    end
    for r in s.runes() do if r != 0x2500 then return false end end
    true

  fun name_first(forms: Array[SExp] val): Array[SExp] val ? =>
    """
    Each rule written as Redex writes one, the name after the line,
    `(rule P... ─── NAME C)` and the axiom `(rule ─── NAME C)`, in the
    older form with the name first, `(rule NAME P... ─── C)` and
    `(rule NAME C)`, which the two may be mixed with; and the sources of
    judgments and rules left out.  A rule is of the
    newer form when the element after `rule` is a line or a list.
    """
    let out = recover trn Array[SExp] end
    for f in forms.values() do
      match f
      | let l: SList if _is_judgment(l) =>
        let items = recover trn Array[SExp] end
        for x in l.items.values() do
          match x
          | let r: SList if r.head_is("rule") => items.push(_name_first_rule(_unsourced(r))?)
          | let r: SList if r.head_is("source") => None
          else items.push(x)
          end
        end
        out.push(SList(consume items, l.tail, l.line))
      else out.push(f)
      end
    end
    consume out

  fun _unsourced(r: SList): SList =>
    """
    A rule without its `(source KIND TEXT...)`s (and a judgment without
    its): where it comes from is for people, and means nothing to a
    checker.
    """
    let items = recover trn Array[SExp] end
    for x in r.items.values() do
      match x
      | let s: SList if s.head_is("source") => None
      else items.push(x)
      end
    end
    SList(consume items, r.tail, r.line)

  fun _name_first_rule(r: SList): SExp ? =>
    let newer = match r(1)?
      | let s: SSym => _is_line(s.name)
      else true
      end
    if not newer then return r end
    // The line, the name after it and the conclusion are the last three.
    let n = r.size()
    if (n < 4) or (match r(n - 3)? | let s: SSym => not _is_line(s.name) else true end) then
      error
    end
    let parts = recover trn Array[SExp] end
    parts.push(SSym("rule"))
    parts.push(r(n - 2)?)
    var i: USize = 1
    while i < (n - 3) do parts.push(r(i)?); i = i + 1 end
    if n > 4 then parts.push(SSym("───")) end
    parts.push(r(n - 1)?)
    SList(consume parts, None, r.line)

  fun _calls(x: SExp, ops: Set[String] box, used: Set[String]) =>
    match x
    | let l: SList =>
      if l.head_is("quote") then return end
      match try l(0)? end
      | let s: SSym => if ops.contains(s.name) then used.set(s.name) end
      end
      for c in l.items.values() do _calls(c, ops, used) end
    end
