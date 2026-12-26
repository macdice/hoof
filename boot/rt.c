/* boot/rt.c: the runtime of Pony translated to C by boot/pony2c.awk:
   values, numbers, strings, arrays, errors and a behaviour queue.
   Methods of builtin values are B_NAME(self, n, args); the translator
   finds them by that signature at a line's start, and sends a method
   its program doesn't define for a value to them. */
#include "rt.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

V NONE = {T_NONE}, TRUE_ = {T_BOOL, 0, {.u = 1}}, FALSE_ = {T_BOOL};
V UNSET = {T_UNSET};
jmp_buf *rt_jb;

/* Methods every program has (the translator makes them). */
V M_add(V, int, V *);
V M_sub(V, int, V *);
V M_mul(V, int, V *);
V M_div(V, int, V *);
V M_rem(V, int, V *);
V M_mod(V, int, V *);
V M_eq(V, int, V *);
V M_ne(V, int, V *);
V M_lt(V, int, V *);
V M_le(V, int, V *);
V M_gt(V, int, V *);
V M_ge(V, int, V *);
V M_string(V, int, V *);
V M_neg(V, int, V *);
V M_op_not(V, int, V *);
V M_op_and(V, int, V *);
V M_op_or(V, int, V *);
V M_op_xor(V, int, V *);
V M_shl(V, int, V *);
V M_shr(V, int, V *);
V M_has_next(V, int, V *);
V M_next(V, int, V *);
V M_apply(V, int, V *);
static V M_apply_rt(V f, V x, V y) {
  V b[2] = {x, y};
  return M_apply(f, 2, b);
}

/* The heap: boot/gc.c's collector.  String bytes aren't scanned. */
static void *xbytes(size_t n) { return gc_alloc(n, 0); }

static void *xalloc(size_t n) { return gc_alloc(n, 1); }

void rt_fail(const char *what, V v) {
  fprintf(stderr, "pony2c runtime: %s (%s)\n", what, rt_name(v));
  exit(3);
}

void rt_error(void) {
  if (!rt_jb) {
    fputs("pony2c runtime: error outside try\n", stderr);
    exit(3);
  }
  longjmp(*rt_jb, 1);
}

/* ---- Numbers ---- */

static int is_signed(uint32_t t) {
  return t >= T_I8 && t <= T_ILONG;
}
static int is_float(uint32_t t) {
  return t == T_F32 || t == T_F64 || t == T_LITF;
}
static int is_num(uint32_t t) {
  return t >= T_U8 && t <= T_LITF;
}
int rt_is_int(V v) {
  return (v.t >= T_U8 && v.t <= T_ILONG) || v.t == T_LIT;
}

static int bits(uint32_t t) {
  switch (t) {
  case T_U8:
  case T_I8:
    return 8;
  case T_U16:
  case T_I16:
    return 16;
  case T_U32:
  case T_I32:
    return 32;
  case T_U64:
  case T_I64:
  case T_USIZE:
  case T_ISIZE:
  case T_ULONG:
  case T_ILONG:
    return 64;
  default:
    return 128;
  }
}

/* A number's bits: the word, or (big set) a box of 128 bits. */
static u128 W(V v) {
  if (v.big)
    return *(u128 *)v.v.p;
  if (is_signed(v.t) || v.t == T_LIT)
    return (u128)(i128)v.v.i;
  return (u128)v.v.u;
}

/* A number of type t from bits already wrapped to its width: in the
   word when they fit (as signed for signed types and literals), else
   boxed. */
static V mkw(uint32_t t, u128 w) {
  V r = {0};
  r.t = t;
  r.big = 0;
  int fits = (is_signed(t) || t == T_LIT)
                 ? ((i128)w >= INT64_MIN && (i128)w <= INT64_MAX)
                 : (w >> 64) == 0;
  if (fits) {
    r.v.u = (uint64_t)w;
  } else {
    u128 *b = gc_alloc(sizeof(u128), 0);
    *b = w;
    r.big = 1;
    r.v.p = b;
  }
  return r;
}

/* A number of type t from its bits, wrapped to its width. */
static V norm(uint32_t t, u128 w) {
  V r = {0};
  r.t = t;
  int b = bits(t);
  if (b < 128) {
    u128 m = ((u128)1 << b) - 1;
    w &= m;
    if (is_signed(t) && (w >> (b - 1)) & 1)
      w |= ~m;
  }
  return mkw(t, w);
}

V rt_num(uint32_t t, u128 w) {
  return norm(t, w);
}
V rt_lit(int64_t i) {
  return mkw(T_LIT, (u128)(i128)i);
}
V rt_litu(uint64_t u) {
  return mkw(T_LIT, (u128)u);
}
V rt_litf(double f) {
  V r = {0};
  r.t = T_LITF;
  r.v.f = f;
  return r;
}
V rt_bool(int b) {
  return b ? TRUE_ : FALSE_;
}
V rt_type(uint32_t t) {
  V r = {0};
  r.t = T_TYPE;
  r.v.u = t;
  return r;
}

static double as_f(V v) {
  if (is_float(v.t))
    return v.v.f;
  if (is_signed(v.t) || v.t == T_LIT)
    return (double)(i128)W(v);
  return (double)W(v);
}

V rt_conv(V v, uint32_t t) {
  if (!is_num(v.t) || v.t == t)
    return v;
  if (t == T_F64 || t == T_F32 || t == T_LITF) {
    V r = {0};
    r.t = t;
    r.v.f = as_f(v);
    if (t == T_F32)
      r.v.f = (float)r.v.f;
    return r;
  }
  if (!is_num(t) || t == T_LIT)
    return v;
  if (is_float(v.t)) {
    double f = v.v.f;
    if (f != f)
      return norm(t, 0);
    return norm(t, is_signed(t) ? (u128)(i128)f : (f < 0 ? 0 : (u128)f));
  }
  return norm(t, W(v));
}

/* The type two numbers meet at: a typed one's, else a literal's. */
static uint32_t meet(V a, V b) {
  if (a.t != T_LIT && a.t != T_LITF)
    return a.t;
  if (b.t != T_LIT && b.t != T_LITF)
    return b.t;
  return (a.t == T_LITF || b.t == T_LITF) ? T_LITF : T_LIT;
}

static int num2(V *a, V *b) {
  if (!is_num(a->t) || !is_num(b->t))
    return 0;
  uint32_t t = meet(*a, *b);
  *a = rt_conv(*a, t);
  *b = rt_conv(*b, t);
  return 1;
}

static int lt128(V a, V b) {
  if (is_float(a.t))
    return a.v.f < b.v.f;
  if (is_signed(a.t) || a.t == T_LIT)
    return (i128)W(a) < (i128)W(b);
  return W(a) < W(b);
}

#define ARITH(name, fop, iop, meth)                                            \
  V rt_##name(V a, V b) {                                                      \
    if (num2(&a, &b)) {                                                        \
      if (is_float(a.t)) {                                                     \
        V r = {0};                                                                   \
        r.t = a.t;                                                             \
        r.v.f = fop;                                                           \
        if (a.t == T_F32)                                                      \
          r.v.f = (float)r.v.f;                                                \
        return r;                                                              \
      }                                                                        \
      return norm(a.t, iop);                                                   \
    }                                                                          \
    return meth(a, 1, &b);                                                     \
  }
ARITH(add, a.v.f + b.v.f, W(a) + W(b), M_add)
ARITH(sub, a.v.f - b.v.f, W(a) - W(b), M_sub)
ARITH(mul, a.v.f *b.v.f, W(a) *W(b), M_mul)

V rt_div(V a, V b) {
  if (!num2(&a, &b))
    return M_div(a, 1, &b);
  if (is_float(a.t)) {
    V r = {0};
    r.t = a.t;
    r.v.f = a.v.f / b.v.f;
    return r;
  }
  if (W(b) == 0)
    return norm(a.t, 0);
  if (is_signed(a.t) || a.t == T_LIT) {
    i128 x = (i128)W(a), y = (i128)W(b);
    if (y == -1)
      return norm(a.t, (u128)(-x));
    return norm(a.t, (u128)(x / y));
  }
  return norm(a.t, W(a) / W(b));
}

V rt_rem(V a, V b) {
  if (!num2(&a, &b))
    return M_rem(a, 1, &b);
  if (is_float(a.t)) {
    V r = {0};
    r.t = a.t;
    double x = a.v.f, y = b.v.f;
    r.v.f = y == 0 ? 0 : x - y * (double)(int64_t)(x / y);
    return r;
  }
  if (W(b) == 0)
    return norm(a.t, 0);
  if (is_signed(a.t) || a.t == T_LIT) {
    i128 x = (i128)W(a), y = (i128)W(b);
    if (y == -1)
      return norm(a.t, 0);
    return norm(a.t, (u128)(x % y));
  }
  return norm(a.t, W(a) % W(b));
}

V rt_mod(V a, V b) {
  if (!num2(&a, &b))
    return M_mod(a, 1, &b);
  V r = rt_rem(a, b);
  if ((is_signed(a.t) || a.t == T_LIT) && W(r) != 0 &&
      (((i128)W(r) < 0) != ((i128)W(b) < 0)))
    r = rt_add(r, b);
  return r;
}

V rt_shl(V a, V b) {
  if (!is_num(a.t))
    return M_shl(a, 1, &b);
  /* A count of the width or more is the width less one, as ponyc's. */
  u128 s = W(b);
  if (s >= (u128)bits(a.t))
    s = bits(a.t) - 1;
  return norm(a.t, W(a) << s);
}

