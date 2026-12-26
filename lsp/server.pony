use "collections"
use "files"
use "json"
use "time"

actor Server
  """
  The documents the editor has open (by path, with their text), the
  last analysis of each package, and the requests.  A change schedules a
  check of its package; changes that come faster than checks are folded
  into one, the latest.
  """
  let _env: Env
  let _auth: FileAuth
  let _stdlib: String
  let _search: Array[String] val
  let _docs: Map[String, String] = Map[String, String]
  // Each package's last analysis that parsed: the questions are asked
  // of it while the text being typed doesn't.
  let _analyses: Map[String, Analysis] = Map[String, Analysis]
  // Each package's program with all its packages typed, but the standard
  // library's, made when uses of a name are asked for, until a change.
  let _wide: Map[String, Analysis] = Map[String, Analysis]
  let _shown: Map[String, Set[String]] = Map[String, Set[String]]
  let _dirty: Set[String] = Set[String]
  var _gen: USize = 0
  var _shutdown: Bool = false

  new create(env: Env) =>
    _env = env
    _auth = FileAuth(env.root)
    _stdlib = Stdlib.find(env, _auth)
    _search = Stdlib.search(env, _stdlib)

  be message(body: String) =>
    match JSONParser.parse(body)
    | let o: JSONObject => _handle(o)
    end

  be closed() =>
    None

  fun ref _handle(o: JSONObject) =>
    let meth = try o("method")? as String else "" end
    let params = try o("params")? as JSONObject else JSONObject end
    match meth
    | "initialize" => _reply(o, _capabilities())
    | "initialized" => None
    | "shutdown" => _shutdown = true; _reply(o, None)
    | "exit" =>
      _env.exitcode(if _shutdown then 0 else 1 end)
      _env.input.dispose()
    | "textDocument/didOpen" =>
      try
        let td = params("textDocument")? as JSONObject
        _changed(Uri.path(td("uri")? as String), td("text")? as String)
      end
    | "textDocument/didChange" =>
      try
        let td = params("textDocument")? as JSONObject
        let changes = params("contentChanges")? as JSONArray
        let last = changes(changes.size() - 1)? as JSONObject
        _changed(Uri.path(td("uri")? as String), last("text")? as String)
      end
    | "textDocument/didSave" =>
      try
        let td = params("textDocument")? as JSONObject
        _dirty.set(Path.dir(Uri.path(td("uri")? as String)))
        _schedule()
      end
    | "textDocument/didClose" =>
      try
        let path = Uri.path((params("textDocument")? as JSONObject)("uri")? as String)
        try _docs.remove(path)? end
      end
    | "textDocument/hover" => _reply(o, _hover(params))
    | "textDocument/definition" => _reply(o, _definition(params))
    | "textDocument/documentSymbol" => _reply(o, _symbols(params))
    | "textDocument/completion" => _reply(o, _complete(params))
    | "textDocument/signatureHelp" => _reply(o, _signature(params))
    | "textDocument/references" => _reply(o, _references(params))
    | "textDocument/documentHighlight" => _reply(o, _highlight(params))
    | "textDocument/rename" => _rename(o, params)
    else
      if o.contains("id") and not meth.at("$/") then
        _error(o, -32601, "hoof-lsp doesn't handle " + meth)
      end
    end

  fun _capabilities(): JSONObject =>
    JSONObject
      .update("capabilities", JSONObject
        .update("textDocumentSync", JSONObject
          .update("openClose", true)
          .update("change", I64(1))
          .update("save", JSONObject.update("includeText", false)))
        .update("hoverProvider", true)
        .update("definitionProvider", true)
        .update("documentSymbolProvider", true)
        .update("referencesProvider", true)
        .update("documentHighlightProvider", true)
        .update("renameProvider", true)
        .update("signatureHelpProvider", JSONObject
          .update("triggerCharacters", JSONArray.push("(").push(",")))
        .update("completionProvider", JSONObject
          .update("triggerCharacters", JSONArray.push("."))))
      .update("serverInfo", JSONObject.update("name", "hoof-lsp"))

  // ---- Checking ----

  fun ref _changed(path: String, text: String) =>
    _docs(path) = text
    _wide.clear()
    _dirty.set(Path.dir(path))
    _schedule()

  fun ref _schedule() =>
    _gen = _gen + 1
    _check(_gen)

  be _check(gen: USize) =>
    """Only the latest of a run of changes is checked."""
    if gen != _gen then return end
    let dirs = Array[String]
    for d in _dirty.values() do dirs.push(d) end
    _dirty.clear()
    for dir in dirs.values() do _check_dir(dir) end

  fun ref _check_dir(dir: String) =>
    let t0 = Time.nanos()
    let a = Analysis(_auth, _stdlib, _search, dir, _docs)
    if a.loaded or not _analyses.contains(dir) then _analyses(dir) = a end
    let ms = (Time.nanos() - t0) / 1_000_000
    _env.err.print("hoof-lsp: checked " + dir + " in " + ms.string() + " ms, "
      + a.diags.size().string() + " problems, " + a.typers.size().string() + " methods")
    // The standard library (opened by going to a definition) is read,
    // not judged: hoof doesn't check it.
    if (dir + "/").at(Path.clean(_stdlib) + "/") then return end
    // Diagnostics for every file with any now, and none for those that
    // had some before.
    let by_file = Map[String, Array[Diag]]
    for d in a.diags.values() do
      by_file.insert_if_absent(d.path, Array[Diag]).push(d)
    end
    let before = try _shown(dir)? else Set[String] end
    let now = Set[String]
    for (path, ds) in by_file.pairs() do
      now.set(path)
      var arr = JSONArray
      for d in ds.values() do arr = arr.push(_diag(d)) end
      _publish(path, arr)
    end
    // Open files with none now are told so too, which clears any the
    // editor still shows.
    for path in _docs.keys() do
      if (Path.dir(path) == dir) and not now.contains(path) then before.set(path) end
    end
    for path in before.values() do
      if not now.contains(path) then _publish(path, JSONArray) end
    end
    _shown(dir) = now

  fun _diag(d: Diag): JSONObject =>
    let text = try _docs(d.path)? else Files.read(_auth, d.path) end
    let r = Pos.token(text, d.line, d.col)
    JSONObject
      .update("range", Pos.range(r._1, r._2, r._3))
      .update("severity", I64(1))
      .update("source", "hoof")
      .update("message", d.message)

  fun _publish(path: String, diags: JSONArray) =>
    _notify("textDocument/publishDiagnostics", JSONObject
      .update("uri", Uri.from(path))
      .update("diagnostics", diags))

  // ---- Questions ----

  fun ref _where(params: JSONObject): (Analysis, String, USize, USize) ? =>
    let path = Uri.path((params("textDocument")? as JSONObject)("uri")? as String)
    let pos = params("position")? as JSONObject
    let line = (pos("line")? as I64).usize() + 1
    let col = (pos("character")? as I64).usize() + 1
    (_analyses(Path.dir(path))?, path, line, col)

  fun ref _hover(params: JSONObject): JSONValue =>
    try
      (let a, let path, let line, let col) = _where(params)?
      match Query(a).hover(path, line, col)
      | let md: String =>
        JSONObject.update("contents", JSONObject
          .update("kind", "markdown").update("value", md))
      else None
      end
    else None
    end

  fun ref _definition(params: JSONObject): JSONValue =>
    try
      (let a, let path, let line, let col) = _where(params)?
      match Query(a).definition(path, line, col)
      | (let p: String, let l: USize, let c: USize, let n: USize) =>
        JSONObject.update("uri", Uri.from(p)).update("range", Pos.range(l, c, n))
      else None
      end
    else None
    end

  fun ref _complete(params: JSONObject): JSONValue =>
    try
      (let a, let path, let line, let col) = _where(params)?
      let text = try _docs(path)? else Files.read(_auth, path) end
      JSONObject.update("isIncomplete", false)
        .update("items", Complete(a, path, line)?.items(text, line, col))
    else None
    end

  fun ref _wide_where(params: JSONObject): (Analysis, String, USize, USize) ? =>
    (_, let path, let line, let col) = _where(params)?
    let dir = Path.dir(path)
    let a = try _wide(dir)? else
        let t0 = Time.nanos()
        let w = Analysis(_auth, _stdlib, _search, dir, _docs, true)
        _env.err.print("hoof-lsp: typed " + dir + " and the packages it uses in "
          + ((Time.nanos() - t0) / 1_000_000).string() + " ms, " + w.typers.size().string() + " methods")
        _wide(dir) = w
        w
      end
    if not a.loaded then error end
    (a, path, line, col)

  fun ref _signature(params: JSONObject): JSONValue =>
    try
      (let a, let path, let line, let col) = _where(params)?
      let text = try _docs(path)? else Files.read(_auth, path) end
      Complete(a, path, line)?.signature(text, line, col)
    else None
    end

  fun ref _references(params: JSONObject): JSONValue =>
    try
      (let a, let path, let line, let col) = _wide_where(params)?
      let decl = try ((params("context")? as JSONObject)("includeDeclaration")? as Bool) else true end
      var out = JSONArray
      for (p, l, c, n) in Query(a).references(path, line, col, decl).values() do
        out = out.push(JSONObject.update("uri", Uri.from(p)).update("range", Pos.range(l, c, n)))
      end
      out
    else None
    end

  fun ref _highlight(params: JSONObject): JSONValue =>
    try
      (let a, let path, let line, let col) = _where(params)?
      var out = JSONArray
      for (p, l, c, n) in Query(a).references(path, line, col).values() do
        if p == path then out = out.push(JSONObject.update("range", Pos.range(l, c, n))) end
      end
      out
    else None
    end

  fun ref _rename(req: JSONObject, params: JSONObject) =>
    """
    Every use of the name, in the editor's files and on disk, and its
    declaration; none in the standard library, which isn't ours to change.
    """
    try
      (let a, let path, let line, let col) = _wide_where(params)?
      let name = params("newName")? as String
      let refs = Query(a).references(path, line, col)
      if refs.size() == 0 then
        return _error(req, -32602, "nothing to rename here")
      end
      if not Rename.valid(name, refs, _docs, _auth) then
        return _error(req, -32602, "'" + name + "' can't be that name")
      end
      let root: String val = Path.clean(_stdlib) + "/"
      var changes = JSONObject
      for (p, l, c, n) in refs.values() do
        let dir: String val = p + "/"
        if dir.at(root) then
          return _error(req, -32602, "the standard library defines that")
        end
        let uri = Uri.from(p)
        let edits = try changes(uri)? as JSONArray else JSONArray end
        changes = changes.update(uri, edits.push(JSONObject
          .update("range", Pos.range(l, c, n)).update("newText", name)))
      end
      _reply(req, JSONObject.update("changes", changes))
    else
      _reply(req, None)
    end

  fun ref _symbols(params: JSONObject): JSONValue =>
    try
      let path = Uri.path((params("textDocument")? as JSONObject)("uri")? as String)
      let text = try _docs(path)? else Files.read(_auth, path) end
      Symbols(_auth, path, text)
    else None
    end

  // ---- Sending ----

  fun _reply(req: JSONObject, result: JSONValue) =>
    try
      _send(JSONObject.update("jsonrpc", "2.0").update("id", req("id")?)
        .update("result", result))
    end

  fun _error(req: JSONObject, code: I64, msg: String) =>
    try
      _send(JSONObject.update("jsonrpc", "2.0").update("id", req("id")?)
        .update("error", JSONObject.update("code", code).update("message", msg)))
    end

  fun _notify(meth: String, params: JSONObject) =>
    _send(JSONObject.update("jsonrpc", "2.0").update("method", meth)
      .update("params", params))

  fun _send(o: JSONObject) =>
    let body: String val = JSONPrinter.print(o)
    _env.out.write("Content-Length: " + body.size().string() + "\r\n\r\n" + body)
    _env.out.flush()   // (ponyc's runtime holds back what follows a newline)
