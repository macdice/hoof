class C
  var x: U32 = 0
  fun ref bump() => x = x + 1
actor Main
  new create(env: Env) =>
    let c: C box = C
    c.bump()