V rt_shr(V a, V b) {
  if (!is_num(a.t))
    return M_shr(a, 1, &b);
  u128 s = W(b);
  int bt = bits(a.t);
  if (s >= (u128)bt)
    s = bt - 1;
  if (is_signed(a.t) || a.t == T_LIT)
    return norm(a.t, (u128)((i128)W(a) >> s));
  return norm(a.t, W(a) >> s);
}

#define BITOP(name, op, meth)                                                  \
  V rt_##name(V a, V b) {                                                      \
    if (a.t == T_BOOL && b.t == T_BOOL)                                        \
      return rt_bool((int)(a.v.u op b.v.u));                                   \
    if (num2(&a, &b))                                                          \
      return norm(a.t, W(a) op W(b));                                        \
    return meth(a, 1, &b);                                                     \
  }
BITOP(and, &, M_op_and)
BITOP(or, |, M_op_or)
BITOP(xor, ^, M_op_xor)

static int streq(V a, V b);
static int strlt(V a, V b);

V rt_eq(V a, V b) {
  if (num2(&a, &b))
    return rt_bool(is_float(a.t) ? a.v.f == b.v.f : W(a) == W(b));
  if (a.t == T_BOOL || a.t == T_NONE || b.t == T_NONE || a.t == T_TYPE)
    return rt_bool(a.t == b.t && a.v.u == b.v.u);
  if (a.t == T_OBJ && a.v.o->cls == C_STRING)
    return rt_bool(b.t == T_OBJ && b.v.o->cls == C_STRING && streq(a, b));
  return M_eq(a, 1, &b);
}
V rt_ne(V a, V b) {
  V x = a, y = b;
  if (num2(&x, &y) && is_float(x.t)) /* NaN != anything is false */
    return rt_bool(x.v.f < y.v.f || x.v.f > y.v.f);
  return rt_bool(!rt_truthy(rt_eq(a, b)));
}

V rt_lt(V a, V b) {
  if (num2(&a, &b))
    return rt_bool(lt128(a, b));
  if (a.t == T_OBJ && a.v.o->cls == C_STRING)
    return rt_bool(strlt(a, b));
  return M_lt(a, 1, &b);
}
V rt_gt(V a, V b) {
  if (num2(&a, &b))
    return rt_bool(lt128(b, a));
  if (a.t == T_OBJ && a.v.o->cls == C_STRING)
    return rt_bool(strlt(b, a));
  return M_gt(a, 1, &b);
}
V rt_le(V a, V b) {
  if (num2(&a, &b)) /* (with a NaN, false) */
    return rt_bool(is_float(a.t) ? a.v.f <= b.v.f : !lt128(b, a));
  if (a.t == T_OBJ && a.v.o->cls == C_STRING)
    return rt_bool(!strlt(b, a));
  return M_le(a, 1, &b);
}
V rt_ge(V a, V b) {
  if (num2(&a, &b))
    return rt_bool(is_float(a.t) ? a.v.f >= b.v.f : !lt128(a, b));
  if (a.t == T_OBJ && a.v.o->cls == C_STRING)
    return rt_bool(!strlt(a, b));
  return M_ge(a, 1, &b);
}

V rt_neg(V a) {
  if (is_float(a.t)) {
    a.v.f = -a.v.f;
    return a;
  }
  if (is_num(a.t))
    return norm(a.t, -W(a));
  return M_neg(a, 0, NULL);
}

V rt_not(V a) {
  if (a.t == T_BOOL)
    return rt_bool(!a.v.u);
  if (is_num(a.t))
    return norm(a.t, ~W(a));
  return M_op_not(a, 0, NULL);
}

int rt_truthy(V v) {
  if (v.t != T_BOOL)
    rt_fail("not a Bool", v);
  return v.v.u != 0;
}

uint32_t rt_cls(V v) {
  return v.t == T_OBJ ? v.v.o->cls : v.t;
}

V rt_is(V a, V b) {
  if (a.t != b.t)
    return FALSE_;
  if (a.t == T_OBJ)
    return rt_bool(a.v.o == b.v.o);
  if (is_num(a.t) && !is_float(a.t))
    return rt_bool(W(a) == W(b));
  return rt_bool(a.v.u == b.v.u);
}

/* ---- Objects and tuples ---- */

V rt_obj(uint32_t cls, uint32_t nf) {
  Obj *o = xalloc(sizeof(Obj) + nf * sizeof(V));
  o->cls = cls;
  o->n = nf;
  for (uint32_t i = 0; i < nf; i++)
    o->f[i] = NONE;
  V r = {0};
  r.t = T_OBJ;
  r.v.o = o;
  return r;
}

V *rt_unset16(void) {
  V *a = xalloc(16 * sizeof(V));
  for (int i = 0; i < 16; i++)
    a[i] = UNSET;
  return a;
}

V rt_tuple(int n, V *a) {
  V t = rt_obj(C_TUPLE, (uint32_t)n);
  for (int i = 0; i < n; i++)
    t.v.o->f[i] = a[i];
  return t;
}

V rt_tget(V t, int i) {
  if (t.t != T_OBJ || t.v.o->cls != C_TUPLE || (uint32_t)i >= t.v.o->n)
    rt_fail("not a tuple of that size", t);
  return t.v.o->f[i];
}

V rt_istuple(V v, int n) {
  return rt_bool(v.t == T_OBJ && v.v.o->cls == C_TUPLE &&
                 v.v.o->n == (uint32_t)n);
}

/* ---- Strings ---- */

static Str *S(V v) {
  if (v.t != T_OBJ || v.v.o->cls != C_STRING)
    rt_fail("not a String", v);
  return (Str *)v.v.o;
}

static uint32_t utf8at(Str *s, size_t i, int *len);
static int is_str(V v);

static void sreserve(Str *s, size_t n) {
  if (n + 1 <= s->cap)
    return;
  size_t c = s->cap ? s->cap * 2 : 16;
  while (c < n + 1)
    c *= 2;
  char *p = xbytes(c);
  if (s->len)
    memcpy(p, s->s, s->len);
  s->s = p;
  s->cap = c;
}

V rt_str(const char *p, size_t n) {
  Str *s = xalloc(sizeof(Str));
  s->cls = C_STRING;
  sreserve(s, n);
  if (n)
    memcpy(s->s, p, n);
  s->len = n;
  s->s[n] = 0;
  V r = {0};
  r.t = T_OBJ;
  r.v.o = (Obj *)s;
  return r;
}
V rt_cstr(const char *p) {
  return rt_str(p, strlen(p));
}

static void sappend(Str *s, const char *p, size_t n) {
  sreserve(s, s->len + n);
  memcpy(s->s + s->len, p, n);
  s->len += n;
  s->s[s->len] = 0;
}

static int streq(V a, V b) {
  Str *x = S(a), *y = S(b);
  return x->len == y->len && memcmp(x->s, y->s, x->len) == 0;
}
static int strlt(V a, V b) {
  Str *x = S(a), *y = S(b);
  size_t n = x->len < y->len ? x->len : y->len;
  int c = memcmp(x->s, y->s, n);
  return c < 0 || (c == 0 && x->len < y->len);
}

/* ---- Arrays ---- */

static Arr *A(V v) {
  if (v.t != T_OBJ || v.v.o->cls != C_ARRAY)
    rt_fail("not an Array", v);
  return (Arr *)v.v.o;
}

static void areserve(Arr *a, size_t n) {
  if (n <= a->cap)
    return;
  size_t c = a->cap ? a->cap * 2 : 8;
  while (c < n)
    c *= 2;
  V *p = xalloc(c * sizeof(V));
  if (a->len)
    memcpy(p, a->a, a->len * sizeof(V));
  a->a = p;
  a->cap = c;
}

V rt_array(int n, V *v) {
  Arr *a = xalloc(sizeof(Arr));
  a->cls = C_ARRAY;
  areserve(a, (size_t)n);
  for (int i = 0; i < n; i++)
    a->a[i] = v[i];
  a->len = (size_t)n;
  V r = {0};
  r.t = T_OBJ;
  r.v.o = (Obj *)a;
  return r;
}

static size_t idx(V v) {
  if (!rt_is_int(v))
    rt_fail("not an index", v);
  return (size_t)W(v);
}

/* ---- Names, for messages ---- */

const char *rt_name(V v) {
  static const char *names[] = {
      "object", "None",    "Bool",          "U8",    "U16",     "U32",
      "U64",    "U128",    "USize",         "ULong", "I8",      "I16",
      "I32",    "I64",     "I128",          "ISize", "ILong",   "F32",
      "F64",    "literal", "float literal", "type",  "Pointer", "unset"};
  if (v.t == T_OBJ) {
    uint32_t c = v.v.o->cls;
    switch (c) {
    case C_STRING:
      return "String";
    case C_ARRAY:
      return "Array";
    case C_TUPLE:
      return "tuple";
    case C_ENV:
      return "Env";
    case C_OUT:
      return "OutStream";
    }
    return c >= C_USER ? rt_classname[c - C_USER] : "builtin object";
  }
  return v.t <= T_UNSET ? names[v.t] : "?";
}

/* ---- Builtin methods ---- */

