"""
hoof-lsp: a language server for Pony, on hoof's parser and checker.

It speaks the Language Server Protocol over stdin and stdout: an editor
starts it and sends it the documents it opens and changes, and asks it
about them.  It checks the package a document is in as hoof checks a
program, from the editor's unsaved text, and keeps what the checker
found (every expression's type, what each name refers to) to answer
hover and go-to-definition.

The standard library is found as hoof finds it: ponyc-stdlib/ beside
the binary's directory, or HOOF_STDLIB; PONYPATH adds others.
"""

actor Main
  new create(env: Env) =>
    env.input(_Frames(Server(env)), 65536)

class _Frames is InputNotify
  """LSP's framing: headers, a blank line, then Content-Length bytes."""
  let _server: Server
  var _buf: String ref = String

  new iso create(server: Server) =>
    _server = server

  fun ref apply(data: Array[U8] iso) =>
    _buf.append(consume data)
    while true do
      let hdr_end = try _buf.find("\r\n\r\n")? else return end
      var len: USize = 0
      for line in _buf.substring(0, hdr_end).split_by("\r\n").values() do
        if line.lower().at("content-length:") then
          let v: String ref = line.substring(15)
          v.strip()
          len = try v.usize()? else 0 end
        end
      end
      let start = hdr_end.usize() + 4
      if _buf.size() < (start + len) then return end
      let body: String val = _buf.substring(start.isize(), (start + len).isize())
      _buf = _buf.substring((start + len).isize())
      _server.message(body)
    end

  fun ref dispose() =>
    _server.closed()
