// Elements of a union type taken out of a collection, as seen through
// it (Array[(T, T)] ref->T), are still that union.
class Foo
  fun name(): String => "foo"
class Bar
  fun name(): String => "bar"
type T is (Foo | Bar)

primitive Pairs
  fun make(): (Bool, Array[(T, T)]) =>
    (true, [(Foo, Bar); (Bar, Bar)])
  fun name(x: T): String =>
    match x
    | let f: Foo => f.name()
    | let b: Bar => b.name()
    end

actor Main
  new create(env: Env) =>
    (let ok, let pairs) = Pairs.make()
    for (a, b) in pairs.values() do
      env.out.print(Pairs.name(a) + " " + Pairs.name(b))
    end
