// Loops over an array: the sieve of Eratosthenes, repeated.
actor Main
  new create(env: Env) =>
    var total: USize = 0
    var r: USize = 0
    while r < 60 do
      total = total + sieve(2_000_000)
      r = r + 1
    end
    env.out.print(total.string())

  fun sieve(n: USize): USize =>
    let flags = Array[Bool].init(true, n + 1)
    var count: USize = 0
    var i: USize = 2
    while i <= n do
      if try flags(i)? else false end then
        count = count + 1
        var j = i * i
        while j <= n do
          try flags(j)? = false end
          j = j + i
        end
      end
      i = i + 1
    end
    count
