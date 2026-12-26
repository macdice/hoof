use "collections"
use "files"
use "json"
use "../src/syntax"
use "../src/sema"

class val Diag
  """A problem the checker found: where, and what."""
  let path: String
  let line: USize
  let col: USize   // 0 if not known
  let message: String

  new val create(path': String, line': USize, col': USize, message': String) =>
    path = path'
    line = line'
    col = col'
    message = message'

  new val parse(e: String) =>
    """`path:line:col: message` or `path:line: message`, as hoof writes them."""
    var p = e
    var l: USize = 0
    var c: USize = 0
    var m = e
    try
      let a = e.find(".pony:")? + 5
      p = e.substring(0, a)
      let rest = e.substring(a + 1)
      let parts = rest.split(":", 3)
      l = parts(0)?.usize()?
      try
        c = parts(1)?.usize()?
        m = parts(2)?
      else
        m = rest.substring(rest.find(":")? + 1)
      end
      let t: String iso = m.clone()
      t.strip()
      m = consume t
    end
    path = Path.clean(p)
    line = l
    col = c
    message = m

class Analysis
  """
  One check of a package, from the editor's text for the files it has
  open: the problems found, and the checker's typers (each method's
  expressions' types, its locals) to answer questions with.
  """
  let prog: Program
  let typers: Array[Typer] = Array[Typer]
  let diags: Array[Diag] = Array[Diag]
  var loaded: Bool = false   // whether the package parsed, and was typed

  new create(auth: FileAuth, stdlib: String, search: Array[String] val,
    dir: String, docs: Map[String, String] box, wide: Bool = false)
  =>
    """
    With wide, every package the program loads but the standard
    library's is typed (for the uses of a name in all of them).
    """
    let loader = Loader(auth)
    for (path, text) in docs.pairs() do loader.overlay(path) = text end
    for d in search.values() do loader.search.push(d) end
    prog = Program(loader)
    prog.hoofrt = false
    prog.libc = false
    if prog.load(dir, Path.join(stdlib, "builtin")) then
      loaded = true
      // Generic code is typed (to answer questions about it) but, as
      // when compiling, judged only where it is used.
      let only = Array[Package]
      let root: String val = Path.clean(stdlib) + "/"
      for p in prog.packages.values() do
        let d: String val = p.path + "/"
        if (p is prog.main) or (wide and not p.is_builtin and not d.at(root)) then
          only.push(p)
        end
      end
      if Checker(prog, false, true, typers, false, only) then
        prog.errors.append(prog.missing)
      end
    end
    for e in prog.errors.values() do
      // A message's first line is where it is; later lines say more.
      let lines = e.split_by("\n")
      try
        let d = Diag.parse(lines(0)?)
        let m = recover val
          let s = String.>append(d.message)
          var k: USize = 1
          while k < lines.size() do
            s.append("\n"); s.append(lines(k)?); k = k + 1
          end
          s
        end
        diags.push(Diag(d.path, d.line, d.col, m))
      end
    end


primitive Files
  fun read(auth: FileAuth, path: String): String =>
    match OpenFile(FilePath(auth, path))
    | let f: File => let s = f.read_string(f.size()); f.dispose(); consume s
    else ""
    end

primitive Pos
  """LSP positions: lines and characters from 0; hoof's from 1."""
  fun token(text: String, line: USize, col: USize): (USize, USize, USize) =>
    """Where a name or token at (line, col) is: line, col, length."""
    let lines = text.split_by("\n")
    let s = try lines(line - 1)? else "" end
    if col == 0 then
      // No column: the line's text, from its first non-blank.
      var i: USize = 0
      while (i < s.size()) and (try (s(i)? == ' ') or (s(i)? == '\t') else false end) do i = i + 1 end
      return (line, i + 1, s.size() - i)
    end
    var n: USize = 0
    if (try s(col - 1)? else 0 end) == '"' then
      // A string: to its closing quote, or the end of the line.
      n = 1
      while true do
        let ch = try s((col - 1) + n)? else break end
        n = n + 1
        if ch == '\\' then n = n + 1 elseif ch == '"' then break end
      end
      return (line, col, n.min(s.size() - (col - 1)))
    end
    while true do
      let ch = try s((col - 1) + n)? else break end
      if ((ch >= 'a') and (ch <= 'z')) or ((ch >= 'A') and (ch <= 'Z'))
        or ((ch >= '0') and (ch <= '9')) or (ch == '_') or (ch == '\'')
      then n = n + 1 else break end
    end
    (line, col, if n == 0 then 1 else n end)

  fun range(line: USize, col: USize, len: USize): JSONObject =>
    let l = (line - 1).i64()
    let c = (col - 1).i64()
    JSONObject
      .update("start", JSONObject.update("line", l).update("character", c))
      .update("end", JSONObject.update("line", l).update("character", c + len.i64()))

primitive Uri
  fun path(uri: String): String =>
    let p = if uri.at("file://") then uri.substring(7) else uri end
    let out = String
    var i: USize = 0
    while i < p.size() do
      try
        let ch = p(i)?
        if (ch == '%') and ((i + 2) < p.size()) then
          out.push(p.substring((i + 1).isize(), (i + 3).isize()).u8(16)?)
          i = i + 3
          continue
        end
        out.push(ch)
      end
      i = i + 1
    end
    Path.clean(out.clone())

  fun from(file: String): String =>
    let out = String.>append("file://")
    for ch in file.values() do
      if ((ch >= 'a') and (ch <= 'z')) or ((ch >= 'A') and (ch <= 'Z'))
        or ((ch >= '0') and (ch <= '9')) or (ch == '/') or (ch == '.')
        or (ch == '-') or (ch == '_') or (ch == '~')
      then out.push(ch)
      else
        out.append("%")
        let h = "0123456789ABCDEF"
        try out.push(h((ch >> 4).usize())?); out.push(h((ch and 15).usize())?) end
      end
    end
    out.clone()

primitive Stdlib
  fun find(env: Env, auth: FileAuth): String =>
    """HOOF_STDLIB, else ponyc-stdlib/ beside the binary's directory."""
    for v in env.vars.values() do
      if v.at("HOOF_STDLIB=") then return v.substring(12) end
    end
    let exe = try env.args(0)? else "hoof-lsp" end
    var full = Path.abs(exe)
    if not exe.contains("/") then
      // Found on PATH.
      for v in env.vars.values() do
        if v.at("PATH=") then
          for d in v.substring(5).split(":").values() do
            let c = Path.join(d, exe)
            if FilePath(auth, c).exists() then full = Path.abs(c); break end
          end
        end
      end
    end
    Path.join(Path.dir(Path.dir(full)), "ponyc-stdlib")

  fun search(env: Env, stdlib: String): Array[String] val =>
    """PONYPATH's directories, then the standard library."""
    recover val
      let s = Array[String]
      for v in env.vars.values() do
        if v.at("PONYPATH=") then
          for d in v.substring(9).split(":").values() do
            if d.size() > 0 then s.push(d) end
          end
        end
      end
      s.push(stdlib)
      s
    end
