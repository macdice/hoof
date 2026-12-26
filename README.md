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
`./build.sh` uses it from then on.  The standard library (ponyc
0.78.2's `packages/`) is downloaded on first build.

## Using

```
build/hoof tests/run/actors && ./actors
build/hoof --target aarch64 -o actors.arm tests/run/actors
```

```
hoof [--check] [--emit ir|asm|obj|exe] [--target x86_64|aarch64]
     [--os linux|freebsd] [-D NAME] [--path DIR] [-O0] [-o OUT] PACKAGE
```

## Tests

```
./run-tests && ./run-checks && ./run-parse && ./run-rules
tools/full-programs exe       # ponyc's full-program tests
STAGE3=1 tools/self-host      # hoof builds itself, byte for byte
boot/run-tests                # hawk's translator
```

More in [doc/](doc/).
