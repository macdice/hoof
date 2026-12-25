# hoof's native compiler: research and plan

**Now (December 2026):** hoof IR goes to x86_64 assembly (`src/x86`:
linear scan with live-range holes, address folding, peepholes) or
aarch64 assembly (`src/a64`: AAPCS64, every value in a frame slot but
the busiest, which keep callee-saved registers for the whole function), which the system's compiler driver assembles and links with the
C library.  hoof's own assembler and ELF linker, the LLVM text backend,
the IR interpreter and the libc-free builds were dropped then, for a
smaller compiler: the sections below that describe them are history.

The goal is SSA → x86_64 assembly → machine code, with the usual
optimisation passes, all in Pony. Then measure it against ponyc (LLVM)
on benchmarks and on hoof compiling itself. The runtime (scheduler and
GC) that the code runs on is designed in `doc/runtime.md`.

## 1. Where hoof is

The pipeline already runs end to end in Pony:
- **Lowering:** to hoof's IR (`doc/ir.md`).
- **Passes** (`src/ir`):
  - unreachable blocks;
  - mem2reg, with Cooper–Harvey–Kennedy dominators and phis at
    iterated dominance frontiers;
  - constant folding;
  - DCE.
- **Back end:**
  - an x86_64 back end that writes assembly (`src/x86`, 1,500 lines);
  - an assembler to ELF objects (`src/asm`, checked against GNU as on
    130 forms);
  - an ELF linker (`src/link`);
  - an LLVM text back end, as the reference.

