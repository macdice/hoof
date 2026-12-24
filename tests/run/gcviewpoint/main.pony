// A loop iterator, the only root of its array, typed with a viewpoint
// (this->Array[String] ref) in its type arguments: traced through it.
actor Main
  new create(env: Env) =>
    var n: USize = 0
    for s in ["123"; "4x5"; ""; "99"].values() do
      var j: USize = 0
      while j < 20000 do
        let t = "'" + s
        n = n + t.size()
        j = j + 1
      end
      env.out.print("'" + s)
    end
    env.out.print(n.string())
