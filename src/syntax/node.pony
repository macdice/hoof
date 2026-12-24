class val Source
  """A source file: its path (for messages) and its text."""
  let path: String
  let text: String

  new val create(path': String, text': String) =>
    path = path'
    text = text'

class val Token
  let id: U16
  let text: String
  let line: USize
  let col: USize
  let nl_before: Bool   // the token is the first on its line

  new val create(id': U16, text': String, line': USize, col': USize,
    nl_before': Bool)
  =>
    id = id'
    text = text'
    line = line'
    col = col'
    nl_before = nl_before'

class Node
  """
  A syntax-tree node.  Every node has a kind, an ordered list of
  children (absent parts are `none` nodes, so each kind has a fixed
  shape) and, for names and literals, its text.  Later passes hang
  their results on `ty`, `def` and `info`.
  """
  var id: U16
  var text: String
  let children: Array[Node] = Array[Node]
  let source: Source
  let line: USize
  let col: USize
  var annotations: (Array[String] | None) = None
  // An annotation's value, \name(value)\: (NAME, the integer's text or ?).
  var annotation_values: (Array[(String, String)] | None) = None
  var flag: Bool = false        // bare lambda / '@' entity / partial op / open seq
  var ty: (Any ref | None) = None   // set by the type checker
  var def: (Any ref | None) = None  // set by name resolution
  var info: (Any ref | None) = None // free for passes

  fun ref set_flag() => flag = true

  new create(id': U16, source': Source, line': USize, col': USize,
    text': String = "")
  =>
    id = id'
    text = text'
    source = source'
    line = line'
    col = col'

  fun ref deep_copy(): Node =>
    """A fresh copy of the tree, as the parser (and name resolution) left it."""
    let c = Node(id, source, line, col, text)
    c.annotations = annotations
    c.annotation_values = annotation_values
    c.flag = flag
    c.def = def
    for ch in children.values() do c.children.push(ch.deep_copy()) end
    c

  fun ref add(n: Node): Node =>
    children.push(n)
    this

  fun ref apply(i: USize): Node ? =>
    children(i)?

  fun size(): USize => children.size()

  fun is_none(): Bool => id == Tk.none()

  fun box has_annotation(a: String): Bool =>
    match annotations
    | let as': this->Array[String] =>
      for x in as'.values() do if x == a then return true end end
    end
    false

  fun pos(): String =>
    source.path + ":" + line.string() + ":" + col.string()

  fun ref string(): String iso^ =>
    """S-expression rendering, for --ast and tests."""
    _render(recover iso String end)

  fun ref _render(s: String iso): String iso^ =>
    var out = consume s
    if (children.size() == 0) and (text.size() > 0) and
      ((id == Tk.id()) or (id == Tk.reference()))
    then
      out.append(text)
      return consume out
    end
    if (children.size() == 0) and (text.size() == 0) then
      out.append(Names(id))
      return consume out
    end
    out.append("(")
    out.append(Names(id))
    if text.size() > 0 then
      out.append(" ")
      if id == Tk.string() then
        out.append("\"")
        for c in text.values() do
          match c
          | '"' => out.append("\\\"")
          | '\\' => out.append("\\\\")
          | '\n' => out.append("\\n")
          else out.push(c)
          end
        end
        out.append("\"")
      else
        out.append(text)
      end
    end
    if flag then out.append(" @") end
    for c in children.values() do
      out.append(" ")
      out = c._render(consume out)
    end
    out.append(")")
    consume out

primitive Names
  fun apply(k: U16): String =>
    match k
    | Tk.none() => "-"
    | Tk.program() => "program"
    | Tk.package() => "package"
    | Tk.module() => "module"
    | Tk.ffidecl() => "ffidecl"
    | Tk.members() => "members"
    | Tk.fvar() => "fvar"
    | Tk.flet() => "flet"
    | Tk.fembed() => "fembed"
    | Tk.params() => "params"
    | Tk.param() => "param"
    | Tk.typeparams() => "typeparams"
    | Tk.typeparam() => "typeparam"
    | Tk.typeargs() => "typeargs"
    | Tk.nominal() => "nominal"
    | Tk.uniontype() => "uniontype"
    | Tk.isecttype() => "isecttype"
    | Tk.tupletype() => "tupletype"
    | Tk.arrowtype() => "arrowtype"
    | Tk.thistype() => "thistype"
    | Tk.lambdatype() => "lambdatype"
    | Tk.barelambdatype() => "barelambdatype"
    | Tk.seq() => "seq"
    | Tk.reference() => "reference"
    | Tk.tuple() => "tuple"
    | Tk.array() => "array"
    | Tk.lambda() => "lambda"
    | Tk.barelambda() => "barelambda"
    | Tk.lambdacaptures() => "lambdacaptures"
    | Tk.lambdacapture() => "lambdacapture"
    | Tk.fficall() => "fficall"
    | Tk.call() => "call"
    | Tk.qualify() => "qualify"
    | Tk.positionalargs() => "positionalargs"
    | Tk.namedargs() => "namedargs"
    | Tk.namedarg() => "namedarg"
    | Tk.neg() => "neg"
    | Tk.neg_tilde() => "neg~"
    | Tk.cases() => "cases"
    | Tk.k_case() => "case"
    | Tk.withelems() => "withelems"
    | Tk.withelem() => "withelem"
    | Tk.idseq() => "idseq"
    | Tk.dontcare() => "_"
    | Tk.provides() => "provides"
    | Tk.question_mark() => "?"
    | Tk.id() => "id"
    | Tk.int() => "int"
    | Tk.float() => "float"
    | Tk.string() => "string"
    | Tk.dot() => "dot"
    | Tk.tilde() => "tilde"
    | Tk.chain() => "chain"
    | Tk.assign() => "assign"
    | Tk.constant() => "constant"
    | Tk.ellipsis() => "..."
    | Tk.ephemeral() => "^"
    | Tk.aliased() => "!"
    else
      Tk.name(k)
    end
