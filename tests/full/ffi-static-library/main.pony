// hoof's stand-in for ponyc's ffi-libponyc-standalone, which links the
// compiler itself as a C library (libponyc-standalone.a, needing
// libponyrt's internals and LLVM's dependencies). What the Pony side does
// is the same: link a static library with `use "lib:..."`, get opaque C
// objects back as NullablePointers, unwrap them with `()?`, pass them back
// in, and free them. The library (c-static/handles.c) is built as
// libffi-static-library-static.a.
//
// Exit codes: 0 all well; 1 a pointer came back null; 2 a wrong id;
// 3 a null that should be was not, or the else branch was not taken;
// 4 objects left unfreed.
use "lib:ffi-static-library-static"

use @handles_token_new[NullablePointer[TokenStub]](token_id: TokenId)
use @handles_ast_new[NullablePointer[AstStub]](token: TokenStub,
  token_id: TokenId)
use @handles_ast_id[TokenId](ast: AstStub)
use @handles_token_id[TokenId](ast: AstStub)
use @handles_ast_free[None](ast: AstStub)
use @handles_token_free[None](token: TokenStub)
use @handles_live[I32]()

struct AstStub
struct TokenStub

type TokenId is I32

actor Main
  new create(env: Env) =>
    // As ffi-libponyc-standalone does.
    try
      let token = @handles_token_new(2)()?
      let ast = @handles_ast_new(token, 2)()?
      if (@handles_ast_id(ast) != 2) or (@handles_token_id(ast) != 2) then
        env.exitcode(2)
        return
      end
      @handles_ast_free(ast)
      @handles_token_free(token)
    else
      env.exitcode(1)
      return
    end

    // A null from C: `()?` raises, and the else branch runs.
    var raised = false
    try
      @handles_token_new(-1)()?
    else
      raised = true
    end
    if not raised then
      env.exitcode(3)
      return
    end

    // A null kept as a NullablePointer, tested without unwrapping.
    let t = @handles_token_new(7)
    try
      let mismatched = @handles_ast_new(t()?, 8)
      if not mismatched.is_none() then
        env.exitcode(3)
        return
      end
      @handles_token_free(t()?)
    else
      env.exitcode(1)
      return
    end

    if @handles_live() != 0 then
      env.exitcode(4)
    end
