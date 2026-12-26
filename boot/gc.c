/* boot/gc.c: a small mark-sweep collector for boot/rt.c.

   Conservative: any word on the C stack, in the registers, in a root
   registered with gc_root, or in a block being scanned that points into
   a live block (anywhere in it) keeps that block.  Blocks come in size
   classes from 256 KiB pages; bigger ones get pages of their own.  A
   page table (address >> 18 to page) finds a word's block.  Blocks
   allocated with scan = 0 (string bytes) aren't looked into.

   A collection runs when as much has been allocated since the last as
   was live after it, and at least 64 MiB (PONY2C_GC_MIN MiB: 0 to
   collect at every allocation, for testing). */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <setjmp.h>
#include <stdio.h>

#define PAGE_SHIFT 18
#define PAGE ((size_t)1 << PAGE_SHIFT)
#define MAXBLOCKS (PAGE / 32)

typedef struct Page {
  struct Page *next;
  size_t size;          /* block size, or 0 for a big block */
  size_t big;           /* a big block's size */
  uint32_t nblocks, first;
  uint8_t scan_big, mark_big;
  uint8_t alloc[MAXBLOCKS / 8], mark[MAXBLOCKS / 8], scan[MAXBLOCKS / 8];
} Page;

#define HDR ((sizeof(Page) + 15) & ~(size_t)15)

/* Block sizes: multiples of 16 (a value's alignment), from 32 (an
   object's header and one field); between powers of two, steps of a
   quarter and a half, so a block wastes at most about a quarter of
   itself.  The largest is a quarter of a page, so a page holds at least
   three blocks; anything bigger gets pages of its own. */
static const size_t sizes[] = {
  32, 48, 64, 80, 96, 128, 160, 192, 256, 320, 384, 512, 640, 768, 1024,
  1280, 1536, 2048, 2560, 3072, 4096, 5120, 6144, 8192, 10240, 12288,
  16384, 20480, 24576, 32768, 40960, 49152, 65536 };
#define NCLASS (sizeof sizes / sizeof sizes[0])

static void *freelist[NCLASS];
static Page *pages, *bigs;
static uintptr_t lo = UINTPTR_MAX, hi;
static size_t since, threshold = (size_t)64 << 20, least = (size_t)64 << 20, live;
static void *stack_base;

/* Roots: places outside the heap that hold references. */
static struct { void *p; size_t n; } *roots;
static size_t nroots, caproots;

/* The page table: open addressing on the page number. */
static uintptr_t *tkeys;
static Page **tvals;
static size_t tcap, tcount;

static void *xmalloc(size_t n) {
  void *p = malloc(n);
  if (!p) { fputs("out of memory\n", stderr); exit(2); }
  return p;
}

/* A page number's slot.  The multiplier is 2^64 divided by the golden
   ratio (as in Fibonacci hashing), an odd number: multiplying by it
   permutes the low bits and scatters them, so neighbouring pages, the
   usual case, land in different slots spread over the table. */
static size_t slot(uintptr_t k) { return (size_t)(k * 0x9E3779B97F4A7C15ULL) & (tcap - 1); }

static void tput(uintptr_t k, Page *v);
static void tgrow(void) {
  uintptr_t *ok = tkeys; Page **ov = tvals; size_t oc = tcap;
  tcap = tcap ? tcap * 2 : 1024;
  tkeys = xmalloc(tcap * sizeof *tkeys); tvals = xmalloc(tcap * sizeof *tvals);
  memset(tkeys, 0, tcap * sizeof *tkeys);
  tcount = 0;
  for (size_t i = 0; i < oc; i++) if (ok[i]) tput(ok[i], ov[i]);
  free(ok); free(ov);
}

static void tput(uintptr_t k, Page *v) {
  if ((tcount + 1) * 2 > tcap) tgrow();
  size_t i = slot(k);
  while (tkeys[i] && tkeys[i] != k) i = (i + 1) & (tcap - 1);
  if (!tkeys[i]) tcount++;
  tkeys[i] = k; tvals[i] = v;
}

