class Counter
  """Counts things."""
  var count: U32 = 0
  fun ref bump(by: U32 = 1): U32 =>
    """Adds by."""
    count = count + by

actor Main
  new create(env: Env) =>
    let c = Counter
    c.bump(2)
    env.out.print(c.count.string())
