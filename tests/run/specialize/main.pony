class Container[A: Any val]
  var _data: A
  new create(data: A) => _data = data
  fun describe(): String => "opaque value"
  fun describe(): String iftype A <: Stringable val => _data.string()

class Pair[A: Any val, B: Any val]
  fun process(): String => "generic"
  fun process(): String iftype A <: Stringable val and B <: Stringable val =>
    "both stringable"
  fun process(): String iftype A <: Stringable val or A <: U8 val =>
    "stringable or hashable"

trait Describable[A: Any val]
  fun describe(): String => "unknown"
  fun describe(): String iftype A <: Stringable val => "stringable"

class MyType[A: Any val] is Describable[A]

primitive Opaque

primitive Pick
  fun size[S: Any val](s: S): USize => 0
  fun size[S: Any val](s: S): USize iftype S <: String val => s.size()

actor Main
  new create(env: Env) =>
    env.out.print(Container[U32](7).describe())
    env.out.print(Container[Opaque](Opaque).describe())
    env.out.print(Pair[U8, String].process())
    env.out.print(Pair[U8, Opaque].process())
    env.out.print(Pair[Opaque, Opaque].process())
    env.out.print(MyType[String].describe())
    env.out.print(MyType[Opaque].describe())
    let d: Describable[U8] = MyType[U8]
    env.out.print(d.describe())
    env.out.print(Pick.size[String]("hello").string())
    env.out.print(Pick.size[U8](3).string())
