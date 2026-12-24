// A reference in a tuple taken out of a ref container is a ref: its
// fields can be assigned (hoof once took it for a box).
class C
  var x: String = ""
  new create() => None

actor Main
  new create(env: Env) =>
    let c = C
    let a = Array[(C, USize)]
    a.push((c, 1))
    try a(0)?._1.x = "1" end
    env.out.print(c.x)
    try (let p, let q) = a(0)?; p.x = "2" end
    env.out.print(c.x)
    for (i, k) in a.values() do i.x = "3" end
    env.out.print(c.x)
