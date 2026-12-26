use "collections"
use "files"
use "syntax"
use "sema"
use "gen"
use "ir"
use "x86"
use "a64"
use "time"

use @system[I32](cmd: Pointer[U8] tag)
use @unlink[I32](path: Pointer[U8] tag)

actor Main
  """
  hoof [--check] [--emit ir|asm|obj|exe] [--os linux|freebsd]
       [--target x86_64|aarch64] [-D NAME] [--builtin DIR] [--path DIR]
       [-O0] [-o OUT] PACKAGE

  Check the package, lower it to hoof's IR, optimise it, write assembly
  for the target and hand it to the system's compiler driver (cc, or CC)
  to assemble and link with the C library and the packages' C files.
  """
  var _job: (_Job | None) = None
  var _stage: (_Stage | None) = None

  new create(env: Env) =>
    let auth = FileAuth(env.root)
    let args = env.args
    let loader = Loader(auth)
    var mode = "compile"
    var builtin_dir = ""
    var output = ""
    var target = ""
    var emit = "exe"
    var optimise = true
    var os = "linux"
    var arch = _host_arch()
    var check_all = false
    var unchecked = false
    var rules_file = ""
    var given = recover trn Array[String] end
    let options = Map[String, String]
    let defines = Array[String]
    var i: USize = 1
    while i < args.size() do
      let a = try args(i)? else "" end
      match a
      | "--parse" => mode = "parse"
      | "--ast" => mode = "ast"
      | "--check" => mode = "check"
      | "--unchecked" =>
        // Proto-pony: compile without the checker.  Capabilities and
        // the other safety rules aren't checked, so a program that
        // breaks them may crash; types are still needed to compile.
        unchecked = true
      | "--check-all" =>
        // Every package loaded, not just the main one (for measuring).
        mode = "check"
        check_all = true
      | "-O0" => optimise = false
      | "-D" | "--define" =>
        // A name for ifdef, as ponyc's --define.
        i = i + 1
        defines.push(try args(i)? else "" end)
      | "--os" =>
        i = i + 1
        os = try args(i)? else "linux" end
      | "--target" =>
        i = i + 1
        arch = try args(i)? else arch end
      | "--builtin" =>
        i = i + 1
        builtin_dir = try args(i)? else "" end
      | "--rules" =>
        // The checker's rules (with --check, by default
        // spec/pony-0.78.2/pony-0.78.2.rules beside lib/), or "none" for hoof's own
        // checker alone.
        i = i + 1
        rules_file = try args(i)? else "" end
      | "--path" =>
        i = i + 1
        let d = try args(i)? else "" end
        loader.search.push(d)
        given.push(d)
      | "--safe" | "--shim-output" | "--triple" =>
        // ponyc's options for its C shim pass, as the checker sees them.
        if a == "--safe" then options("safe") = "" else
          i = i + 1
          options(if a == "--triple" then "triple" else "output" end) = try args(i)? else "" end
        end
      | "-o" =>
        i = i + 1
        output = try args(i)? else "" end
      | "--emit" =>
        i = i + 1
        emit = try args(i)? else "exe" end
      else
        if mode == "parse" then
          match loader.parse_file(a)
          | None => env.exitcode(1)
          end
        elseif mode == "ast" then
          match loader.parse_file(a)
          | let m: Node => env.out.print(m.string())
          else env.exitcode(1)
          end
        else
          target = a
        end
      end
      i = i + 1
    end
    if (mode == "parse") or (mode == "ast") then
      for e in loader.errors.values() do env.err.print(e) end
      return
    end
    if target == "" then
      env.err.print("usage: hoof [--check] [--emit ir|asm|obj|exe] [--os linux|freebsd] "
        + "[--target x86_64|aarch64] [--builtin DIR] [--path DIR] [-O0] [-o OUT] PACKAGE")
      env.exitcode(2)
      return
    end
    let hoof_builtin = _default_builtin(env, auth)
    // After --path: PONYPATH, as ponyc does.
    for v in env.vars.values() do
      if v.at("PONYPATH=") then
        for d in v.substring(9).split(":").values() do
          if d.size() > 0 then loader.search.push(d) end
        end
      end
    end
    // Then the standard library tools/fetch-stdlib fetched: ponyc-stdlib/
    // beside lib/ (where the runtime is).
    loader.search.push(Path.join(Path.dir(Path.dir(hoof_builtin)), "ponyc-stdlib"))
    // The builtin package is ponyc's (0.78.2's), found as ponyc finds it,
    // on the package path, unless --builtin names one.
    if builtin_dir == "" then
      for d in loader.search.values() do
        let b = Path.join(d, "builtin")
        if FilePath(auth, Path.join(b, "builtin.pony")).exists() then
          builtin_dir = b
          break
        end
      end
      if builtin_dir == "" then
        env.err.print("hoof: no builtin package on the package path (--path, "
          + "PONYPATH, ponyc-stdlib/: tools/fetch-stdlib)")
        env.exitcode(2)
        return
      end
    end
    // hoof's runtime joins it: lib/builtin's hoof_*.pony files.
    if mode != "check" then
      try
        let d = Directory(FilePath(auth, hoof_builtin))?
        for e in d.entries()?.values() do
          if e.at("hoof_") and (e.substring(-5) == ".pony") then
            loader.builtin_extra.push(Path.join(hoof_builtin, e))
          end
        end
      end
    end
    let prog = Program(loader)
    prog.os = os
    if (arch != "x86_64") and (arch != "aarch64") then
      env.err.print("hoof: unknown target " + arch + " (x86_64 or aarch64)")
      env.exitcode(2)
      return
    end
    prog.arch = arch
    for d in defines.values() do prog.defines.set(d) end
    prog.hoofrt = mode != "check"
    prog.libc = prog.hoofrt
    if not prog.load(target, builtin_dir) then
      _report(env, prog)
      return
    end
    var generic = false
    var times = false
    for v in env.vars.values() do
      if v == "HOOF_GENERIC=1" then generic = true end
      if v.at("HOOF_TIMES=") then times = true end
    end
    var t0 = Time.nanos()
    let lap = {ref(what: String)(env) =>
      if times then
        let t1 = Time.nanos()
        env.err.print("hoof: " + what + " " + ((t1 - t0) / 1_000_000).string() + " ms")
        t0 = t1
      end }
    lap("load")
    // --check: the program checked as ponyc 0.78.2 checks it, by
    // Shanks's rules.  Compiling, hoof's own checker types it for
    // lowering, after the rules only if --rules asks for them: the
    // packages it compiles may be newer than the rules (ponyc main's).
    if (rules_file == "") and (mode != "check") then rules_file = "none" end
    if rules_file == "" then
      rules_file = Path.join(Path.dir(Path.dir(hoof_builtin)), "spec/pony-0.78.2/pony-0.78.2.rules")
    end
    let st = _Stage(env, auth, loader, prog, mode, check_all, generic, unchecked,
      optimise, emit, output, target, arch, hoof_builtin, lap)
    if (not unchecked) and (rules_file != "none") then
      match _read(auth, rules_file)
      | let text: String =>
        let flags: Array[String] val =
          if arch == "aarch64" then ["linux"; "arm"; "lp64"; "littleendian"]
          else ["linux"; "x86"; "lp64"; "littleendian"] end
        let given': Array[String] val = given = recover trn Array[String] end
        match RulesCheck.start(prog, auth, text, flags, given', options)
        | let run: RulesRun =>
          // A few steps a behaviour (_rules_step), then the rest.
          st.rules = run
          _stage = st
          _rules_step()
        else
          _after_rules(st, false)
        end
        return
      else
        if mode == "check" then
          env.err.print("hoof: no rules at " + rules_file + "; checking with hoof's own checker")
          st.rules_none = true
        end
      end
    else
      st.rules_none = true
    end
    _after_rules(st, true)

  be _rules_step() =>
    match _stage
    | let st: _Stage =>
      match st.rules
      | let run: RulesRun =>
        var k: USize = 0
        while k < 4 do
          if not run.step() then
            let ok = run.finish()
            st.rules = None
            _stage = None
            st.lap("rules")
            _after_rules(st, ok)
            return
          end
          k = k + 1
        end
        _rules_step()
      end
    end

  fun ref _after_rules(st: _Stage, rules_ok: Bool) =>
    """hoof's own checker where it is wanted, then lowering and the rest."""
    let env = st.env
    let auth = st.auth
    let prog = st.prog
    let mode = st.mode
    let lap = st.lap
    let optimise = st.optimise
    let emit = st.emit
    var output = st.output
    let target = st.target
    let arch = st.arch
    let hoof_builtin = st.hoof_builtin
    let loader = st.loader
    var ok = rules_ok
    if ok and ((mode != "check") or st.rules_none) then
      ok = st.unchecked or Checker(prog, st.check_all, st.generic)
    end
    if ok and (prog.missing.size() > 0) then
      prog.errors.append(prog.missing)
      ok = false
    end
    lap("check")
    if (not ok) or (mode == "check") then
      _report(env, prog)
      return
    end
    let g = Gen(prog)
    g.optimise = optimise
    for v in env.vars.values() do
      if v.at("HOOF_VERIFY=") then g.verify_passes = true end
    end
    // The passes and the assembly run a few functions a behaviour
    // (PassSteps), so that the compiler's garbage is collected as it
    // goes: in one behaviour, hoof compiling itself made gigabytes.
    g.defer_passes = not g.verify_passes
    let gen_ok = g.run()
    lap("lower")
    if not gen_ok then
      _report(env, prog)
      return
    end
    if output == "" then
      let base = Path.base(Path.clean(Path.abs(target)))
      output = match emit
        | "ir" => base + ".hir"
        | "asm" => base + ".s"
        | "obj" => base + ".o"
        else base
        end
    end
    let job = _Job(env, auth, g, prog, loader, emit, output, hoof_builtin, lap,
      arch == "aarch64")
    job.steps = if g.defer_passes then PassSteps(g.m, optimise) else None end
    _job = job
    _work()

  be _work() =>
    """A step of the passes, then of the assembly, then the rest."""
    match _job
    | let job: _Job =>
      match job.steps
      | let st: PassSteps =>
        if not st.step(100) then _work(); return end
        job.steps = None
        let errs = Verifier(job.g.m)
        for e in errs.values() do job.prog.errors.push("IR: " + e) end
        job.lap("optimise")
        if errs.size() > 0 then _report(job.env, job.prog); return end
      end
      if (job.emit != "ir") and not job.asm_done then
        let a64 = job.a64
        if job.asm_at == 0 then job.asm.append(if a64 then A64.head() else X86.head() end) end
        var k: USize = 0
        while (k < 100) and (job.asm_at < job.g.m.funcs.size()) do
          try
            let f = job.g.m.funcs(job.asm_at)?
            job.asm.append(if a64 then A64.func(job.g.m, f, job.asm_at + 1)
              else X86.func(job.g.m, f, job.asm_at + 1) end)
          end
          job.asm_at = job.asm_at + 1
          k = k + 1
        end
        if job.asm_at < job.g.m.funcs.size() then _work(); return end
        job.asm.append(if a64 then A64.tail(job.g.m) else X86.tail(job.g.m) end)
        job.asm_done = true
        job.lap("assembly")
      end
      _job = None
      _finish(job)
    end

  fun ref _finish(job: _Job) =>
    let env = job.env
    let auth = job.auth
    let output = job.output
    match job.emit
    | "ir" =>
      _write(env, auth, output, Printer.module(job.g.m))
      return
    | "asm" =>
      _write(env, auth, output, job.asm.clone())
      return
    end
    // (Cross-compiling: the target's GNU compiler driver.)
    var cc: String val = if job.a64 == (_host_arch() == "aarch64") then "cc"
      elseif job.a64 then "aarch64-linux-gnu-gcc" else "x86_64-linux-gnu-gcc" end
    for v in env.vars.values() do
      if v.at("CC=") then cc = v.substring(3) end
    end
    let s: String val = output + ".s"
    if not _write(env, auth, s, job.asm.clone()) then return end
    // HOOF_ASM=1: the assembly kept, beside the output.
    var keep = false
    for v in env.vars.values() do if v.at("HOOF_ASM=") then keep = true end end
    if job.emit == "obj" then
      _run(env, cc + " -c -o '" + output + "' '" + s + "'")
      if not keep then @unlink(s.cstring()) end
      return
    end
    // The packages' C files, compiled with their cdefines and include
    // directories and the headers of what they export.
    let cdir: String val = output + ".hoof-c"
    let cobjs = _compile_c(env, auth, job.prog, job.g, cc, cdir,
      Path.join(Path.dir(job.hoof_builtin), "include"))
    var extra: String val = ""
    for o in cobjs.values() do extra = extra + " '" + o + "'" end
    for d in job.loader.search.values() do
      extra = extra + " -L'" + d + "' -Wl,-rpath,'" + d + "'"
    end
    for l in job.prog.libs.values() do extra = extra + " -l'" + l + "'" end
    // -rdynamic: libraries linked in may call back into the runtime.
    _run(env, cc + " -no-pie -rdynamic -o '" + output + "' '" + s + "'"
      + extra + " -lpthread -lm")
    if not keep then @unlink(s.cstring()) end
    @system(("rm -rf '" + cdir + "'").cstring())

  fun _run(env: Env, cmd: String): Bool =>
    if @system(cmd.cstring()) != 0 then
      env.err.print("hoof: failed: " + cmd)
      env.exitcode(1)
      false
    else true end

  fun _write(env: Env, auth: FileAuth, path: String, text: String): Bool =>
    match CreateFile(FilePath(auth, path))
    | let f: File =>
      f.set_length(0)
      f.write(text)
      f.dispose()
      true
    else
      env.err.print(path + ": cannot write file")
      env.exitcode(1)
      false
    end

  fun _compile_c(env: Env, auth: FileAuth, prog: Program, g: Gen,
    cc: String, cdir: String, incdir: String): Array[String] val
  =>
    """Compile each package's .c files; the objects to link."""
    let objs = recover iso Array[String] end
    @system(("mkdir -p '" + cdir + "'").cstring())
    for hn in Sorted.keys[String](g.exported_headers).values() do
      try _write(env, auth, Path.join(cdir, hn), g.exported_headers(hn)?) end
    end
    for cn in Sorted.keys[String](g.c_sources).values() do
      let text = try g.c_sources(cn)? else continue end
      let cf: String val = Path.join(cdir, cn + ".c")
      _write(env, auth, cf, text)
      let o: String val = cf + ".o"
      if _run(env, cc + " -c -O2 -o '" + o + "' '" + cf + "'") then objs.push(o) end
    end
    var k: USize = 0
    for pkg in prog.packages.values() do
      if pkg.is_builtin then continue end
      let names = try Directory(FilePath(auth, pkg.path))?.entries()?
        else Array[String] end
      for n in names.values() do
        if not (n.size() > 2) or not n.at(".c", -2) then continue end
        k = k + 1
        let o: String val = Path.join(cdir, k.string() + "_" + n + ".o")
        // hoof's pony.h is on the path, as ponyc's is.
        var cmd: String val = cc + " -c -O2 -I'" + cdir + "' -I'" + pkg.path
          + "' -I'" + incdir + "'"
        for d in pkg.cincludes.values() do cmd = cmd + " -I'" + d + "'" end
        for d in pkg.cdefines.values() do cmd = cmd + " -D'" + d + "'" end
        cmd = cmd + " -o '" + o + "' '" + Path.join(pkg.path, n) + "'"
        if _run(env, cmd) then objs.push(o) end
      end
    end
    consume objs

  fun _read(auth: FileAuth, path: String): (String | None) =>
    match OpenFile(FilePath(auth, path))
    | let f: File =>
      let t = f.read_string(f.size())
      f.dispose()
      consume t
    end

  fun _report(env: Env, prog: Program) =>
    for e in prog.errors.values() do env.err.print(e) end
    if prog.errors.size() > 0 then env.exitcode(1) end

  fun _host_arch(): String =>
    ifdef arm then "aarch64" else "x86_64" end

  fun _default_builtin(env: Env, auth: FileAuth): String =>
    """
    Hoof's runtime (hoof_*.pony, joining ponyc's builtin package) lives in
    lib/builtin beside the binary's directory, or wherever HOOF_BUILTIN
    says.
    """
    for v in env.vars.values() do
      if v.at("HOOF_BUILTIN=") then return v.substring(13) end
    end
    let exe = try env.args(0)? else "hoof" end
    Path.join(Path.dir(Path.dir(Path.abs(exe))), "lib/builtin")

class _Job
  """What a compilation carries from one step (behaviour) to the next."""
  let env: Env
  let auth: FileAuth
  let g: Gen
  let prog: Program
  let loader: Loader
  let emit: String
  let output: String
  let hoof_builtin: String
  let lap: {ref(String)}
  let a64: Bool
  var steps: (PassSteps | None) = None
  var asm_done: Bool = false
  var asm_at: USize = 0
  let asm: String ref = String

  new create(env': Env, auth': FileAuth, g': Gen, prog': Program,
    loader': Loader, emit': String, output': String, hoof_builtin': String,
    lap': {ref(String)}, a64': Bool)
  =>
    env = env'; auth = auth'; g = g'; prog = prog'; loader = loader'
    emit = emit'; output = output'; hoof_builtin = hoof_builtin'; lap = lap'
    a64 = a64'

class _Stage
  """What compiling needs after the rules' check, which runs a step a behaviour."""
  let env: Env
  let auth: FileAuth
  let loader: Loader
  let prog: Program
  let mode: String
  let check_all: Bool
  let generic: Bool
  let unchecked: Bool
  let optimise: Bool
  let emit: String
  let output: String
  let target: String
  let arch: String
  let hoof_builtin: String
  let lap: {ref(String)} ref
  var rules: (RulesRun | None) = None
  var rules_none: Bool = false

  new create(env': Env, auth': FileAuth, loader': Loader, prog': Program,
    mode': String, check_all': Bool, generic': Bool, unchecked': Bool,
    optimise': Bool, emit': String, output': String, target': String,
    arch': String, hoof_builtin': String, lap': {ref(String)} ref)
  =>
    env = env'
    auth = auth'
    loader = loader'
    prog = prog'
    mode = mode'
    check_all = check_all'
    generic = generic'
    unchecked = unchecked'
    optimise = optimise'
    emit = emit'
    output = output'
    target = target'
    arch = arch'
    hoof_builtin = hoof_builtin'
    lap = lap'