static V num_string(V v) {
  char b[64];
  if (is_float(v.t)) {
    snprintf(b, sizeof b, "%.15g", v.v.f);
    return rt_cstr(b);
  }
  int neg = (is_signed(v.t) || v.t == T_LIT) && (i128)W(v) < 0;
  u128 w = neg ? -(u128)W(v) : W(v);
  char *p = b + sizeof b - 1;
  *p = 0;
  do {
    *--p = (char)('0' + (int)(w % 10));
    w /= 10;
  } while (w);
  if (neg)
    *--p = '-';
  return rt_cstr(p);
}

V B_string(V self, int n, V *a) {
  (void)n;
  (void)a;
  switch (self.t) {
  case T_NONE:
    return rt_cstr("None");
  case T_BOOL:
    return rt_cstr(self.v.u ? "true" : "false");
  case T_OBJ:
    if (self.v.o->cls == C_STRING) {
      Str *s = S(self);
      return rt_str(s->s, s->len);
    }
    break;
  default:
    if (is_num(self.t))
      return num_string(self);
  }
  rt_fail("no string()", self);
}

V B_add(V self, int n, V *a) {
  (void)n;
  if (self.t == T_OBJ && self.v.o->cls == C_STRING) {
    Str *x = S(self), *y = S(a[0]);
    V r = rt_str(x->s, x->len);
    sappend(S(r), y->s, y->len);
    return r;
  }
  if (!is_num(self.t))
    rt_fail("no add", self);
  return rt_add(self, a[0]);
}
V B_sub(V self, int n, V *a) {
  (void)n;
  return rt_sub(self, a[0]);
}
V B_mul(V self, int n, V *a) {
  (void)n;
  return rt_mul(self, a[0]);
}
V B_div(V self, int n, V *a) {
  (void)n;
  return rt_div(self, a[0]);
}
V B_rem(V self, int n, V *a) {
  (void)n;
  return rt_rem(self, a[0]);
}
V B_mod(V self, int n, V *a) {
  (void)n;
  return rt_mod(self, a[0]);
}
V B_shl(V self, int n, V *a) {
  (void)n;
  return rt_shl(self, a[0]);
}
V B_shr(V self, int n, V *a) {
  (void)n;
  return rt_shr(self, a[0]);
}
V B_op_and(V self, int n, V *a) {
  (void)n;
  return rt_and(self, a[0]);
}
V B_op_or(V self, int n, V *a) {
  (void)n;
  return rt_or(self, a[0]);
}
V B_op_xor(V self, int n, V *a) {
  (void)n;
  return rt_xor(self, a[0]);
}
V B_op_not(V self, int n, V *a) {
  (void)n;
  (void)a;
  return rt_not(self);
}
V B_neg(V self, int n, V *a) {
  (void)n;
  (void)a;
  return rt_neg(self);
}
V B_lt(V self, int n, V *a) {
  (void)n;
  return rt_lt(self, a[0]);
}
V B_le(V self, int n, V *a) {
  (void)n;
  return rt_le(self, a[0]);
}
V B_gt(V self, int n, V *a) {
  (void)n;
  return rt_gt(self, a[0]);
}
V B_ge(V self, int n, V *a) {
  (void)n;
  return rt_ge(self, a[0]);
}
V B_ne(V self, int n, V *a) {
  (void)n;
  return rt_ne(self, a[0]);
}
V B_eq(V self, int n, V *a) {
  (void)n;
  if (self.t == T_OBJ && self.v.o->cls != C_STRING)
    return rt_is(self, a[0]);
  return rt_eq(self, a[0]);
}

static V type_limit(V self, int max) {
  uint32_t t = (uint32_t)self.v.u;
  int b = bits(t);
  if (t == T_F64 || t == T_F32) {
    V r = {0};
    r.t = t;
    r.v.f = max ? 1.7976931348623157e308 : -1.7976931348623157e308;
    return r;
  }
  if (is_signed(t)) {
    u128 m = (u128)1 << (b - 1);
    return norm(t, max ? m - 1 : m);
  }
  return norm(t, max ? ~(u128)0 : 0);
}
V B_max_value(V self, int n, V *a) {
  (void)n;
  (void)a;
  return type_limit(self, 1);
}
V B_min_value(V self, int n, V *a) {
  (void)n;
  (void)a;
  return type_limit(self, 0);
}

V B_max(V self, int n, V *a) {
  (void)n;
  return rt_truthy(rt_lt(self, a[0])) ? rt_conv(a[0], self.t) : self;
}
V B_min(V self, int n, V *a) {
  (void)n;
  return rt_truthy(rt_lt(a[0], self)) ? rt_conv(a[0], self.t) : self;
}

/* create: a builtin type called. */
V B_create(V self, int n, V *a) {
  if (self.t == T_TYPE) {
    uint32_t t = (uint32_t)self.v.u;
    if (t == C_STRING) {
      V s = rt_str("", 0);
      if (n > 0 && rt_is_int(a[0]))
        sreserve(S(s), idx(a[0]));
      return s;
    }
    if (t == C_ARRAY) {
      V r = rt_array(0, NULL);
      if (n > 0 && rt_is_int(a[0]))
        areserve(A(r), idx(a[0]));
      return r;
    }
    if (is_num(t))
      return n > 0 ? rt_conv(a[0], t) : norm(t, 0);
    if (t == T_NONE)
      return NONE;
  }
  rt_fail("no create", self);
}

V B_size(V self, int n, V *a) {
  (void)n;
  (void)a;
  if (self.t == T_OBJ && self.v.o->cls == C_STRING)
    return norm(T_USIZE, S(self)->len);
  return norm(T_USIZE, A(self)->len);
}

V B_append(V self, int n, V *a) {
  (void)n;
  if (self.v.o->cls == C_STRING && is_str(a[0])) {
    Str *y = S(a[0]);
    sappend(S(self), y->s, y->len);
    return NONE;
  }
  if (self.v.o->cls == C_STRING) {   /* bytes from an Array[U8] */
    Arr *y = A(a[0]);
    for (size_t i = 0; i < y->len; i++) {
      char c = (char)W(y->a[i]);
      sappend(S(self), &c, 1);
    }
    return NONE;
  }
  Arr *x = A(self), *y = A(a[0]);
  areserve(x, x->len + y->len);
  memcpy(x->a + x->len, y->a, y->len * sizeof(V));
  x->len += y->len;
  return NONE;
}

V B_push(V self, int n, V *a) {
  (void)n;
  if (self.v.o->cls == C_STRING) {
    char c = (char)W(a[0]);
    sappend(S(self), &c, 1);
    return NONE;
  }
  Arr *x = A(self);
  areserve(x, x->len + 1);
  x->a[x->len++] = a[0];
  return NONE;
}

V B_pop(V self, int n, V *a) {
  (void)n;
  (void)a;
  Arr *x = A(self);
  if (x->len == 0)
    rt_error();
  return x->a[--x->len];
}

V B_apply(V self, int n, V *a) {
  (void)n;
  if (self.t == T_OBJ && self.v.o->cls == C_STRING) {
    Str *s = S(self);
    size_t i = idx(a[0]);
    if (i >= s->len)
      rt_error();
    return norm(T_U8, (unsigned char)s->s[i]);
  }
  Arr *x = A(self);
  size_t i = idx(a[0]);
  if (i >= x->len)
    rt_error();
  return x->a[i];
}

V B_update(V self, int n, V *a) {
  (void)n;
  Arr *x = A(self);
  size_t i = idx(a[0]);
  if (i >= x->len)
    rt_error();
  V old = x->a[i];
  x->a[i] = a[1];
  return old;
}

V B_values(V self, int n, V *a) {
  (void)n;
  (void)a;
  V it = rt_obj(C_ARRAYVALUES, 2);
  it.v.o->f[0] = self;
  it.v.o->f[1] = norm(T_USIZE, 0);
  return it;
}

V B_has_next(V self, int n, V *a) {
  (void)n;
  (void)a;
  if (self.t == T_OBJ &&
      (self.v.o->cls == C_ARRAYVALUES || self.v.o->cls == C_ARRAYKEYS ||
       self.v.o->cls == C_ARRAYPAIRS || self.v.o->cls == C_STRINGRUNES)) {
    V c = self.v.o->f[0];
    size_t len = c.v.o->cls == C_STRING ? S(c)->len : A(c)->len;
    return rt_bool(W(self.v.o->f[1]) < len);
  }
  rt_fail("no has_next", self);
}

V B_next(V self, int n, V *a) {
  if (self.t == T_OBJ && self.v.o->cls == C_STRINGRUNES) {
    Str *s = S(self.v.o->f[0]);
    size_t i = (size_t)W(self.v.o->f[1]);
    int l;
    if (i >= s->len)
      rt_error();
    uint32_t u = utf8at(s, i, &l);
    self.v.o->f[1] = norm(T_USIZE, i + (size_t)l);
    return norm(T_U32, u);
  }
  if (self.t == T_OBJ &&
      (self.v.o->cls == C_ARRAYKEYS || self.v.o->cls == C_ARRAYPAIRS)) {
    V i = self.v.o->f[1];
    if (W(i) >= A(self.v.o->f[0])->len)
      rt_error();
    self.v.o->f[1] = norm(T_USIZE, W(i) + 1);
    if (self.v.o->cls == C_ARRAYKEYS)
      return i;
    V t[2] = {i, A(self.v.o->f[0])->a[W(i)]};
    (void)n;
    (void)a;
    return rt_tuple(2, t);
  }
  if (self.t == T_OBJ && self.v.o->cls == C_ARRAYVALUES) {
    V i = self.v.o->f[1];
    V r = B_apply(self.v.o->f[0], 1, &i);
    self.v.o->f[1] = norm(T_USIZE, W(i) + 1);
    (void)n;
    (void)a;
    return r;
  }
  rt_fail("no next", self);
}

