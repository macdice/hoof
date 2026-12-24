// Collections: a hash map's inserts, lookups and removals.
use "collections"

actor Main
  new create(env: Env) =>
    let m = Map[U64, U64]
    var sum: U64 = 0
    var r: U64 = 0
    while r < 4 do
      var i: U64 = 0
      while i < 400_000 do
        m((i * 7919) % 1_000_003) = i + r
        i = i + 1
      end
      i = 0
      while i < 400_000 do
        sum = sum + m.get_or_else(i, 1)
        i = i + 1
      end
      i = 0
      while i < 200_000 do
        try m.remove(i * 3)? end
        i = i + 1
      end
      r = r + 1
    end
    env.out.print((sum + m.size().u64()).string())
