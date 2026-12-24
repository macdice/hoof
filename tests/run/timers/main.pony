// Timers through ponyc's own time package: a repeating timer that
// stops after four ticks, and a one-shot timer that fires between the
// second and third.
use "time"

class Tick is TimerNotify
  let _out: OutStream
  let _name: String
  var _left: USize

  new iso create(out: OutStream, name: String, count: USize) =>
    _out = out
    _name = name
    _left = count

  fun ref apply(timer: Timer, count: U64): Bool =>
    _left = _left - 1
    _out.print(_name + " fired, " + _left.string() + " to go")
    _left > 0

  fun ref cancel(timer: Timer) =>
    _out.print(_name + " done")

actor Main
  new create(env: Env) =>
    let timers = Timers
    let every = Timer(Tick(env.out, "every 100ms", 4), 100_000_000, 100_000_000)
    let once = Timer(Tick(env.out, "once at 250ms", 1), 250_000_000)
    timers(consume every)
    timers(consume once)
