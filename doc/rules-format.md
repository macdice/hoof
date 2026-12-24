# Shared rules

The typing rules hoof and Shanks share live in **spec/pony-0.78.2/pony-0.78.2.rules**,
part of the specification of Pony 0.78.2 that Shanks
(https://github.com/macdice/shanks), schanks and hoof each keep an
identical copy of (spec/pony-0.78.2, with its own README: the goals,
grammar, trace, messages, platforms, packages and the conformance
suite).  `tools/sync-spec [SHANKS-CHECKOUT]` copies it (cloning Shanks
if no checkout is given), notes the commit in spec/SOURCE and
regenerates cap_rules.pony; `./run-rules` and `tools/conformance` then
check it.  The format is specified in spec/pony-0.78.2/rules-format-4.md;
this note only says how hoof uses it.

## Pieces

- **src/sexp** — an S-expression reader and printer (symbols in any
  script, so `≤ₜ`, `κ′`, `▷`; strings; integers; dotted lists).
- **src/rules** — an interpreter for the format: loads `vocabulary`,
  `literals`, `operation` and `judgment` forms and answers a judgment
  for given inputs by trying its rules in order (patterns with `_`,
  `or`, `@`, dotted tails; premises `when`/`if`, `≡`, `¬`, `∀`, `∃`,
  `do`, `expect`, `with` (parts of Γ given values through the host's
  `gamma` and `set-gamma`, put back however the premises end), judgment
  premises; the whole expression vocabulary, with `fn` and `function`
  as values for `map`, `filter`, `any` and the like).  A judgment
  flagged `cached` has its outputs remembered.  Operations — `helpers`
  of a judgment — are asked of a `Host`.
- **tools/replay-judgments** — asks the interpreter, with no host, the
  judgment calls in a trace from Shanks's `tools/ops-trace.el` whose
  results depend on their arguments alone, and compares:
  `replay-judgments spec/pony-0.78.2/pony-0.78.2.rules < TRACE`.  `TRACE=FILE
  ./run-rules` runs it and `tools/replay-trace` (hoof's own operations on
  capabilities and types) after the goals.
- **tools/rules-goals** — runs every goal of the goals file through the
  interpreter: `cat spec/pony-0.78.2/pony-0.78.2.rules spec/pony-0.78.2/pony-0.78.2.goals | rules-goals`.
- **tools/rules2pony** — writes judgments as Pony methods of a primitive.
  It reads a host file, then the rule file:
  `cat rules/hoof.host spec/pony-0.78.2/pony-0.78.2.rules | rules2pony > src/sema/cap_rules.pony`.
- **tools/check-cap-rules** — asks the generated `CapRules` every goal
  (they must all agree) and compares `Caps` with ponyc 0.61's tables.

The tools are built by hoof itself with `--unchecked` (proto-pony: no
type checking, so a type mistake is a crash rather than an error).
`make rules` regenerates; `./run-rules` checks it all.

## The host file

rules/hoof.host says how a rule file becomes hoof's Pony:

    (target NAME "doc")       the primitive the judgments become methods of
    (value TYPE)              the Pony type of every position (atoms only)
    (literal SYMBOL "EXPR")   the Pony expression for a literal symbol
    (provided JUDGMENT "F")   a judgment the host writes itself, as the
                              Pony function F (outputs: a tuple or None)
    (generate JUDGMENT ...)   the judgments to write

A judgment becomes a method named by its `ascii-name` (`-` → `_`): ins
are parameters, a judgment with outs returns a tuple or `None`, one
without returns `Bool`.  Each rule becomes a private method and the
judgment tries them in order.  Judgments with helpers aren't written:
rules2pony covers the capability judgments, ≤ₜ, and ⊑ ▷ ⊓ with their
cores ⊑ⁿ ▷ⁿ ⊓ⁿ (each normalises its inputs with ≐, then asks its core),
and ⇝.  ≐ has rules for type parameters' series of capabilities, which
hoof doesn't have, so the host provides it: `Caps.cap_norm`
(src/sema/caps.pony).  tools/rules-goals's host answers ≐'s operations
the same way (nothing is a series).

## Versions

The rules follow ponyc's main branch (after 0.78.2): Shanks's
tools/ponyc-cap-goals compiles ponyc's own capability functions and
finds all 3,509 goals of ⊑, ⊓, ▷ and ⇝ agree.  Against the 0.78.0
release, 50 differ (main refuses any ephemeral capability in ⊓, and
reads ephemeral iso and trn fields through iso and trn as ephemeral).
Against ponyc 0.61's tables, which hoof's run tests were first written
against, 38 differ (0.78 adapts through iso and trn origins by
extraction, George Steed's rules); run-rules lists them.

`tools/build-ponyc.sh [REF [DIR]]` builds a ponyc (a tag, or main) on
apt.llvm.org's LLVM 23.  `tools/ponyc-truth` runs hoof on the
type-checker tests of that ponyc's sources (extracted by
tools/extract-ponyc-tests.py), with its own builtin package; their
expectations are that ponyc's own verdicts (`tools/ponyc-truth`, which
runs it through type checking: some tests stop at an earlier pass, such
as refer, and expect less).  On ponyc main's 3,342 programs hoof
accepts 90% of those ponyc accepts and rejects 73% of those it rejects (with the same message in 734).
