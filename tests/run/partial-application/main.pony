class Adder
  let base: U32
  new create(b: U32) => base = b
  fun add(x: U32, y: U32 = 1): U32 => base + x + y

primitive Fmt
  fun join(a: String, b: String, sep: String = "-"): String => a + sep + b
  fun pick[A: Any val](x: A, y: A, first: Bool): A => if first then x else y end

actor Main
  new create(env: Env) =>
    let a = Adder(100)
    let f = a~add(5)
    env.out.print(f().string())
    env.out.print(f(10).string())
    let g = a~add()
    env.out.print(g(1, 2).string())
    let j = Fmt~join(where sep = "+")
    env.out.print(j("x", "y"))
    let k = Fmt~pick[String]("one", "two")
    env.out.print(k(false))
    let mk = Adder~create()
    env.out.print(mk(7).add(0, 0).string())
    let out = env.out
    let pr = out~print()
    pr("printed through ~")
