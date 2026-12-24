/* hoof's ponyassert.h: pony_assert, as libponyrt's in a debug build. */
#ifndef HOOF_PONYASSERT_H
#define HOOF_PONYASSERT_H

#include <stdio.h>
#include <stdlib.h>

#define pony_assert(expr) \
  ((expr) ? (void)0 : (fprintf(stderr, "%s:%d: %s: Assertion `%s` failed.\n", \
    __FILE__, __LINE__, __func__, #expr), abort()))

#endif