/* ---- Env and the output streams ---- */

static void out_write(V self, V s, int nl) {
  int fd = (int)W(self.v.o->f[0]);
  Str *x = S(s);
  if (x->len && write(fd, x->s, x->len) < 0)
    exit(4);
  if (nl && write(fd, "\n", 1) < 0)
    exit(4);
}

V B_print(V self, int n, V *a) {
  (void)n;
  out_write(self, a[0], 1);
  return NONE;
}
V B_write(V self, int n, V *a) {
  (void)n;
  out_write(self, a[0], 0);
  return NONE;
}

V B_field(V self, const char *name) {
  if (self.t == T_OBJ && self.v.o->cls == C_ENV) {
    if (!strcmp(name, "out"))
      return self.v.o->f[0];
    if (!strcmp(name, "err"))
      return self.v.o->f[1];
    if (!strcmp(name, "args"))
      return self.v.o->f[2];
    if (!strcmp(name, "root"))
      return NONE;
    if (!strcmp(name, "vars")) {
      extern char **environ;
      V r = rt_array(0, NULL);
      for (char **e = environ; *e; e++) {
        V s = rt_cstr(*e);
        B_push(r, 1, &s);
      }
      return r;
    }
  }
  fprintf(stderr, "pony2c runtime: no field %s in %s\n", name, rt_name(self));
  rt_fail("no such field", self);
}

V B_setfield(V self, const char *name, V v) {
  (void)v;
  fprintf(stderr, "pony2c runtime: no field %s in %s to set\n", name,
          rt_name(self));
  exit(3);
}

/* env.input(notify, chunk): all of stdin, now, to notify.apply in
   chunks of bytes, then notify.dispose(). */
V M_dispose(V, int, V *);
V B_input(V self, int n, V *a) {
  size_t chunk = n > 1 && a[1].t != T_UNSET ? (size_t)W(a[1]) : 32;
  if (chunk == 0 || chunk > 65536)
    chunk = 65536;
  char *b = xbytes(chunk);
  ssize_t k;
  (void)self;
  while ((k = read(0, b, chunk)) > 0) {
    V arr = rt_array(0, NULL);
    for (ssize_t i = 0; i < k; i++) {
      V c = norm(T_U8, (unsigned char)b[i]);
      B_push(arr, 1, &c);
    }
    M_apply(a[0], 1, &arr);
  }
  return M_dispose(a[0], 0, NULL);
}

/* ---- Behaviours ---- */

typedef struct Msg {
  struct Msg *next;
  V to;
  Meth m;
  int n;
  V a[];
} Msg;
static Msg *qhead, *qtail;

void rt_send(V to, Meth m, int n, V *a) {
  Msg *g = xalloc(sizeof(Msg) + (size_t)n * sizeof(V));
  g->to = to;
  g->m = m;
  g->n = n;
  for (int i = 0; i < n; i++)
    g->a[i] = a[i];
  if (qtail)
    qtail->next = g;
  else
    qhead = g;
  qtail = g;
}

void rt_run(void) {
  while (qhead) {
    Msg *g = qhead;
    qhead = g->next;
    if (!qhead)
      qtail = NULL;
    g->m(g->to, g->n, g->a);
  }
}

int main(int argc, char **argv) {
  gc_init(__builtin_frame_address(0));
  gc_root(&qhead, sizeof qhead);
  gc_root(&qtail, sizeof qtail);
  V env = rt_obj(C_ENV, 3);
  V out = rt_obj(C_OUT, 1), err = rt_obj(C_OUT, 1);
  out.v.o->f[0] = norm(T_I32, 1);
  err.v.o->f[0] = norm(T_I32, 2);
  env.v.o->f[0] = out;
  env.v.o->f[1] = err;
  V args = rt_array(0, NULL);
  for (int i = 0; i < argc; i++) {
    V s = rt_cstr(argv[i]);
    B_push(args, 1, &s);
  }
  env.v.o->f[2] = args;
  rt_main_create(rt_obj(rt_main_class, rt_main_fields), 1, &env);
  rt_run();
  extern int rt_exit_code(void);
  return rt_exit_code();
}

/* ---- More of the builtin package: String, Array, numbers ---- */

static V usz(size_t n) {
  return norm(T_USIZE, n);
}
static V isz(int64_t n) {
  return norm(T_ISIZE, (u128)(i128)n);
}
static int64_t ival(V v) {
  return (int64_t)(i128)W(v);
}
static int has(int n, V *a, int i) {
  return n > i && a[i].t != T_UNSET;
}
static int is_str(V v) {
  return v.t == T_OBJ && v.v.o->cls == C_STRING;
}
static V tuple2(V x, V y) {
  V t[2] = {x, y};
  return rt_tuple(2, t);
}

/* An offset that may count from the end, clamped to [0, len]. */
static size_t off(V v, size_t len) {
  int64_t i = ival(v);
  if (v.t != T_LIT && !is_signed(v.t))
    i = (int64_t)W(v);
  if (i < 0)
    i += (int64_t)len;
  if (i < 0)
    i = 0;
  if ((size_t)i > len)
    i = (int64_t)len;
  return (size_t)i;
}

static uint64_t fnv(const char *p, size_t n) {
  uint64_t h = 0xcbf29ce484222325ULL;   /* FNV-1a, as hoof's runtime */
  for (size_t i = 0; i < n; i++) {
    h ^= (unsigned char)p[i];
    h *= 1099511628211ULL;
  }
  return h;
}

/* Hashes as hoof's runtime and ponyc's builtin give them, so that what
   hawk iterates over comes in the same order: strings by FNV-1a,
   integers by Real.hash64's mixing (128 bits folded first), floats by
   their bits, objects by address. */
static uint64_t mix64(uint64_t x) {
  x = (~x) + (x << 21);
  x = x ^ (x >> 24);
  x = (x + (x << 3)) + (x << 8);
  x = x ^ (x >> 14);
  x = (x + (x << 2)) + (x << 4);
  x = x ^ (x >> 28);
  x = x + (x << 31);
  return x;
}
static uint64_t hash_of(V self) {
  if (is_str(self))
    return fnv(S(self)->s, S(self)->len);
  if (self.t == T_OBJ)
    return mix64((uint64_t)(uintptr_t)self.v.o);
  if (self.t == T_F64) {
    uint64_t u;
    memcpy(&u, &self.v.f, 8);
    return mix64(u);
  }
  if (self.t == T_F32) {
    float f = (float)self.v.f;
    uint32_t u;
    memcpy(&u, &f, 4);
    return mix64(u);
  }
  if (bits(self.t) == 128)
    return mix64((uint64_t)W(self) ^ (uint64_t)(W(self) >> 64));
  return mix64((uint64_t)W(self));
}
V B_hash(V self, int n, V *a) {
  (void)n;
  (void)a;
  return usz(hash_of(self));
}
V B_hash64(V self, int n, V *a) {
  (void)n;
  (void)a;
  return norm(T_U64, hash_of(self));
}
V B_clone(V self, int n, V *a) {
  (void)n;
  (void)a;
  if (is_str(self))
    return rt_str(S(self)->s, S(self)->len);
  Arr *x = A(self);
  return rt_array((int)x->len, x->a);
}
V B_space(V self, int n, V *a) {
  (void)n;
  (void)a;
  return usz(is_str(self) ? S(self)->cap : A(self)->cap);
}
V B_reserve(V self, int n, V *a) {
  (void)n;
  if (is_str(self))
    sreserve(S(self), idx(a[0]));
  else
    areserve(A(self), idx(a[0]));
  return NONE;
}
V B_compact(V self, int n, V *a) {
  (void)self;
  (void)n;
  (void)a;
  return NONE;
}
V B_clear(V self, int n, V *a) {
  (void)n;
  (void)a;
  if (is_str(self)) {
    S(self)->len = 0;
    S(self)->s[0] = 0;
  } else
    A(self)->len = 0;
  return NONE;
}
V B_truncate(V self, int n, V *a) {
  (void)n;
  size_t l = idx(a[0]);
  if (is_str(self)) {
    Str *s = S(self);
    if (l < s->len) {
      s->len = l;
      s->s[l] = 0;
    }
  } else {
    Arr *x = A(self);
    if (l < x->len)
      x->len = l;
  }
  return NONE;
}

