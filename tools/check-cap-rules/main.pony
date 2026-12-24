"""
check-cap-rules: the capability rules generated from Shanks's
spec/pony-0.78.2/pony-0.78.2.rules (src/sema/cap_rules.pony).

    check-cap-rules < spec/pony-0.78.2/pony-0.78.2.goals

First, every goal of the goals file (Shanks's answers) is asked of the
generated CapRules: they must all agree, or it exits 1.  Then, through
Caps, the rules are compared with tables transcribed from ponyc 0.61's
src/libponyc/type/cap.c (below), on every combination of capabilities
and ephemerality; differences are listed (0.78 and 0.61 may differ).
"""
use "../../src/sema"
use "../../src/sexp"

primitive RefTables
  fun order(): Array[String] val =>
    ["iso"; "trn"; "ref"; "val"; "box"; "tag"; "#read"; "#send"; "#share"
      "#alias"; "#any"]

  fun sub(): Array[String] val =>
    """
    Subcapabilities, for capabilities that are not ephemeral: row <: column.
    (Ephemeral iso and trn are handled by `sub_ephemeral`.)
    """
    //            iso trn ref val box tag rd  snd shr als any
    [ "iso   :    1   0   0   0   0   1   0   0   0   0   0"
      "trn   :    0   1   0   0   1   1   0   0   0   0   0"
      "ref   :    0   0   1   0   1   1   0   0   0   0   0"
      "val   :    0   0   0   1   1   1   0   0   1   0   0"
      "box   :    0   0   0   0   1   1   0   0   0   0   0"
      "tag   :    0   0   0   0   0   1   0   0   0   0   0"
      "#read :    0   0   0   0   1   1   0   0   0   0   0"
      "#send :    0   0   0   0   0   1   0   0   0   0   0"
      "#share:    0   0   0   0   0   1   0   0   0   0   0"
      "#alias:    0   0   0   0   0   1   0   0   0   0   0"
      "#any  :    0   0   0   0   0   1   0   0   0   0   0" ]

  fun sub_ephemeral(): Array[String] val =>
    """Subcapabilities of iso^ and trn^ (the only caps ephemerality changes)."""
    //            iso trn ref val box tag rd  snd shr als any
    [ "iso^  :    1   1   1   1   1   1   1   1   1   1   1"
      "trn^  :    0   1   1   1   1   1   1   0   1   1   0" ]

  fun view(): Array[String] val =>
    """
    Viewpoint adaptation, row->column: the capability a field or result of
    capability `column` has when read through an origin of capability
    `row`.  `-` means the origin can't be read through at all; `*` marks
    results that stay ephemeral when the origin is ephemeral.
    """
    //            iso   trn   ref   val   box   tag   rd    snd   shr    als   any
    [ "iso   :    iso*  tag   tag   val   tag   tag   tag   #send* #share tag   tag"
      "trn   :    iso*  box   box   val   box   tag   box   #send* #share tag   tag"
      "ref   :    iso   trn   ref   val   box   tag   #read #send #share #alias #any"
      "val   :    val   val   val   val   val   tag   val   #share #share #share #share"
      "box   :    tag   box   box   val   box   tag   box   tag   #share tag   tag"
      "tag   :    -     -     -     -     -     -     -     -     -      -     -"
      "#read :    tag   box   box   val   box   tag   box   tag   #share tag   tag"
      "#send :    -     -     -     -     -     -     -     -     -      -     -"
      "#share:    -     -     -     -     -     -     -     -     -      -     -"
      "#alias:    -     -     -     -     -     -     -     -     -      -     -"
      "#any  :    -     -     -     -     -     -     -     -     -      -     -" ]

  fun sendable(): String =>
    """Capabilities that may be sent to another actor."""
    "iso val tag #send #share"

  fun safe_to_move(): Array[String] val =>
    """
    What may be moved into a recover block (or written into an object) of
    capability `row`: W marks caps that may only bq written, X caps that
    may only bq extracted.
    """
    //            iso trn ref val box tag rd  snd shr als any
    [ "iso   :    1   0   0   1   0   1   0   1   1   0   0"
      "trn   :    1   W   0   1   X   1   0   1   1   0   0"
      "ref   :    1   1   1   1   1   1   1   1   1   1   1"
      "val   :    1   W   0   1   X   1   0   1   1   0   0" ]

  fun cell(table: Array[String] val, row: U8, col: U8): String =>
    try
      let line = table(row.usize())?
      let after = line.substring(line.find(":")? + 1)
      let cells: Array[String] ref = after.split(" ")
      var i: USize = 0
      for c in cells.values() do
        if c.size() == 0 then continue end
        if i == col.usize() then return c end
        i = i + 1
      end
    end
    ""

