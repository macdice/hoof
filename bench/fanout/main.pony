// Actors: many workers, each sent many small messages, summed back.
actor Worker
  let _main: Main
  var _sum: U64 = 0

  new create(main: Main) => _main = main

  be work(x: U64) => _sum = _sum + (x * x)

  be report() => _main.add(_sum)

actor Main
  let _env: Env
  var _left: USize = 0
  var _total: U64 = 0

  new create(env: Env) =>
    _env = env
    let workers = Array[Worker]
    var i: USize = 0
    while i < 1000 do workers.push(Worker(this)); i = i + 1 end
    _left = workers.size()
    var k: U64 = 0
    while k < 6000 do
      for w in workers.values() do w.work(k) end
      k = k + 1
    end
    for w in workers.values() do w.report() end

  be add(s: U64) =>
    _total = _total + s
    _left = _left - 1
    if _left == 0 then _env.out.print(_total.string()) end
