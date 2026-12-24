"""
replay-judgments: the judgment calls in Shanks's trace whose results
depend on their arguments alone (`(call J (IN...) (OUT...) t)`, J by its
ASCII name), asked of hoof's interpreter of the rules with no host:

    replay-judgments RULES < TRACE

A call that needs the host (an operation, Γ) is skipped.  Each
disagreement is printed; the exit status is 1 if there is any.
"""
use "collections"
use "files"
use "../../src/rules"
use "../../src/sexp"

actor Main
  let _env: Env
  let _book: RuleBook = RuleBook

  new create(env: Env) =>
    _env = env
    let path = try env.args(1)? else
      env.err.print("usage: replay-judgments RULES < TRACE")
      env.exitcode(2)
      return
    end
    let file = File.open(FilePath(FileAuth(env.root), path))
    let text: String val = file.read_string(file.size())
    if text.size() == 0 then
      env.err.print("can't read " + path)
      env.exitcode(2)
      return
    end
    let r = SReader(text)
    try _book.load(r.read_all()?)? else
      env.err.print("can't load the rules: " + r.error_message)
      env.exitcode(2)
      return
    end
    env.input(recover Collect(this) end, 65536)

  be trace(src: String val) =>
    let r = SReader(src)
    let calls = try r.read_all()? else
      _env.err.print("can't read the trace: " + r.error_message)
      _env.exitcode(2)
      return
    end
    var ok: USize = 0
    var bad: USize = 0
    var skipped: USize = 0
    let per = Map[String, (USize, USize)]
    for c in calls.values() do
      try
        let l = c as SList
        if not l.head_is("call") then continue end
        let op = (l(1)? as SSym).name
        let name = try _book.by_ascii(op)? else
          if _book.judgments.contains(op) then op else continue end
        end
        if V.is_false(l(4)?) then skipped = skipped + 1; continue end
        let ins = V.elements(l(2)?)?
        let want = l(3)?
        _book.problem = ""
        let got: SExp = try
            match _book.ask(name, ins)?
            | let outs: Array[SExp] val => if outs.size() == 0 then V.t() else V.list(outs) end
            else V.nothing()
            end
          else
            skipped = skipped + 1
            continue
          end
        (let a, let b) = try per(op)? else (0, 0) end
        if V.equal(got, want) then
          ok = ok + 1
          per(op) = (a + 1, b)
        else
          bad = bad + 1
          per(op) = (a, b + 1)
          if bad <= 400 then
            _env.out.print("differs: " + SPrint(c) + "\n     got " + SPrint(got))
          end
        end
      else
        skipped = skipped + 1
      end
    end
    _env.out.print("replayed " + (ok + bad).string() + " judgment calls in "
      + per.size().string() + " judgments: " + ok.string() + " agree, "
      + bad.string() + " differ (" + skipped.string() + " skipped)")
    if bad > 0 then _env.exitcode(1) end

class Collect is InputNotify
  let _main: Main
  var _buf: String iso = recover String end
  new create(main: Main) => _main = main
  fun ref apply(data: Array[U8] iso) => _buf.append(consume data)
  fun ref dispose() =>
    let s: String val = _buf = recover String end
    _main.trace(s)
