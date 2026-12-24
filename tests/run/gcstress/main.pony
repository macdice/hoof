class Node
  let value: U64
  let next: (Node | None)
  new create(value': U64, next': (Node | None)) =>
    value = value'
    next = next'

actor Builder
  var _list: (Node | None) = None
  var _junk: Array[String] = Array[String]
  let _main: Main

  new create(main: Main) =>
    _main = main

  be build(round: U64) =>
    // Allocate plenty, keep some, drop the rest: the GC must keep what
    // the fields reach.
    var i: U64 = 0
    while i < 2000 do
      _list = Node(i + (round * 2000), _list)
      _junk.push(i.string())
      if _junk.size() > 100 then _junk = Array[String] end
      i = i + 1
    end
    if round < 20 then build(round + 1) else report() end

  be report() =>
    var sum: U64 = 0
    var count: U64 = 0
    var cur = _list
    while true do
      match cur
      | let n: Node =>
        sum = sum + n.value
        count = count + 1
        cur = n.next
      else
        break
      end
    end
    _main.done(count, sum, _junk.size())

actor Main
  let _env: Env
  new create(env: Env) =>
    _env = env
    Builder(this).build(0)
    var strings = Array[String]
    var j: U64 = 0
    while j < 20000 do
      strings.push("s" + j.string())
      if strings.size() > 50 then strings = Array[String] end
      j = j + 1
    end
    env.out.print("main kept " + strings.size().string())

  be done(count: U64, sum: U64, junk: USize) =>
    _env.out.print(count.string() + " nodes, sum " + sum.string()
      + ", junk " + junk.string())
