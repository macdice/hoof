/* hoof's pony.h: what hoof's runtime (written in Pony, lib/builtin/
 * hoof_*.pony) offers C code linked with a program, under ponyc's names:
 * allocating on the calling actor's heap, sending a message from C (with
 * the objects it carries traced), the exit code.  Not all of libponyrt's
 * pony.h: no embedding (pony_init, pony_start) and nothing of the
 * runtime's insides, which aren't laid out as libponyrt's.  The types
 * are opaque; only pointers to them are passed.  PONY_TRACE_* are the
 * trace modes. */
#ifndef HOOF_PONY_H
#define HOOF_PONY_H

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct pony_ctx_t pony_ctx_t;
typedef struct pony_actor_t pony_actor_t;
typedef struct pony_type_t pony_type_t;
typedef struct pony_msg_t pony_msg_t;

#define PONY_TRACE_MUTABLE 0
#define PONY_TRACE_IMMUTABLE 1
#define PONY_TRACE_OPAQUE 2

pony_ctx_t* pony_ctx(void);
void* pony_alloc(pony_ctx_t* ctx, size_t size);
void* pony_alloc_final(pony_ctx_t* ctx, size_t size);
void* pony_realloc(pony_ctx_t* ctx, void* p, size_t size, size_t copy);
pony_actor_t* pony_create(pony_ctx_t* ctx, pony_type_t* type, bool orphaned);
pony_msg_t* pony_alloc_msg(uint32_t index, uint32_t id);
void pony_sendv(pony_ctx_t* ctx, pony_actor_t* to, pony_msg_t* first,
  pony_msg_t* last, bool has_app_msg);
void pony_sendv_single(pony_ctx_t* ctx, pony_actor_t* to, pony_msg_t* first,
  pony_msg_t* last, bool has_app_msg);
void pony_gc_send(pony_ctx_t* ctx);
void pony_gc_recv(pony_ctx_t* ctx);
void pony_send_done(pony_ctx_t* ctx);
void pony_recv_done(pony_ctx_t* ctx);
void pony_trace(pony_ctx_t* ctx, void* p);
void pony_traceknown(pony_ctx_t* ctx, void* p, pony_type_t* t, int m);
void pony_traceunknown(pony_ctx_t* ctx, void* p, int m);
int32_t pony_tracing_enable_categories(uint64_t categories);
int32_t pony_tracing_disable_categories(uint64_t categories);
int32_t pony_tracing_set_categories(uint64_t categories);
void pony_triggergc(pony_ctx_t* ctx);
int pony_get_exitcode(void);
void pony_exitcode(int code);
int32_t pony_scheduler_index(void);
uint32_t pony_schedulers(void);
int pony_os_errno(void);

#ifdef __cplusplus
}
#endif

#endif
