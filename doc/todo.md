# To do

The bigger things known to be missing or slow, roughly in order of
value.  Small fixes go straight into the code; this is for work that
needs a plan.

## Type checker

- **The rest of the conformance suite.**  `hoof --check` gives ponyc's
  result on 1,794 of the shared suite's 1,824 programs (Shanks: 1,820).
  Most of the 32 left are the grammar's parser-path programs, whose
  first error is the syntax pass's or the parser's in ponyc's order
  (Shanks now has the syntax pass as rules: spec/pony-0.78.2's
  `pony-0.78.2.syntax`, which could replace src/syntax/syntaxpass.pony),
  and messages ponyc gives beside another (the sendable-capture
  messages before "left side must be something that can be assigned
  to", "type argument is outside its constraint").  Three are the
  rules' (in Shanks).
- **ponyc main's full-program tests under the rules**: 40 of them are
  rejected by the 0.78.2 rules (doc/rules-vs-ponyc-main.txt).  Most use
  what ponyc main has added since 0.78.2 (Range.till, exhaustive
  sequence patterns, riscv, StartProcess); a few look like the rules'
  own false errors (a bare method called on a tag receiver; behaviours
  satisfying box and ref interface methods), worth reporting to Shanks.
  All of them now check within 3 GB (the two largest,
  embed-gc-actor-too-large-for-an-arena and sub-expression-scopes, used
  to need more before the rules were resolved at load).
- **Columns**: the rules give lines; ponyc's messages have columns too.
  Taking each expression's column from hoof's trees was tried: 3 of
  tests/check's 10 matched ponyc's, which places a node at the token
  that made it (an operator, the `=`, a call's arguments), not where it
  starts; hoof's trees would need ponyc's positions.
- **One checker**: hoof's own checker still types the program for
  lowering, so its false errors (rarer now) can stop a program the rules
  accept.  The rules know each expression's type; lowering could take
  them from the rules' host instead.
- **Memory and speed**: the rules check hoof's own source in about
  1 s (Shanks: 14 s; the old interpreter that looked every name up on
  every use: 3 s).  A check runs a method a behaviour, so Pony collects
  between.  What's left, by a release profile (`ponyc --extfun
  --cpu=x86-64-v2` runs under valgrind): the rules' own quadratic
  lookups of facts through lists that grow with the method (fact-of,
  current-facts), allocation and GC (a quarter), and V.equal.  A
  generated Pony engine was tried and dropped: 56-93k lines, against
  resolve.pony's 800.
- Match-capture soundness (task 27).
- The shared grammar (`pony-0.78.grammar`) in place of the hand-written
  parser (task 40).

## Code generation

- **aarch64 register allocation**: only the busiest values have
  registers (callee-saved, for the whole function); the rest go through
  frame slots.  x86's linear scan, made target-neutral, would serve both.
- **Shrink-wrapping**: save callee-saved registers only on the paths
  that use them.  Allocation's and tracing's fast paths pay for saves
  their slow paths need.
- **Live-range splitting**: a value is in one register or in memory for
  its whole life; a parameter only passed on to a slow path takes a
  register through the fast path.
- **More allocatable registers**: rax, rcx, rdx and r11 are scratch for
  every template, which leaves five caller-saved registers.
- **Devirtualisation**: a dynamic call whose receiver's descriptor is
  known after inlining (allocated there, or returned by a function that
  always returns one type) could be a direct call and be inlined; the
  descriptor's vtable entry is a constant.  Worth about 4% of strings
  now that dynamic calls don't box numbers.
- **The polls that stay** are calls now (IdlePolls needs to see them):
  2% of strings.  Inlining them after IdlePolls would give the fast path
  back.
- **Accumulator recursion** (`fib(n - 1) + fib(n - 2)`: the second call
  a loop, as LLVM does); fib is hoof's worst benchmark (2.8x).
- Smaller fixed frame areas (every frame reserves ~0x60 bytes).
- `clc` only where a caller may read the error flag.
- Loop-invariant code motion and strength reduction of induction
  variables (array loops recompute `base + i*8`).
- The `_unsafe` arithmetic used in the runtime, and the bounds checks
  the optimiser could drop in user loops.

## Runtime

- **Completion I/O, if it comes back** (dropped in December 2026:
  doc/runtime.md has the measurements; the code is in git history,
  lib/builtin/hoof_cio.pony and hoof_sockio.pony).  It lost to readiness
  on loopback, for streams and for many small connections.  To win it
  would need at least: a ring per worker, waited on with io_uring_enter
  instead of watched through epoll, and no shared lock; a real network
  card to measure, where SEND_ZC saves the copy of what is written; and
  then registered buffers and fixed files, and kTLS (rustls exporting
  the traffic secrets, the kernel or the card doing the records) for
  zero-copy TLS.  `net` would need a receive that hands over the
  backend's buffer (`TCPBackend` is a synchronous copy into the
  connection's own).
- **Windows**: the Win64 calling convention in the backend (other
  argument registers, shadow space, xmm6-15 kept), COFF through mingw's
  assembler, the runtime on Win32 (threads, VirtualAlloc, files,
  processes, Winsock DNS), and the event layer by readiness, as ponyc's
  Windows backend now is; tested under Wine (mingw-w64 cross builds).
- **A rare crash**: ponyc's child-stdin-when-fd-0-closed died with
  SIGSEGV once in a full run (December 2026).  Probably what the resolve
  test showed more often (one run in five): epoll giving back an event
  its owner had just destroyed, fixed by keeping "disposable" back while
  a worker waits for events (hoof_asio.pony); not seen since.
- **Two workers slower than one on small messages**: bench/tcpmany
  takes 4.1 s on two workers and 3.2 s on one.  Waking the other worker
  for work it then steals, and a connection's actor moving between
  workers, cost more than the second CPU gives.
- **Generational or incremental marking.**  When hoof compiles itself,
  marking is about a third of the time, held up by cache misses on a
  large live heap that every collection marks again.
- Large chunks that stay free are never given back to the system.
- Cycle detection for actors (ponyc's cycle detector); actors that only
  refer to each other are not collected.
- Work stealing between workers' run queues, and ponyc's scheduler
  scaling (sleeping workers suspended by count).
- Serialisation (`serialise` package): not implemented.
- Back pressure (`ponyint_sched_mute`) is approximate.

## HoofOS

- The research notes (tasks 34-39) became plans, none of it built: boot,
  many Mains on one runtime, a network stack and drivers, an sshd in
  Pony, FAT storage and a monitor shell.
