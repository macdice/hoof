use "files"
use "collections"

class Loader
  """
  Finds, reads and parses packages.  A package is a directory; its
  modules are the `.pony` files in it.  Package paths are looked up
  relative to the using package, then on the search path (the
  directories given with `--path`, then PONYPATH).
  """
  let _auth: FileAuth
  let search: Array[String] = Array[String]
  let errors: Array[String] = Array[String]
  // The syntax pass's errors that don't stop checking, by file.
  let deferred: Map[String, Array[(USize, String)]] = Map[String, Array[(USize, String)]]
  let packages: Array[Node] = Array[Node]
  let _by_path: Map[String, Node] = Map[String, Node]
  // Files to add to the builtin package (hoof's runtime, when the builtin
  // package is another's, such as ponyc's).
  let builtin_extra: Array[String] = Array[String]
  // Text to read in place of a file's (an editor's unsaved buffers), by
  // the file's cleaned path.
  let overlay: Map[String, String] = Map[String, String]

  new create(auth: FileAuth) =>
    _auth = auth

  fun ref parse_file(path: String, syntax: Bool = false): (Node | None) =>
    try return parse_text(path, overlay(Path.clean(path))?, syntax) end
    let fp = FilePath(_auth, path)
    let text = match OpenFile(fp)
      | let f: File =>
        let t = f.read_string(f.size())
        f.dispose()
        consume t
      else
        errors.push(path + ": cannot read file")
        return None
      end
    parse_text(path, consume text, syntax)

  fun ref parse_text(path: String, text: String, syntax: Bool = false): (Node | None) =>
    """
    A module; with syntax, ponyc's syntax pass on it too (the program's
    own code: the packages it uses are taken as they are, for the ponyc
    they were written for).
    """
    let src = Source(path, text)
    let lx = Lexer(src)
    let toks = lx.tokens()
    if lx.errors.size() > 0 then
      errors.append(lx.errors)
      return None
    end
    let p = Parser(src, toks)
    try
      let m = p.module()?
      if syntax then
        let later = Array[(USize, String)]
        let problems = SyntaxPass(m, p.soft, later)
        if later.size() > 0 then deferred(path) = later end
        if problems.size() > 0 then
          errors.append(consume problems)
          return None
        end
      end
      m
    else
      errors.push(p.error_message)
      None
    end

  fun ref find_package(name: String, from: String): (String | None) =>
    """Resolve a package name used from directory `from`."""
    let candidates = Array[String]
    candidates.push(Path.join(from, name))
    for d in search.values() do candidates.push(Path.join(d, name)) end
    for c in candidates.values() do
      let fp = FilePath(_auth, c)
      try
        let info = FileInfo(fp)?
        if info.directory then return Path.clean(c) end
      end
    end
    None

  fun ref load_package(dir: String, name: String): (Node | None) =>
    """Parse every module of the package in `dir` (once)."""
    let key = Path.clean(dir)
    try return _by_path(key)? end
    let pkg = Node(Tk.package(), Source(key, ""), 0, 0, name)
    _by_path(key) = pkg
    packages.push(pkg)
    let files = Array[String]
    try
      let d = Directory(FilePath(_auth, key))?
      for e in d.entries()?.values() do
        // (A directory named like a source file isn't one.)
        if (e.size() > 5) and (e.substring(-5) == ".pony")
          and (try FileInfo(FilePath(_auth, Path.join(key, e)))?.file else false end)
        then
          files.push(e)
        end
      end
    else
      errors.push(key + ": cannot read package directory")
      return None
    end
    Sort[Array[String], String](files)
    for f in files.values() do
      match parse_file(Path.join(key, f), name == "main")
      | let m: Node => pkg.add(m)
      end
    end
    if name == "builtin" then
      for f in builtin_extra.values() do
        match parse_file(f)
        | let m: Node => pkg.add(m)
        end
      end
    end
    pkg

