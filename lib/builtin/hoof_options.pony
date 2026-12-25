"""
hoof's runtime: the runtime's options, as libponyrt's sched/start.c and
options/options.c take them: defaults, then Main.runtime_override_defaults
(given the options, as RuntimeOptions), then --pony options on the
command line, which are taken out of argv.  A bad option or value is
reported on stdout, as libponyrt does, and the program exits with 255.

The options: _Opts, below.
"""

use @strtod[F64](s: USize, endp: USize)
use @Main_runtime_override_defaults_oo[None](opt: USize)

primitive _Opts
  """
  The options (libponyrt's options_t, which RuntimeOptions lays out the
  same; 112 bytes, at _State.options).
  """
  // 0: --ponymaxthreads
  fun threads(o: USize): U32 => _Hoof.load32(o)
  fun set_threads(o: USize, v: U32) => _Hoof.store32(o, v)
  // 4: --ponyminthreads
  fun min_threads(o: USize): U32 => _Hoof.load32(o + 4)
  fun set_min_threads(o: USize, v: U32) => _Hoof.store32(o + 4, v)
  // 8: --ponynoscale
  fun noscale(o: USize): U8 => _Hoof.load8(o + 8)
  fun set_noscale(o: USize, v: U8) => _Hoof.store8(o + 8, v)
  // 12: --ponysuspendthreshold
  fun suspend_threshold(o: USize): U32 => _Hoof.load32(o + 12)
  fun set_suspend_threshold(o: USize, v: U32) => _Hoof.store32(o + 12, v)
  // 16: --ponycdinterval (ms)
  fun cd_interval(o: USize): U32 => _Hoof.load32(o + 16)
  fun set_cd_interval(o: USize, v: U32) => _Hoof.store32(o + 16, v)
  // 24: --ponygcinitial (a power of two)
  fun gc_initial(o: USize): USize => _Hoof.load64(o + 24)
  fun set_gc_initial(o: USize, v: USize) => _Hoof.store64(o + 24, v)
  // 32: --ponygcfactor (an F64, as its bits)
  fun gc_factor(o: USize): USize => _Hoof.load64(o + 32)
  fun set_gc_factor(o: USize, v: USize) => _Hoof.store64(o + 32, v)
  // 40: --ponynoyield
  fun noyield(o: USize): U8 => _Hoof.load8(o + 40)
  fun set_noyield(o: USize, v: U8) => _Hoof.store8(o + 40, v)
  // 41: --ponynoblock
  fun noblock(o: USize): U8 => _Hoof.load8(o + 41)
  fun set_noblock(o: USize, v: U8) => _Hoof.store8(o + 41, v)
  // 42: --ponypin
  fun pin(o: USize): U8 => _Hoof.load8(o + 42)
  fun set_pin(o: USize, v: U8) => _Hoof.store8(o + 42, v)
  // 43: --ponypinasio
  fun pinasio(o: USize): U8 => _Hoof.load8(o + 43)
  fun set_pinasio(o: USize, v: U8) => _Hoof.store8(o + 43, v)
  // 44: --ponypinpat
  fun pinpat(o: USize): U8 => _Hoof.load8(o + 44)
  fun set_pinpat(o: USize, v: U8) => _Hoof.store8(o + 44, v)
  // 48: --ponyprintstatsinterval (s)
  fun stats_interval(o: USize): U32 => _Hoof.load32(o + 48)
  fun set_stats_interval(o: USize, v: U32) => _Hoof.store32(o + 48, v)
  // 52: --ponyversion
  fun version(o: USize): U8 => _Hoof.load8(o + 52)
  fun set_version(o: USize, v: U8) => _Hoof.store8(o + 52, v)
  // 53: --ponyhelp
  fun help(o: USize): U8 => _Hoof.load8(o + 53)
  fun set_help(o: USize, v: U8) => _Hoof.store8(o + 53, v)
  // 56: --ponymemoryprofile
  fun memory_profile(o: USize): U32 => _Hoof.load32(o + 56)
  fun set_memory_profile(o: USize, v: U32) => _Hoof.store32(o + 56, v)
  // 64: --ponytracingformat
  fun tracing_format(o: USize): USize => _Hoof.load64(o + 64)
  fun set_tracing_format(o: USize, v: USize) => _Hoof.store64(o + 64, v)
  // 72: --ponytracingoutput
  fun tracing_output(o: USize): USize => _Hoof.load64(o + 72)
  fun set_tracing_output(o: USize, v: USize) => _Hoof.store64(o + 72, v)
  // 80: --ponytracingcategories
  fun tracing_categories(o: USize): USize => _Hoof.load64(o + 80)
  fun set_tracing_categories(o: USize, v: USize) => _Hoof.store64(o + 80, v)
  // 88: --ponytracingmode
  fun tracing_mode(o: USize): USize => _Hoof.load64(o + 88)
  fun set_tracing_mode(o: USize, v: USize) => _Hoof.store64(o + 88, v)
  // 96: --ponytracingflightrecorderbuffersize
  fun flight_buffer(o: USize): USize => _Hoof.load64(o + 96)
  fun set_flight_buffer(o: USize, v: USize) => _Hoof.store64(o + 96, v)
  // 104: handle SIGTERM and SIGINT
  fun handle_term(o: USize): U8 => _Hoof.load8(o + 104)
  fun set_handle_term(o: USize, v: U8) => _Hoof.store8(o + 104, v)
  // 105: pin the tracing thread
  fun pin_tracing(o: USize): U8 => _Hoof.load8(o + 105)
  fun set_pin_tracing(o: USize, v: U8) => _Hoof.store8(o + 105, v)

