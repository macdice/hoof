class Res
  let _name: String
  let _out: OutStream
  new create(name: String, out: OutStream) =>
    _name = name
    _out = out
    out.print("open " + name)
  fun use_it(): String => "using " + _name
  fun fail() ? => error
  fun dispose() => _out.print("close " + _name)

actor Main
  new create(env: Env) =>
    let r = with a = Res("a", env.out) do
      env.out.print(a.use_it())
      U32(7)
    end
    env.out.print("got " + r.string())
    try
      with b = Res("b", env.out), c = Res("c", env.out) do
        env.out.print(b.use_it() + " and " + c.use_it())
        c.fail()?
        env.out.print("not reached")
      end
    else
      env.out.print("error passed through")
    end
