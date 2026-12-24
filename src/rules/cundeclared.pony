primitive CUndeclared
  """
  shanks-check--c-undeclared: the first identifier a C source file uses
  that it doesn't declare, as clang reports it: (LINE, NAME), or None.
  Only for a file with no preprocessor lines, whose every name is in the
  file itself; its declarations are the names after a type's words (or
  `*`), and struct, union and enum tags.
  """
  fun _keywords(): Array[String] val =>
    [ "auto"; "break"; "case"; "char"; "const"; "continue"; "default"; "do"
      "double"; "else"; "enum"; "extern"; "float"; "for"; "goto"; "if"; "inline"
      "int"; "long"; "register"; "restrict"; "return"; "short"; "signed"; "sizeof"
      "static"; "struct"; "switch"; "typedef"; "union"; "unsigned"; "void"
      "volatile"; "while"; "_Bool" ]

  fun _type_words(): Array[String] val =>
    [ "char"; "const"; "double"; "float"; "int"; "long"; "short"; "signed"
      "unsigned"; "void"; "volatile"; "_Bool"; "static"; "extern"; "register"
      "inline"; "restrict" ]

  fun _in(s: String, xs: Array[String] box): Bool =>
    for x in xs.values() do if x == s then return true end end
    false

  fun apply(text: String): ((USize, String) | None) =>
    // No preprocessor lines.
    for l in text.split("\n").values() do
      if l.clone().>lstrip(" \t").at("#") then return None end
    end
    // Tokens: (kind, line, text), kind 0 identifier, 1 punctuation, 2 literal.
    let toks = Array[(U8, USize, String)]
    var line: USize = 1
    var i: USize = 0
    let n = text.size()
    try
      while i < n do
        let c = text(i)?
        if c == '\n' then line = line + 1; i = i + 1
        elseif (c == ' ') or (c == '\t') or (c == '\r') or (c == '\x0C') then i = i + 1
        elseif (c == '/') and ((i + 1) < n) and (text(i + 1)? == '*') then
          i = i + 2
          while ((i + 1) < n) and not ((text(i)? == '*') and (text(i + 1)? == '/')) do
            if text(i)? == '\n' then line = line + 1 end
            i = i + 1
          end
          i = i + 2
        elseif (c == '/') and ((i + 1) < n) and (text(i + 1)? == '/') then
          while (i < n) and (text(i)? != '\n') do i = i + 1 end
        elseif (c == '"') or (c == '\'') then
          i = i + 1
          while (i < n) and (text(i)? != c) and (text(i)? != '\n') do
            if text(i)? == '\\' then i = i + 1 end
            i = i + 1
          end
          i = i + 1
          toks.push((2, line, ""))
        elseif _alpha(c) then
          let start = i
          while (i < n) and (_alpha(text(i)?) or _digit(text(i)?)) do i = i + 1 end
          toks.push((0, line, text.substring(start.isize(), i.isize())))
        elseif _digit(c) then
          while (i < n) and (_alpha(text(i)?) or _digit(text(i)?) or (text(i)? == '.')) do i = i + 1 end
          toks.push((2, line, ""))
        elseif (c == '-') and ((i + 1) < n) and (text(i + 1)? == '>') then
          toks.push((1, line, "->")); i = i + 2
        else
          toks.push((1, line, String.from_array([c]))); i = i + 1
        end
      end
    end
    let declared = Array[String]
    var k: USize = 0
    while k < toks.size() do
      try
        (let kind, _, let t) = toks(k)?
        if (kind == 0) and not _in(t, _keywords()) then
          let prev = _text(toks, k.isize() - 1)
          let decl =
            _typey(toks, k.isize() - 1, declared)
              or _in(prev, ["struct"; "union"; "enum"; "goto"])
              or ((prev == ",") and _list_of_type(toks, k.isize() - 2))
              or (_text(toks, k.isize() + 1) == ":")
          if decl then declared.push(t) end
        end
      end
      k = k + 1
    end
    k = 0
    while k < toks.size() do
      try
        (let kind, let l, let t) = toks(k)?
        if (kind == 0) and (not _in(t, _keywords())) and (not _in(t, declared))
          and not _in(_text(toks, k.isize() - 1), [".";"->"])
        then
          return (l, t)
        end
      end
      k = k + 1
    end
    None

  fun _alpha(c: U8): Bool =>
    ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or (c == '_')

  fun _digit(c: U8): Bool => (c >= '0') and (c <= '9')

  fun _text(toks: Array[(U8, USize, String)] box, i: ISize): String =>
    if (i < 0) then return "" end
    try toks(i.usize())?._3 else "" end

  fun _is_id(toks: Array[(U8, USize, String)] box, i: ISize): Bool =>
    (i >= 0) and (try toks(i.usize())?._1 == 0 else false end)

  fun _typey(toks: Array[(U8, USize, String)] box, i: ISize, declared: Array[String] box): Bool =>
    var j = i
    while _text(toks, j) == "*" do j = j - 1 end
    _in(_text(toks, j), _type_words())
      or (_is_id(toks, j) and _in(_text(toks, j - 1), ["struct"; "union"; "enum"]))
      or (_is_id(toks, j) and _in(_text(toks, j), declared) and (_text(toks, j - 1) == "typedef"))

  fun _list_of_type(toks: Array[(U8, USize, String)] box, from: ISize): Bool =>
    """A declaration list, int a, b: a type's word before, in the statement."""
    var j = from
    while j >= 0 do
      let x = _text(toks, j)
      if _in(x, [";"; "{"; "}"; "("; ")"; "="]) then return false end
      if _in(x, _type_words()) then return true end
      j = j - 1
    end
    false
