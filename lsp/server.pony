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
  let _analyses: Map[String, Analysis] = Map[String, Analysis]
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
        .update("documentSymbolProvider", true))
      .update("serverInfo", JSONObject.update("name", "hoof-lsp"))

  // ---- Checking ----

  fun ref _changed(path: String, text: String) =>
    _docs(path) = text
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
    _analyses(dir) = a
    let ms = (Time.nanos() - t0) / 1_000_000
    _env.err.print("hoof-lsp: checked " + dir + " in " + ms.string() + " ms, "
      + a.diags.size().string() + " problems")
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
