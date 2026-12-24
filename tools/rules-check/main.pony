"""
rules-check [--path DIR]... [--safe] [--output DIR] [--triple T] RULES
PACKAGES PATH: check the Pony program in PATH (a file or a directory) by
Shanks's rules (RULES, spec/pony-0.78.2/pony-0.78.2.rules) run by
hoof's interpreter, with hoof's host (src/rules/host.pony) in place of
Shanks's Emacs Lisp.  PACKAGES is the directory of ponyc's packages:
builtin, and the packages the program uses, come from there.

--path adds a directory to look for packages in first (ponyc's magic
paths); --safe allows only builtin C source files (ponyc's --safe);
--output and --triple are ponyc's, for its C shim pass.

HOOF_TRACE=J,K... traces those judgments (* for all); HOOF_REPORTS=1
shows each method as it is checked, every report, and what the rules
asked most, every 5000 questions.

Prints the errors, FILE:LINE: MESSAGE, in ponyc's order; the exit status
is 1 if there are any, 2 if the program or the rules can't be read.
"""
use "collections"
use "files"
use "../../src/rules"
use "../../src/sexp"
use "../../src/syntax"

class _Files is HostFiles
  let _auth: FileAuth
  let _paths: Array[String] val
  let _pkgs: String

  new create(auth: FileAuth, paths: Array[String] val, pkgs: String) =>
    _auth = auth
    _paths = paths
    _pkgs = pkgs

  fun _is_dir(d: String): Bool =>
    try FileInfo(FilePath(_auth, d))?.directory else false end

  fun ref package_dir(name: String, from: String): (String | None) =>
    for p in _paths.values() do
      let d = Path.join(p, name)
      if _is_dir(d) then return d end
    end
    let local = Path.join(Path.dir(from), name)
    if _is_dir(local) then return local end
    let d = Path.join(_pkgs, name)
    if _is_dir(d) then d else None end

  fun ref has_files(dir: String, ext: String): Bool =>
    try
      for n in Directory(FilePath(_auth, dir))?.entries()?.values() do
        if (n.size() > ext.size()) and (n.substring(n.size().isize() - ext.size().isize()) == ext)
          and (try FileInfo(FilePath(_auth, Path.join(dir, n)))?.file else false end)
        then
          return true
        end
      end
    end
    false

  fun ref dir_of(file: String): String => Path.dir(Path.abs(file))

  fun ref files_with(dir: String, ext: String): Array[String] val =>
    let out = recover trn Array[String] end
    try
      let names: Array[String] ref = Array[String]
      for n in Directory(FilePath(_auth, dir))?.entries()?.values() do names.push(n) end
      Sort[Array[String], String](names)
      for n in names.values() do
        if (n.size() > ext.size()) and (n.substring(n.size().isize() - ext.size().isize()) == ext) then
          out.push(Path.join(dir, n))
        end
      end
    end
    consume out

  fun ref read(path: String): String =>
    let f = File.open(FilePath(_auth, path))
    f.read_string(f.size())

  fun ref is_dir(path: String): Bool => _is_dir(path)

