class Parser
  let _text: String
  var _pos: USize = 0
  new create(text: String) => _text = text

  fun ref digit(): U64 ? =>
    let c = _text(_pos)?
    if (c < '0') or (c > '9') then error end
    _pos = _pos + 1
    (c - '0').u64()

  fun ref number(): U64 ? =>
    var n = digit()?
    while _pos < _text.size() do
      n = (n * 10) + digit()?
    end
    n

primitive Calc
  fun parse(s: String): U64 ? => Parser(s).number()?
  fun twice(s: String): U64 ? => parse(s)? * 2

actor Main
  new create(env: Env) =>
    for s in ["123"; "4x5"; ""; "99"].values() do
      let r = try Calc.twice(s)?.string() else "error" end
      env.out.print("'" + s + "' -> " + r)
    end
    try
      Calc.twice("7")?
      Calc.twice("bad")?
      env.out.print("not reached")
    else
      env.out.print("second call failed")
    end
