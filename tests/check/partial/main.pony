actor Main
  new create(env: Env) => None
  fun f(x: U32): U32 =>
    if x == 0 then error end
    x
