interface Shower
  fun show(): String

actor Main
  new create(env: Env) =>
    let add: {(U32, U32): U32} val = {(a: U32, b: U32): U32 => a + b}
    env.out.print(add(2, 3).string())
    let inc: {(U32): U32} = {(x) => x + 1}
    env.out.print(inc(41).string())
    let k: U32 = 10
    let addk = {(x: U32)(k): U32 => x + k}
    env.out.print(addk(5).string())
    let addk2 = {(x: U32): U32 => x + k}
    env.out.print(addk2(6).string())
    let name = "world"
    let s: Shower = object
        let greeting: String = "hello"
        fun show(): String => greeting + " " + name
      end
    env.out.print(s.show())
    let p = object fun show(): String => "prim" end
    env.out.print(p.show())
    env.out.print(twice({(x: U32): U32 => x * 3}, 2).string())
    let out = env.out
    let a = object
        be hi() => out.print("actor says hi")
      end
    a.hi()

  fun twice(f: {(U32): U32} box, x: U32): U32 => f(f(x))
