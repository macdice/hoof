// Signals through ponyc's own signals package: a handler that counts
// SIGUSR1s and stops after three.  Each signal makes another actor
// raise the next one.
use "constrained_types"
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

  fun ref disposed() =>
    _out.print("handler disposed")

actor Raiser
  let _out: OutStream
  let _auth: SignalAuth
  var _handler: (SignalHandler | None) = None
  var _left: U32 = 3

  new create(out: OutStream, auth: SignalAuth) =>
    _out = out
    _auth = auth

  be start(h: SignalHandler) =>
    _handler = h
    next()

  be next() =>
    match _handler
    | let h: SignalHandler if _left > 0 =>
      _left = _left - 1
      _out.print("raising")
      h.raise(_auth)
    end

actor Main
  new create(env: Env) =>
    let auth = SignalAuth(env.root)
    let r = Raiser(env.out, auth)
    match MakeHandleableSignal(Sig.usr1())
    | let sig: HandleableSignal =>
      r.start(SignalHandler(auth, Counting(env.out, r), sig, true))
    | let _: ValidationFailure => env.out.print("can't handle SIGUSR1")
    end