Measured now (fib(35), linked against ponyc's libponyrt in each case):

| Build | Time |
|---|---|
| ponyc 0.61 | 0.03–0.04 s |
| hoof → LLVM IR → clang -O1 | 0.03 s |
| hoof native | 0.07–0.08 s |

So the native code takes about 2.5 times as long. The reason, as
`doc/ir.md` says, is that the back end:
- computes in scratch registers and moves values in and out of the
  allocated ones;
- allocates only the five callee-saved registers;
- has no inlining, which Pony needs more than most languages, since
  arithmetic, comparisons and most of builtin are method calls.

**Self-hosting.** (Then hoof couldn't compile itself; it does now,
against ponyc 0.78.2's builtin: tools/self-host.)

Past those it will meet whatever comes next. Getting through is the
first step, because hoof built by hoof is the best test there is: about
21,000 lines using collections, files, classes, traits, generics and
closures.

## 2. Reference points

Small back ends that came close to the big ones show what to build and
what to expect:
- **QBE** (about 14,000 lines of C) aims at 70% of the performance of
  industrial compilers in 10% of the code. Its passes are:
  - SSA construction;
  - sparse conditional constant propagation;
  - copy elimination;
  - GVN;
  - DCE;
  - graph-colouring register allocation.

  Release 1.3 (2026) added global value numbering and global code
  motion, which took it past 63% of gcc -O2. It is the closest model
  for hoof.
- **MIR** (Makarov, the author of GCC's register allocator) set out to
  generate code comparable to GCC -O2 while compiling 100 times faster,
  and reports meeting both goals. It shows a small optimiser can come
  close.
- **HotSpot's client compiler (C1):** linear-scan register allocation
  on SSA form (Wimmer and Franz, CGO 2010) is simpler and faster than
  allocating after SSA destruction, and gives as good or slightly
  better code. SSA destruction happens in the allocator's resolution
  phase, with no separate pass.
- **Interval splitting** (Wimmer and Mössenböck 2005): lifetime holes,
  splitting under pressure, and register constraints modelled in the
  allocator, which brings linear scan close to graph colouring.
- **Cranelift's regalloc2:** a backtracking allocator that improved
  generated code by up to 10–20% on register-pressure benchmarks. The
  allocator dominates Cranelift's compile time, so it is a later step,
  not a first one.
- **TPDE** (2025): a fast back end for SSA IR, compiling LLVM IR 8–24
  times faster than LLVM -O0 does. It notes that a better
  register-allocation heuristic would substantially improve run time.

## 3. The pipeline to build

On hoof's IR (machine independent), in order:

1. **SSA construction:** mem2reg as now.
2. **Inlining:**
   - bottom up over the call graph (which is whole-program, as in
     ponyc);
   - inline below a size threshold, always for builtin primitives'
     methods on machine words (`U64.add`, `I32.lt`, …);
   - not partial callees with error edges at first, then those too.

   The largest single win expected for Pony.
3. **SCCP** (Wegman–Zadeck): constants through phis and branches, in
   place of today's fold, removing dead branches at the same time.
4. **Copy propagation and phi simplification;** CFG simplification
   (merge straight-line blocks, thread jumps to jumps).
5. **GVN and GCM** (Click, 1995): hash-based value numbering in
   dominator order, then scheduling each instruction early (out of
   loops) and late (off paths that don't need it). This gives
   loop-invariant code motion and partial redundancy for little code.
   It is what QBE added in 1.3.
6. **Devirtualisation.** A call through a trait or interface whose
   reachable implementers are one type becomes a direct call. A type
   test that whole-program reachability decides is folded.
7. **Heap to stack, and scalar replacement.**
   - An allocation that doesn't escape the function (not stored, not
     sent, not passed to anything that keeps it) goes on the stack.
   - When its fields are only read and written whole, it becomes SSA
     values. This covers boxing machine words into unions and the
     temporary objects of iterators and tuples.
   - ponyc runs its own HeapToStack pass for the same reason.
8. **Algebraic simplification and strength reduction:** multiply by a
   constant to shifts and `lea`, division by a constant to multiply,
   compare-with-zero forms.
9. **DCE.**

In the back end:

10. **Instruction selection** by maximal munch over each block's
    expression trees, on the IR in SSA form. It should:
    - use x86 addressing modes (`[base + index*scale + disp]`, `lea`);
    - fold loads into operands;
    - fuse compare and branch (as now);
    - use immediate forms;
    - pin results to registers only where the ISA requires it
      (division, shifts by `cl`, calls).
11. **Register allocation:** linear scan on SSA form (Wimmer–Franz),
    over all 14 integer registers and 16 XMM registers.
    - **Intervals:** built from block-level liveness in one backward
      pass, which SSA allows, with lifetime holes.
    - **Splitting:** at calls (caller-saved registers), and under
      pressure (Wimmer–Mössenböck).
    - **Hints:** to coalesce phi operands and moves.
    - **Resolution:** moves on edges and phi destruction, sequenced as
      parallel copies.
12. **Frames:** save only the callee-saved registers used; no frame
    pointer unless asked; spill slots coloured by interval.
13. **Block layout:** fall through to the likelier successor (loop
    bodies first, error paths last); align loop heads.
14. **Peephole:**
    - remove moves to self and jumps to the next block;
    - `xor r, r` for 0;
    - `test` for compare with 0.
15. **Encoding:** the assembler as now. Later, writing bytes directly
    instead of text, for compile speed.

Pony-specific things to keep or add:
- **Errors in the carry flag,** as now: cheap, and the allocator treats
  `jc` like any branch.
- **The context pointer** kept in one register across a behaviour.
- **Allocation fast paths inlined** (the size-class bitmap scan of
  `doc/runtime.md`).
- **Message sends whose tracing is known** at compile time traced
  inline. ponyc merges sends for the same reason (MergeMessageSend).

About 4,000–5,000 lines of Pony in all, beside what exists.

## 4. Measuring

**Builds compared:**
- ponyc (LLVM, release);
- hoof → LLVM IR → clang -O2, which separates hoof's front end from its
  back end;
- hoof native.

**Hold the runtime fixed.** Link all three against ponyc's libponyrt
first, so that only code generation differs. Later, run hoof's code on
hoof's runtime against libponyrt, so that only the runtime differs.

**Benchmarks** (in `bench/`, each printing a checksum so that results
are also checked):
- **calls and integers:** fib, Ackermann;
- **loops and arrays:** sieve, matrix multiply, n-body (floats),
  mandelbrot;
- **strings and collections:** building Strings, `Map` inserts and
  lookups, sorting;
- **allocation and GC:** binary-trees, many short-lived objects;
- **actors:** a ring passing a token, fan-out and fan-in, a million
  actors;
- **the macro test:** hoof checking and compiling its own source, the
  hoof binary built each of the three ways.

**What to report:**
- run time, best of 5;
- compile time;
- code size;
- the geometric mean of each build's time over ponyc's.

Target: native within 1.5 times ponyc overall, the QBE ballpark, first
reached on the micro benchmarks, then on hoof itself.

## 5. Runtime feedback

ponyc compiles ahead of time only: no profile-guided optimisation and
no JIT. It has nothing beyond coverage builds of its runtime. hoof
could do better in two steps.

**Profile-guided optimisation, ahead of time.**
- An instrumented build counts:
  - each block or edge;
  - the receiver types at each call through a trait or interface;
  - allocation sites, and which objects are sent in messages.
- A training run writes the counts, and the next compile uses them:
  - block layout and branch direction;
  - inlining at hot call sites only;
  - devirtualising a polymorphic call that is nearly always one type, as
    a type test and a direct call, with the general call kept as the
    fallback;
  - spill weights for the register allocator;
  - heap-to-stack at the sites that matter.
- Since hoof controls the whole pipeline, this is mostly bookkeeping,
  and hoof compiling hoof is a ready training run.

**Tiered compilation, HotSpot-like, later.** Pony makes it easier than
Java in two ways:
- **Behaviours run to completion, and an actor has no stack between
  them.** So a behaviour's code can be replaced at the dispatch
  boundary with no on-stack replacement, except for long loops inside
  one behaviour.
- **The program is closed.** It loads no code at run time, so nothing
  can invalidate an assumption about which types exist. Speculation is
  only about which types or values occur at a site, guarded by a test
  with the general path behind it, so it needs no deoptimisation
  machinery.

What it does need is the compiler in the running program, emitting to
executable memory, on threads competing with the workers. That costs
binary size, start-up time and complexity. So profile-guided
optimisation comes first, and tiering is worth trying once the native
back end is good.

## 6. Order of work

1. **Self-hosting through the LLVM path with libponyrt:**
   - the bitcast intrinsics;
   - default-argument lambdas over type parameters;
   - then whatever comes next.

   This gives the macro benchmark and a large correctness test early,
   and a hoof built by hoof must check and compile the same as a hoof
   built by ponyc.
2. **The benchmark harness** and the three-way table, run after every
   step below.
3. **Inlining.**
4. **Instruction selection on allocated registers, with full linear
   scan** (all registers, splitting, hints).
5. **SCCP, then GVN/GCM, CFG simplification, algebraic simplification.**
6. **Heap to stack and scalar replacement; devirtualisation.**
7. **Block layout and peephole.**
8. **Link with `ld` and libc**, then the runtime of `doc/runtime.md`
   stage by stage. Then hoof native on hoof's runtime, against ponyc on
   libponyrt, for the full comparison.

Each step is checked by the existing suites (`run-tests`, `run-checks`,
`run-asm`, the interpreter as the reference for IR passes) and by
hoof built by hoof compiling hoof to the same output.

## Status (December 2026)

`bench/` holds ten benchmarks and `tools/bench` times them against ponyc
0.78 (release, LLVM, libponyrt), both on two workers, each checked to
print the same.  First measurements, hoof's native back end on hoof's
runtime (best of one run; the machine is noisy, ±20%):

| bench | ponyc | hoof | ratio | in the previous table |
|---|---|---|---|---|
| binarytrees | 0.80 s | 2.0 s | 2.6 | 40 |
| fanout | 0.41 s | 0.55 s | 1.3 (0.8–1.3) | 2.0 (2–13) |
| fib | 0.09 s | 0.26 s | 2.7 | 2.8 |
| mandelbrot | 0.24 s | 0.42 s | 1.8 | 1.7 |
| maps | 1.1 s | 2.2 s | 2.0 (1.0–2.0) | 2.4 |
| nbody | 0.32 s | 0.85 s | 2.7 | 4.5 |
| ring | 1.8 s | 0.18 s | 0.1 | 2.2 |
| sieve | 0.39 s | 0.49 s | 1.3 | 3.6 |
| sort | 0.27 s | 0.35 s | 1.3 | 2.2 |
| strings | 0.32 s | 2.1 s | 6.7 | 18 |

Geometric mean 1.6 (best of five runs; the machine is noisy, so the
ratios move by ±30% between runs).  Done so far:
- an inliner (src/ir/inline.pony);
- linear scan over ten integer registers: the callee-saved five for
  values live across a call, and r10, r9, r8, rdi and rsi for the rest
  (templates keep rax, rcx, rdx and r11 as scratch); floats in
  xmm2–xmm14 where not live across a call.  128-bit values, system
  calls and memmove still go through memory;
- calls and parameters as one parallel move into and out of the
  argument registers; phi copies likewise;
- templates working on the allocated registers (three-operand lea and
  imul, base+offset addressing, compares at the operands' width);
- blocks in reverse postorder, empty jumps threaded, branches falling
  through; spill choice by uses weighted by loop depth;
- the runtime's scheduler, message pool and heap (doc/runtime.md,
  section 4 and the status), which account for most of the change in
  binarytrees, fanout, ring and strings;
- liveness on dense bit sets, and the compiler's passes, x86 and
  assembly a part per behaviour (hoof compiling itself with inlining
  needed 6 GB in one behaviour; now 2 GB).

Since then:
- a value live across calls (and nothing else that clobbers registers)
  may take a caller-saved register, saved before each call it spans and
  loaded after, when no callee-saved one is free;
- conversions take over a dying operand's register; `select` is cmov;
  multiplying, and unsigned dividing, by a power of two are shifts; the
  `_unsafe` word operations leave out the safe forms' checks;
- sqrt is sqrtsd, so floats stay in registers through it, and float
  arithmetic works in its result's register;
- reverse postorder visits a branch's last successor first, so a loop's
  body follows its condition and the exit comes after (before, a loop
  body's values had intervals spanning code laid out in between);
- functions of up to 40 instructions are always inlined (from 12);
- `pony_ctx` is one load of an ELF thread-local word (`hoof_tls`, from
  the `_Hoof.tls_get` intrinsic; local exec, `fs:hoof_tls@tpoff`, which
  the assembler writes as R_X86_64_TPOFF32), not pthread_getspecific;
- an actor's constructor polls for collection when none of the actor's
  fields needs tracing (strings did all its work in Main.create, and
  never collected: 1.2 GB where ponyc took 13 MB).

Then:
- live ranges with holes (one range per block a value is live in):
  linear scan keeps an interval in a hole inactive, and a register is
  free if no active interval has it and no inactive one with it meets
  the new one; positions step by four, so the point after a block
  (phi copies) and the point before the next differ;
- a phi and its operands hint each other's registers, and an operand of
  a binary operation or conversion that dies there hands its register
  to the result: a loop's induction variable and its increment share
  one, and the back edge's copy (and its block) goes;
- jumps and branches go past blocks that would only jump on;
- a ptradd used only as a load's or store's address folds into it;
- cttz and ctlz are bsf and bsr (the shims looped), popcount is done in
  parallel;
- after inlining, an object that doesn't escape and holds no references
  becomes a slot per field and then values (src/ir/sroa.pony), and a
  constructor of up to 120 instructions is inlined where its object is
  allocated; tiny functions are inlined past the depth.

Instructions run, one worker, reduced sizes, from the start of this
work to now: sieve 315M to 210M, sort 81M to 64M, nbody 114M to 94M, fib
17.5M to 15.5M, maps 441M to 381M, binarytrees 1.56G to 1.26G, strings
2.59G to 2.11G.

Then:
- an address used more than once (c + 32 + (w << 3), used by a load
  and a store) is one lea of base, index, scale and displacement, the
  additions and shift that make it folded in (as a load's or store's
  address already was);
- jump threading (src/ir/opt.pony, ThreadBranches): where `a and b` or
  `a or b` meets in a phi only a branch reads, each predecessor goes
  straight to the target its edge decides (a constant, or its own
  condition), and one that only jumps there branches on its value;
- a not-yet-used callee-saved register costs a save and a restore: a
  value used about twice (a parameter only passed on to a slow path)
  gives up its caller-saved register instead and stays in memory;
- the ctlz/cttz shims are never inlined, so the backend still sees the
  call it makes bsr or bsf (inlined, they were loops); nor is a method
  named ..._slow;
- a GC root's type with a viewpoint left in a type argument
  (`ArrayValues[String, this->Array[String] ref]`) is traced as its
  right side: the trace emitted nothing, and an array literal reached
  only through its loop iterator was freed under it.

Instructions run now: sieve 202M, sort 51M, nbody 77M, fib 15.0M, maps
283M, binarytrees 714M, strings 1.38G.

Identity of values of abstract types: `may_box` looks through a
viewpoint (`box->A`, as generic code has) and through unions of concrete
types, so `x is y` and `digestof` of a class held as `box->Instr` are a
compare and the address, not a call to $is.box; descriptors' byte 102
says what kind of box an object is (1 a number's, 2 a tuple's, 0 none),
so $is.box, $digestof.box and the tuple walks of an object that is no
box return at once instead of comparing its descriptor with every box
type's (which was a fifth of hoof compiling itself).

What limits it, from profiles and the generated code:
- **No splitting.**  An interval has one place for its
  whole life: a value used in a hot loop and live across a call on a
  cold path is either saved around that call or in memory throughout.
- **The allocator's hot path** (strings: still about 40% of its
  instructions) and the collector's tracing.

December 2026, measured by CPU time (`tools/bench` now times user plus
system time on one worker: ponyc 0.78.2 idles up to a second before it
exits, which wall-clock time counted against it):
- **GC polls only where a loop can allocate** (src/ir/opt.pony,
  IdlePolls): after inlining, a poll whose loop, other polls' blocks
  cut out, makes no call (every allocation is a call) is taken away.
  The inliner keeps `ponyint_gc_poll` a call so that it can be seen.
  mandelbrot 0.196 s to 0.173 s (ponyc 0.141 s).
- **Dynamic calls pass numbers as themselves** (src/gen/fn.pony,
  DynSig): a vtable slot is a method's name and arity and which of its
  result and parameters are machine words of which type at the call
  (`size/0|USize:`), and each type's entry converts for its method.
  Before, every number went through a vtable boxed: an allocation for
  each `seq.size()` through ReadSeq.  strings 0.585 s to 0.375 s (ponyc
  0.37 s).
- **Boxed tuples with nothing to trace** (a map's `(U64, U64)`) are
  marked without a visit through the visited set, and trace_object
  looks the page up once, marking the actor's own objects (opaque ones
  too) at once.  maps 1.95 s to 1.05 s (ponyc 0.53 s; the rest is
  collecting inside the one behaviour, which ponyc 0.78.2 doesn't do,
  for 136 MB at most against its 434 MB).
- **Functions nothing refers to are dropped** after the passes
  (UnusedFuncs, src/ir/passes.pony): kept are what is exported, and what
  a kept function calls or names, or a global (a descriptor, a vtable)
  names.  A function inlined everywhere, as the runtime's accessors and
  many small methods are, had its own copy emitted all the same:
  tests/run/tcpbulk's assembly was 245,000 lines, now 145,000.
