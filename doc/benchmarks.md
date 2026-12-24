# Benchmarks: what Pony's own work measures

What the Pony papers, ponyc's repository and the actor-benchmarking
literature use to measure message passing, scheduling and GC. These
become hoof's suite (`bench/`), so that hoof's runtime and compiler are
measured the way ponyc's were.

## 1. The papers

**Pony-ORCA (Clebsch, Blessing, Franco, Drossopoulou, 2015) and
Clebsch's thesis (2017, §7.2).**
- **Benchmarks:** four, three of them from the CAF benchmark suite
  (github.com/actor-framework/benchmarks):

  | Benchmark | Origin | Size | What it stresses |
  |---|---|---|---|
  | actor creation | CAF | 1,048,576 actors | actor and object collection; in the thesis, an interconnected tree of actors that can't be collected before the end, Pony's worst case |
  | mailbox | CAF | 100,000,000 messages | one highly contended mailbox |
  | mixed | CAF | not given | a heavy message load with brute-force factorisation of large integers |
  | GUPS (RandomAccess) | HPC Challenge | | random memory access, not written for actors |

- **Method:**
  - time over 1–12 cores;
  - averages of 100 runs;
  - normalised to Erlang on one core.
- **Compared:**
  - GUPS: against MPI only;
  - the rest: Erlang, Akka, CAF and Charm++.

**Orca: GC and type system co-design (OOPSLA 2017).** The fullest GC
evaluation.
- **Benchmarks:**

  | Benchmark | Origin | What it stresses |
  |---|---|---|
  | trees | GCBench and binary-trees | allocation, many short-lived objects, many messages, little sharing |
  | trees′ | variant of trees | far more actors and trees |
  | rings | | several rings passing a number round N times: message volume with little tracing |
  | heavyRing | written to stress Orca's weak point | a ring forwarding large mutable object graphs, so every message is traced deeply |
  | mailbox | CAF | one highly contended mailbox |
  | serverSim | | servers building a binary tree per request (depth 14 or 8), measuring jitter between completions, which exposes GC pauses |

- **Metrics:**
  - execution time split into stop-the-world GC, concurrent GC,
    mutator overhead (tracing) and mutator;
  - jitter;
  - maximum resident set;
  - counts of application, INC and DEC messages;
  - GC cycles.
- **Setup:**
  - Orca's defaults: an initial GC threshold of 2^14 bytes and a growth
    factor of 2;
  - Pony programs untuned;
  - 10 runs each;
  - core counts 4–64, restricted with numactl.
- **Findings worth reproducing:**
  - Orca scales better than C4 and Erlang on trees, trees′, rings and
    mailbox, with no stop-the-world time;
  - Orca's standard deviation is far smaller (trees on 4 cores: 0.233 s,
    against 3.537 s for Erlang and 35.459 s for C4);
  - on heavyRing at depth 16, tracing reached 21% of run time, and
    nearly vanished when the graphs were immutable;
  - trees, trees′, rings and mailbox sent no INC messages at all;
  - Orca used more memory than C4, since it collects only between
    behaviours and keeps reference-count tables;
  - with collection switched off, trees slowed down and scaled poorly.

**Run, Actor, Run (Blessing, Fernandez-Reyes, Yang, Drossopoulou,
Wrigstad; AGERE 2019).** Savina on Pony, Akka and CAF.
- **Setup:**
  - core counts 1 to 112;
  - median wall time per core count.
- **Savina programs:**
  - micro: big, count, chameneos, fib, fjcreate, fjthrput, ping pong,
    thread ring;
  - concurrency: bank transaction, logistic map, dining philosophers,
    bounded buffer, concurrent dictionary, concurrent sorted linked
    list, cigarette smokers, sleeping barber;
  - parallelism: trapezoid, recursive matrix multiply, sieve,
    quicksort, radix sort, filter bank.
- **What they found about Pony:**
  - ping pong and thread ring stay flat, as they should;
  - a small slowdown from 1 to 2 cores in some programs, from mailbox
    contention;
  - parallel speed-ups level off between 8 and 32 cores.

  More generally, many Savina programs behave alike once their
  parameters are tuned.
- **ChatApp:** they propose a single tunable benchmark, modelled on chat
  services:
  - clients, directories and chats;
  - knobs for turns, actors, work per client move, behaviour
    probabilities, clients per directory, message size and
    connectedness;
  - meant to show whether a workload is bound by memory, computation or
    messages.

**Implementations to borrow:**
- github.com/sblessing/pony-savina (Pony Savina);
- github.com/shamsimam/savina (original, Akka);
- github.com/woelke/savina (CAF).

## 2. ponyc's repository (main)

- **`examples/actors`:**
  - `message-ubench`: ponyc's own message-passing micro-benchmark;
    pingers in groups, coordinated by a leader with interval reports;
  - `mailbox`: many senders into one mailbox;
  - `mixed`: factorisation plus messages, as CAF's;
  - `ring`: rings of actors;
  - `spreader`: a binary tree of actor spawns that sums its results;
  - `yield`: the "lonely pony" scheduling case;
  - `counter`, `timers`.
- **`examples/benchmarks`:** `gups_basic`, `gups_opt`, `mandelbrot`,
  `n-body`.
- **`test/rt-stress`:** the runtime stress tests run in CI, for
  concurrency bugs rather than speed: `generative`, `reask-activation`,
  `suspend-drain`, `tcp-swarm`, `udp-swarm`.
- **`test/midbehavior-gc`:** ponyc main's new collection inside long
  behaviours: allocating loops, recursion, stack objects, unwinding.

All of these are Pony, so hoof can compile them directly. They are
correctness tests before they are benchmarks.

## 3. hoof's suite

| Area | Programs | Measures |
|---|---|---|
| messages | message-ubench, ping pong, thread ring, rings, mailbox | messages per second, per core count |
| scheduling | spreader, fjcreate/fjthrput, big, chameneos, yield, mixed | time and scaling, 1 to N cores |
| GC | trees, trees′, heavyRing (mutable and immutable), serverSim, actor creation (1,048,576) | time, maximum RSS, jitter, INC/DEC counts, GC cycles |
| compute | mandelbrot, n-body, GUPS, fib, sieve | code generation more than the runtime |
| macro | hoof checking and compiling itself; ChatApp | everything at once |

**Builds** (see `doc/backend.md` §4):
- ponyc on libponyrt;
- hoof's code on libponyrt, which compares code generation;
- hoof's code on hoof's runtime, which compares runtimes.

**Method, as the Orca paper:**
- 10 runs, mean and standard deviation (median as Savina);
- core counts swept;
- maximum RSS from `getrusage`;
- the runtime's own counters (messages, INC/DEC, collections) printed
  at exit under `HOOF_STATS=1`.

**Order:**
1. message-ubench, rings, mailbox, spreader and trees: the smallest set
   that covers messages, scheduling and GC;
2. heavyRing and serverSim, when the collector's tracing and pauses
   matter;
3. the Savina ports and ChatApp.
