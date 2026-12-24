# hoof IR

hoof compiles a Pony program to its own intermediate representation
(IR), and the backends start from that: x86_64 and aarch64 code
generators that write assembly for the system's assembler.

This document describes the IR as it is now, its passes, and the
backends that read it.  It is small on purpose,
since every backend must implement all of it.

## Goals

- **Everything is explicit.**  By the time a program is in IR, Pony has
  gone: generics are monomorphised, methods are resolved or turned into
  vtable loads, objects are byte offsets, boxing is explicit, tracing
  and message sends are calls.  A backend needs no knowledge of Pony.
- **No OS and no C ABI assumptions.**  The IR talks to the runtime
  through named external functions (`pony_alloc`, `pony_sendv`, ...).
  Which runtime implements them (ponyc's libponyrt today, hoof's own
  libc-free runtime later) and how a call is made on a given OS and CPU
  is the backend's business.
- **Errors are control flow.**  Pony's `error` is not an exception in
  the IR: a call that may raise names the block to go to when it does.
  The backends use the carry flag: set by a function that raises,
  tested after a call that may.
- **One form, two uses.**  Lowering writes simple code (locals in stack
  slots, no phis), the way clang does.  Optimisation passes (mem2reg
  first) rewrite it into better code in the same IR.

## Types

Scalars:

| type | meaning |
|------|---------|
| `i1` | Bool |
| `i8` `i16` `i32` `i64` `i128` | integers; signedness is in the operations, not the type |
| `f32` `f64` | IEEE floating point |
| `ptr` | an address (64 bits) |

Aggregates, for tuples: `{t1, t2, ...}`, laid out as a C struct would
be.  Aggregates are values; `extract` and `insert` take them apart and
build them.

Sizes and alignments are the natural ones: `i1` and `i8` 1 byte, ...,
`i128` 16 bytes, `ptr` 8 bytes.  An aggregate is laid out member by
member, each at the next offset aligned for it, and padded to its
largest alignment.  Globals use the same rule.

## Values

An operand is either a **register** (`%7`, the result of exactly one
instruction or a parameter) or a **constant**:

- integers in decimal, possibly negative: `42`, `-1`;
- floating point as the hex of its IEEE double bits, `0x3FF0000000000000`
  (an `f32` constant is the double of the same value, as in LLVM);
- `null`; `undef`; `@name`, the address of a global or function.

## Functions

```
func @"Point.add"(ptr %0, ptr %1) -> ptr partial {
entry:
  ...
}
extern @pony_alloc(ptr, i64) -> ptr
extern @snprintf(ptr, i64, ptr, ...) -> i32
```

A function has typed parameters, a result type (none for no result),
and these flags:
- `partial`: it may raise an error;
- `export`: the name must be kept, as for `main`.

Its body is a list of blocks; the first is the entry block.  Each block
ends with exactly one terminator.

## Instructions

`%r = op type operands` for those with a result; the type is the result
type.

| instruction | meaning |
|-------------|---------|
| `add sub mul and or xor shl lshr ashr` | integer arithmetic (wrapping) |
| `udiv sdiv urem srem` | integer division; the divisor is never 0 (lowering guards it) |
| `fadd fsub fmul fdiv frem fneg` | floating point |
| `icmp eq/ne/ult/ule/ugt/uge/slt/sle/sgt/sge a, b` | integer or pointer comparison: `i1` |
| `fcmp oeq/une/olt/ole/ogt/oge a, b` | floating-point comparison: `i1` |
| `trunc zext sext fptosi fptoui sitofp uitofp fpext fptrunc ptrtoint bitcast v` | conversions to the result type |
| `select c, a, b` | `c ? a : b` |
| `slot T` | a stack slot for a `T`: `ptr` (entry block only) |
| `load T p, off` | load a `T` from `p + off` (`off` a constant byte offset) |
| `store T v, p, off` | store |
| `ptradd p, n` | `p + n`, `n` an `i64` byte count |
| `memmove dst, src, n` | copy `n` bytes |
| `extract agg, i` / `insert agg, v, i` | aggregates |
| `call T @f(args)` / `call T %fp(args)` | call; `T` may be absent |
| `phi T [v, label] ...` | SSA join (made by optimisation, not lowering) |

Terminators:

| terminator | meaning |
|------------|---------|
| `br label` | jump |
| `cbr c, then, else` | conditional jump |
| `switch v, default [k: label ...]` | multiway jump on an integer |
| `ret` / `ret T v` | return |
| `raise` | raise a Pony error out of this (partial) function |
| `unreachable` | can't happen |
| `call ... to normal else err` | a call that may raise: on return continue at `normal`; if it raised, at `err` |

Every call to a `partial` function must have an error edge, and
`raise` may only appear in a partial function.  Lowering sends the
error edge of a call that isn't inside a `try` to a block that
just raises again.  Backends may treat "error edge to a block holding
only `raise`" as "let the error propagate".

## Globals

```
global @"String.desc" const = { i32 3, i32 32, i64 0, ..., ptr @"String.trace", ... }
global @"bytes.1" const = { bytes "Hello\00" }
```

A global is a list of typed items laid out by the aggregate rule.
`bytes "..."` is a byte string (C-style escapes `\HH`).  Items may be
`@name` addresses.  Globals are `const` unless marked otherwise.

## The runtime interface

Objects, descriptors and messages follow ponyc's runtime ABI, so that
libponyrt can run hoof's code; hoof's own runtime will implement the
same functions.  Lowering uses these:

- memory: `pony_ctx`, `pony_alloc`, `pony_realloc`;
- actors: `pony_create`, `pony_alloc_msg`, `pony_sendv`,
  `pony_sendv_single`, `ponyint_become`;
- GC: `pony_gc_send`, `pony_gc_recv`, `pony_send_done`,
  `pony_recv_done`, `pony_trace`, `pony_traceknown`,
  `pony_traceunknown`;
- start-up: `pony_init`, `pony_start`, `pony_get_exitcode`, and
  `Main_runtime_override_defaults_oo`, which the program exports.

Layouts:
- **Objects:** a descriptor pointer, then the fields.  Actors have the
  runtime's 296 bytes between the two.
- **Descriptors:** ponyc's `pony_type_t`; the vtable starts at byte
  offset 120.
- **Messages:** `{i32 pool index, i32 id, ptr next, arguments...}`.

`main` is an ordinary exported IR function that calls the start-up
functions.

## Text form and tools

`hoof --emit ir -o out.hir PACKAGE` writes the IR as text, in the form
shown here.  The verifier runs after lowering and after the passes
(after every pass with `HOOF_VERIFY=1`).

## Passes

`src/ir/passes.pony` runs the pipeline, and the verifier after every
pass (`-O0` runs only the first):

1. **unreachable-blocks:** remove blocks the entry can't reach.
2. **mem2reg:** promote stack slots that are only loaded and stored
   whole to SSA registers.  Dominators use Cooper, Harvey and Kennedy's
   iterative algorithm; phis go at the iterated dominance frontiers;
   renaming walks the dominator tree.
3. **fold:** constant-fold integer operations, comparisons and
   extensions; remove phis whose incoming values are all the same;
   fold selects and branches on constants.
4. **unreachable-blocks** again, for the branches fold removed.
5. **dce:** remove instructions whose results are unused and that have
   no other effect.

Together these remove about a third of the instructions in the test
programs.

## The backends

`src/x86` and `src/a64` write GNU assembly, which the system's compiler
driver assembles and links with the C library; doc/backend.md describes
them.
