primitive Layout
  """Sizes, alignments and member offsets of IR types (natural rules)."""
  fun size(t: String): USize =>
    match t
    | "i1" | "i8" => 1
    | "i16" => 2
    | "i32" | "f32" => 4
    | "i64" | "f64" | "ptr" => 8
    | "i128" => 16
    | "" => 0
    else
      if t.at("[") then return _array_size(t) end
      (let offs, let sz) = struct_layout(members(t))
      sz
    end

  fun align(t: String): USize =>
    match t
    | "i1" | "i8" => 1
    | "i16" => 2
    | "i32" | "f32" => 4
    | "i64" | "f64" | "ptr" => 8
    | "i128" => 16
    else
      if t.at("[") then
        // "[N x T]": as its element.
        return try align(t.substring(t.find(" x ")? + 3, -1)) else 1 end
      end
      var a: USize = 1
      for m in members(t).values() do a = a.max(align(m)) end
      a
    end

  fun _array_size(t: String): USize =>
    // "[N x T]", T a scalar.
    try
      let n = t.substring(1, t.find(" ")?).usize()?
      n * size(t.substring(t.find(" x ")? + 3, -1))
    else 0 end

  fun struct_layout(ms: Array[String] box): (Array[USize], USize) =>
    """Offsets of each member, and the total (padded) size."""
    let offs = Array[USize]
    var size': USize = 0
    var al: USize = 1
    for m in ms.values() do
      let a = align(m)
      size' = round(size', a)
      offs.push(size')
      size' = size' + size(m)
      al = al.max(a)
    end
    (offs, round(size', al))

  fun round(n: USize, a: USize): USize =>
    if a <= 1 then n else ((n + a) - 1) and (not (a - 1)) end

  fun is_aggregate(t: String): Bool => t.at("{")

  fun members(t: String): Array[String] =>
    """Split `{a, b, {c, d}}` into its members."""
    let out = Array[String]
    if not t.at("{") then return out end
    var depth: USize = 0
    var cur = String
    let inner = t.substring(1, t.size().isize() - 1)
    for c in (consume inner).values() do
      if (c == ',') and (depth == 0) then
        let s: String iso = cur.clone()
        s.strip()
        out.push(consume s)
        cur = String
      else
        if c == '{' then depth = depth + 1 end
        if c == '}' then depth = depth - 1 end
        cur.push(c)
      end
    end
    let s: String iso = cur.clone()
    s.strip()
    if s.size() > 0 then out.push(consume s) end
    out

  fun bits(t: String): USize =>
    match t
    | "i1" => 1
    | "i8" => 8
    | "i16" => 16
    | "i32" | "f32" => 32
    | "i128" => 128
    else 64
    end

  fun is_float(t: String): Bool => (t == "f32") or (t == "f64")

  fun item_size(ty: String, value: String): USize =>
    """Size of a global item: bytes items are their length."""
    if ty == "bytes" then value.size() else size(ty) end

  fun item_align(ty: String): USize =>
    if ty == "bytes" then 1 else align(ty) end