primitive _Options
  fun block(): USize => _State.options(_Hoof.state())

  fun init(argc: I32, argv: USize): I32 =>
    """pony_init's options: returns the new argc."""
    let o = _Rt.alloc(112)
    _State.set_options(_Hoof.state(), o)
    _Opts.set_cd_interval(o, 100)
    _Opts.set_gc_initial(o, 14)
    _Opts.set_gc_factor(o, F64(2.0).bits().usize())
    _Opts.set_stats_interval(o, U32.max_value())
    _Opts.set_flight_buffer(o, 16384)
    @Main_runtime_override_defaults_oo(o)
    let conflict = (_Opts.noscale(o) != 0) and (_Opts.min_threads(o) != 0)
    let n = parse(argc.usize(), argv, o)
    if _Opts.help(o) != 0 then
      out("Pony runtime options: see --ponyhelp in ponyc's documentation.\n")
      quit(0)
    end
    if _Opts.version(o) != 0 then
      out("0.78.2-hoof\n")
      quit(0)
    end
    if conflict then bad("ponyminthreads & ponynoscale are mutually exclusive") end
    if _Opts.gc_initial(o) >= 64 then bad("ponygcinitial is too large") end
    let frb = _Opts.flight_buffer(o)
    if frb == 0 then bad("ponytracingflightrecorderbuffer can't be less than 1") end
    if frb > max_flight() then bad("ponytracingflightrecorderbuffer is too large") end
    if _Opts.suspend_threshold(o) > 1000 then
      bad("ponysuspendthreshold can't be more than 1000")
    end
    let cd = _Opts.cd_interval(o)
    if cd < 10 then bad("ponycdinterval can't be less than 10") end
    if cd > 1000 then bad("ponycdinterval can't be more than 1000") end
    let f = F64.from_bits(_Opts.gc_factor(o).u64())
    if (f != f) or (f > F64.max_value()) or (f < 1.0) then
      bad("ponygcfactor must be a finite number of at least 1.0")
    end
    if _Opts.stats_interval(o) == 0 then
      bad("ponyprintstatsinterval can't be less than 1 second")
    end
    let mp = _Opts.memory_profile(o)
    if (mp != 0) and (mp > 10) then bad("ponymemoryprofile must be between 1 and 10") end
    // The thread counts, final here.
    var t = _Opts.threads(o)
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
    if _Opts.noscale(o) != 0 then _Opts.set_min_threads(o, t) end
    let mt = _Opts.min_threads(o)
    if mt > t then
      out("Can't have --ponyminthreads > --ponymaxthreads (")
      out(mt.string())
      out(" > ")
      out(t.string())
      bad(")")
    end
    _Opts.set_threads(o, t)
    n.i32()

  fun max_flight(): USize => ((USize.max_value() >> 1) / 8) + 1

  fun threads(): USize =>
    """--ponymaxthreads (or its override), else 0."""
    let o = block()
    if o == 0 then 0 else _Opts.threads(o).usize() end

  fun min_threads(): U32 =>
    let o = block()
    if o == 0 then 0 else _Opts.min_threads(o) end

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
    if (_Opts.noscale(o) != 0) and minthreads_set then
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
    | 1 => _Opts.set_threads(o, uint(n, v, 1, "can't be less than 1"))
    | 2 => _Opts.set_min_threads(o, uint(n, v, 0, "can't be less than 0"))
    | 3 => _Opts.set_noscale(o, 1)
    | 4 =>
      let x = uint(n, v, 1, "can't be less than 1")
      if x > 1000 then err_out(n, "can't be more than 1000") end
      _Opts.set_suspend_threshold(o, x)
    | 5 =>
      let x = uint(n, v, 10, "can't be less than 10")
      if x > 1000 then err_out(n, "can't be more than 1000") end
      _Opts.set_cd_interval(o, x)
    | 6 =>
      let x = whole(n, v, 0, USize.max_value().u64(), "can't be less than 0")
      if x >= 64 then err_out(n, "can't be 64 or greater") end
      _Opts.set_gc_initial(o, x.usize())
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
      _Opts.set_gc_factor(o, x.bits().usize())
    | 8 => _Opts.set_noyield(o, 1)
    | 9 => _Opts.set_noblock(o, 1)
    | 10 => _Opts.set_pin(o, 1)
    | 11 => _Opts.set_pinasio(o, 1)
    | 12 => _Opts.set_pinpat(o, 1)
    | 13 => _Opts.set_stats_interval(o, uint(n, v, 1, "can't be less than 1 second"))
    | 14 =>
      let x = uint(n, v, 1, "must be between 1 and 10")
      if x > 10 then err_out(n, "must be between 1 and 10") end
      _Opts.set_memory_profile(o, x)
    | 15 => _Opts.set_version(o, 1)
    | 16 => _Opts.set_help(o, 1)
    | 17 => _Opts.set_tracing_format(o, v)
    | 18 => _Opts.set_tracing_output(o, v)
    | 19 => _Opts.set_tracing_categories(o, v)
    | 20 => _Opts.set_tracing_mode(o, v)
    | 21 =>
      _Opts.set_flight_buffer(o,
        whole(n, v, 1, max_flight().u64(), "can't be less than 1").usize())
    | 22 => _Opts.set_handle_term(o, 1)
    | 23 => _Opts.set_pin_tracing(o, 1)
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
