actor Main
  new create(env: Env) =>
    var sum: U64 = 0
    var i: U64 = 0
    while i < 10 do
      sum = sum + (i * i)
      i = i + 1
    end
    env.out.print(sum.string())
    env.out.print(fib(20).string())
    let x: I32 = -42
    env.out.print(x.string())
    env.out.print((x / 5).string())
    env.out.print((x % 5).string())
    let y: U8 = 250
    env.out.print((y + 10).string())
    let zero: U32 = 0
    env.out.print((U32(7) / zero).string())
    let f: F64 = 1.5
    env.out.print((f * 3).string())
    env.out.print(U64.max_value().string())
    env.out.print(I64.min_value().string())
    var n: U32 = 0
    repeat n = n + 3 until n > 10 end
    env.out.print(n.string())
    if (n > 5) and (n < 20) then env.out.print("between") end
    if not (n == 12) then env.out.print("not twelve") else env.out.print("twelve") end
    env.out.print(classify(5) + " " + classify(-3) + " " + classify(0))

  fun fib(n: U32): U32 =>
    if n < 2 then n else fib(n - 1) + fib(n - 2) end

  fun classify(v: I32): String =>
    if v > 0 then "positive"
    elseif v < 0 then "negative"
    else "zero"
    end
