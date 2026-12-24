// Sorting: collections' Sort on numbers from a simple generator.
use "collections"

actor Main
  new create(env: Env) =>
    var check: U64 = 0
    var r: U64 = 0
    while r < 6 do
      let a = Array[U64](500_000)
      var x: U64 = 88172645463325252 + r
      var i: USize = 0
      while i < 500_000 do
        x = x xor (x << 13); x = x xor (x >> 7); x = x xor (x << 17)
        a.push(x % 1_000_000)
        i = i + 1
      end
      Sort[Array[U64], U64](a)
      try check = check + a(0)? + a(250_000)? + a(499_999)? end
      r = r + 1
    end
    env.out.print(check.string())
