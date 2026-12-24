class Lexer
  """
  Turns a source file into tokens.  Each token records whether it is the
  first on its line, which the parser needs: `(`, `[` and `-` at the start
  of a line begin a new expression rather than continuing the last one.
  """
  let _src: Source
  let _text: String
  var _pos: USize = 0
  var _line: USize = 1
  var _col: USize = 1
  var _nl: Bool = true
  let errors: Array[String] = Array[String]

  new create(src: Source) =>
    _src = src
    _text = src.text

  fun _peek(off: USize = 0): U8 =>
    try _text(_pos + off)? else 0 end

  fun ref _adv(n: USize = 1) =>
    var i: USize = 0
    while i < n do
      if _peek() == '\n' then
        _line = _line + 1
        _col = 1
        _nl = true
      else
        _col = _col + 1
      end
      _pos = _pos + 1
      i = i + 1
    end

  fun ref _err(msg: String, line: USize, col: USize) =>
    errors.push(_src.path + ":" + line.string() + ":" + col.string() + ": "
      + msg)

  fun ref tokens(): Array[Token] =>
    let out = Array[Token]
    while true do
      _skip()
      let line = _line
      let col = _col
      let nl = _nl
      _nl = false
      let c = _peek()
      if c == 0 then
        out.push(Token(Tk.eof(), "", line, col, true))
        break
      end
      let t =
        if _is_letter(c) or (c == '_') then
          _ident(line, col, nl)
        elseif _is_digit(c) then
          _number(line, col, nl)
        elseif c == '"' then
          _string(line, col, nl)
        elseif c == '\'' then
          _char(line, col, nl)
        elseif (c == '#') and _gencap() then
          _gencap_token(line, col, nl)
        else
          _symbol(line, col, nl)
        end
      // (A newline inside the token, as in a string, doesn't start a
      // line for the next.)
      _nl = false
      out.push(t)
    end
    out

  fun ref _skip() =>
    while true do
      let c = _peek()
      if (c == ' ') or (c == '\t') or (c == '\r') or (c == '\n') then
        _adv()
      elseif (c == '/') and (_peek(1) == '/') then
        while (_peek() != '\n') and (_peek() != 0) do _adv() end
      elseif (c == '/') and (_peek(1) == '*') then
        let line = _line
        let col = _col
        _adv(2)
        var depth: USize = 1
        while depth > 0 do
          if _peek() == 0 then
            _err("unterminated comment", line, col)
            return
          elseif (_peek() == '/') and (_peek(1) == '*') then
            depth = depth + 1
            _adv(2)
          elseif (_peek() == '*') and (_peek(1) == '/') then
            depth = depth - 1
            _adv(2)
          else
            _adv()
          end
        end
      else
        return
      end
    end

  fun _is_letter(c: U8): Bool =>
    ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z'))

  fun _is_digit(c: U8): Bool =>
    (c >= '0') and (c <= '9')

  fun _is_hex(c: U8): Bool =>
    _is_digit(c) or ((c >= 'a') and (c <= 'f')) or ((c >= 'A') and (c <= 'F'))

  fun ref _ident(line: USize, col: USize, nl: Bool): Token =>
    let start = _pos
    while true do
      let c = _peek()
      if _is_letter(c) or _is_digit(c) or (c == '_') or (c == '\'') then
        _adv()
      else
        break
      end
    end
    let s: String val = _text.substring(start.isize(), _pos.isize())
    for (k, t) in Lexemes.keywords().values() do
      if k == s then return Token(t, s, line, col, nl) end
    end
    Token(Tk.id(), s, line, col, nl)

  fun ref _number(line: USize, col: USize, nl: Bool): Token =>
    let t = _number_text(line, col, nl)
    if (t.id == Tk.int()) and _overflows(t.text) then
      _err("overflow in numeric literal", line, col)
    end
    t

  fun _overflows(s: String): Bool =>
    """Whether an integer literal is beyond 128 bits, as ponyc's lexer checks."""
    (let digits, let most, let max) =
      if s.at("0x") then (s.substring(2), USize(32), "")
      elseif s.at("0b") then (s.substring(2), USize(128), "")
      else (s, USize(39), "340282366920938463463374607431768211455")
      end
    var d = digits
    while (d.size() > 1) and d.at("0") do d = d.substring(1) end
    (d.size() > most) or ((max.size() > 0) and (d.size() == most) and (d > max))

  fun ref _number_text(line: USize, col: USize, nl: Bool): Token =>
    let s = recover String end
    if (_peek() == '0') and ((_peek(1) == 'x') or (_peek(1) == 'X')) then
      _adv(2)
      s.append("0x")
      while _is_hex(_peek()) or (_peek() == '_') do
        if _peek() != '_' then s.push(_peek()) end
        _adv()
      end
      return Token(Tk.int(), consume s, line, col, nl)
    end
    if (_peek() == '0') and ((_peek(1) == 'b') or (_peek(1) == 'B')) then
      _adv(2)
      s.append("0b")
      while (_peek() == '0') or (_peek() == '1') or (_peek() == '_') do
        if _peek() != '_' then s.push(_peek()) end
        _adv()
      end
      return Token(Tk.int(), consume s, line, col, nl)
    end
    var is_float = false
    while _is_digit(_peek()) or (_peek() == '_') do
      if _peek() != '_' then s.push(_peek()) end
      _adv()
    end
    if (_peek() == '.') and _is_digit(_peek(1)) then
      is_float = true
      s.push('.')
      _adv()
      while _is_digit(_peek()) or (_peek() == '_') do
        if _peek() != '_' then s.push(_peek()) end
        _adv()
      end
    end
    if ((_peek() == 'e') or (_peek() == 'E')) and
      (_is_digit(_peek(1)) or (((_peek(1) == '+') or (_peek(1) == '-')) and
        _is_digit(_peek(2))))
    then
      is_float = true
      s.push('e')
      _adv()
      if (_peek() == '+') or (_peek() == '-') then
        s.push(_peek())
        _adv()
      end
      while _is_digit(_peek()) do
        s.push(_peek())
        _adv()
      end
    end
    Token(if is_float then Tk.float() else Tk.int() end, consume s, line,
      col, nl)

  fun ref _escape(out: String ref, line: USize, col: USize) =>
    """Read an escape sequence after a backslash."""
    let c = _peek()
    _adv()
    match c
    | 'n' => out.push('\n')
    | 't' => out.push('\t')
    | 'r' => out.push('\r')
    | '0' => out.push(0)
    | 'a' => out.push(7)
    | 'b' => out.push(8)
    | 'e' => out.push(27)
    | 'f' => out.push(12)
    | 'v' => out.push(11)
    | '\\' => out.push('\\')
    | '"' => out.push('"')
    | '\'' => out.push('\'')
    | 'x' => out.push(_hexdigits(2).u8())
    | 'u' => _utf8(out, _hexdigits(4))
    | 'U' => _utf8(out, _hexdigits(6))
    else
      _err("invalid escape sequence", line, col)
    end

  fun ref _hexdigits(n: USize): U32 =>
    var v: U32 = 0
    var i: USize = 0
    while i < n do
      let c = _peek()
      let d: U32 =
        if _is_digit(c) then (c - '0').u32()
        elseif (c >= 'a') and (c <= 'f') then (c - 'a').u32() + 10
        elseif (c >= 'A') and (c <= 'F') then (c - 'A').u32() + 10
        else
          _err("invalid escape sequence", _line, _col)
          return v
        end
      v = (v * 16) + d
      _adv()
      i = i + 1
    end
    v

  fun _utf8(out: String ref, cp: U32) =>
    if cp < 0x80 then
      out.push(cp.u8())
    elseif cp < 0x800 then
      out.push((0xC0 or (cp >> 6)).u8())
      out.push((0x80 or (cp and 0x3F)).u8())
    elseif cp < 0x10000 then
      out.push((0xE0 or (cp >> 12)).u8())
      out.push((0x80 or ((cp >> 6) and 0x3F)).u8())
      out.push((0x80 or (cp and 0x3F)).u8())
    else
      out.push((0xF0 or (cp >> 18)).u8())
      out.push((0x80 or ((cp >> 12) and 0x3F)).u8())
      out.push((0x80 or ((cp >> 6) and 0x3F)).u8())
      out.push((0x80 or (cp and 0x3F)).u8())
    end

  fun ref _string(line: USize, col: USize, nl: Bool): Token =>
    if (_peek(1) == '"') and (_peek(2) == '"') then
      return _triple(line, col, nl)
    end
    _adv()
    let s = String
    while true do
      let c = _peek()
      if c == 0 then
        _err("unterminated string", line, col)
        break
      elseif c == '"' then
        _adv()
        break
      elseif c == '\\' then
        _adv()
        _escape(s, _line, _col)
      else
        s.push(c)
        _adv()
      end
    end
    Token(Tk.string(), s.clone(), line, col, nl)

  fun ref _triple(line: USize, col: USize, nl: Bool): Token =>
    _adv(3)
    let raw = String
    while true do
      if _peek() == 0 then
        _err("unterminated string", line, col)
        break
      elseif (_peek() == '"') and (_peek(1) == '"') and (_peek(2) == '"')
      then
        // Extra quotes at the end belong to the string.
        while _peek(3) == '"' do
          raw.push('"')
          _adv()
        end
        _adv(3)
        break
      else
        raw.push(_peek())
        _adv()
      end
    end
    Token(Tk.string(), _normalise(raw), line, col, nl)

  fun _normalise(raw: String box): String =>
    """
    As ponyc does for triple-quoted strings: drop a first line that is
    only whitespace, then remove the indentation common to all lines.
    """
    var text: String = raw.clone()
    // Drop the first line if it is blank.
    var i: USize = 0
    var blank = true
    while i < text.size() do
      let c = try text(i)? else 0 end
      if c == '\n' then break end
      if (c != ' ') and (c != '\t') and (c != '\r') then blank = false end
      i = i + 1
    end
    if blank and (i < text.size()) then
      text = text.substring((i + 1).isize())
    end
    // Find the smallest indentation over non-blank lines.
    let lines: Array[String] ref = text.split_by("\n")
    var indent: USize = USize.max_value()
    for l in lines.values() do
      var n: USize = 0
      var all_ws = true
      for c in l.values() do
        if (c == ' ') or (c == '\t') then n = n + 1
        else all_ws = false; break end
      end
      if not all_ws then indent = indent.min(n) end
    end
    if (indent == 0) or (indent == USize.max_value()) then return text end
    let out = recover String end
    var first = true
    for ln in lines.values() do
      if not first then out.push('\n') end
      first = false
      if ln.size() >= indent then
        out.append(ln.substring(indent.isize()))
      end
    end
    consume out

  fun ref _char(line: USize, col: USize, nl: Bool): Token =>
    _adv()
    let bytes = String
    while true do
      let c = _peek()
      if c == 0 then
        _err("unterminated character literal", line, col)
        break
      elseif c == '\'' then
        _adv()
        break
      elseif c == '\\' then
        _adv()
        _escape(bytes, _line, _col)
      else
        bytes.push(c)
        _adv()
      end
    end
    var v: U128 = 0
    for b in bytes.values() do v = (v << 8) or b.u128() end
    Token(Tk.int(), v.string(), line, col, nl)

  fun _gencap(): Bool =>
    for w in ["read"; "send"; "share"; "alias"; "any"].values() do
      if _text.at(w, (_pos + 1).isize()) and
        not (_is_letter(_peek(w.size() + 1)) or _is_digit(_peek(w.size() + 1))
          or (_peek(w.size() + 1) == '_'))
      then
        return true
      end
    end
    false

  fun ref _gencap_token(line: USize, col: USize, nl: Bool): Token =>
    for (w, t) in [("read", Tk.cap_read()); ("send", Tk.cap_send())
      ("share", Tk.cap_share()); ("alias", Tk.cap_alias())
      ("any", Tk.cap_any())].values()
    do
      if _text.at(w, (_pos + 1).isize()) then
        _adv(w.size() + 1)
        return Token(t, "#" + w, line, col, nl)
      end
    end
    _adv()
    Token(Tk.constant(), "#", line, col, nl)

  fun ref _symbol(line: USize, col: USize, nl: Bool): Token =>
    for (s, t) in Lexemes.symbols().values() do
      if _text.at(s, _pos.isize()) then
        _adv(s.size())
        return Token(t, s, line, col, nl)
      end
    end
    _err("unexpected character '" + String.from_array([_peek()]) + "'",
      line, col)
    _adv()
    tokens_error(line, col, nl)

  fun tokens_error(line: USize, col: USize, nl: Bool): Token =>
    Token(Tk.semi(), "", line, col, nl)
