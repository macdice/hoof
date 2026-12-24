class P
  var a: String = "a0"
  var n: U32 = 0

actor Main
  new create(env: Env) =>
    ((let w: U8, let x: U16), (let y: U32, let z: U64)) = ((2, 3), (4, 5))
    env.out.print((w.u64() + x.u64() + y.u64() + z).string())
    let p = P
    (p.a, p.n) = ("a1", 9)
    env.out.print(p.a + " " + p.n.string())
    var q: U32 = 0
    (_, (q, p.a)) = (U8(1), (7, "a2"))
    env.out.print(q.string() + " " + p.a)
