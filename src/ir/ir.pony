"""
hoof's intermediate representation: see doc/ir.md.

Types are written as strings ("i32", "ptr", "{i64, ptr}"); an empty
string means no value.
"""
use "collections"

class Operand
  """A register (the result of an instruction or a parameter) or a constant."""
  let ty: String
  let reg: (Instr | None)
  let text: String

  new of(i: Instr) =>
    ty = i.ty
    reg = i
    text = ""

  new const(ty': String, text': String) =>
    ty = ty'
    reg = None
    text = text'

  fun is_const(): Bool => reg is None

  fun name(): String =>
    match reg
    | let i: Instr box => "%" + i.id.string()
    else
      if text.at("@") then Printer.sym(text.substring(1)) else text end
    end

interface box Keyed
  """Something with a number of its own, the same from run to run."""
  fun key(): USize

primitive HashKey[A: Keyed #read] is HashFunction[A]
  """
  Hashing by that number, where HashIs hashes by address: the order a map
  of instructions or blocks gives its entries in then doesn't change with
  where the allocator put them, and neither does the code made from it
  (with address randomisation, hoof's output differed run to run).
  """
  fun hash(x: box->A!): USize => x.key().hash()
  fun eq(x: box->A!, y: box->A!): Bool => x is y

type MapKey[K: Keyed #read, V] is HashMap[K, V, HashKey[K]]
type SetKey[K: Keyed #read] is HashSet[K, HashKey[K]]

class Instr
  let op: String
  let ty: String                  // result type, "" if none
  let id: USize                   // register number
  let args: Array[Operand] = Array[Operand]
  let targets: Array[Block] = Array[Block]   // successors
  var aux: String = ""            // predicate, callee, offset, ...
  let keys: Array[String] = Array[String]    // switch cases
  let phi_from: Array[Block] = Array[Block]  // phi predecessors

  new create(op': String, ty': String, id': USize) =>
    op = op'
    ty = ty'
    id = id'

  fun key(): USize => id

  fun is_terminator(): Bool =>
    match op
    | "br" | "cbr" | "switch" | "ret" | "raise" | "unreachable" => true
    | "call" => targets.size() > 0
    else false
    end

  fun ref result(): Operand => Operand.of(this)

class Block
  let name: String
  let instrs: Array[Instr] = Array[Instr]

  new create(name': String) =>
    name = name'

  fun key(): USize => name.hash()

  fun terminated(): Bool =>
    try instrs(instrs.size() - 1)?.is_terminator() else false end

  fun ref terminator(): (Instr | None) =>
    try
      let i = instrs(instrs.size() - 1)?
      if i.is_terminator() then i end
    end

class Func
  let name: String
  let params: Array[Instr] = Array[Instr]
  let ret: String
  var partial: Bool = false
  var export: Bool = false
  let blocks: Array[Block] = Array[Block]
  var next_id: USize = 0
  var _labels: USize = 0

  new create(name': String, param_types: Array[String] box, ret': String) =>
    name = name'
    ret = ret'
    for t in param_types.values() do
      params.push(Instr("param", t, next_id))
      next_id = next_id + 1
    end

  fun ref new_block(prefix: String): Block =>
    _labels = _labels + 1
    let b = Block(if blocks.size() == 0 then "entry"
      else prefix + "." + _labels.string() end)
    blocks.push(b)
    b

  fun ref instr(op: String, ty: String): Instr =>
    let i = Instr(op, ty, next_id)
    next_id = next_id + 1
    i

  fun ref param(i: USize): Operand =>
    try Operand.of(params(i)?) else Operand.const("ptr", "undef") end

class Extern
  let name: String
  let params: Array[String]
  let ret: String
  let variadic: Bool

  new create(name': String, params': Array[String], ret': String,
    variadic': Bool = false)
  =>
    name = name'
    params = params'
    ret = ret'
    variadic = variadic'

class Global
  """
  A global: typed items laid out like a C struct.  An item's value is a
  constant (`42`, `null`, `@sym`), or for type "bytes" the raw bytes.
  """
  let name: String
  let items: Array[(String, String)] = Array[(String, String)]
  var constant: Bool = true
  // Where it goes: 0 data; 1 a type descriptor, 2 a constant object or
  // its bytes (read only, in sections of their own: ponyc's
  // ponyint_desc_section and ponyint_const_section).
  var section: U8 = 0

  new create(name': String) =>
    name = name'

  fun ref in_section(s: U8): Global =>
    section = s
    this

  fun ref add(ty: String, value: String): Global =>
    items.push((ty, value))
    this

class IrModule
  let funcs: Array[Func] = Array[Func]
  var os: String = "linux"
  let externs: Map[String, Extern] = Map[String, Extern]
  let extern_order: Array[Extern] = Array[Extern]
  let globals: Array[Global] = Array[Global]

  fun ref add_extern(e: Extern) =>
    if not externs.contains(e.name) then
      externs(e.name) = e
      extern_order.push(e)
    end

  fun ref func(name: String): (Func | None) =>
    for f in funcs.values() do if f.name == name then return f end end
    None
