"""
S-expressions, read as Emacs reads them (the part of its syntax that the
shared rule files use): lists, dotted lists, symbols, strings, integers
and `;` comments.  Text is UTF-8 and handled as bytes, so Greek letters,
primes, subscripts and `─` are ordinary symbol characters.  `\\` in a
symbol makes the next character part of it (`\\#read` is the symbol
`#read`), as in Emacs.

Written in plain Pony that ponyc checks and that hoof can also compile
unchecked (proto-pony), so that the rule converter can be built before
hoof has a checker of its own.
"""

class val SSym
  """A symbol: its name, as UTF-8, and whether it is nil (asked often)."""
  let name: String
  let nil: Bool
  new val create(name': String) => name = name'; nil = name' == "nil"

class val SStr
  """A string."""
  let value: String
  new val create(value': String) => value = value'

class val SInt
  """An integer."""
  let value: I128
  new val create(value': I128) => value = value'

class val SList
  """A list: its elements, and the tail after a dot (None if proper)."""
  let items: Array[SExp] val
  let tail: (SExp | None)
  let line: USize
  // Made by a cons onto a list: that list, which its rest is (so that the
  // rest is the very list, as a node the host knows things about).
  let rest: (SList | None)

  new val create(items': Array[SExp] val, tail': (SExp | None), line': USize) =>
    items = items'
    tail = tail'
    line = line'
    rest = None

  new val consed(items': Array[SExp] val, rest': SList) =>
    """(X . REST), flat: REST's elements (its tail's too) after X."""
    items = items'
    tail = None
    line = 0
    rest = rest'

  fun size(): USize => items.size()

  fun apply(i: USize): SExp ? => items(i)?

  fun head_is(name: String): Bool =>
    """Does the list start with this symbol?"""
    try
      match items(0)?
      | let s: SSym => s.name == name
      else false
      end
    else
      false
    end

type SExp is (SSym | SStr | SInt | SList)

class SReader
  """Reads all the s-expressions of a text."""
  let _src: String
  var _pos: USize = 0
  var _line: USize = 1
  var error_message: String = ""

  new create(src: String) =>
    _src = src

  fun ref read_all(): Array[SExp] val ? =>
    """Every form in the text; on a syntax error, error_message says why."""
    let out = recover trn Array[SExp] end
    while true do
      _skip()
      if _pos >= _src.size() then break end
      out.push(_read()?)
    end
    consume out

  fun ref _fail(msg: String) ? =>
    error_message = "line " + _line.string() + ": " + msg
    error

  fun _at(i: USize): U8 =>
    try _src(i)? else 0 end

  fun ref _skip() =>
    """Skip whitespace and comments."""
    while _pos < _src.size() do
      let c = _at(_pos)
      if c == '\n' then
        _line = _line + 1
        _pos = _pos + 1
      elseif (c == ' ') or (c == '\t') or (c == '\r') or (c == '\f') then
        _pos = _pos + 1
      elseif c == ';' then
        while (_pos < _src.size()) and (_at(_pos) != '\n') do _pos = _pos + 1 end
      else
        break
      end
    end

  fun _delimiter(c: U8): Bool =>
    (c == ' ') or (c == '\t') or (c == '\n') or (c == '\r') or (c == '\f')
      or (c == '(') or (c == ')') or (c == '"') or (c == ';') or (c == 0)

  fun ref _read(): SExp ? =>
    _skip()
    if _pos >= _src.size() then _fail("unexpected end of text")? end
    let c = _at(_pos)
    if c == '(' then
      _pos = _pos + 1
      _list()?
    elseif c == ')' then
      _fail("unexpected )")?
      SInt(0)
    elseif c == '"' then
      _pos = _pos + 1
      _string()?
    elseif c == '\'' then
      // 'D is (quote D).
      let line = _line
      _pos = _pos + 1
      let d = _read()?
      SList(recover val [as SExp: SSym("quote"); d] end, None, line)
    elseif (c == '`') or (c == ',') or (c == '#') then
      _fail("backquote, comma and # syntax aren't part of rule files")?
      SInt(0)
    else
      _atom()?
    end

  fun ref _list(): SList ? =>
    let line = _line
    let items = recover trn Array[SExp] end
    var tail: (SExp | None) = None
    while true do
      _skip()
      if _pos >= _src.size() then _fail("a list isn't closed")? end
      let c = _at(_pos)
      if c == ')' then
        _pos = _pos + 1
        break
      end
      // A lone `.` before the last element: a dotted list.
      if (c == '.') and _delimiter(_at(_pos + 1)) and (items.size() > 0) then
        _pos = _pos + 1
        tail = _read()?
        _skip()
        if _at(_pos) != ')' then _fail("expected ) after a dotted tail")? end
        _pos = _pos + 1
        break
      end
      items.push(_read()?)
    end
    SList(consume items, tail, line)

  fun ref _string(): SStr ? =>
    let s = recover trn String end
    while true do
      if _pos >= _src.size() then _fail("a string isn't closed")? end
      let c = _at(_pos)
      _pos = _pos + 1
      if c == '"' then break end
      if c == '\\' then
        let e = _at(_pos)
        _pos = _pos + 1
        if e == 'n' then s.push('\n')
        elseif e == 't' then s.push('\t')
        elseif e == '\n' then _line = _line + 1   // a continued line
        else s.push(e)
        end
      else
        if c == '\n' then _line = _line + 1 end
        s.push(c)
      end
    end
    SStr(consume s)

  fun ref _atom(): SExp ? =>
    let s = recover trn String end
    var escaped = false
    while (_pos < _src.size()) and not _delimiter(_at(_pos)) do
      let c = _at(_pos)
      if c == '\\' then
        escaped = true
        _pos = _pos + 1
        if _pos >= _src.size() then _fail("\\ at the end of the text")? end
        s.push(_at(_pos))
      else
        s.push(c)
      end
      _pos = _pos + 1
    end
    let text: String val = consume s
    if not escaped then
      match _integer(text)
      | let n: I128 => return SInt(n)
      end
    end
    SSym(text)

  fun _integer(text: String): (I128 | None) =>
    """
    An integer's value, if the text is one that fits in 128 bits (signed);
    a longer one is read as a symbol.
    """
    if text.size() == 0 then return None end
    var i: USize = 0
    var neg = false
    if (_byte(text, 0) == '-') or (_byte(text, 0) == '+') then
      if text.size() == 1 then return None end
      neg = _byte(text, 0) == '-'
      i = 1
    end
    // Negative throughout, so that the least I128 fits.
    var v: I128 = 0
    let least: I128 = I128.min_value()
    while i < text.size() do
      let c = _byte(text, i)
      if (c < '0') or (c > '9') then return None end
      let d = (c - '0').i128()
      if v < ((least + d) / 10) then return None end
      v = (v * 10) - d
      i = i + 1
    end
    if neg then v elseif v == least then None else -v end

  fun _byte(text: String, i: USize): U8 =>
    try text(i)? else 0 end

primitive SPrint
  """S-expressions as text again (for messages and comments)."""
  fun apply(x: SExp): String =>
    match x
    | let s: SSym => s.name
    | let n: SInt => n.value.string()
    | let t: SStr => "\"" + t.value + "\""
    | let l: SList =>
      let out = recover trn String end
      out.append("(")
      var first = true
      for item in l.items.values() do
        if not first then out.append(" ") end
        first = false
        out.append(apply(item))
      end
      // A tail that is a list continues it, as Lisp prints (A . (B)).
      var tl: (SExp | None) = l.tail
      while true do
        match tl
        | let m: SList if (m.items.size() > 0) =>
          for item in m.items.values() do
            out.append(" ")
            out.append(apply(item))
          end
          tl = m.tail
        | let n: SSym if n.nil => break
        | let t: SExp =>
          out.append(" . ")
          out.append(apply(t))
          break
        else break
        end
      end
      out.append(")")
      consume out
    end
