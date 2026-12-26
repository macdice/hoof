/* boot/rt.h: the runtime of Pony translated to C by boot/pony2c.awk.

   A value is a tag and a payload.  Numbers carry their type in the tag
   (with LIT for an integer literal whose type nothing has fixed yet: it
   takes the type of what it meets); objects carry a class.  Nothing is
   type checked and nothing is freed: this is only for building hoof
   once, with no Pony compiler. */
#include <stdint.h>
#include <stddef.h>
#include <setjmp.h>

enum {
  T_OBJ, T_NONE, T_BOOL,
  T_U8, T_U16, T_U32, T_U64, T_U128, T_USIZE, T_ULONG,
  T_I8, T_I16, T_I32, T_I64, T_I128, T_ISIZE, T_ILONG,
  T_F32, T_F64,
  T_LIT, T_LITF,       /* literals not yet typed */
  T_TYPE,              /* a builtin type used as a value: U32, String */
  T_PTR,               /* a C pointer */
  T_UNSET              /* an argument left to its default */
};

typedef unsigned __int128 u128;
typedef __int128 i128;
struct Obj;
/* A number's bits are in the word (u or i), or, past 64 bits, boxed
   (big set, p pointing at 128 bits): values stay 16 bytes. */
typedef struct {
  uint32_t t, big;
  union { uint64_t u; int64_t i; double f; struct Obj *o; void *p; } v;
} V;

typedef struct Obj { uint32_t cls; uint32_t n; V f[]; } Obj;

/* Builtin classes; the translator numbers the program's from C_USER. */
enum { C_STRING = 64, C_ARRAY, C_TUPLE, C_ENV, C_OUT, C_ARRAYVALUES,
  C_ARRAYPAIRS, C_ARRAYKEYS, C_STRINGRUNES, C_RANGE, C_INPUT, C_USER = 100 };

typedef struct { uint32_t cls, n; size_t len, cap; char *s; } Str;
typedef struct { uint32_t cls, n; size_t len, cap; V *a; } Arr;

extern V NONE, TRUE_, FALSE_, UNSET;
V rt_num(uint32_t t, u128 w);
V rt_lit(int64_t i);
V rt_litu(uint64_t u);
V rt_litf(double f);
V rt_bool(int b);
V rt_type(uint32_t t);
V rt_str(const char *s, size_t n);
V rt_cstr(const char *s);
V rt_obj(uint32_t cls, uint32_t nfields);
V rt_tuple(int n, V *a);
V *rt_unset16(void);
V rt_tget(V t, int i);
V rt_array(int n, V *a);
V rt_conv(V v, uint32_t t);
int rt_truthy(V v);
int rt_is_int(V v);
uint32_t rt_cls(V v);
V rt_is(V a, V b);
V rt_istuple(V v, int n);
const char *rt_name(V v);

/* Operators: numbers here, objects through their methods. */
V rt_add(V a, V b); V rt_sub(V a, V b); V rt_mul(V a, V b);
V rt_div(V a, V b); V rt_rem(V a, V b); V rt_mod(V a, V b);
V rt_shl(V a, V b); V rt_shr(V a, V b);
V rt_and(V a, V b); V rt_or(V a, V b); V rt_xor(V a, V b);
V rt_eq(V a, V b); V rt_ne(V a, V b);
V rt_lt(V a, V b); V rt_le(V a, V b); V rt_gt(V a, V b); V rt_ge(V a, V b);
V rt_neg(V a); V rt_not(V a);

/* The heap (boot/gc.c): collected, conservatively. */
void *gc_alloc(size_t n, int scan);
void gc_root(void *p, size_t n);
void gc_init(void *stack_base);

/* Errors: a stack of handlers. */
extern jmp_buf *rt_jb;
void rt_error(void) __attribute__((noreturn));
void rt_fail(const char *what, V v) __attribute__((noreturn));

/* Behaviours: one queue, run to empty after Main's constructor. */
typedef V (*Meth)(V, int, V *);
void rt_send(V to, Meth m, int n, V *a);
void rt_run(void);

/* What the translator generates. */
V M_create(V self, int n, V *a);
V B_field(V self, const char *name);
V B_setfield(V self, const char *name, V v);
extern const char *rt_classname[];
V rt_main_create(V self, int n, V *a);
extern uint32_t rt_main_class;
extern uint32_t rt_main_fields;

#define ARG(i, dflt) ((n > (i) && a[i].t != T_UNSET) ? a[i] : (dflt))
#define SF(k) (self.v.o->f[k])
