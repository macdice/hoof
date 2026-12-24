actor Counter
  var _count: U64 = 0
  let _main: Main

  new create(main: Main) =>
    _main = main

  be increment(by: U64) =>
    _count = _count + by

  be report() =>
    _main.result(_count)

actor Main
  let _env: Env

  new create(env: Env) =>
    _env = env
    let c = Counter(this)
    var i: U64 = 1
    while i <= 100 do
      c.increment(i)
      i = i + 1
    end
    c.report()

  be result(n: U64) =>
    _env.out.print("total: " + n.string())
    Pinger(_env, 3).ping("ping")

actor Pinger
  let _env: Env
  var _left: U32

  new create(env: Env, n: U32) =>
    _env = env
    _left = n

  be ping(msg: String) =>
    _env.out.print(msg + " " + _left.string())
    if _left > 0 then
      _left = _left - 1
      ping(msg + "!")
    end
