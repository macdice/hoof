"""
check-cap-rules: the capability rules generated from Shanks's
spec/pony-0.78.2/pony-0.78.2.rules (src/sema/cap_rules.pony).

    check-cap-rules < spec/pony-0.78.2/pony-0.78.2.goals

Every goal of the goals file (Shanks's answers) is asked of the
generated CapRules: they must all agree, or it exits 1.
"""
use "../../src/sema"
use "../../src/sexp"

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
    if not _goals(text) then _env.exitcode(1) end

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
