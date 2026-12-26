use "files"
use "json"
use "../src/syntax"

primitive Symbols
  """
  A document's outline: its types, and their fields and methods, from
  the parser alone (so it works while the file doesn't check).
  """
  fun apply(auth: FileAuth, path: String, text: String): JSONValue =>
    let m = match Loader(auth).parse_text(path, text)
      | let n: Node => n
      else return None
      end
    var out = JSONArray
    for d in m.children.values() do
      let kind = _kind(d.id)
      if kind == 0 then continue end
      let name = try d(0)? else continue end
      var members = JSONArray
      for c in d.children.values() do
        if c.id != Tk.members() then continue end
        for mem in c.children.values() do
          (let k, let idx) =
            if (mem.id == Tk.fvar()) or (mem.id == Tk.flet()) or (mem.id == Tk.fembed())
            then (I64(8), USize(0))
            elseif mem.id == Tk.k_new() then (I64(9), USize(1))
            elseif (mem.id == Tk.k_fun()) or (mem.id == Tk.k_be()) then (I64(6), USize(1))
            else (I64(0), USize(0))
            end
          if k == 0 then continue end
          try members = members.push(_symbol(mem(idx)?, k, mem, JSONArray)) end
        end
      end
      out = out.push(_symbol(name, kind, d, members))
    end
    out

  fun _symbol(name: Node, kind: I64, whole: Node, children: JSONArray): JSONObject =>
    let sel = Pos.range(name.line, name.col, name.text.size().max(1))
    JSONObject
      .update("name", name.text)
      .update("kind", kind)
      .update("range", Pos.range(whole.line, whole.col, 1))
      .update("selectionRange", sel)
      .update("children", children)

  fun _kind(id: U16): I64 =>
    """LSP's SymbolKind: Class 5, Interface 11, Struct 23, TypeParameter 26."""
    if (id == Tk.k_class()) or (id == Tk.k_actor()) then 5
    elseif (id == Tk.k_primitive()) or (id == Tk.k_struct()) then 23
    elseif (id == Tk.k_trait()) or (id == Tk.k_interface()) then 11
    elseif id == Tk.k_type() then 26
    else 0
    end