/* Strings. */
V B_cstring(V self, int n, V *a) {
  (void)n;
  (void)a;
  V p = {0};
  p.t = T_PTR;
  p.v.p = S(self)->s;
  return p;
}
V B_cpointer(V self, int n, V *a) {
  V p = {0};
  p.t = T_PTR;
  size_t o = has(n, a, 0) ? idx(a[0]) : 0;
  p.v.p = is_str(self) ? (void *)(S(self)->s + o) : (void *)(A(self)->a + o);
  return p;
}
V B_is_null(V self, int n, V *a) {
  (void)n;
  (void)a;
  return rt_bool(self.t == T_PTR && self.v.p == NULL);
}
V B_copy_cstring(V self, int n, V *a) {
  (void)self;
  const char *p = a[0].v.p;
  if (!p)
    return rt_str("", 0);
  size_t l =
      has(n, a, 1) && (int64_t)W(a[1]) >= 0 ? (size_t)W(a[1]) : strlen(p);
  return rt_str(p, l);
}
V B_from_cstring(V self, int n, V *a) {
  return B_copy_cstring(self, n, a);
}
V B_from_array(V self, int n, V *a) {
  (void)self;
  (void)n;
  Arr *x = A(a[0]);
  V s = rt_str("", 0);
  sreserve(S(s), x->len);
  for (size_t i = 0; i < x->len; i++)
    S(s)->s[i] = (char)W(x->a[i]);
  S(s)->len = x->len;
  S(s)->s[x->len] = 0;
  return s;
}
V B_from_iso_array(V self, int n, V *a) {
  return B_from_array(self, n, a);
}
V B_array(V self, int n, V *a) {
  (void)n;
  (void)a;
  Str *s = S(self);
  V r = rt_array(0, NULL);
  areserve(A(r), s->len);
  for (size_t i = 0; i < s->len; i++)
    A(r)->a[i] = norm(T_U8, (unsigned char)s->s[i]);
  A(r)->len = s->len;
  return r;
}
V B_iso_array(V self, int n, V *a) {
  return B_array(self, n, a);
}
V B_offset_to_index(V self, int n, V *a) {
  (void)n;
  return usz(off(a[0], is_str(self) ? S(self)->len : A(self)->len));
}

static int64_t sfind(Str *s, const char *p, size_t pl, int64_t from,
                     int64_t nth) {
  for (int64_t i = from; i >= 0 && (size_t)i + pl <= s->len; i++)
    if (memcmp(s->s + i, p, pl) == 0) {
      if (nth == 0)
        return i;
      nth--;
    }
  return -1;
}

