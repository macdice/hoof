// Strings: formatting numbers, appending, searching.
actor Main
  new create(env: Env) =>
    var total: USize = 0
    var r: USize = 0
    while r < 400 do
      let s = String
      var i: USize = 0
      while i < 20_000 do
        s.append(i.string())
        s.push(',')
        i = i + 1
      end
      total = total + s.size() + s.count(",9")
      r = r + 1
    end
    env.out.print(total.string())
