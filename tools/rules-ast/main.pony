"""
rules-ast FILE...: hoof's parse of each Pony file, as Shanks's trees
(src/rules/ast.pony), one definition per line, in the form of the dump that
checks them against Shanks's own parser.
"""
use "files"
use "../../src/rules"
use "../../src/sexp"
use "../../src/syntax"

actor Main
  new create(env: Env) =>
    var i: USize = 1
    while i < env.args.size() do
      try
        let path = env.args(i)?
        let file = File.open(FilePath(FileAuth(env.root), path))
        let text: String val = file.read_string(file.size())
        let src = Source(path, text)
        let lx = Lexer(src)
        let toks = lx.tokens()
        let p = Parser(src, toks)
        let m = p.module()?
        let ast = RuleAst
        for e in m.children.values() do
          match Names(e.id)
          | "use" => ast.use_clause(e)
          | "class" | "actor" | "primitive" | "struct" | "trait" | "interface" | "type" =>
            try env.out.print(ast.print(ast.entity(e)?)) end
          end
        end
      end
      i = i + 1
    end