V B_find(V self, int n, V *a) {
  if (is_str(self)) {
    Str *s = S(self), *t = S(a[0]);
    int64_t r =
        sfind(s, t->s, t->len, has(n, a, 1) ? (int64_t)off(a[1], s->len) : 0,
              has(n, a, 2) ? ival(a[2]) : 0);
    if (r < 0)
      rt_error();
    return isz(r);
  }
  Arr *x = A(self);
  size_t from = has(n, a, 1) ? idx(a[1]) : 0;
  int64_t nth = has(n, a, 2) ? ival(a[2]) : 0;
  for (size_t i = from; i < x->len; i++) {
    V eq =
        has(n, a, 3) ? M_apply_rt(a[3], x->a[i], a[0]) : rt_is(x->a[i], a[0]);
    if (rt_truthy(eq)) {
      if (nth == 0)
        return usz(i);
      nth--;
    }
  }
  rt_error();
}
V B_rfind(V self, int n, V *a) {
  Str *s = S(self), *t = S(a[0]);
  int64_t start =
      has(n, a, 1) ? (int64_t)off(a[1], s->len) : (int64_t)s->len - 1;
  int64_t nth = has(n, a, 2) ? ival(a[2]) : 0;
  for (int64_t i = start; i >= 0; i--)
    if ((size_t)i + t->len <= s->len && memcmp(s->s + i, t->s, t->len) == 0) {
      if (nth == 0)
        return isz(i);
      nth--;
    }
  rt_error();
}
V B_contains(V self, int n, V *a) {
  if (is_str(self)) {
    Str *s = S(self), *t = S(a[0]);
    return rt_bool(sfind(s, t->s, t->len,
                         has(n, a, 1) ? (int64_t)off(a[1], s->len) : 0,
                         has(n, a, 2) ? ival(a[2]) : 0) >= 0);
  }
  Arr *x = A(self);
  for (size_t i = 0; i < x->len; i++)
    if (rt_truthy(has(n, a, 1) ? M_apply_rt(a[1], x->a[i], a[0])
                               : rt_is(x->a[i], a[0])))
      return TRUE_;
  return FALSE_;
}
V B_count(V self, int n, V *a) {
  Str *s = S(self), *t = S(a[0]);
  size_t c = 0;
  int64_t i = has(n, a, 1) ? (int64_t)off(a[1], s->len) : 0;
  if (t->len == 0)
    return usz(0);
  while ((i = sfind(s, t->s, t->len, i, 0)) >= 0) {
    c++;
    i += (int64_t)t->len;
  }
  return usz(c);
}
V B_at(V self, int n, V *a) {
  Str *s = S(self), *t = S(a[0]);
  size_t o = has(n, a, 1) ? off(a[1], s->len) : 0;
  return rt_bool(o + t->len <= s->len && memcmp(s->s + o, t->s, t->len) == 0);
}
V B_substring(V self, int n, V *a) {
  Str *s = S(self);
  size_t from = off(a[0], s->len);
  size_t to = has(n, a, 1) ? off(a[1], s->len) : s->len;
  if (has(n, a, 1) && ival(a[1]) > (int64_t)s->len)
    to = s->len;
  if (to < from)
    to = from;
  return rt_str(s->s + from, to - from);
}
V B_trim(V self, int n, V *a) {
  if (is_str(self)) {
    Str *s = S(self);
    size_t from = has(n, a, 0) ? idx(a[0]) : 0,
           to = has(n, a, 1) ? idx(a[1]) : s->len;
    if (to > s->len)
      to = s->len;
    if (from > to)
      from = to;
    return rt_str(s->s + from, to - from);
  }
  Arr *x = A(self);
  size_t from = has(n, a, 0) ? idx(a[0]) : 0,
         to = has(n, a, 1) ? idx(a[1]) : x->len;
  if (to > x->len)
    to = x->len;
  if (from > to)
    from = to;
  return rt_array((int)(to - from), x->a + from);
}
V B_trim_in_place(V self, int n, V *a) {
  V t = B_trim(self, n, a);
  if (is_str(self)) {
    Str *s = S(self), *u = S(t);
    memmove(s->s, u->s, u->len);
    s->len = u->len;
    s->s[s->len] = 0;
  } else {
    Arr *x = A(self), *y = A(t);
    memmove(x->a, y->a, y->len * sizeof(V));
    x->len = y->len;
  }
  return NONE;
}
V B_cut(V self, int n, V *a) {
  Str *s = S(self);
  size_t from = off(a[0], s->len),
         to = has(n, a, 1) ? off(a[1], s->len) : s->len;
  if (has(n, a, 1) && ival(a[1]) > (int64_t)s->len)
    to = s->len;
  if (to < from)
    to = from;
  V r = rt_str(s->s, from);
  sappend(S(r), s->s + to, s->len - to);
  return r;
}
V B_cut_in_place(V self, int n, V *a) {
  V r = B_cut(self, n, a);
  Str *s = S(self), *u = S(r);
  memcpy(s->s, u->s, u->len);
  s->len = u->len;
  s->s[s->len] = 0;
  return NONE;
}
V B_lower(V self, int n, V *a) {
  (void)n;
  (void)a;
  Str *s = S(self);
  V r = rt_str(s->s, s->len);
  for (size_t i = 0; i < s->len; i++)
    if (S(r)->s[i] >= 'A' && S(r)->s[i] <= 'Z')
      S(r)->s[i] += 32;
  return r;
}
V B_upper(V self, int n, V *a) {
  (void)n;
  (void)a;
  Str *s = S(self);
  V r = rt_str(s->s, s->len);
  for (size_t i = 0; i < s->len; i++)
    if (S(r)->s[i] >= 'a' && S(r)->s[i] <= 'z')
      S(r)->s[i] -= 32;
  return r;
}
V B_lower_in_place(V self, int n, V *a) {
  V r = B_lower(self, n, a);
  memcpy(S(self)->s, S(r)->s, S(r)->len);
  return NONE;
}
V B_upper_in_place(V self, int n, V *a) {
  V r = B_upper(self, n, a);
  memcpy(S(self)->s, S(r)->s, S(r)->len);
  return NONE;
}
static int inset(char c, Str *set) {
  return memchr(set->s, c, set->len) != NULL;
}
static V default_ws(void) {
  return rt_cstr(" \t\v\f\r\n");
}
V B_strip(V self, int n, V *a) {
  Str *s = S(self);
  Str *set = S(has(n, a, 0) ? a[0] : default_ws());
  size_t i = 0, j = s->len;
  while (i < j && inset(s->s[i], set))
    i++;
  while (j > i && inset(s->s[j - 1], set))
    j--;
  memmove(s->s, s->s + i, j - i);
  s->len = j - i;
  s->s[s->len] = 0;
  return NONE;
}
V B_lstrip(V self, int n, V *a) {
  Str *s = S(self);
  Str *set = S(has(n, a, 0) ? a[0] : default_ws());
  size_t i = 0;
  while (i < s->len && inset(s->s[i], set))
    i++;
  memmove(s->s, s->s + i, s->len - i);
  s->len -= i;
  s->s[s->len] = 0;
  return NONE;
}
V B_rstrip(V self, int n, V *a) {
  Str *s = S(self);
  Str *set = S(has(n, a, 0) ? a[0] : default_ws());
  while (s->len && inset(s->s[s->len - 1], set))
    s->len--;
  s->s[s->len] = 0;
  return NONE;
}
V B_split_by(V self, int n, V *a) {
  Str *s = S(self), *d = S(a[0]);
  size_t max = has(n, a, 1) ? (size_t)W(a[1]) : (size_t)-1;
  V r = rt_array(0, NULL);
  size_t i = 0;
  if (d->len == 0) {
    V x = rt_str(s->s, s->len);
    B_push(r, 1, &x);
    return r;
  }
  while (A(r)->len + 1 < max) {
    int64_t j = sfind(s, d->s, d->len, (int64_t)i, 0);
    if (j < 0)
      break;
    V x = rt_str(s->s + i, (size_t)j - i);
    B_push(r, 1, &x);
    i = (size_t)j + d->len;
  }
  V x = rt_str(s->s + i, s->len - i);
  B_push(r, 1, &x);
  return r;
}
V B_split(V self, int n, V *a) {
  Str *s = S(self);
  Str *d = S(has(n, a, 0) ? a[0] : default_ws());
  size_t max = has(n, a, 1) && W(a[1]) ? (size_t)W(a[1]) : (size_t)-1;
  V r = rt_array(0, NULL);
  size_t i = 0, st = 0;
  for (; i < s->len; i++)
    if (A(r)->len + 1 < max && inset(s->s[i], d)) {
      V x = rt_str(s->s + st, i - st);
      B_push(r, 1, &x);
      st = i + 1;
    }
  V x = rt_str(s->s + st, s->len - st);
  B_push(r, 1, &x);
  return r;
}
V B_join(V self, int n, V *a) {
  (void)n;
  V r = rt_str("", 0);
  int first = 1;
  V it = a[0];
  if (it.t == T_OBJ && it.v.o->cls == C_ARRAY)
    it = B_values(it, 0, NULL);
  while (rt_truthy(M_has_next(it, 0, NULL))) {
    V x = M_next(it, 0, NULL);
    if (!first)
      sappend(S(r), S(self)->s, S(self)->len);
    first = 0;
    V xs = is_str(x) ? x : M_string(x, 0, NULL);
    sappend(S(r), S(xs)->s, S(xs)->len);
  }
  return r;
}
V B_insert(V self, int n, V *a) {
  (void)n;
  if (is_str(self)) {
    Str *s = S(self), *t = S(a[1]);
    size_t o = off(a[0], s->len);
    V r = rt_str(s->s, o);
    sappend(S(r), t->s, t->len);
    sappend(S(r), s->s + o, s->len - o);
    return r;
  }
  Arr *x = A(self);
  size_t i = idx(a[0]);
  if (i > x->len)
    rt_error();
  areserve(x, x->len + 1);
  memmove(x->a + i + 1, x->a + i, (x->len - i) * sizeof(V));
  x->a[i] = a[1];
  x->len++;
  return NONE;
}
V B_insert_in_place(V self, int n, V *a) {
  V r = B_insert(self, n, a);
  Str *s = S(self), *u = S(r);
  sreserve(s, u->len);
  memcpy(s->s, u->s, u->len);
  s->len = u->len;
  s->s[s->len] = 0;
  return NONE;
}
V B_insert_byte(V self, int n, V *a) {
  (void)n;
  Str *s = S(self);
  size_t o = off(a[0], s->len);
  sreserve(s, s->len + 1);
  memmove(s->s + o + 1, s->s + o, s->len - o);
  s->s[o] = (char)W(a[1]);
  s->len++;
  s->s[s->len] = 0;
  return NONE;
}
V B_delete(V self, int n, V *a) {
  if (is_str(self)) {
    Str *s = S(self);
    size_t o = off(a[0], s->len), l = has(n, a, 1) ? idx(a[1]) : 1;
    if (o + l > s->len)
      l = s->len - o;
    memmove(s->s + o, s->s + o + l, s->len - o - l);
    s->len -= l;
    s->s[s->len] = 0;
    return NONE;
  }
  Arr *x = A(self);
  size_t i = idx(a[0]);
  if (i >= x->len)
    rt_error();
  V v = x->a[i];
  memmove(x->a + i, x->a + i + 1, (x->len - i - 1) * sizeof(V));
  x->len--;
  return v;
}
V B_remove(V self, int n, V *a) {
  if (is_str(self)) {
    Str *s = S(self), *t = S(a[0]);
    size_t c = 0;
    int64_t i;
    while (t->len && (i = sfind(s, t->s, t->len, 0, 0)) >= 0) {
      memmove(s->s + i, s->s + i + t->len, s->len - (size_t)i - t->len);
      s->len -= t->len;
      c++;
    }
    s->s[s->len] = 0;
    return usz(c);
  }
  Arr *x = A(self);
  size_t i = idx(a[0]), k = has(n, a, 1) ? idx(a[1]) : 1;
  if (i >= x->len)
    return NONE;
  if (i + k > x->len)
    k = x->len - i;
  memmove(x->a + i, x->a + i + k, (x->len - i - k) * sizeof(V));
  x->len -= k;
  return NONE;
}
V B_replace(V self, int n, V *a) {
  Str *s = S(self), *f = S(a[0]), *t = S(a[1]);
  size_t max = has(n, a, 2) && W(a[2]) ? (size_t)W(a[2]) : (size_t)-1, c = 0;
  if (!f->len)
    return usz(0);
  V r = rt_str("", 0);
  size_t i = 0;
  int64_t j;
  while (c < max && (j = sfind(s, f->s, f->len, (int64_t)i, 0)) >= 0) {
    sappend(S(r), s->s + i, (size_t)j - i);
    sappend(S(r), t->s, t->len);
    i = (size_t)j + f->len;
    c++;
  }
  sappend(S(r), s->s + i, s->len - i);
  s->len = 0;
  sappend(s, S(r)->s, S(r)->len);
  return usz(c);
}
V B_repeat_str(V self, int n, V *a) {
  Str *s = S(self);
  size_t k = has(n, a, 0) ? idx(a[0]) : 1;
  V r = rt_str("", 0);
  for (size_t i = 0; i < k; i++) {
    if (i && has(n, a, 1))
      sappend(S(r), S(a[1])->s, S(a[1])->len);
    sappend(S(r), s->s, s->len);
  }
  return r;
}
V B_reverse(V self, int n, V *a) {
  (void)n;
  (void)a;
  if (is_str(self)) {
    Str *s = S(self);
    V r = rt_str(s->s, s->len);
    for (size_t i = 0; i < s->len; i++)
      S(r)->s[i] = s->s[s->len - 1 - i];
    return r;
  }
  Arr *x = A(self);
  V r = rt_array((int)x->len, x->a);
  for (size_t i = 0; i < x->len; i++)
    A(r)->a[i] = x->a[x->len - 1 - i];
  return r;
}
V B_reverse_in_place(V self, int n, V *a) {
  V r = B_reverse(self, n, a);
  if (is_str(self))
    memcpy(S(self)->s, S(r)->s, S(r)->len);
  else
    memcpy(A(self)->a, A(r)->a, A(r)->len * sizeof(V));
  return NONE;
}
V B_concat(V self, int n, V *a) {
  V it = a[0];
  while (rt_truthy(M_has_next(it, 0, NULL))) {
    V x = M_next(it, 0, NULL);
    B_push(self, 1, &x);
  }
  (void)n;
  return NONE;
}
V B_push_utf32(V self, int n, V *a) {
  (void)n;
  uint32_t c = (uint32_t)W(a[0]);
  char b[4];
  size_t l;
  if (c < 0x80) {
    b[0] = (char)c;
    l = 1;
  } else if (c < 0x800) {
    b[0] = (char)(0xC0 | (c >> 6));
    b[1] = (char)(0x80 | (c & 63));
    l = 2;
  } else if (c < 0x10000) {
    b[0] = (char)(0xE0 | (c >> 12));
    b[1] = (char)(0x80 | ((c >> 6) & 63));
    b[2] = (char)(0x80 | (c & 63));
    l = 3;
  } else {
    b[0] = (char)(0xF0 | (c >> 18));
    b[1] = (char)(0x80 | ((c >> 12) & 63));
    b[2] = (char)(0x80 | ((c >> 6) & 63));
    b[3] = (char)(0x80 | (c & 63));
    l = 4;
  }
  sappend(S(self), b, l);
  return NONE;
}
V B_from_utf32(V self, int n, V *a) {
  (void)self;
  V s = rt_str("", 0);
  B_push_utf32(s, n, a);
  return s;
}
static uint32_t utf8at(Str *s, size_t i, int *len) {
  unsigned char c = (unsigned char)s->s[i];
  if (c < 0x80) {
    *len = 1;
    return c;
  }
  int l = c >= 0xF0 ? 4 : c >= 0xE0 ? 3 : 2;
  uint32_t u = c & (0x7F >> l);
  for (int k = 1; k < l && i + (size_t)k < s->len; k++)
    u = (u << 6) | ((unsigned char)s->s[i + (size_t)k] & 63);
  *len = l;
  return u;
}
V B_utf32(V self, int n, V *a) {
  (void)n;
  Str *s = S(self);
  size_t i = off(a[0], s->len);
  if (i >= s->len)
    rt_error();
  int l;
  uint32_t u = utf8at(s, i, &l);
  return tuple2(norm(T_U32, u), norm(T_U8, (u128)l));
}
V B_runes(V self, int n, V *a) {
  (void)n;
  (void)a;
  V it = rt_obj(C_STRINGRUNES, 2);
  it.v.o->f[0] = self;
  it.v.o->f[1] = usz(0);
  return it;
}
V B_shift(V self, int n, V *a) {
  (void)n;
  (void)a;
  Arr *x = A(self);
  if (!x->len)
    rt_error();
  V v = x->a[0];
  memmove(x->a, x->a + 1, (x->len - 1) * sizeof(V));
  x->len--;
  return v;
}
V B_unshift(V self, int n, V *a) {
  V z = usz(0);
  V b[2] = {z, a[0]};
  (void)n;
  return B_insert(self, 2, b);
}

