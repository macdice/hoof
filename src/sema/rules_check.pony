use "collections"
use "files"
use "../rules"
use "../sexp"
use "../syntax"

class _ProgramFiles is HostFiles
  """What the rules' host asks of the file system, for a loaded program."""
  let _auth: FileAuth
  let _loader: Loader

  new create(auth: FileAuth, loader: Loader) =>
    _auth = auth
    _loader = loader

  fun _is_dir(d: String): Bool =>
    try FileInfo(FilePath(_auth, d))?.directory else false end

  fun ref package_dir(name: String, from: String): (String | None) =>
    _loader.find_package(name, Path.dir(from))

  fun ref has_files(dir: String, ext: String): Bool => files_with(dir, ext).size() > 0

  fun ref dir_of(file: String): String => Path.dir(Path.abs(file))

  fun ref files_with(dir: String, ext: String): Array[String] val =>
    let names = Array[String]
    try
      for n in Directory(FilePath(_auth, dir))?.entries()?.values() do
        if (n.size() > ext.size()) and (n.substring(n.size().isize() - ext.size().isize()) == ext)
          and (try FileInfo(FilePath(_auth, Path.join(dir, n)))?.file else false end)
        then
          names.push(n)
        end
      end
    end
    Sort[Array[String], String](names)
    let out = recover trn Array[String] end
    for n in names.values() do out.push(Path.join(dir, n)) end
    consume out

  fun ref read(path: String): String =>
    let f = File.open(FilePath(_auth, path))
    f.read_string(f.size())

  fun ref is_dir(path: String): Bool => _is_dir(path)

primitive RulesCheck
  """
  The program checked as ponyc 0.78.2 checks it: by Shanks's rules
  (spec/pony-0.78.2/pony-0.78.2.rules), run by hoof's interpreter of them with
  hoof's host (src/rules).  The program's own package is checked, with
  the others' definitions in scope.  The modules are parsed again, as
  hoof's loader adds to its trees.  Returns false, with the errors in
  prog.errors, if it finds any; a problem with the rules themselves is
  reported too.
  """
  fun apply(prog: Program, auth: FileAuth, rules_text: String,
    target: Array[String] val, given: Array[String] val = [],
    options: Map[String, String] box = Map[String, String]): Bool
  =>
    """All at once: start, every step, finish."""
    match start(prog, auth, rules_text, target, given, options)
    | let run: RulesRun =>
      while run.step() do None end
      run.finish()
    else false
    end

  fun start(prog: Program, auth: FileAuth, rules_text: String,
    target: Array[String] val, given: Array[String] val = [],
    options: Map[String, String] box = Map[String, String]): (RulesRun | None)
  =>
    """
    The check begun, to be run a step at a time (a step a behaviour, so
    that its garbage is collected as it goes), or None, the rules not
    loaded (said in prog.errors).  given: directories (--path) whose packages are checked too, as the
    program's own; options: ponyc's safe, output and triple, for its C
    shim pass.
    """
    let book = RuleBook
    let r = SReader(rules_text)
    try book.load(r.read_all()?)? else
      prog.errors.push("hoof: can't load the checker's rules: " + r.error_message + book.problem)
      return None
    end
    let host = RuleHost(book)
    book.host = host
    host.files = _ProgramFiles(auth, prog.loader)
    host.target = target
    for (f, es) in prog.loader.deferred.pairs() do host.deferred(f) = es end
    host.safe = options.contains("safe")
    host.output_dir = try options("output")? else "" end
    host.triple = try options("triple")? else "" end
    // The program's own package first, then builtin, then the rest.
    let order = Array[Package]
    match prog.main | let p: Package => order.push(p) end
    match prog.builtin | let b: Package => order.push(b) end
    for p in prog.packages.values() do
      var seen = false
      for q in order.values() do if q is p then seen = true end end
      if not seen then order.push(p) end
    end
    let main = try order(0)? else return None end
    let key_of = {(p: Package box): String =>
      if p is main then "$main" elseif p.is_builtin then "builtin" else p.path end }
    for p in order.values() do
      let key = key_of(p)
      var mine = p is main
      for d in given.values() do
        if (d.size() > 0) and p.path.at(Path.clean(Path.abs(d))) then mine = true end
      end
      for m in p.modules.values() do
        let src = m.node.source
        if src.path.contains("/hoof_") and p.is_builtin then continue end
        // UseTest's handler for test: uses, as an extracted test says.
        if p is main then
          try
            let at = src.text.find("// ponyc test use handler: alias ")?
            let w = src.text.substring(at).split(" \n")
            host.test_handler = (w(6)? == "true", w(8)? == "true", w(10)? == "true")
          end
        end
        let toks = Lexer(src).tokens()
        let parser = Parser(src, toks)
        try host.add_module(parser.module()?, src.path, key, mine) end
        // The packages the file opens and its aliases, by their keys.
        let opens = recover trn Array[String] end
        for o in m.opened.values() do opens.push(key_of(o)) end
        host.file_opens(src.path) = consume opens
        let aliases = Map[String, String]
        for (a, ap) in m.aliases.pairs() do aliases(a) = key_of(ap) end
        host.file_uses(src.path) = aliases
      end
    end
    host.check_start()
    RulesRun(prog, host)

class RulesRun
  """A check by the rules, a step at a time."""
  let _prog: Program
  let _host: RuleHost

  new create(prog: Program, host: RuleHost) =>
    _prog = prog
    _host = host

  fun ref step(): Bool => _host.check_step()

  fun ref finish(): Bool =>
    """The errors into the program's; whether there were none."""
    let errors = _host.check_finish()
    for (file, line, message) in errors.values() do
      _prog.errors.push(file + ":" + line.string() + ": " + message)
    end
    if _host.problem.size() > 0 then _prog.errors.push("hoof: checker host: " + _host.problem) end
    errors.size() == 0