static Page *tget(uintptr_t k) {
  if (!tcap) return NULL;
  size_t i = slot(k);
  while (tkeys[i]) { if (tkeys[i] == k) return tvals[i]; i = (i + 1) & (tcap - 1); }
  return NULL;
}

/* Deleting from open addressing: the entries after it put back. */
static void tdel(uintptr_t k) {
  size_t i = slot(k);
  while (tkeys[i] && tkeys[i] != k) i = (i + 1) & (tcap - 1);
  if (!tkeys[i]) return;
  tkeys[i] = 0; tcount--;
  for (size_t j = (i + 1) & (tcap - 1); tkeys[j]; j = (j + 1) & (tcap - 1)) {
    uintptr_t kk = tkeys[j]; Page *vv = tvals[j];
    tkeys[j] = 0; tcount--;
    tput(kk, vv);
  }
}

static void *pagealloc(size_t n) {
  void *p = NULL;
  if (posix_memalign(&p, PAGE, n)) { fputs("out of memory\n", stderr); exit(2); }
  uintptr_t a = (uintptr_t)p;
  if (a < lo) lo = a;
  if (a + n > hi) hi = a + n;
  return p;
}

#define BIT(m, i) (((m)[(i) >> 3] >> ((i) & 7)) & 1)
#define SET(m, i) ((m)[(i) >> 3] |= (uint8_t)(1 << ((i) & 7)))
#define CLR(m, i) ((m)[(i) >> 3] &= (uint8_t)~(1 << ((i) & 7)))

static void newpage(int c) {
  Page *pg = pagealloc(PAGE);
  memset(pg, 0, HDR);
  pg->size = sizes[c];
  pg->first = (uint32_t)HDR;
  pg->nblocks = (uint32_t)((PAGE - HDR) / sizes[c]);
  pg->next = pages; pages = pg;
  tput((uintptr_t)pg >> PAGE_SHIFT, pg);
  for (uint32_t i = pg->nblocks; i-- > 0;) {
    void **b = (void **)((char *)pg + pg->first + i * pg->size);
    *b = freelist[c]; freelist[c] = b;
  }
}

static void collect(void);

void gc_init(void *base) {
  const char *m = getenv("PONY2C_GC_MIN");
  if (m) threshold = least = (size_t)atol(m) << 20;
  stack_base = base;
}

void gc_root(void *p, size_t n) {
  if (nroots == caproots) {
    caproots = caproots ? caproots * 2 : 64;
    void *r = realloc(roots, caproots * sizeof *roots);
    if (!r) { fputs("out of memory\n", stderr); exit(2); }
    roots = r;
  }
  roots[nroots].p = p; roots[nroots].n = n; nroots++;
}

void *gc_alloc(size_t n, int scan) {
  if (n == 0) n = 1;
  since += n;
  if (since >= threshold && stack_base) collect();
  if (n > sizes[NCLASS - 1]) {
    size_t total = (HDR + n + PAGE - 1) & ~(PAGE - 1);
    Page *pg = pagealloc(total);
    memset(pg, 0, HDR);
    pg->big = n; pg->scan_big = (uint8_t)scan;
    pg->next = bigs; bigs = pg;
    for (size_t o = 0; o < total; o += PAGE) tput(((uintptr_t)pg + o) >> PAGE_SHIFT, pg);
    void *b = (char *)pg + HDR;
    memset(b, 0, n);
    return b;
  }
  int c = 0;
  while (sizes[c] < n) c++;
  if (!freelist[c]) newpage(c);
  void **b = freelist[c];
  freelist[c] = *b;
  Page *pg = (Page *)((uintptr_t)b & ~(PAGE - 1));
  uint32_t i = (uint32_t)(((char *)b - (char *)pg - pg->first) / pg->size);
  SET(pg->alloc, i);
  if (scan) SET(pg->scan, i); else CLR(pg->scan, i);
  memset(b, 0, pg->size);
  return b;
}

/* ---- Marking ---- */

static void **mstack;
static size_t msp, mcap;

