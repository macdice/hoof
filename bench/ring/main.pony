// Actors: a token passed round a ring of actors.
actor Link
  var _next: (Link | None) = None
  let _main: Main

  new create(main: Main) => _main = main

  be set(next: Link) => _next = next

  be pass(n: U64) =>
    if n == 0 then
      _main.done()
    else
      match _next | let l: Link => l.pass(n - 1) end
    end

actor Main
  let _env: Env

  new create(env: Env) =>
    _env = env
    let first = Link(this)
    var last = first
    var i: USize = 1
    while i < 500 do
      let l = Link(this)
      last.set(l)
      last = l
      i = i + 1
    end
    last.set(first)
    first.pass(3_000_000)

  be done() => _env.out.print("done")
