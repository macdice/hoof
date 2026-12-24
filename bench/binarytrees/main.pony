// Allocation and the GC: binary trees built, checked and dropped.
class Node
  let left: (Node | None)
  let right: (Node | None)
  new create(l: (Node | None), r: (Node | None)) => left = l; right = r

  fun check(): USize =>
    var c: USize = 1
    match left | let l: Node box => c = c + l.check() end
    match right | let r: Node box => c = c + r.check() end
    c

actor Main
  let _env: Env
  var _total: USize = 0

  new create(env: Env) =>
    _env = env
    let long = make(18)
    var d: USize = 4
    while d <= 18 do
      round(d, USize(1) << ((18 - d) + 4))
      d = d + 2
    end
    finish(long.check())

  be round(depth: USize, iterations: USize) =>
    var i: USize = 0
    var sum: USize = 0
    while i < iterations do
      sum = sum + make(depth).check()
      i = i + 1
    end
    _total = _total + sum

  be finish(c: USize) =>
    _env.out.print((_total + c).string())

  fun make(d: USize): Node =>
    if d == 0 then Node(None, None) else Node(make(d - 1), make(d - 1)) end