static void push(void *b, size_t n) {
  if (msp + 2 > mcap) {
    mcap = mcap ? mcap * 2 : 4096;
    void **m = realloc(mstack, mcap * sizeof *mstack);
    if (!m) { fputs("out of memory\n", stderr); exit(2); }
    mstack = m;
  }
  mstack[msp++] = b; mstack[msp++] = (void *)n;
}

/* A word that may point into a block: mark the block. */
static void mark(uintptr_t w) {
  if (w < lo || w >= hi) return;
  Page *pg = tget(w >> PAGE_SHIFT);
  if (!pg) return;
  if (pg->size == 0) {
    char *b = (char *)pg + HDR;
    if (w < (uintptr_t)b || w >= (uintptr_t)b + pg->big || pg->mark_big) return;
    pg->mark_big = 1;
    live += pg->big;
    if (pg->scan_big) push(b, pg->big);
    return;
  }
  uintptr_t start = (uintptr_t)pg + pg->first;
  if (w < start) return;
  uint32_t i = (uint32_t)((w - start) / pg->size);
  if (i >= pg->nblocks || !BIT(pg->alloc, i) || BIT(pg->mark, i)) return;
  SET(pg->mark, i);
  live += pg->size;
  if (BIT(pg->scan, i)) push((void *)(start + i * pg->size), pg->size);
}

static void scanrange(void *p, size_t n) {
  uintptr_t *w = (uintptr_t *)(((uintptr_t)p + sizeof(uintptr_t) - 1) & ~(sizeof(uintptr_t) - 1));
  uintptr_t *e = (uintptr_t *)((uintptr_t)p + n);
  for (; w + 1 <= e; w++) mark(*w);
}

static void drain(void) {
  while (msp) {
    size_t n = (size_t)mstack[--msp];
    void *b = mstack[--msp];
    scanrange(b, n);
  }
}

static void __attribute__((noinline)) markstack(void) {
  jmp_buf regs;   /* the callee-saved registers, on the stack */
  setjmp(regs);
  volatile char here = 0;
  char *top = (char *)&here, *base = stack_base;
  if (top > base) { char *t = top; top = base; base = t; }
  scanrange(top, (size_t)(base - top));
  scanrange(&regs, sizeof regs);
}

/* ---- Sweeping ---- */

static void sweep(void) {
  for (size_t c = 0; c < NCLASS; c++) freelist[c] = NULL;
  Page **pp = &pages;
  while (*pp) {
    Page *pg = *pp;
    int any = 0;
    for (uint32_t i = 0; i < pg->nblocks; i++) {
      if (BIT(pg->alloc, i) && !BIT(pg->mark, i)) CLR(pg->alloc, i);
      if (BIT(pg->alloc, i)) any = 1;
    }
    memset(pg->mark, 0, sizeof pg->mark);
    if (!any) {
      *pp = pg->next;
      tdel((uintptr_t)pg >> PAGE_SHIFT);
      free(pg);
      continue;
    }
    int c = 0;
    while (sizes[c] != pg->size) c++;
    for (uint32_t i = pg->nblocks; i-- > 0;)
      if (!BIT(pg->alloc, i)) {
        void **b = (void **)((char *)pg + pg->first + i * pg->size);
        *b = freelist[c]; freelist[c] = b;
      }
    pp = &pg->next;
  }
  pp = &bigs;
  while (*pp) {
    Page *pg = *pp;
    if (!pg->mark_big) {
      *pp = pg->next;
      size_t total = (HDR + pg->big + PAGE - 1) & ~(PAGE - 1);
      for (size_t o = 0; o < total; o += PAGE) tdel(((uintptr_t)pg + o) >> PAGE_SHIFT);
      free(pg);
      continue;
    }
    pg->mark_big = 0;
    pp = &pg->next;
  }
}

static void collect(void) {
  live = 0;
  markstack();
  for (size_t i = 0; i < nroots; i++) scanrange(roots[i].p, roots[i].n);
  drain();
  sweep();
  since = 0;
  threshold = live > least ? live : least;
  if (getenv("PONY2C_GC_TRACE"))
    fprintf(stderr, "gc: %zu MiB live\n", live >> 20);
}