/* Parsing numbers out of strings. */
static int parse_int(Str *s, size_t from, int base, i128 *out, size_t *used) {
  size_t i = from;
  int neg = 0;
  if (i < s->len && (s->s[i] == '-' || s->s[i] == '+')) {
    neg = s->s[i] == '-';
    i++;
  }
  if (base == 0) {
    base = 10;
    if (i + 1 < s->len && s->s[i] == '0' &&
        (s->s[i + 1] == 'x' || s->s[i + 1] == 'X')) {
      base = 16;
      i += 2;
    } else if (i + 1 < s->len && s->s[i] == '0' &&
               (s->s[i + 1] == 'b' || s->s[i + 1] == 'B')) {
      base = 2;
      i += 2;
    }
  }
  size_t start = i;
  u128 v = 0;
  for (; i < s->len; i++) {
    int c = s->s[i], d;
    if (c == '_')
      continue;
    if (c >= '0' && c <= '9')
      d = c - '0';
    else if (c >= 'a' && c <= 'z')
      d = c - 'a' + 10;
    else if (c >= 'A' && c <= 'Z')
      d = c - 'A' + 10;
    else
      break;
    if (d >= base)
      break;
    v = v * (u128)base + (u128)d;
  }
  if (i == start)
    return 0;
  *out = neg ? -(i128)v : (i128)v;
  *used = i - from;
  return 1;
}
static V str_num(V self, int n, V *a, uint32_t t) {
  Str *s = S(self);
  i128 v;
  size_t used;
  size_t from = has(n, a, 0) ? idx(a[0]) : 0;
  int base = has(n, a, 1) ? (int)W(a[1]) : 0;
  if (!parse_int(s, from, base, &v, &used) || from + used != s->len)
    rt_error();
  return norm(t, (u128)v);
}
V B_read_int(V self, int n, V *a) {
  Str *s = S(self);
  i128 v;
  size_t used;
  size_t from = has(n, a, 0) ? idx(a[0]) : 0;
  int base = has(n, a, 1) ? (int)W(a[1]) : 0;
  if (!parse_int(s, from, base, &v, &used))
    return tuple2(rt_lit(0), usz(0));
  return tuple2(mkw(T_LIT, (u128)v), usz(used));
}

/* Conversions: of a number, its value; of a String, it parsed. */
static double str_f64(V self, int n, V *a) {
  Str *s = S(self);
  size_t from = has(n, a, 0) ? idx(a[0]) : 0;
  char *e;
  double d = strtod(s->s + from, &e);
  if (e == s->s + from)
    rt_error();
  return d;
}
static V cv(V s, int n, V *a, uint32_t t) {
  if (is_str(s)) {
    if (t == T_F64 || t == T_F32) {
      V r = {0};
      r.t = t;
      r.v.f = str_f64(s, n, a);
      return r;
    }
    return str_num(s, n, a, t);
  }
  return rt_conv(s, t);
}
V B_u8(V s, int n, V *a) {
  return cv(s, n, a, T_U8);
}
V B_u16(V s, int n, V *a) {
  return cv(s, n, a, T_U16);
}
V B_u32(V s, int n, V *a) {
  return cv(s, n, a, T_U32);
}
V B_u64(V s, int n, V *a) {
  return cv(s, n, a, T_U64);
}
V B_u128(V s, int n, V *a) {
  return cv(s, n, a, T_U128);
}
V B_usize(V s, int n, V *a) {
  return cv(s, n, a, T_USIZE);
}
V B_ulong(V s, int n, V *a) {
  return cv(s, n, a, T_ULONG);
}
V B_i8(V s, int n, V *a) {
  return cv(s, n, a, T_I8);
}
V B_i16(V s, int n, V *a) {
  return cv(s, n, a, T_I16);
}
V B_i32(V s, int n, V *a) {
  return cv(s, n, a, T_I32);
}
V B_i64(V s, int n, V *a) {
  return cv(s, n, a, T_I64);
}
V B_i128(V s, int n, V *a) {
  return cv(s, n, a, T_I128);
}
V B_isize(V s, int n, V *a) {
  return cv(s, n, a, T_ISIZE);
}
V B_ilong(V s, int n, V *a) {
  return cv(s, n, a, T_ILONG);
}
V B_f32(V s, int n, V *a) {
  return cv(s, n, a, T_F32);
}
V B_f64(V s, int n, V *a) {
  return cv(s, n, a, T_F64);
}
V B_u8_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_U8);
}
V B_u16_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_U16);
}
V B_u32_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_U32);
}
V B_u64_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_U64);
}
V B_u128_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_U128);
}
V B_usize_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_USIZE);
}
V B_i8_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_I8);
}
V B_i16_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_I16);
}
V B_i32_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_I32);
}
V B_i64_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_I64);
}
V B_i128_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_I128);
}
V B_isize_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_ISIZE);
}
V B_f32_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_F32);
}
V B_f64_unsafe(V s, int n, V *a) {
  return cv(s, n, a, T_F64);
}

/* Numbers. */
static u128 nmask(uint32_t t) {
  int b = bits(t);
  return b == 128 ? ~(u128)0 : (((u128)1 << b) - 1);
}
V B_abs(V s, int n, V *a) {
  (void)n;
  (void)a;
  if (is_float(s.t)) {
    s.v.f = s.v.f < 0 ? -s.v.f : s.v.f;
    return s;
  }
  if ((is_signed(s.t) || s.t == T_LIT) && (i128)W(s) < 0)
    return norm(s.t, -W(s));
  return s;
}
V B_clz(V s, int n, V *a) {
  (void)n;
  (void)a;
  int b = bits(s.t);
  u128 w = W(s) & nmask(s.t);
  int c = 0;
  for (int i = b - 1; i >= 0 && !((w >> i) & 1); i--)
    c++;
  return norm(s.t, (u128)c);
}
V B_ctz(V s, int n, V *a) {
  (void)n;
  (void)a;
  int b = bits(s.t);
  u128 w = W(s) & nmask(s.t);
  int c = 0;
  while (c < b && !((w >> c) & 1))
    c++;
  return norm(s.t, (u128)c);
}
V B_popcount(V s, int n, V *a) {
  (void)n;
  (void)a;
  u128 w = W(s) & nmask(s.t);
  int c = 0;
  while (w) {
    c += (int)(w & 1);
    w >>= 1;
  }
  return norm(s.t, (u128)c);
}
V B_bit_reverse(V s, int n, V *a) {
  (void)n;
  (void)a;
  int b = bits(s.t);
  u128 w = W(s), r = 0;
  for (int i = 0; i < b; i++)
    if ((w >> i) & 1)
      r |= (u128)1 << (b - 1 - i);
  return norm(s.t, r);
}
V B_bswap(V s, int n, V *a) {
  (void)n;
  (void)a;
  int b = bits(s.t);
  u128 w = W(s), r = 0;
  for (int i = 0; i < b / 8; i++)
    r |= ((w >> (8 * i)) & 0xFF) << (b - 8 - 8 * i);
  return norm(s.t, r);
}
V B_next_pow2(V s, int n, V *a) {
  (void)n;
  (void)a;
  u128 w = W(s) & nmask(s.t), p = 1;
  while (p < w && p)
    p <<= 1;
  return norm(s.t, p);
}
V B_finite(V s, int n, V *a) {
  (void)n;
  (void)a;
  if (!is_float(s.t))
    return TRUE_;
  return rt_bool(s.v.f == s.v.f && s.v.f != 1.0 / 0.0 && s.v.f != -1.0 / 0.0);
}
V B_nan(V s, int n, V *a) {
  (void)n;
  (void)a;
  if (s.t == T_TYPE) {
    V r = {0};
    r.t = (uint32_t)s.v.u;
    r.v.f = 0.0 / 0.0;
    return r;
  }
  return rt_bool(is_float(s.t) && s.v.f != s.v.f);
}
V B_epsilon(V s, int n, V *a) {
  (void)n;
  (void)a;
  V r = {0};
  r.t = (uint32_t)s.v.u;
  r.v.f = r.t == T_F32 ? 1.1920929e-07 : 2.220446049250313e-16;
  return r;
}
V B_from_bits(V s, int n, V *a) {
  (void)n;
  V r = {0};
  r.t = (uint32_t)s.v.u;
  if (r.t == T_F32) {
    uint32_t u = (uint32_t)W(a[0]);
    float f;
    memcpy(&f, &u, 4);
    r.v.f = f;
  } else {
    uint64_t u = (uint64_t)W(a[0]);
    memcpy(&r.v.f, &u, 8);
  }
  return r;
}
V B_bits(V s, int n, V *a) {
  (void)n;
  (void)a;
  if (s.t == T_F32) {
    float f = (float)s.v.f;
    uint32_t u;
    memcpy(&u, &f, 4);
    return norm(T_U32, u);
  }
  uint64_t u;
  memcpy(&u, &s.v.f, 8);
  return norm(T_U64, u);
}
V B_pow(V s, int n, V *a) {
  (void)n;
  double x = s.v.f, y = as_f(a[0]), r = 1;
  if (y == (int64_t)y && y >= 0) {
    for (int64_t i = 0; i < (int64_t)y; i++)
      r *= x;
  } else {
    extern double pow(double, double);
    r = pow(x, y);
  }
  V v = {0};
  v.t = s.t;
  v.v.f = r;
  return v;
}
V B_floor(V s, int n, V *a) {
  (void)n;
  (void)a;
  double f = (double)(int64_t)s.v.f;
  if (f > s.v.f)
    f -= 1;
  s.v.f = f;
  return s;
}
V B_ceil(V s, int n, V *a) {
  (void)n;
  (void)a;
  double f = (double)(int64_t)s.v.f;
  if (f < s.v.f)
    f += 1;
  s.v.f = f;
  return s;
}
V B_round(V s, int n, V *a) {
  (void)n;
  (void)a;
  s.v.f = (double)(int64_t)(s.v.f + (s.v.f < 0 ? -0.5 : 0.5));
  return s;
}
V B_trunc(V s, int n, V *a) {
  (void)n;
  (void)a;
  s.v.f = (double)(int64_t)s.v.f;
  return s;
}
V B_addc(V s, int n, V *a) {
  (void)n;
  V b = rt_conv(a[0], s.t);
  V r = rt_add(s, b);
  int o = is_signed(s.t) ? (((i128)W(b) > 0 && (i128)W(r) < (i128)W(s)) ||
                            ((i128)W(b) < 0 && (i128)W(r) > (i128)W(s)))
                         : (W(r) & nmask(s.t)) < (W(s) & nmask(s.t));
  return tuple2(r, rt_bool(o));
}
V B_subc(V s, int n, V *a) {
  (void)n;
  V b = rt_conv(a[0], s.t);
  V r = rt_sub(s, b);
  int o = is_signed(s.t) ? (((i128)W(b) < 0 && (i128)W(r) < (i128)W(s)) ||
                            ((i128)W(b) > 0 && (i128)W(r) > (i128)W(s)))
                         : (W(s) & nmask(s.t)) < (W(b) & nmask(s.t));
  return tuple2(r, rt_bool(o));
}
V B_mulc(V s, int n, V *a) {
  (void)n;
  V b = rt_conv(a[0], s.t);
  V r = rt_mul(s, b);
  int o = 0;
  if (W(s) && W(b)) {
    V back = rt_div(r, b);
    o = W(back) != W(s);
  }
  return tuple2(r, rt_bool(o));
}
V B_min_value_of(V s, int n, V *a) {
  return B_min_value(s, n, a);
}
V B_fld(V s, int n, V *a) {
  (void)n;
  V q = rt_div(s, a[0]);
  if ((is_signed(s.t) || s.t == T_LIT) && !is_float(s.t)) {
    V r = rt_rem(s, a[0]);
    if (W(r) != 0 && (((i128)W(r) < 0) != ((i128)W(rt_conv(a[0], s.t)) < 0)))
      q = rt_sub(q, rt_conv(rt_lit(1), s.t));
  }
  return q;
}

