// Signals through ponyc's own signals package: a handler that counts
// SIGUSR1s and stops after three.  Each signal makes another actor
// raise the next one.
use "signals"

class Counting is SignalNotify
  let _out: OutStream
  let _raiser: Raiser
  var _seen: U32 = 0

  new iso create(out: OutStream, raiser: Raiser) =>
    _out = out
    _raiser = raiser

  fun ref apply(count: U32): Bool =>
    _seen = _seen + count
    _out.print("got SIGUSR1, " + _seen.string() + " so far")
    _raiser.next()
    _seen < 3

  fun ref dispose() =>
    _out.print("handler disposed")

actor Raiser
  let _out: OutStream
  var _handler: (SignalHandler | None) = None
  var _left: U32 = 3

  new create(out: OutStream) =>
    _out = out

  be start(h: SignalHandler) =>
    _handler = h
    next()

  be next() =>
    match _handler
    | let h: SignalHandler if _left > 0 =>
      _left = _left - 1
      _out.print("raising")
      h.raise()
    end

actor Main
  new create(env: Env) =>
    let r = Raiser(env.out)
    r.start(SignalHandler(Counting(env.out, r), Sig.usr1(), true))