primitive RefCaps
  fun aliasing(cap: U8, eph: U8): (U8, U8) =>
    """Normalise a capability with an ephemeral or aliased mark."""
    if eph == Eph.ephemeral() then
      match cap
      | Cap.ciso() | Cap.ctrn() | Cap.send() | Cap.any() => (cap, eph)
      else (cap, Eph.none())
      end
    elseif eph == Eph.aliased() then
      let c = match cap
        | Cap.ciso() => Cap.ctag()
        | Cap.ctrn() => Cap.cbox()
        | Cap.send() => Cap.share()
        | Cap.any() => Cap.alias()
        else cap
        end
      (c, Eph.none())
    else
      (cap, eph)
    end

  fun sub(sub_cap: U8, sub_eph: U8, sup_cap: U8, sup_eph: U8): Bool =>
    if (sub_cap == Cap.none()) or (sup_cap == Cap.none()) then return true end
    (let a, let ae) = aliasing(sub_cap, sub_eph)
    (let b, let bq') = aliasing(sup_cap, sup_eph)
    if (bq' == Eph.ephemeral()) and (ae != Eph.ephemeral()) then
      return false
    end
    if ae == Eph.ephemeral() then
      if a == Cap.ciso() then
        return RefTables.cell(RefTables.sub_ephemeral(), 0, b) == "1"
      elseif a == Cap.ctrn() then
        return RefTables.cell(RefTables.sub_ephemeral(), 1, b) == "1"
      end
    end
    RefTables.cell(RefTables.sub(), a, b) == "1"

  fun view(left: U8, left_eph: U8, right: U8, right_eph: U8): (U8, U8) =>
    """
    Viewpoint adaptation, as `left->right`.  Where the origin can't bq
    read through (tag), the result is tag.
    """
    if (left == Cap.none()) then return (right, right_eph) end
    if right == Cap.none() then return (right, right_eph) end
    (let l, let le) = aliasing(left, left_eph)
    (let r, let re) = aliasing(right, right_eph)
    let c = RefTables.cell(RefTables.view(), l, r)
    if c == "-" then return (Cap.ctag(), Eph.none()) end
    let starred = c.contains("*")
    let name: String ref = c.clone()
    name.strip("*")
    var result: U8 = r
    for (i, n) in RefTables.order().pairs() do
      if n == name then result = i.u8() end
    end
    let eph =
      if l == Cap.cref() then re
      elseif starred and (le == Eph.ephemeral()) then Eph.ephemeral()
      else Eph.none()
      end
    (result, eph)

  fun sendable(cap: U8): Bool =>
    let names: Array[String] ref = RefTables.sendable().split(" ")
    for n in names.values() do if n == Cap.name(cap) then return true end end
    false


primitive RefMove
  fun apply(into: U8, cap: U8, dir: U8): Bool =>
    """ponyc's cap_safetomove, from the table."""
    if into > 3 then return false end
    let c = RefTables.cell(RefTables.safe_to_move(), into, cap)
    (c == "1") or ((c == "W") and (dir == Move.write()))
      or ((c == "X") and (dir == Move.extract()))

class Collect is InputNotify
  let _main: Main
  var _text: String iso = recover String end
  new iso create(main: Main) => _main = main
  fun ref apply(data: Array[U8] iso) => _text.append(consume data)
  fun ref dispose() =>
    let t = _text = recover String end
    _main.run(consume t)

primitive Atom
  """A goal's symbol as hoof's number for it."""
  fun apply(x: SExp): U8 ? =>
    let n = (x as SSym).name
    match n
    | "iso" => Cap.ciso() | "trn" => Cap.ctrn() | "ref" => Cap.cref()
    | "val" => Cap.cval() | "box" => Cap.cbox() | "tag" => Cap.ctag()
    | ":read" => Cap.read() | ":send" => Cap.send() | ":share" => Cap.share()
    | ":alias" => Cap.alias() | ":any" => Cap.any()
    | "nil" => Eph.none() | "^" => Eph.ephemeral() | "!" => Eph.aliased()
    | "write" => Move.write() | "extract" => Move.extract()
    else error
    end

actor Main
  let _env: Env

  new create(env: Env) =>
    _env = env
    env.input(Collect(this), 65536)

  be run(text: String val) =>
    let goals_ok = _goals(text)
    let differences = _tables(_env)
    if not goals_ok then _env.exitcode(1) end

  fun _goals(text: String): Bool =>
    let reader = SReader(text)
    let forms = try reader.read_all()? else
        _env.out.print("can't read the goals: " + reader.error_message)
        return false
      end
    var ok: USize = 0
    var bad: USize = 0
    for f in forms.values() do
      try
        let g = f as SList
        let name = (g(0)? as SSym).name
        let ins = g(1)? as SList
        let want = g(2)?
        let wants_t = match want | let s: SSym => s.name == "t" else false end
        let agrees = match name
          | "≤ₜ" => CapRules.subcap(Atom(ins(0)?)?, Atom(ins(1)?)?) == wants_t
          | "⊑" => CapRules.subcap_eph(Atom(ins(0)?)?, Atom(ins(1)?)?,
              Atom(ins(2)?)?, Atom(ins(3)?)?) == wants_t
          | "⇝" => CapRules.safe_to_move(Atom(ins(0)?)?, Atom(ins(1)?)?,
              Atom(ins(2)?)?) == wants_t
          | "⊓" => CapRules.compatible_caps(Atom(ins(0)?)?, Atom(ins(1)?)?,
              Atom(ins(2)?)?, Atom(ins(3)?)?) == wants_t
          | "▷" =>
            match CapRules.view_cap(Atom(ins(0)?)?, Atom(ins(1)?)?, Atom(ins(2)?)?,
              Atom(ins(3)?)?)
            | (let c: U8, let e: U8) =>
              match want
              | let wl: SList => (Atom(wl(0)?)? == c) and (Atom(wl(1)?)? == e)
              else false
              end
            else
              match want
              | let _: SList => false
              else true
              end
            end
          else error
          end
        if agrees then ok = ok + 1 else
          bad = bad + 1
          _env.out.print("goal differs: " + SPrint(f))
        end
      else
        bad = bad + 1
        _env.out.print("can't ask: " + SPrint(f))
      end
    end
    _env.out.print("goals: " + ok.string() + " of " + (ok + bad).string()
      + " agree with Shanks")
    bad == 0

  fun _tables(env: Env): USize =>
    var bad: USize = 0
    var checked: USize = 0
    let names = ["iso"; "trn"; "ref"; "val"; "box"; "tag"; "#read"; "#send"
      "#share"; "#alias"; "#any"]
    let ephs = ["·"; "^"; "!"]
    var a: U8 = 0
    while a < 11 do
      var ae: U8 = 0
      while ae < 3 do
        // Normalising.
        checked = checked + 1
        (let n1, let n1e) = RefCaps.aliasing(a, ae)
        (let n2, let n2e) = Caps.aliasing(a, ae)
        if (n1 != n2) or (n1e != n2e) then
          bad = bad + 1
          env.out.print("≈ " + _n(names, a) + _n(ephs, ae))
        end
        var b: U8 = 0
        while b < 11 do
          var bq: U8 = 0
          while bq < 3 do
            checked = checked + 2
            if RefCaps.sub(a, ae, b, bq) != Caps.sub(a, ae, b, bq) then
              bad = bad + 1
              env.out.print("⊑ " + _n(names, a) + _n(ephs, ae) + " " + _n(names, b)
                + _n(ephs, bq) + ": tables " + RefCaps.sub(a, ae, b, bq).string())
            end
            (let v1, let v1e) = RefCaps.view(a, ae, b, bq)
            (let v2, let v2e) = Caps.view(a, ae, b, bq)
            if (v1 != v2) or (v1e != v2e) then
              bad = bad + 1
              env.out.print("▷ " + _n(names, a) + _n(ephs, ae) + " " + _n(names, b)
                + _n(ephs, bq) + ": tables " + _n(names, v1) + _n(ephs, v1e)
                + ", rules " + _n(names, v2) + _n(ephs, v2e))
            end
            bq = bq + 1
          end
          var dir: U8 = 0
          while dir < 3 do
            checked = checked + 1
            if (a < 4) and (RefMove(a, b, dir) != Caps.safe_to_move(a, b, dir)) then
              bad = bad + 1
              env.out.print("⇝ " + _n(names, a) + " " + _n(names, b) + " dir "
                + dir.string() + ": tables " + RefMove(a, b, dir).string())
            end
            dir = dir + 1
          end
          b = b + 1
        end
        ae = ae + 1
      end
      checked = checked + 1
      if RefCaps.sendable(a) != Caps.sendable(a) then
        bad = bad + 1
        env.out.print("𝕊 " + _n(names, a))
      end
      a = a + 1
    end
    env.out.print("against ponyc 0.61's tables: " + checked.string() + " cases, "
      + bad.string() + " differences")
    bad

  fun _n(names: Array[String] box, i: U8): String =>
    try names(i.usize())? else "?" end
