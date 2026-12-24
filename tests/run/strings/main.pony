actor Main
  new create(env: Env) =>
    let s = "Hello"
    let t: String = s + ", " + "world"
    env.out.print(t)
    env.out.print(t.size().string())
    var vowels: U32 = 0
    for c in t.values() do
      match c
      | 'a' | 'e' | 'i' | 'o' | 'u' => vowels = vowels + 1
      end
    end
    env.out.print("vowels " + vowels.string())
    env.out.print(if s == "Hello" then "equal" else "different" end)
    env.out.print(if s < "World" then "less" else "not less" end)
    let b = recover String end
    var i: U8 = 0
    while i < 5 do
      b.push('a' + i)
      i = i + 1
    end
    env.out.print(consume b)
    env.out.print(t.substring(7))
    try env.out.print(t(1)?.string()) end
    env.out.print((F64(1) / 3).string())
    env.out.print(I128(-170141183460469231731687303715884105728).string())
    env.out.print(U128.max_value().string())