actor Main
  let _env: Env
  let _auth: FileAuth
  var _host: (RuleHost | None) = None
  var _book: (RuleBook | None) = None
  let _paths: Array[String] val
  var _safe: Bool = false
  let _deferred: Map[String, Array[(USize, String)]] = Map[String, Array[(USize, String)]]
  var _output: String = ""
  var _triple: String = ""

  new create(env: Env) =>
    _env = env
    _auth = FileAuth(env.root)
    let args = Array[String]
    let paths = recover trn Array[String] end
    var i: USize = 1
    while i < env.args.size() do
      try
        let a = env.args(i)?
        if a == "--path" then
          i = i + 1
          paths.push(env.args(i)?)
        elseif a == "--safe" then _safe = true
        elseif a == "--output" then i = i + 1; _output = env.args(i)?
        elseif a == "--triple" then i = i + 1; _triple = env.args(i)?
        else args.push(a)
        end
      end
      i = i + 1
    end
    _paths = consume paths
    try
      let rules = args(0)?
      let pkgs = args(1)?
      let path = args(2)?
      _run(rules, pkgs, path)
    else
      env.err.print("usage: rules-check RULES PACKAGES PATH")
      env.exitcode(2)
    end

  fun _read(path: String): String =>
    let file = File.open(FilePath(_auth, path))
    file.read_string(file.size())

  fun _pony_files(dir: String): Array[String] =>
    """The .pony files of a directory (not its tests), sorted."""
    let out = Array[String]
    try
      let d = Directory(FilePath(_auth, dir))?
      for n in d.entries()?.values() do
        if (n.size() > 5) and (n.substring(n.size().isize() - 5) == ".pony")
          and not n.at("_test")
        then
          out.push(Path.join(dir, n))
        end
      end
    end
    Sort[Array[String], String](out)
    out

  fun ref _run(rules: String, pkgs: String, path: String) =>
    let book = RuleBook
    let text = _read(rules)
    let r = SReader(text)
    try book.load(r.read_all()?)? else
      _env.err.print("can't load the rules: " + r.error_message + book.problem)
      _env.exitcode(2)
      return
    end
    for kv in _env.vars.values() do
      if kv.at("HOOF_TRACE=") then
        for name in kv.substring(11).split(",").values() do book.traced.set(name) end
      end
    end
    let host = RuleHost(book)
    book.host = host
    for kv in _env.vars.values() do
      if kv == "HOOF_REPORTS=1" then host.debug_reports = true; book.counting = true end
    end
    host.files = _Files(_auth, _paths, pkgs)
    host.safe = _safe
    host.output_dir = _output
    host.triple = _triple
    let info = try FileInfo(FilePath(_auth, path))? else
      _env.err.print("can't read " + path)
      _env.exitcode(2)
      return
    end
    let files = if info.directory then _pony_files(path) else [path] end
    let dir = if info.directory then path else Path.dir(path) end
    // The program's own modules, then builtin, then what is used.
    let queue = Array[(String, String)]   // (package, directory)
    let seen = Set[String]
    seen.set("builtin")
    for f in files.values() do
      try
        let source = _read(f)
        // UseTest's handler for test: uses, as the extracted test says.
        try
          let at = source.find("// ponyc test use handler: alias ")?
          let words = source.substring(at).split(" \n")
          host.test_handler = (words(6)? == "true", words(8)? == "true", words(10)? == "true")
        end
        let m = _parse(f, true)?
        try host.deferred(f) = _deferred(f)? end
        host.add_module(m, f, "main", true)
        _uses(m, pkgs, dir, queue, seen)
      else
        return
      end
    end
    queue.unshift(("builtin", Path.join(pkgs, "builtin")))
    var i: USize = 0
    while i < queue.size() do
      try
        (let pkg, let d) = queue(i)?
        for f in _pony_files(d).values() do
          try
            let m = _parse(f)?
            // The packages given as source (as magic paths) are checked too.
            var given = false
            for p in _paths.values() do if d.at(p) then given = true end end
            host.add_module(m, f, pkg, given)
            _uses(m, pkgs, d, queue, seen)
          end
        end
      end
      i = i + 1
    end
    host.check_start()
    _host = host
    _book = book
    _step()

  be _step() =>
    """A few of the check's steps a behaviour: its garbage is collected between."""
    match (_host, _book)
    | (let host: RuleHost, let book: RuleBook) =>
      var k: USize = 0
      while k < 4 do
        if not host.check_step() then
          _finish(host, book)
          return
        end
        k = k + 1
      end
      _step()
    end

  fun ref _finish(host: RuleHost, book: RuleBook) =>
    let errors = host.check_finish()
    _host = None
    for l in book.trace_log.values() do _env.err.print(l) end
    for l in host.debug_log.values() do _env.err.print(l) end
    for (file, line, message) in errors.values() do
      _env.out.print(file + ":" + line.string() + ": " + message)
    end
    if host.problem.size() > 0 then _env.err.print("host: " + host.problem) end
    if book.problem.size() > 0 then _env.err.print("rules: " + book.problem) end
    _env.exitcode(if errors.size() > 0 then 1 else 0 end)

  fun ref _parse(f: String, syntax: Bool = false): Node ? =>
    """A module, or its syntax errors printed and an error."""
    let src = Source(f, _read(f))
    let lx = Lexer(src)
    let toks = lx.tokens()
    if lx.errors.size() > 0 then
      for e in lx.errors.values() do _env.out.print(e) end
      _env.exitcode(1)
      error
    end
    let p = Parser(src, toks)
    let m = try p.module()? else
      _env.out.print(p.error_message)
      _env.exitcode(1)
      error
    end
    let later = Array[(USize, String)]
    let problems: Array[String] val = if syntax then SyntaxPass(m, p.soft, later) else [] end
    if later.size() > 0 then _deferred(f) = later end
    if problems.size() > 0 then
      for e in problems.values() do _env.out.print(e) end
      _env.exitcode(1)
      error
    end
    m

  fun _uses(m: Node box, pkgs: String, from: String,
    queue: Array[(String, String)], seen: Set[String])
  =>
    """Queue the packages a module uses: ponyc's, or relative to it."""
    for e in m.children.values() do
      if Names(e.id) == "use" then
        try
          let u = e.children(1)?
          if Names(u.id) != "string" then continue end
          let name = u.text
          if name.contains(":") then continue end
          if seen.contains(name) then continue end
          seen.set(name)
          var d = Path.join(pkgs, name)
          let local = Path.join(from, name)
          if (try FileInfo(FilePath(_auth, local))?.directory else false end) then d = local end
          for p in _paths.values() do
            let m' = Path.join(p, name)
            if (try FileInfo(FilePath(_auth, m'))?.directory else false end) then d = m'; break end
          end
          queue.push((name, d))
        end
      end
    end
