# Shared rules

The typing rules hoof shares with Shanks, cl-shanks and schanks live in
**spec/pony-0.78.2/pony-0.78.2.rules**, part of the description of Pony
0.78.2 whose home is pony-semantics
(https://github.com/macdice/pony-semantics), of which each keeps an
identical copy (spec/, with its own README: the goals, grammar,
messages, platforms, packages and the conformance suite).  hoof never
edits its copy: a change is made there.  `tools/sync-spec [CHECKOUT]`
copies it (cloning pony-semantics if no checkout is given), notes the
commit in spec/SOURCE and regenerates cap_rules.pony; `./run-rules` and
`tools/conformance` then check it.  The trace of a checker's operations
that run-rules replays, which pony-semantics doesn't keep, is
rules/pony-0.78.2.trace.xz.  The format is specified in
spec/rules-format-4.md; this note only says how hoof uses it.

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
  `replay-judgments spec/pony-0.78.2/pony-0.78.2.rules < TRACE`.  `./run-rules`
  runs it (on rules/pony-0.78.2.trace.xz, or `TRACE=FILE`) and `tools/replay-trace` (hoof's own operations on
  capabilities and types) after the goals.
- **tools/rules-goals** — runs every goal of the goals file through the
  interpreter: `cat spec/pony-0.78.2/pony-0.78.2.rules spec/pony-0.78.2/pony-0.78.2.goals | rules-goals`.
- **tools/rules2pony** — writes judgments as Pony methods of a primitive.
  It reads a host file, then the rule file:
  `cat rules/hoof.host spec/pony-0.78.2/pony-0.78.2.rules | rules2pony > src/sema/cap_rules.pony`.
- **tools/check-cap-rules** — asks the generated `CapRules` every goal
  (they must all agree).

The tools are built by hoof itself with `--unchecked` (proto-pony: no
type checking, so a type mistake is a crash rather than an error).
`make rules` regenerates; `./run-rules` checks it all.  Being plain
Pony, they build with any Pony compiler: ponyc, or hawk's translator
(`boot/pony2c.awk`, with `src/rules`, `src/sexp`, `src/syntax` and
collections) for regenerating the rules with no Pony compiler at all;
each gives the same `cap_rules.pony` (the CI checks hawk's).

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

The rules are ponyc 0.78.2's (spec/pony-0.78.2, from pony-semantics,
kept in step by tools/sync-spec).  tools/conformance runs hoof's checker over the
shared conformance suite, ponyc's own type-checker tests among them,
each with ponyc's verdict: hoof gives the same on 1,794 of 1,824
programs.  `tools/build-ponyc.sh [REF [DIR]]` builds a ponyc (a tag, or
main) on apt.llvm.org's LLVM 23, for a reference.
