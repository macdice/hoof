actor Main
  new create(env: Env) =>
    let x: U32 = "hi"
    env.out.print(x.string())
