class Cell[A]
  var _value: A
  new create(value: A) => _value = consume value
  fun get(): this->A => _value
  fun ref set(value: A): A^ => _value = consume value

primitive Sum
  fun apply(xs: Array[U64] box): U64 =>
    var total: U64 = 0
    for x in xs.values() do total = total + x end
    total

actor Main
  new create(env: Env) =>
    let a = Cell[U32](5)
    a.set(a.get() * 2)
    env.out.print(a.get().string())
    let b = Cell[String]("hello")
    let old = b.set("world")
    env.out.print(old + " " + b.get())
    let xs = Array[U64]
    var i: U64 = 0
    while i < 5 do
      xs.push(i * 10)
      i = i + 1
    end
    env.out.print(Sum(xs).string())
    let words = ["alpha"; "beta"; "gamma"]
    for w in words.values() do
      env.out.print(w + " has " + w.size().string() + " letters")
    end
    let pair = (U32(3), "three")
    env.out.print(pair._2 + "=" + pair._1.string())
    (let num, let word) = pair
    env.out.print(word + num.string())
