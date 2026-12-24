"""
Hoof's stand-in for ponyc's builtin package.

It keeps the real package's names and signatures, for the parts it has,
so that programs written against it are valid Pony that ponyc also
compiles.  Hoof will compile ponyc's own builtin once it supports
enough of the language; this package is the stepping stone.
"""

// Declared in ponyc's builtin.pony, used by its string.pony.
use @ponyint_hash_block[USize](ptr: Pointer[None] tag, size: USize)
use @ponyint_hash_block64[U64](ptr: Pointer[None] tag, size: USize)
use @pony_exitcode[None](code: I32)
use @pony_os_stdout_setup[None]()
use @pony_os_stdout[Pointer[U8]]()
use @pony_os_stderr[Pointer[U8]]()
use @pony_os_std_print[None](fp: Pointer[U8] tag, buffer: Pointer[U8] tag,
  len: USize)
use @pony_os_std_write[None](fp: Pointer[U8] tag, buffer: Pointer[U8] tag,
  len: USize)
use @pony_os_std_flush[None](fp: Pointer[U8] tag)
use @strlen[USize](s: Pointer[U8] tag)
use @snprintf[I32](buf: Pointer[U8] tag, size: USize, fmt: Pointer[U8] tag, ...)

interface tag Any

interface box Stringable
  fun string(): String iso^

interface ref Iterator[A]
  fun has_next(): Bool
  fun ref next(): A ?

primitive None is Stringable
  fun string(): String iso^ => "None".clone()

primitive AmbientAuth

primitive Bool is Stringable
  new create(from: Bool) => from
  fun eq(y: Bool): Bool => compile_intrinsic
  fun ne(y: Bool): Bool => compile_intrinsic
  fun op_and(y: Bool): Bool => compile_intrinsic
  fun op_or(y: Bool): Bool => compile_intrinsic
  fun op_xor(y: Bool): Bool => compile_intrinsic
  fun op_not(): Bool => compile_intrinsic
  fun string(): String iso^ =>
    (if this then "true" else "false" end).clone()

class val Env
  """The program's environment: its streams, arguments and variables."""
  let root: AmbientAuth
  let input: Stdin
  let out: OutStream
  let err: OutStream
  let args: Array[String] val
  let vars: Array[String] val

  new _create(argc: U32, argv: Pointer[Pointer[U8]] val,
    envp: Pointer[Pointer[U8]] val)
  =>
    root = AmbientAuth
    input = Stdin._create()
    @pony_os_stdout_setup()
    out = StdStream._out()
    err = StdStream._err()
    args = _strings_from_pointers(argv, argc.usize())
    vars = _strings_from_pointers(envp, _count_strings(envp))

  fun tag _count_strings(data: Pointer[Pointer[U8]] val): USize =>
    if data.is_null() then return 0 end
    var i: USize = 0
    while not data._apply(i).is_null() do i = i + 1 end
    i

  fun tag _strings_from_pointers(data: Pointer[Pointer[U8]] val, len: USize)
    : Array[String] iso^
  =>
    let array = recover Array[String](len) end
    var i: USize = 0
    while i < len do
      let p = data._apply(i)
      array.push(recover String.copy_cstring(p) end)
      i = i + 1
    end
    array

  fun exitcode(code: I32) =>
    """Set the exit code the program will end with."""
    @pony_exitcode(code)

type ByteSeq is (String | Array[U8] val)

interface val ByteSeqIter
  """Accept an iterable collection of String or Array[U8] val."""
  fun values(): Iterator[this->ByteSeq box]

interface tag OutStream
  """An asynchronous stream to write to, as in ponyc."""
  be print(data: ByteSeq)
  be write(data: ByteSeq)
  be printv(data: ByteSeqIter)
  be writev(data: ByteSeqIter)
  be flush()

actor StdStream is OutStream
  """Standard output or error."""
  var _stream: Pointer[U8] = Pointer[U8]

  new _out() =>
    _stream = @pony_os_stdout()

  new _err() =>
    _stream = @pony_os_stderr()

  be print(data: ByteSeq) =>
    _print(data)

  be write(data: ByteSeq) =>
    _write(data)

  be printv(data: ByteSeqIter) =>
    for bytes in data.values() do _print(bytes) end

  be writev(data: ByteSeqIter) =>
    for bytes in data.values() do _write(bytes) end

  fun ref _print(data: ByteSeq box) =>
    match data
    | let s: String box => @pony_os_std_print(_stream, s.cpointer(), s.size())
    | let a: Array[U8] box => @pony_os_std_print(_stream, a.cpointer(), a.size())
    end

  fun ref _write(data: ByteSeq box) =>
    match data
    | let s: String box => @pony_os_std_write(_stream, s.cpointer(), s.size())
    | let a: Array[U8] box => @pony_os_std_write(_stream, a.cpointer(), a.size())
    end

  be flush() =>
    @pony_os_std_flush(_stream)

primitive _ToString
  fun _u64(x: U64, neg: Bool): String iso^ =>
    let s = recover String(24) end
    var v = x
    repeat
      s.push((v % 10).u8() + '0')
      v = v / 10
    until v == 0 end
    if neg then s.push('-') end
    s.reverse_in_place()
    consume s

  fun _u128(x: U128, neg: Bool): String iso^ =>
    let s = recover String(48) end
    var v = if neg then -x else x end
    repeat
      s.push((v % 10).u8() + '0')
      v = v / 10
    until v == 0 end
    if neg then s.push('-') end
    s.reverse_in_place()
    consume s

  fun _f64(x: F64): String iso^ =>
    let s = recover String(32) end
    let n = @snprintf(s.cpointer(), 32, "%g".cpointer(), x)
    s.recalc()
    consume s

interface val SourceLoc
  """A place in a source file, as __loc gives it."""
  fun file(): String
  fun type_name(): String
  fun method_name(): String
  fun line(): USize
  fun pos(): USize
