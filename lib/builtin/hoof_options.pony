"""
hoof's runtime: the runtime's options, as libponyrt's sched/start.c and
options/options.c take them: defaults, then Main.runtime_override_defaults
(given the options, as RuntimeOptions), then --pony options on the
command line, which are taken out of argv.  A bad option or value is
reported on stdout, as libponyrt does, and the program exits with 255.

The options (libponyrt's options_t, which RuntimeOptions lays out the
same; 112 bytes, at the address at byte 416 of the runtime's state):
     0  threads (u32)            4  min threads (u32)       8  noscale
    12  suspend threshold (u32) 16  cd interval (u32)      24  gc initial
    32  gc factor (f64)         40  noyield  41 noblock  42 pin  43 pinasio
    44  pinpat                  48  stats interval (u32)   52  version
    53  ponyhelp                56  memory profile (u32)
    64  tracing format          72  tracing output         80  categories
    88  tracing mode            96  flight recorder buffer
   104  handle term/int        105  pin tracing thread
"""

use @strtod[F64](s: USize, endp: USize)
use @Main_runtime_override_defaults_oo[None](opt: USize)

primitive _Options
  fun block(): USize => _Hoof.load64(_Hoof.state() + 416)

  fun init(argc: I32, argv: USize): I32 =>
    """pony_init's options: returns the new argc."""
    let o = _Rt.alloc(112)
    _Hoof.store64(_Hoof.state() + 416, o)
    _Hoof.store32(o + 16, 100)                 // cd interval
    _Hoof.store64(o + 24, 14)                  // gc initial
    _Hoof.store64(o + 32, F64(2.0).bits().usize())
    _Hoof.store32(o + 48, U32.max_value())     // stats interval
    _Hoof.store64(o + 96, 16384)               // flight recorder buffer
    @Main_runtime_override_defaults_oo(o)
    let conflict = (_Hoof.load8(o + 8) != 0) and (_Hoof.load32(o + 4) != 0)
    let n = parse(argc.usize(), argv, o)
    if _Hoof.load8(o + 53) != 0 then
      out("Pony runtime options: see --ponyhelp in ponyc's documentation.\n")
      quit(0)
    end
    if _Hoof.load8(o + 52) != 0 then
      out("0.78.2-hoof\n")
      quit(0)
    end
    if conflict then bad("ponyminthreads & ponynoscale are mutually exclusive") end
    if _Hoof.load64(o + 24) >= 64 then bad("ponygcinitial is too large") end
    let frb = _Hoof.load64(o + 96)
    if frb == 0 then bad("ponytracingflightrecorderbuffer can't be less than 1") end
    if frb > max_flight() then bad("ponytracingflightrecorderbuffer is too large") end
    if _Hoof.load32(o + 12) > 1000 then
      bad("ponysuspendthreshold can't be more than 1000")
    end
    let cd = _Hoof.load32(o + 16)
    if cd < 10 then bad("ponycdinterval can't be less than 10") end
    if cd > 1000 then bad("ponycdinterval can't be more than 1000") end
    let f = F64.from_bits(_Hoof.load64(o + 32).u64())
    if (f != f) or (f > F64.max_value()) or (f < 1.0) then
      bad("ponygcfactor must be a finite number of at least 1.0")
    end
    if _Hoof.load32(o + 48) == 0 then
      bad("ponyprintstatsinterval can't be less than 1 second")
    end
    let mp = _Hoof.load32(o + 56)
    if (mp != 0) and (mp > 10) then bad("ponymemoryprofile must be between 1 and 10") end
    // The thread counts, final here.
    var t = _Hoof.load32(o)
    let ncpu = _Sched.cpus().u32()
    if t == 0 then
      t = _Sched.default_threads().u32()
    elseif t > ncpu then
      out("Can't have --ponymaxthreads > physical cores, the number of threads you'd be running with (")
      out(t.string())
      out(" > ")
      out(ncpu.string())
      bad(")")
    end
    if _Hoof.load8(o + 8) != 0 then _Hoof.store32(o + 4, t) end
    let mt = _Hoof.load32(o + 4)
    if mt > t then
      out("Can't have --ponyminthreads > --ponymaxthreads (")
      out(mt.string())
      out(" > ")
      out(t.string())
      bad(")")
    end
    _Hoof.store32(o, t)
    n.i32()

  fun max_flight(): USize => ((USize.max_value() >> 1) / 8) + 1

  fun threads(): USize =>
    """--ponymaxthreads (or its override), else 0."""
    let o = block()
    if o == 0 then 0 else _Hoof.load32(o).usize() end

  fun min_threads(): U32 =>
    let o = block()
    if o == 0 then 0 else _Hoof.load32(o + 4) end

  fun out(s: String) => _Os.write(1, s.cpointer().usize(), s.size())

  fun outc(p: USize) => _Os.write(1, p, _Rt.strlen(p))

  fun quit(code: I32) => _Os.exit(code)

  fun bad(msg: String) =>
    out(msg)
    out("\n")
    quit(255)

  fun err_out(name: String, msg: String) =>
    out("--")
    out(name)
    out(" ")
    bad(msg)

  // ---- The command line (options.c) ----

  fun parse(argc': USize, argv: USize, o: USize): USize =>
    """
    Take the --pony options out of argv (they may be --name=value or
    --name value), and return the new argc.
    """
    var argc = argc'
    var minthreads_set = false
    var i: USize = 1
    while i < argc do
      let a = _Hoof.load64(argv + (i * 8))
      // An option: "-" and more.  Only long ones name the runtime's.
      if (_Hoof.load8(a) != '-') or (_Hoof.load8(a + 1) == 0) then
        i = i + 1
        continue
      end
      let long = _Hoof.load8(a + 1) == '-'
      let start = a + (if long then 2 else 1 end)
      var stop = start
      while (_Hoof.load8(stop) != 0) and (_Hoof.load8(stop) != '=') do stop = stop + 1 end
      let id = if long then lookup(start, stop - start) else USize(0) end
      if id == 0 then
        if _starts(start, "pony") then
          outc(_Hoof.load64(argv))
          out(": Unrecognised pony runtime option: '")
          outc(a)
          out("'!\nRun '")
          outc(_Hoof.load64(argv))
          out(" --ponyhelp' for available pony runtime options.\n")
          out("If you're trying to use this as an application argument, you'll need to rename it to not include the '--pony' prefix.\n")
          quit(255)
        end
        i = i + 1
        continue
      end
      // Its value, if it takes one.
      var value = USize(0)
      var remove: USize = 1
      if takes_value(id) then
        if _Hoof.load8(stop) == '=' then
          value = stop + 1
        elseif (i + 1) < argc then
          let next = _Hoof.load64(argv + ((i + 1) * 8))
          if not ((_Hoof.load8(next) == '-') and (_Hoof.load8(next + 1) != 0)) then
            value = next
            remove = 2
          end
        end
        if value == 0 then
          outc(_Hoof.load64(argv))
          out(": '")
          outc(a)
          out("' option requires an argument!\n")
          quit(255)
        end
      end
      apply(id, value, o)
      if id == 2 then minthreads_set = true end
      // Take it out of argv.
      var k = i
      while (k + remove) < argc do
        _Hoof.store64(argv + (k * 8), _Hoof.load64(argv + ((k + remove) * 8)))
        k = k + 1
      end
      argc = argc - remove
      _Hoof.store64(argv + (argc * 8), 0)
    end
    if (_Hoof.load8(o + 8) != 0) and minthreads_set then
      bad("--ponyminthreads & --ponynoscale are mutually exclusive")
    end
    argc

  fun _starts(p: USize, s: String): Bool =>
    var i: USize = 0
    while i < s.size() do
      if _Hoof.load8(p + i) != (try s(i)? else 0 end) then return false end
      i = i + 1
    end
    true

  fun _is(p: USize, n: USize, s: String): Bool =>
    (n == s.size()) and _starts(p, s)

  fun names(): Array[String] val =>
    [ "ponymaxthreads"; "ponyminthreads"; "ponynoscale"; "ponysuspendthreshold"
      "ponycdinterval"; "ponygcinitial"; "ponygcfactor"; "ponynoyield"
      "ponynoblock"; "ponypin"; "ponypinasio"; "ponypinpinnedactorthread"
      "ponyprintstatsinterval"; "ponymemoryprofile"; "ponyversion"; "ponyhelp"
      "ponytracingformat"; "ponytracingoutput"; "ponytracingcategories"
      "ponytracingmode"; "ponytracingflightrecorderbuffer"
      "ponytracingflightrecorderhandletermint"; "ponypintracingthread" ]

  fun lookup(p: USize, n: USize): USize =>
    """An option's number (1 on), or 0."""
    var i: USize = 0
    for name in names().values() do
      i = i + 1
      if _is(p, n, name) then return i end
    end
    0

  fun name(id: USize): String => try names()(id - 1)? else "" end

  fun takes_value(id: USize): Bool =>
    match id
    | 1 | 2 | 4 | 5 | 6 | 7 | 13 | 14 | 17 | 18 | 19 | 20 | 21 => true
    else false
    end

  fun apply(id: USize, v: USize, o: USize) =>
    """parse_opts: one option's value, checked."""
    let n = name(id)
    match id
    | 1 => _Hoof.store32(o, uint(n, v, 1, "can't be less than 1"))
    | 2 => _Hoof.store32(o + 4, uint(n, v, 0, "can't be less than 0"))
    | 3 => _Hoof.store8(o + 8, 1)
    | 4 =>
      let x = uint(n, v, 1, "can't be less than 1")
      if x > 1000 then err_out(n, "can't be more than 1000") end
      _Hoof.store32(o + 12, x)
    | 5 =>
      let x = uint(n, v, 10, "can't be less than 10")
      if x > 1000 then err_out(n, "can't be more than 1000") end
      _Hoof.store32(o + 16, x)
    | 6 =>
      let x = whole(n, v, 0, USize.max_value().u64(), "can't be less than 0")
      if x >= 64 then err_out(n, "can't be 64 or greater") end
      _Hoof.store64(o + 24, x.usize())
    | 7 =>
      let endp = _Rt.alloc(8)
      let x = @strtod(v, endp)
      var rest = _Hoof.load64(endp)
      while _space(_Hoof.load8(rest)) do rest = rest + 1 end
      if (_Hoof.load64(endp) == v) or (_Hoof.load8(rest) != 0) or (x != x)
        or (x > F64.max_value()) or (x < -F64.max_value()) or (x < 1.0)
      then
        err_out(n, "must be a finite number of at least 1.0")
      end
      _Hoof.store64(o + 32, x.bits().usize())
    | 8 => _Hoof.store8(o + 40, 1)
    | 9 => _Hoof.store8(o + 41, 1)
    | 10 => _Hoof.store8(o + 42, 1)
    | 11 => _Hoof.store8(o + 43, 1)
    | 12 => _Hoof.store8(o + 44, 1)
    | 13 => _Hoof.store32(o + 48, uint(n, v, 1, "can't be less than 1 second"))
    | 14 =>
      let x = uint(n, v, 1, "must be between 1 and 10")
      if x > 10 then err_out(n, "must be between 1 and 10") end
      _Hoof.store32(o + 56, x)
    | 15 => _Hoof.store8(o + 52, 1)
    | 16 => _Hoof.store8(o + 53, 1)
    | 17 => _Hoof.store64(o + 64, v)
    | 18 => _Hoof.store64(o + 72, v)
    | 19 => _Hoof.store64(o + 80, v)
    | 20 => _Hoof.store64(o + 88, v)
    | 21 =>
      _Hoof.store64(o + 96,
        whole(n, v, 1, max_flight().u64(), "can't be less than 1").usize())
    | 22 => _Hoof.store8(o + 104, 1)
    | 23 => _Hoof.store8(o + 105, 1)
    end

  fun _space(c: U8): Bool =>
    (c == ' ') or (c == '\t') or (c == '\n') or (c == '\r') or (c == 11) or (c == 12)

  fun uint(n: String, v: USize, min: U32, below: String): U32 =>
    whole(n, v, min.u64(), U32.max_value().u64(), below).u32()

  fun whole(n: String, v: USize, min: U64, max: U64, below: String): U64 =>
    """
    parse_whole: a whole decimal number, with spaces around it allowed.
    Not one: "must be a whole number"; over max: "is too large"; under
    min (any negative but -0): the caller's message.
    """
    var p = v
    while _space(_Hoof.load8(p)) do p = p + 1 end
    let negative = _Hoof.load8(p) == '-'
    if negative or (_Hoof.load8(p) == '+') then p = p + 1 end
    let c0 = _Hoof.load8(p)
    if (c0 < '0') or (c0 > '9') then err_out(n, "must be a whole number") end
    var x: U64 = 0
    var over = false
    while (_Hoof.load8(p) >= '0') and (_Hoof.load8(p) <= '9') do
      let d = (_Hoof.load8(p) - '0').u64()
      if x > ((U64.max_value() - d) / 10) then over = true else x = (x * 10) + d end
      p = p + 1
    end
    while _space(_Hoof.load8(p)) do p = p + 1 end
    if _Hoof.load8(p) != 0 then err_out(n, "must be a whole number") end
    if negative and (x != 0) then err_out(n, below) end
    if over or (x > max) then err_out(n, "is too large") end
    if x < min then err_out(n, below) end
    x
