trait Shape
  fun area(): F64
  fun name(): String => "shape"
  fun describe(): String => name() + " with area " + area().string()

class Square is Shape
  let _side: F64
  new create(side: F64) => _side = side
  fun area(): F64 => _side * _side
  fun name(): String => "square"

class Rect is Shape
  let _w: F64
  let _h: F64
  new create(w: F64, h: F64) =>
    _w = w
    _h = h
  fun area(): F64 => _w * _h

interface Named
  fun name(): String

primitive Red
primitive Green
type Colour is (Red | Green)

actor Main
  new create(env: Env) =>
    let shapes: Array[Shape] = Array[Shape]
    shapes.push(Square(3))
    shapes.push(Rect(2, 5))
    for s in shapes.values() do
      env.out.print(s.describe())
    end
    let n: Named = Square(1)
    env.out.print(n.name())
    env.out.print(show(None))
    env.out.print(show(U32(7)))
    env.out.print(show("text"))
    env.out.print(show(Square(2)))
    env.out.print(colour(Red) + " " + colour(Green))
    let maybe: (String | None) = if shapes.size() > 1 then "some" else None end
    match maybe
    | let s: String => env.out.print("got " + s)
    | None => env.out.print("got nothing")
    end

  fun show(x: (U32 | String | None | Shape)): String =>
    match x
    | None => "none"
    | let u: U32 => "u32 " + u.string()
    | let s: String => "string " + s
    | let sh: Shape => "a " + sh.name()
    end

  fun colour(c: Colour): String =>
    match c
    | Red => "red"
    | Green => "green"
    end
