class Point
  var x: I64
  var y: I64

  new create(x': I64, y': I64) =>
    x = x'
    y = y'

  fun add(that: Point box): Point iso^ =>
    recover Point(x + that.x, y + that.y) end

  fun ref scale(k: I64) =>
    x = x * k
    y = y * k

  fun string(): String iso^ =>
    let s = recover String end
    s.append("(")
    s.append(x.string())
    s.append(", ")
    s.append(y.string())
    s.append(")")
    consume s

class Counter
  var count: U32 = 0
  fun ref bump(): U32 =>
    count = count + 1

actor Main
  new create(env: Env) =>
    let p = Point(1, 2)
    let q = Point(10, 20)
    let r: Point ref = p + q
    env.out.print(r.string())
    r.scale(3)
    env.out.print(r.string())
    let c = Counter
    c.bump()
    c.bump()
    let old = c.bump()
    env.out.print(old.string() + " " + c.count.string())
