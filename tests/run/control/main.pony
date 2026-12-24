actor Main
  new create(env: Env) =>
    var i: U32 = 0
    var odd: U32 = 0
    while i < 20 do
      i = i + 1
      if (i % 2) == 0 then continue end
      if i > 15 then break end
      odd = odd + i
    end
    env.out.print("odd sum " + odd.string() + " stopped at " + i.string())
    let ns: Array[U32] = [1; 2; 3; 15; 42]
    for n in ns.values() do
      env.out.print(n.string() + " " + fizz(n))
    end
    let things: Array[Stringable] = Array[Stringable]
    things.push(U8(7))
    things.push(F32(2.5))
    things.push("str")
    things.push(true)
    things.push(None)
    for t in things.values() do env.out.print(t.string()) end
    let t2 = swap((1, "one"))
    env.out.print(t2._1 + " " + t2._2.string())
    match (U32(2), "b")
    | (1, let s: String) => env.out.print("one " + s)
    | (2, let s: String) => env.out.print("two " + s)
    end
    var count: U32 = 0
    let res = while count < 3 do count = count + 1 end
    env.out.print("loop value " + res.string())

  fun fizz(n: U32): String =>
    match n
    | 1 => "one"
    | 15 => "fizzbuzz"
    | let x: U32 if (x % 3) == 0 => "fizz"
    else
      "other"
    end

  fun swap(p: (U32, String)): (String, U32) =>
    (p._2, p._1)
