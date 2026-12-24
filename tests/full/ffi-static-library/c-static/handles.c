/* A small C library linked statically (lib<TEST>-static.a), shaped like
 * libponyc's token/ast API that ponyc's ffi-libponyc-standalone test
 * calls: opaque objects made and freed by C, returned as possibly-null
 * pointers, passed back in, and read through accessors. */
#include <stdint.h>
#include <stdlib.h>

typedef struct token { int32_t id; } token_t;
typedef struct ast { token_t* token; int32_t id; } ast_t;

static int32_t live = 0;

/* Null for a negative id: the Pony side's `else` branch. */
token_t* handles_token_new(int32_t id)
{
  if(id < 0)
    return NULL;

  token_t* t = malloc(sizeof(token_t));
  t->id = id;
  live++;
  return t;
}

/* Null unless the id agrees with the token's. */
ast_t* handles_ast_new(token_t* token, int32_t id)
{
  if((token == NULL) || (token->id != id))
    return NULL;

  ast_t* a = malloc(sizeof(ast_t));
  a->token = token;
  a->id = id;
  live++;
  return a;
}

int32_t handles_ast_id(ast_t* ast)
{
  return ast->id;
}

int32_t handles_token_id(ast_t* ast)
{
  return ast->token->id;
}

void handles_ast_free(ast_t* ast)
{
  free(ast);
  live--;
}

void handles_token_free(token_t* token)
{
  free(token);
  live--;
}

/* How many objects are made and not freed. */
int32_t handles_live(void)
{
  return live;
}