/* Arrays. */
V B_init(V self, int n, V *a) {
  (void)self;
  (void)n;
  size_t k = idx(a[1]);
  V r = rt_array(0, NULL);
  areserve(A(r), k);
  for (size_t i = 0; i < k; i++)
    A(r)->a[i] = a[0];
  A(r)->len = k;
  return r;
}
V B_undefined(V self, int n, V *a) {
  (void)self;
  (void)n;
  size_t k = idx(a[0]);
  V r = rt_array(0, NULL);
  areserve(A(r), k);
  for (size_t i = 0; i < k; i++)
    A(r)->a[i] = norm(T_U8, 0);
  A(r)->len = k;
  return r;
}
V B_copy_to(V self, int n, V *a) {
  (void)n;
  Arr *x = A(self), *y = A(a[0]);
  size_t si = idx(a[1]), di = idx(a[2]), l = idx(a[3]);
  if (si + l > x->len)
    l = si < x->len ? x->len - si : 0;
  areserve(y, di + l);
  for (size_t i = 0; i < l; i++)
    y->a[di + i] = x->a[si + i];
  if (di + l > y->len)
    y->len = di + l;
  return NONE;
}
V B_slice(V self, int n, V *a) {
  Arr *x = A(self);
  size_t from = has(n, a, 0) ? idx(a[0]) : 0,
         to = has(n, a, 1) && (int64_t)W(a[1]) >= 0 ? idx(a[1]) : x->len,
         st = has(n, a, 2) ? idx(a[2]) : 1;
  if (to > x->len)
    to = x->len;
  V r = rt_array(0, NULL);
  for (size_t i = from; i < to; i += st)
    B_push(r, 1, &x->a[i]);
  return r;
}
V B_swap_elements(V self, int n, V *a) {
  (void)n;
  Arr *x = A(self);
  size_t i = idx(a[0]), j = idx(a[1]);
  if (i >= x->len || j >= x->len)
    rt_error();
  V t = x->a[i];
  x->a[i] = x->a[j];
  x->a[j] = t;
  return NONE;
}
V B_keys(V self, int n, V *a) {
  (void)n;
  (void)a;
  V it = rt_obj(C_ARRAYKEYS, 2);
  it.v.o->f[0] = self;
  it.v.o->f[1] = usz(0);
  return it;
}
V B_pairs(V self, int n, V *a) {
  (void)n;
  (void)a;
  V it = rt_obj(C_ARRAYPAIRS, 2);
  it.v.o->f[0] = self;
  it.v.o->f[1] = usz(0);
  return it;
}
V B_rvalues(V self, int n, V *a) {
  (void)n;
  (void)a;
  V r = B_reverse(self, 0, NULL);
  return B_values(r, 0, NULL);
}

/* Env. */
static int exit_code;
V B_exitcode(V self, int n, V *a) {
  (void)self;
  (void)n;
  exit_code = (int)W(a[0]);
  return NONE;
}
int rt_exit_code(void) {
  return exit_code;
}

/* The C functions programs call. */
V FFI_getenv(int n, V *a) {
  (void)n;
  V p = {0};
  p.t = T_PTR;
  p.v.p = getenv((const char *)a[0].v.p);
  return p;
}
V FFI_system(int n, V *a) {
  (void)n;
  return norm(T_I32, (u128)(i128)system((const char *)a[0].v.p));
}
V FFI_unlink(int n, V *a) {
  (void)n;
  return norm(T_I32, (u128)(i128)unlink((const char *)a[0].v.p));
}
V FFI_write(int n, V *a) {
  (void)n;
  return norm(T_ISIZE,
              (u128)(i128)write((int)W(a[0]), a[1].v.p, (size_t)W(a[2])));
}
V FFI_memcmp(int n, V *a) {
  (void)n;
  return norm(T_I32, (u128)(i128)memcmp(a[0].v.p, a[1].v.p, (size_t)W(a[2])));
}
V FFI_ponyint_hash_block(int n, V *a) {
  (void)n;
  return usz(fnv(a[0].v.p, (size_t)W(a[1])));
}
V FFI_ponyint_hash_block64(int n, V *a) {
  (void)n;
  return norm(T_U64, fnv(a[0].v.p, (size_t)W(a[1])));
}

/* For boot/lib's files and time. */
#include <sys/stat.h>
#include <dirent.h>
#include <time.h>
V FFI_rt_file_kind(int n, V *a) {
  (void)n;
  struct stat st;
  if (stat(S(a[0])->s, &st))
    return norm(T_U8, 0);
  return norm(T_U8, S_ISDIR(st.st_mode) ? 2 : 1);
}
V FFI_rt_file_size(int n, V *a) {
  (void)n;
  struct stat st;
  if (stat(S(a[0])->s, &st))
    return usz(0);
  return usz((size_t)st.st_size);
}
V FFI_rt_read_file(int n, V *a) {
  (void)n;
  FILE *f = fopen(S(a[0])->s, "rb");
  if (!f)
    rt_error();
  V s = rt_str("", 0);
  char b[65536];
  size_t k;
  while ((k = fread(b, 1, sizeof b, f)) > 0)
    sappend(S(s), b, k);
  fclose(f);
  return s;
}
V FFI_rt_write_file(int n, V *a) {
  (void)n;
  FILE *f = fopen(S(a[0])->s, rt_truthy(a[2]) ? "ab" : "wb");
  if (!f)
    return FALSE_;
  Str *t = S(a[1]);
  int ok = fwrite(t->s, 1, t->len, f) == t->len;
  fclose(f);
  return rt_bool(ok);
}
V FFI_rt_dir_entries(int n, V *a) {
  (void)n;
  DIR *d = opendir(S(a[0])->s);
  if (!d)
    rt_error();
  V r = rt_array(0, NULL);
  struct dirent *e;
  while ((e = readdir(d))) {
    if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, ".."))
      continue;
    V s = rt_cstr(e->d_name);
    B_push(r, 1, &s);
  }
  closedir(d);
  return r;
}
V FFI_rt_cwd(int n, V *a) {
  (void)n;
  (void)a;
  char b[4096];
  if (!getcwd(b, sizeof b))
    return rt_cstr(".");
  return rt_cstr(b);
}
V FFI_rt_nanos(int n, V *a) {
  (void)n;
  (void)a;
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return norm(T_U64, (u128)t.tv_sec * 1000000000u + (u128)t.tv_nsec);
}
