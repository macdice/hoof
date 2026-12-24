use "../syntax"
use "../sema"
use "../ir"

class Intrinsics
  """
  IR for methods whose body is `compile_intrinsic`: arithmetic and
  comparison on numbers and Bool, conversions between numbers, and the
  raw memory operations of Pointer.
  """
  let f: FnGen

  new create(f': FnGen) =>
    f = f'

  fun ref b(): Builder => f.b

  fun ref method(ptypes: Array[Type]) =>
    """A whole function whose body is intrinsic (for vtables and the like)."""
    let st = f.inst.self_ty
    let recv = Val(f.b.f.param(0), st)
    let avs = Array[Val]
    var i: USize = 0
    for p in ptypes.values() do
      avs.push(Val(f.b.f.param(i + 1), p))
      i = i + 1
    end
    let tg = Target(TargetKind.call())
    tg.param_types = ptypes
    (let _, let rt) = f.typer.signature()
    tg.result = rt
    tg.meth_args = f.inst.meth_args
    let v = call(st, f.inst.meth, tg, recv, avs)
    if f.inst.meth.kind == Tk.k_new() then
      f.b.ret(v.v)
    else
      f.b.ret(f.coerce(v, rt).v)
    end

  fun ref call(st: TNominal, m: Method, tg: Target, recv: Val,
    args: Array[Val]): Val
  =>
    let name = st.ent.name
    if st.ent.pkg.is_builtin and (name == "Pointer") then
      return _pointer(st, m, tg, recv, args)
    end
    if st.ent.pkg.is_builtin and (name == "_Hoof") then
      return _hoof(m, tg, args)
    end
    if st.ent.is_machine_word() then
      return _number(st, m, tg, recv, args)
    end
    if st.ent.pkg.is_builtin and (name == "NullablePointer") then
      return _nullable(st, m, tg, recv, args)
    end
    if st.ent.pkg.is_builtin and (name == "Platform") then
      let os = f.g.prog.os
      let yes = match m.name
        | "linux" => os == "linux"
        | "freebsd" => os == "freebsd"
        | "x86" | "lp64" | "littleendian" | "native128" => true
        else false
        end
      return Val(f.c("i1", if yes then "1" else "0" end), tg.result)
    end
    f.g.err(m.node, "unknown intrinsic " + name + "." + m.name)
    Val(f.c(f.repr(tg.result), "undef"), tg.result)

  fun ref _nullable(st: TNominal, m: Method, tg: Target, recv: Val,
    args: Array[Val]): Val
  =>
    """A NullablePointer[A] is A's pointer, or null."""
    let bb = b()
    match m.name
    | "create" => Val(_arg(args, 0), st)
    | "none" => Val(f.c("ptr", "null"), st)
    | "is_none" =>
      Val(bb.cmp("icmp", "eq", recv.v, f.c("ptr", "null")), tg.result)
    | "apply" =>
      let ok = bb.block("nonnull")
      bb.cbr(bb.cmp("icmp", "eq", recv.v, f.c("ptr", "null")), f.err_target(), ok)
      bb.bb = ok
      Val(recv.v, tg.result)
    else
      f.g.err(m.node, "unknown intrinsic NullablePointer." + m.name)
      Val(f.c(f.repr(tg.result), "undef"), tg.result)
    end

  fun ref _hoof(m: Method, tg: Target, args: Array[Val]): Val =>
    """The runtime's intrinsics: raw memory, system calls, calls."""
    let bb = b()
    let none = f.none_val()
    let addr = {ref()(f, bb, args): Operand =>
      bb.conv("inttoptr", "ptr", try args(0)?.v else f.c("i64", "0") end) }
    match m.name
    | "call3" =>
      let fp = addr()
      bb.call_ind("", fp, [_arg(args, 1); _arg(args, 2); _arg(args, 3)])
      none
    | "call2" =>
      let fp = addr()
      bb.call_ind("", fp, [_arg(args, 1); _arg(args, 2)])
      none
    | "cas64" | "xchg64" | "add64" =>
      let op = match m.name | "cas64" => "atomic_cas" | "xchg64" => "atomic_xchg"
        else "atomic_add" end
      let ops = Array[Operand]
      ops.push(addr())
      var k: USize = 1
      while k < args.size() do ops.push(_arg(args, k)); k = k + 1 end
      Val(bb.ins(op, "i64", ops), tg.result)
    | "fence" =>
      bb.ins("fence", "", Array[Operand])
      none
    | "pause" =>
      bb.ins("pause", "", Array[Operand])
      none
    | "tls_get" => Val(bb.ins("tls_get", "i64", Array[Operand]), tg.result)
    | "tls_set" =>
      bb.ins("tls_set", "", [_arg(args, 0)])
      none
    | "worker_entry" | "signal_entry" =>
      let name = f.g.rt(if m.name == "worker_entry" then "hoof_worker_main"
        else "hoof_signal_handler" end)
      Val(bb.conv("ptrtoint", "i64", bb.sym(name)), tg.result)
    | "load8" => Val(bb.load("i8", addr()), tg.result)
    | "load32" => Val(bb.load("i32", addr()), tg.result)
    | "load64" => Val(bb.load("i64", addr()), tg.result)
    | "store8" | "store32" | "store64" =>
      bb.store(_arg(args, 1), addr())
      none
    | "state" =>
      Val(bb.conv("ptrtoint", "i64", bb.sym(f.g.rt_state())), tg.result)
    else
      f.g.err(m.node, "unknown hoof intrinsic " + m.name)
      Val(f.c(f.repr(tg.result), "undef"), tg.result)
    end

  fun ref _arg(args: Array[Val], i: USize): Operand =>
    try args(i)?.v else f.c("ptr", "undef") end

  fun ref _number(st: TNominal, m: Method, tg: Target, recv: Val,
    args: Array[Val]): Val
  =>
    let name = st.ent.name
    let r = MachineWords.ir(name)
    let is_float = MachineWords.is_float(name)
    let signed = MachineWords.is_signed(name)
    let x = recv.v
    let y = _arg(args, 0)
    let bool_t = f.typer.bool_type()
    var mname = m.name
    // The unsafe variants differ in what they promise: integer division
    // and shifts leave out the checks for a zero divisor and a shift of
    // the width or more (the result is then undefined).
    let unsafe = mname.contains("_unsafe")
    if unsafe then
      try mname = mname.substring(0, mname.find("_unsafe")?) end
    end
    match mname
    | "add" => _bin(if is_float then "fadd" else "add" end, r, x, y, st)
    | "sub" => _bin(if is_float then "fsub" else "sub" end, r, x, y, st)
    | "mul" => _bin(if is_float then "fmul" else "mul" end, r, x, y, st)
    | "div" =>
      if is_float then _bin("fdiv", r, x, y, st)
      elseif unsafe then _bin(if signed then "sdiv" else "udiv" end, r, x, y, st)
      else _safe_div(if signed then "sdiv" else "udiv" end, r, x, y, st, signed)
      end
    | "rem" =>
      if is_float then _bin("frem", r, x, y, st)
      elseif unsafe then _bin(if signed then "srem" else "urem" end, r, x, y, st)
      else _safe_div(if signed then "srem" else "urem" end, r, x, y, st, signed)
      end
    | "mod" =>
      if is_float then
        // Floored modulo: ((x % y) + y) % y
        let a = _bin("frem", r, x, y, st)
        let a2 = _bin("fadd", r, a.v, y, st)
        _bin("frem", r, a2.v, y, st)
      elseif signed then
        let a = _safe_div("srem", r, x, y, st, true)
        let a2 = _bin("add", r, a.v, y, st)
        _safe_div("srem", r, a2.v, y, st, true)
      else
        _safe_div("urem", r, x, y, st, false)
      end
    | "neg" =>
      if is_float then Val(b().ins("fneg", r, [x]), st)
      else _bin("sub", r, f.c(r, "0"), x, st) end
    | "eq" => _cmp(is_float, "oeq", "eq", x, y, bool_t)
    | "ne" => _cmp(is_float, "une", "ne", x, y, bool_t)
    | "lt" => _cmp(is_float, "olt", if signed then "slt" else "ult" end, x, y, bool_t)
    | "le" => _cmp(is_float, "ole", if signed then "sle" else "ule" end, x, y, bool_t)
    | "gt" => _cmp(is_float, "ogt", if signed then "sgt" else "ugt" end, x, y, bool_t)
    | "ge" => _cmp(is_float, "oge", if signed then "sge" else "uge" end, x, y, bool_t)
    | "op_and" => _bin("and", r, x, y, st)
    | "op_or" => _bin("or", r, x, y, st)
    | "op_xor" => _bin("xor", r, x, y, st)
    | "op_not" =>
      _bin("xor", r, x, f.c(r, if r == "i1" then "1" else "-1" end), st)
    | "shl" =>
      if unsafe and not is_float then _bin("shl", r, x, y, st)
      else _shift("shl", r, x, y, st) end
    | "shr" =>
      let sop = if signed then "ashr" else "lshr" end
      if unsafe and not is_float then _bin(sop, r, x, y, st)
      else _shift(sop, r, x, y, st) end
    | "bitwidth" => Val(f.c(r, MachineWords.bits(name).string()), tg.result)
    | "_value" => Val(x, st)
    | "bits" =>
      Val(b().conv("bitcast", if r == "f32" then "i32" else "i64" end, x), tg.result)
    | "from_bits" => Val(b().conv("bitcast", r, y), st)
    | "_nan" | "_inf" =>
      // The bits of a quiet NaN, or of an infinity of either sign.
      let it = if r == "f32" then "i32" else "i64" end
      if mname == "_nan" then
        Val(b().conv("bitcast", r,
          f.c(it, if r == "f32" then "2143289344" else "9221120237041090560" end)), st)
      else
        let pos = f.c(it, if r == "f32" then "2139095040" else "9218868437227405312" end)
        let neg = f.c(it, if r == "f32" then "-8388608" else "-4503599627370496" end)
        Val(b().conv("bitcast", r, b().ins("select", it, [_arg(args, 0); neg; pos])), st)
      end
    | "create" => try args(0)? else recv end
    else
      // Conversions: u8(), f64(), usize() and so on.
      let target = _conversion_target(mname)
      if target != "" then
        match f.g.prog.builtin_type(target)
        | let tt: TNominal =>
          return convert(recv, r, MachineWords.ir(target), st, tt,
            not m.name.contains("_unsafe"))
        end
      end
      f.g.err(m.node, "unknown intrinsic " + name + "." + m.name)
      Val(f.c(f.repr(tg.result), "undef"), tg.result)
    end

  fun _conversion_target(n: String): String =>
    match n
    | "u8" => "U8" | "u16" => "U16" | "u32" => "U32" | "u64" => "U64"
    | "u128" => "U128" | "ulong" => "ULong" | "usize" => "USize"
    | "i8" => "I8" | "i16" => "I16" | "i32" => "I32" | "i64" => "I64"
    | "i128" => "I128" | "ilong" => "ILong" | "isize" => "ISize"
    | "f32" => "F32" | "f64" => "F64"
    else ""
    end

  fun ref _bin(op: String, r: String, x: Operand, y: Operand, t: Type): Val =>
    Val(b().bin(op, r, x, y), t)

  fun ref _cmp(is_float: Bool, fpred: String, ipred: String, x: Operand,
    y: Operand, t: Type): Val
  =>
    if is_float then Val(b().cmp("fcmp", fpred, x, y), t)
    else Val(b().cmp("icmp", ipred, x, y), t) end

  fun ref _safe_div(op: String, r: String, x: Operand, y: Operand, t: Type,
    signed: Bool): Val
  =>
    // Pony defines division by zero as zero, and for signed division the
    // overflowing min / -1 as wrapping.
    let bb = b()
    let z = bb.cmp("icmp", "eq", y, f.c(r, "0"))
    var bad = z
    var m1 = f.c("i1", "0")
    if signed then
      m1 = bb.cmp("icmp", "eq", y, f.c(r, "-1"))
      bad = bb.bin("or", "i1", z, m1)
    end
    let safe_y = bb.ins("select", r, [bad; f.c(r, "1"); y])
    var res = bb.bin(op, r, x, safe_y)
    if signed then
      // y == -1: the quotient is -x and the remainder 0.
      let alt = if op == "sdiv" then bb.bin("sub", r, f.c(r, "0"), x)
        else f.c(r, "0") end
      res = bb.ins("select", r, [m1; alt; res])
    end
    Val(bb.ins("select", r, [z; f.c(r, "0"); res]), t)

  fun ref _shift(op: String, r: String, x: Operand, y: Operand, t: Type): Val =>
    // Shifting by the width or more gives 0 (or the sign).
    let bb = b()
    let bits = Layout.bits(r)
    let big = bb.cmp("icmp", "uge", y, f.c(r, bits.string()))
    let amt = bb.ins("select", r, [big; f.c(r, (bits - 1).string()); y])
    let v = bb.bin(op, r, x, amt)
    if op == "ashr" then return Val(v, t) end
    Val(bb.ins("select", r, [big; f.c(r, "0"); v]), t)

  fun ref convert(v: Val, fr: String, tr: String, from_t: Type, to_t: Type,
    saturate: Bool = false): Val
  =>
    if fr == tr then return Val(v.v, to_t) end
    let from_float = Layout.is_float(fr)
    let to_float = Layout.is_float(tr)
    let signed = match Types.lit(from_t)
      | let n: TNominal => MachineWords.is_signed(n.ent.name)
      else true
      end
    let to_signed = match Types.lit(to_t)
      | let n: TNominal => MachineWords.is_signed(n.ent.name)
      else true
      end
    let op =
      if from_float and to_float then
        if fr == "f32" then "fpext" else "fptrunc" end
      elseif from_float then
        if to_signed then "fptosi" else "fptoui" end
      elseif to_float then
        if signed and (fr != "i1") then "sitofp" else "uitofp" end
      elseif Layout.bits(fr) > Layout.bits(tr) then
        "trunc"
      elseif signed and (fr != "i1") then
        "sext"
      else
        "zext"
      end
    let raw = b().conv(op, tr, v.v)
    if saturate and from_float and not to_float and (tr != "i1") then
      // As ponyc's: NaN is 0, and a value out of range the nearest end.
      let bits = Layout.bits(tr)
      let two = F64(2)
      let hi = if to_signed then two.pow((bits - 1).f64()) else two.pow(bits.f64()) end
      let lo = if to_signed then -hi else F64(0) end
      let maxv = if to_signed then "-1" else "-1" end
      let max_c: String = if to_signed then
          if bits == 128 then "170141183460469231731687303715884105727"
          else ((U128(1) << (bits - 1).u128()) - 1).string() end
        else maxv end
      let min_c: String = if to_signed then
          if bits == 128 then "-170141183460469231731687303715884105728"
          else "-" + (U128(1) << (bits - 1).u128()).string() end
        else "0" end
      let bb = b()
      let too_big = bb.cmp("fcmp", "oge", v.v, f.c(fr, FloatText.hex(hi, fr)))
      let too_small = bb.cmp("fcmp", "olt", v.v, f.c(fr, FloatText.hex(lo, fr)))
      let nan = bb.cmp("fcmp", "une", v.v, v.v)
      var r = bb.ins("select", tr, [too_big; f.c(tr, max_c); raw])
      r = bb.ins("select", tr, [too_small; f.c(tr, min_c); r])
      r = bb.ins("select", tr, [nan; f.c(tr, "0"); r])
      return Val(r, to_t)
    end
    Val(raw, to_t)

  fun ref _pointer(st: TNominal, m: Method, tg: Target, recv: Val,
    args: Array[Val]): Val
  =>
    let bb = b()
    let et = try st.args(0)? else TError end
    let er = f.repr(et)
    let esize = f.c("i64", Layout.size(er).string())
    let usize_t = f.g.prog.builtin_type("USize")
    match m.name
    | "create" => Val(f.c("ptr", "null"), st)
    | "_alloc" =>
      let bytes = bb.bin("mul", "i64", _arg(args, 0), esize)
      Val(bb.call("ptr", f.g.rt("pony_alloc"), [f.ctx(); bytes]), st)
    | "_realloc" =>
      let bytes = bb.bin("mul", "i64", _arg(args, 0), esize)
      let copy = bb.bin("mul", "i64", _arg(args, 1), esize)
      Val(bb.call("ptr", f.g.rt("pony_realloc"), [f.ctx(); recv.v; bytes; copy]),
        st)
    // (Unaligned loads and stores are ordinary ones on x86_64 and aarch64.)
    | "_apply" | "_apply_unaligned" =>
      let p = bb.ptradd(recv.v, bb.bin("mul", "i64", _arg(args, 0), esize))
      Val(bb.load(er, p), tg.result)
    | "_update" | "_update_unaligned" =>
      let p = bb.ptradd(recv.v, bb.bin("mul", "i64", _arg(args, 0), esize))
      let old = bb.load(er, p)
      let nv = try f.coerce(args(1)?, et).v else f.c(er, "undef") end
      bb.store(nv, p)
      Val(old, tg.result)
    | "_offset" =>
      Val(bb.ptradd(recv.v, bb.bin("mul", "i64", _arg(args, 0), esize)), st)
    | "_copy_to" =>
      let bytes = bb.bin("mul", "i64", _arg(args, 1), esize)
      bb.ins("memmove", "", [_arg(args, 0); recv.v; bytes])
      Val(recv.v, st)
    | "is_null" => Val(bb.cmp("icmp", "eq", recv.v, f.c("ptr", "null")),
      f.typer.bool_type())
    | "usize" => Val(bb.conv("ptrtoint", "i64", recv.v), usize_t)
    | "_unsafe" | "_convert" => Val(recv.v, tg.result)
    | "offset" =>
      Val(bb.ptradd(recv.v, bb.bin("mul", "i64", _arg(args, 0), esize)), tg.result)
    | "_element_size" => Val(esize, usize_t)
    | "_min_alloc" =>
      // The allocator's minimum block (32 bytes) in elements, at least 1.
      let sz = Layout.size(er)
      Val(f.c("i64", (if (sz == 0) or (sz >= 32) then USize(1) else 32 / sz end).string()), usize_t)
    | "_insert" =>
      // Make room for n elements at the front: move len elements up.
      let gap = bb.bin("mul", "i64", _arg(args, 0), esize)
      let bytes = bb.bin("mul", "i64", _arg(args, 1), esize)
      bb.ins("memmove", "", [bb.ptradd(recv.v, gap); recv.v; bytes])
      Val(recv.v, st)
    | "_delete" =>
      // Remove n elements from the front (returning the first), moving
      // the len that follow down.
      let first = bb.load(er, recv.v)
      let gap = bb.bin("mul", "i64", _arg(args, 0), esize)
      let bytes = bb.bin("mul", "i64", _arg(args, 1), esize)
      bb.ins("memmove", "", [recv.v; bb.ptradd(recv.v, gap); bytes])
      Val(first, tg.result)
    | "eq" => Val(bb.cmp("icmp", "eq", recv.v, _arg(args, 0)), f.typer.bool_type())
    | "lt" =>
      Val(bb.cmp("icmp", "ult", bb.conv("ptrtoint", "i64", recv.v),
        bb.conv("ptrtoint", "i64", _arg(args, 0))), f.typer.bool_type())
    | "hash" | "hash64" =>
      // Mix the address's bits (objects are 16-byte aligned).
      let x = bb.conv("ptrtoint", "i64", recv.v)
      let h = bb.bin("mul", "i64", bb.bin("xor", "i64", x,
        bb.bin("lshr", "i64", x, f.c("i64", "29"))), f.c("i64", "-7046029254386353131"))
      Val(bb.bin("xor", "i64", h, bb.bin("lshr", "i64", h, f.c("i64", "32"))),
        tg.result)
    else
      f.g.err(m.node, "unknown Pointer intrinsic " + m.name)
      Val(f.c(f.repr(tg.result), "undef"), tg.result)
    end

primitive IntText
  fun apply(s: String): U128 =>
    """The value of an integer literal's text (decimal, 0x or 0b)."""
    var v: U128 = 0
    if s.at("0x") then
      for ch in s.substring(2).values() do
        let d: U128 = if (ch >= '0') and (ch <= '9') then (ch - '0').u128()
          elseif (ch >= 'a') and (ch <= 'f') then (ch - 'a').u128() + 10
          else (ch - 'A').u128() + 10 end
        v = (v * 16) + d
      end
    elseif s.at("0b") then
      for ch in s.substring(2).values() do v = (v * 2) + (ch - '0').u128() end
    else
      for ch in s.values() do v = (v * 10) + (ch - '0').u128() end
    end
    v

primitive FloatText
  fun hex(x: F64, r: String): String =>
    """Floating-point constants are written exactly, as hex doubles."""
    let v = if r == "f32" then x.f32().f64() else x end
    let bits = v.bits()
    let digits = "0123456789ABCDEF"
    let out = recover String end
    out.append("0x")
    var i: USize = 16
    while i > 0 do
      i = i - 1
      try out.push(digits(((bits >> (i * 4).u64()) and 15).usize())?) end
    end
    consume out
