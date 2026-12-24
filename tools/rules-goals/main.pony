"""
rules-goals: run the goals of a goals file against a rule file, with
hoof's interpreter of the rules (src/rules), and compare with the
answers in it (Shanks's).

    cat spec/pony-0.78.2/pony-0.78.2.rules spec/pony-0.78.2/pony-0.78.2.goals | rules-goals

A goal is (JUDGMENT (INPUT...) ANSWER): t or nil for a predicate, the
list of outputs (or nil) otherwise.
"""
use "../../src/sexp"
use "../../src/rules"

class Collect is InputNotify
  let _main: Main
  var _text: String iso = recover String end
  new iso create(main: Main) => _main = main
  fun ref apply(data: Array[U8] iso) => _text.append(consume data)
  fun ref dispose() =>
    let t = _text = recover String end
    _main.run(consume t)

actor Main
  let _env: Env

  new create(env: Env) =>
    _env = env
    env.input(Collect(this), 65536)

  be run(text: String val) =>
    let reader = SReader(text)
    let forms = try reader.read_all()? else
        _env.err.print("rules-goals: " + reader.error_message)
        _env.exitcode(1)
        return
      end
    let book = RuleBook
    book.host = CapHost
    try book.load(forms)? else
      _env.err.print("rules-goals: can't load the rules")
      _env.exitcode(1)
      return
    end
    var passed: USize = 0
    var failed: USize = 0
    var broken: USize = 0
    for f in forms.values() do
      match f
      | let g: SList =>
        let name = match try g(0)? end | let s: SSym => s.name else "" end
        if not book.judgments.contains(name) then continue end
        try
          let ins = V.elements(g(1)?)?
          let want = g(2)?
          let got: SExp = match book.ask(name, ins)?
            | let outs: Array[SExp] val =>
              if outs.size() == 0 then V.t() else V.list(outs) end
            else V.nothing()
            end
          if V.equal(got, want) then
            passed = passed + 1
          else
            failed = failed + 1
            if failed <= 20 then
              _env.out.print("differs: " + SPrint(g) + " -> " + SPrint(got))
            end
          end
        else
          broken = broken + 1
          if broken <= 10 then
            _env.out.print("can't run " + SPrint(g) + ": " + book.problem)
          end
        end
      end
    end
    _env.out.print("goals: " + passed.string() + " passed, " + failed.string()
      + " differ, " + broken.string() + " couldn't run")
    if (failed + broken) > 0 then _env.exitcode(1) end

class CapHost is Host
  """
  The operations the capability judgments need (for ≐): there are no
  type parameters' series of capabilities here, so none is one.
  """
  new create() => None
  fun ref operation(name: String, args: Array[SExp] val): SExp ? =>
    match name
    | "series-p" => V.nothing()
    else error
    end
  fun ref judge(name: String, ins: Array[SExp] val): (Array[SExp] val | None) ? =>
    error
