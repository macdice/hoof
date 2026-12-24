// Collections in the middle of a behaviour: each loop iteration polls, and
// pony_triggergc makes every poll collect. Locals of many kinds (a class, a
// union, a boxed tuple in an Any val, an iso consumed and sent, a for loop's
// iterator, a match capture, an array) must survive as stack roots while
// garbage is made; a consumed local mustn't be traced after it's gone.
// Exit codes: 0 all well; 1..7 the check that failed.
use @pony_triggergc[None](ctx: Pointer[None])
use @pony_ctx[Pointer[None]]()

class Box
  var s: String
  new create(s': String) => s = s'

actor Sink
  be take(b: Box iso) => None

actor Main
  var _junk: String = ""
  let _env: Env

  new create(env: Env) =>
    _env = env
    run(Sink)

  fun ref churn(n: USize) =>
    var k: USize = 0
    while k < n do
      _junk = recover val "junk-" + k.string() end
      k = k + 1
    end

  be run(sink: Sink) =>
    let b = Box("box-" + U64(1).string())
    let u: (Box | String) = Box("union-" + U64(2).string())
    let t: Any val = (recover val Box("tuple-" + U64(3).string()) end, U64(3))
    let arr = Array[String]
    var iso_box: Box iso = recover Box("iso") end
    var i: USize = 0
    while i < 20 do
      @pony_triggergc(@pony_ctx())
      churn(300)
      arr.push("a" + i.string())
      if i == 5 then
        sink.take(iso_box = recover Box("iso2") end)
      end
      i = i + 1
    end
    var total: USize = 0
    for s in arr.values() do
      @pony_triggergc(@pony_ctx())
      churn(100)
      total = total + s.size()
    end
    let m: (Box | None) = Box("match-" + U64(4).string())
    match m
    | let mb: Box =>
      var j: USize = 0
      while j < 10 do
        @pony_triggergc(@pony_ctx())
        churn(200)
        j = j + 1
      end
      if mb.s != "match-4" then _env.exitcode(6); return end
    end
    if b.s != "box-1" then _env.exitcode(1); return end
    match u
    | let ub: Box => if ub.s != "union-2" then _env.exitcode(2); return end
    else _env.exitcode(2); return
    end
    match t
    | (let tb: Box val, let n: U64) =>
      if (tb.s != "tuple-3") or (n != 3) then _env.exitcode(3); return end
    else _env.exitcode(3); return
    end
    if total != 50 then _env.exitcode(4); return end
    if iso_box.s != "iso2" then _env.exitcode(5); return end
    try
      if arr(19)? != "a19" then _env.exitcode(7) end
    else
      _env.exitcode(7)
    end
