primitive Check
  fun positive(x: I64): I64 ? =>
    if x <= 0 then error end
    x * 2

actor Main
  new create(env: Env) =>
    let xs = Array[U32]
    xs.push(1)
    xs.push(2)
    try
      env.out.print(xs(1)?.string())
      env.out.print(xs(5)?.string())
      env.out.print("not reached")
    else
      env.out.print("out of bounds")
    end
    let v = try Check.positive(21)? else -1 end
    let w = try Check.positive(-1)? else -1 end
    env.out.print(v.string() + " " + w.string())
    try
      error
    else
      env.out.print("caught error")
    then
      env.out.print("then clause")
    end
