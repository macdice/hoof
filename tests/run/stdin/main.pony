// Reads all of stdin through env.input, in small chunks, and reports
// what came; another actor counts the chunks meanwhile.
actor Counter
  var _chunks: USize = 0
  var _bytes: USize = 0
  let _out: OutStream

  new create(out: OutStream) =>
    _out = out

  be chunk(n: USize) =>
    _chunks = _chunks + 1
    _bytes = _bytes + n

  be report() =>
    _out.print("bytes: " + _bytes.string())
    _out.print("chunks > 1: " + (_chunks > 1).string())

class Echo is InputNotify
  let _out: OutStream
  let _counter: Counter
  var _text: String ref = String
  var _lines: USize = 0

  new iso create(out: OutStream, counter: Counter) =>
    _out = out
    _counter = counter

  fun ref apply(data: Array[U8] iso) =>
    _counter.chunk(data.size())
    for b in (consume data).values() do
      if b == '\n' then
        _lines = _lines + 1
        if (_lines % 50) == 0 then _out.print(_text.clone()) end
        _text = String
      else
        _text.push(b)
      end
    end

  fun ref dispose() =>
    _out.print("lines: " + _lines.string())
    _counter.report()

actor Main
  new create(env: Env) =>
    env.input(Echo(env.out, Counter(env.out)), 64)
