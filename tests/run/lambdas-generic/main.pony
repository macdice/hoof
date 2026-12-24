class Box[A: Any val]
  let _v: A
  new create(v: A) => _v = v
  fun map[B: Any val](f: {(A): B} val): Box[B] => Box[B](f(_v))
  fun get(): A => _v
  fun getter(): {(): A} val =>
    let v = _v
    {(): A => v}

primitive Apply
  fun twice[T: Any val](f: {(T): T} val, x: T): T => f(f(x))

actor Main
  new create(env: Env) =>
    let b = Box[U32](20)
    env.out.print(b.map[String]({(x: U32): String => "n=" + x.string()}).get())
    env.out.print(b.getter()().string())
    env.out.print(Apply.twice[String]({(s: String): String => s + "!"}, "hey"))
    env.out.print(Box[String]("abc").getter()())
