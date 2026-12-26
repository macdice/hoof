# hoof

A compiler for [Pony](https://www.ponylang.io), written in Pony.  It
writes x86_64 or aarch64 assembly, which the system's `cc` assembles and
links, and programs run on hoof's own runtime, also in Pony.

## Building

hoof needs `cc`, and builds itself.  The first time, it needs some
way to run Pony:

```
./build.sh                    # with hawk (no Pony needed), later with itself
HOOF_BOOT=ponyc ./build.sh    # with another Pony compiler or interpreter
```

**hawk**, the hoof/awk bootstrapper (`boot/`), translates hoof to C
with a POSIX awk script and compiles that.  The result is a proto-pony:
it runs Pony with no type checking and no concurrency, and is only a
stepping stone, good for compiling hoof once.

**`HOOF_BOOT`** names any other way to run Pony: `ponyc`, or a command
taking hoof's arguments (`-o OUT PACKAGE`), such as another hoof or an
interpreter of Pony (Shanks, schanks).

Either way the result is the same `build/hoof`, byte for byte, and
`./build.sh` uses it from then on.

## Where things come from

**From ponyc 0.78.2, unchanged:** the standard library's Pony sources
and their licence, nothing else: builtin's types (String, Array, the
numbers and the rest), collections, net, files, time, process, signals,
term, strings, format, json, cli, itertools, math, random, encode,
buffered, promises, pony_test, pony_bench and the rest.  The files, each
with its SHA-256, are listed in `ponyc-stdlib.sha256`;
`tools/fetch-stdlib` copies exactly those into `ponyc-stdlib/` on first
build, from ponyc's release tarball or a ponyc source tree you name.

**From [pony-semantics](https://github.com/macdice/pony-semantics),
unchanged:** `spec/`, Pony 0.78.2 described as data (the type checker's
rules, which `hoof --check` runs, the grammar, ponyc's messages and a
conformance suite), shared with other implementations;
`tools/sync-spec` copies it, noting the commit in `spec/SOURCE`.

**hoof's own, in Pony** (`lib/builtin`, joining builtin): the runtime,
which ponyc has in C (libponyrt):

- the scheduler: a worker thread per CPU, lock-free run queues with
  work stealing, and each actor's messages in a
  [Vyukov intrusive MPSC queue](https://www.1024cores.net/home/lock-free-algorithms/queues/intrusive-mpsc-node-based-queue);
- garbage collection: a heap per actor, and objects shared between
  actors counted by ORCA
  ([Clebsch et al. 2015](https://www.doc.ic.ac.uk/~scd/icooolps15_GC.pdf);
  [2017](https://www.doc.ic.ac.uk/~scd/ORCA_17.pdf)); cycles of actors
  found when the program is idle, by a detector of hoof's own rather
  than ponyc's
  ([MAC](https://www.ponylang.io/media/papers/opsla237-clebsch.pdf));
- the event layer (epoll, kqueue) and the C library calls behind files,
  net, process and term.

**hawk's own, in C, used once and thrown away** (`boot/`): values that
carry their types, String, Array and the numbers, a conservative
mark-sweep collector, behaviours run one at a time from a single queue,
and the bits of files and time hoof needs (in Pony).  Of ponyc's
library it uses only collections.

## Using

```
build/hoof tests/run/actors && ./actors
build/hoof --target aarch64 -o actors.arm tests/run/actors
```

```
hoof [--check] [--emit ir|asm|obj|exe] [--target x86_64|aarch64]
     [--os linux|freebsd] [-D NAME] [--path DIR] [-O0] [-o OUT] PACKAGE
```

## Editors

`make lsp` builds `build/hoof-lsp`, a language server: problems as you
type (hoof's checker, on the unsaved text), the type of what's under
the cursor, its declaration and docstring, going to definitions
(the standard library's too), completion, signature help, references
and renaming (across the program's packages), and an outline of the
file.  In Emacs
(29 or later) with eglot:

```elisp
(add-to-list 'eglot-server-programs
             '(ponylang-mode . ("/path/to/hoof/build/hoof-lsp")))
```

Any editor that speaks LSP over stdin and stdout can use it the same
way.  It finds `ponyc-stdlib/` beside its `build/` (or `HOOF_STDLIB`),
and other packages on `PONYPATH`.

## Tests

```
./run-tests && ./run-checks && ./run-parse && ./run-rules
tools/full-programs exe       # ponyc's full-program tests
STAGE3=1 tools/self-host      # hoof builds itself, byte for byte
boot/run-tests                # hawk's translator
make lsp && tests/lsp/run     # the language server
```

More in [doc/](doc/).
