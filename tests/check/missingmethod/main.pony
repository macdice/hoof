class Duck
  fun quack(): String => "quack"
actor Main
  new create(env: Env) =>
    env.out.print(Duck.shout())
