# hoof

A compiler for [Pony](https://www.ponylang.io), written in Pony.  It
checks a Pony package, lowers it to its own intermediate representation
(hoof IR, [doc/ir.md](doc/ir.md)), optimises it, and writes x86_64 or
aarch64 assembly, which the system's compiler driver assembles and links
with the C library.  Programs run on hoof's own runtime, also written in
Pony ([doc/runtime.md](doc/runtime.md)): a multithreaded scheduler,
per-actor heaps with ORCA garbage collection, and an event layer (epoll
or io_uring on Linux, kqueue or aio on FreeBSD).

```
Pony source -> parse -> type and check -> lower -> hoof IR -> passes
    -> x86_64 or aarch64 assembly -> cc (as, ld, libc) -> executable
```

It compiles ponyc 0.78.2's standard library and full-program tests (all
604 that a program can run pass), and compiles itself.

## Using it

```
./build.sh                              # build build/hoof with ponyc
build/hoof tests/run/actors && ./actors
build/hoof --target aarch64 -o actors.arm tests/run/actors
qemu-aarch64 -L /usr/aarch64-linux-gnu actors.arm
```

```
hoof [--check] [--emit ir|asm|obj|exe] [--target x86_64|aarch64]
     [--os linux|freebsd] [-D NAME] [--builtin DIR] [--path DIR]
     [--rules FILE|none] [-O0] [-o OUT] PACKAGE
hoof --parse FILE...      # syntax check only
hoof --ast FILE...        # syntax trees as s-expressions
```

`--emit exe` (the default) builds an executable; `obj` an object file,
`asm` the assembly, `ir` hoof IR as text.  `--target` picks the CPU
(default: the host's); cross-compiling uses the target's GNU compiler
driver (`aarch64-linux-gnu-gcc`), or `CC`.  `-D` defines a name for
`ifdef`, as ponyc's `--define` (ponyc's `net` needs `-D openssl_3.0.x`
or another SSL version).  `--check` only checks.  `--builtin` takes
another builtin package (ponyc's own; hoof's runtime files join it);
packages are found on `--path` and `PONYPATH`, as ponyc finds them.
`HOOF_THREADS` sets the number of workers, `HOOF_ASIO=completion` uses
io_uring or aio, `HOOF_ASM=1` keeps the assembly beside the output.

## Layout

```
src/syntax/   lexer, parser, syntax trees, package loading
src/sema/     program and entities, types, capability tables and rules,
              subtyping, the typer, the checker
src/rules/    the shared rules' interpreter (spec/pony-0.78.2/pony-0.78.2.rules)
src/gen/      lowering to hoof IR: types and descriptors, function
              bodies, intrinsics
src/ir/       hoof IR: data structures, layout, printer, verifier, and
              the passes (inlining, scalar replacement, mem2reg, folding,
              jump threading, dead code)
src/target/   what the backends share: symbols, data, block layout
src/x86/      the x86_64 backend (linear scan with live-range holes,
              address folding)
src/a64/      the aarch64 backend (frame slots; the busiest values in
              callee-saved registers)
lib/builtin/  hoof's runtime (hoof_*.pony), joining ponyc 0.78.2's builtin package
lib/include/  pony.h: the runtime's small C interface (allocation, sends)
```

[doc/backend.md](doc/backend.md) has the backends' design and
performance notes, [doc/benchmarks.md](doc/benchmarks.md) the
benchmarks, and [doc/todo.md](doc/todo.md) what is known to be missing.

## The checker

A program is checked as ponyc 0.78.2 checks it by Shanks's rules
(`spec/pony-0.78.2/pony-0.78.2.rules`, in the specification of Pony
0.78.2 that Shanks, schanks and hoof share, copied by `tools/sync-spec`):
hoof's interpreter of the rules (`src/rules/rules.pony`) runs them,
each judgment's rules resolved once when first asked (`src/rules/resolve.pony`:
variables numbered into slots, every name bound to the word, judgment,
table or host operation it means, rules indexed by the symbol heading
their first input), with
a host (`src/rules/host.pony`) that answers what they ask of the program,
as Shanks's `shanks-check.el` does, over hoof's syntax trees given as
Shanks's (`src/rules/ast.pony`).  ponyc's syntax pass, which Shanks does
in its parser, is `src/syntax/syntaxpass.pony`.  That is `hoof --check`.
Compiling, hoof's own checker (`src/sema`) types the program for
lowering, and the rules run first only if `--rules FILE` asks: the
packages hoof compiles may be newer than ponyc 0.78.2 (ponyc main's
full-program tests use features the rules don't know).  `--rules none`
checks with hoof's own checker alone.

Against the shared conformance suite (`tools/conformance`: the 1,824
programs of spec/pony-0.78.2, ponyc 0.78.2's own checker tests and
programs made from the grammar for the parser's paths, each run to its
test's pass and scored as Shanks scores itself), `hoof --check` gives
ponyc's result on 1,789 (Shanks: 1,812): it accepts 793 of the 796
programs ponyc accepts and rejects 234 of the 237 it rejects without
naming messages, gives exactly ponyc's messages for 665 of the 678
that name them, and ponyc's first error, at its line, for 97 of 113.

The capability judgments hoof's own checker uses are generated from the
same rules by `tools/rules2pony`, which hoof builds without its checker
(`--unchecked`): `make rules`.

## Tests

```
./run-tests             # tests/run, each compiled by ponyc and by hoof;
                        #   outputs must agree (TARGET=aarch64: under qemu)
./run-checks            # tests/check: hoof's errors against ponyc's
./run-parse             # parse ponyc's standard library
./run-rules             # the rules against Shanks's goals and trace
tools/full-programs exe # ponyc's full-program tests (exe1: one worker;
                        #   a64: aarch64 under qemu)
tools/self-host         # hoof built by hoof, then the tests with it
tools/conformance       # the checker against the shared conformance suite
                        #   (tools/conformance rules: build/rules-check)
tools/bench             # benchmarks against ponyc
```

The scripts expect ponyc 0.78.2's sources and build in `/tmp/ponyc-0782`:
its compiler builds hoof, its packages (builtin included) are what hoof
compiles against, and its full-program tests are what tools/full-programs
runs.  hoof's own sources are checked by hoof against the same packages
(`hoof --check src`).
