primitive Tk
  """
  Token and syntax-tree node kinds.  Lexical tokens and tree nodes share
  one numbering, as in ponyc, so a keyword token can become the node it
  introduces.
  """
  // Lexical tokens
  fun eof(): U16 => 0
  fun id(): U16 => 1
  fun int(): U16 => 2
  fun float(): U16 => 3
  fun string(): U16 => 4
  fun lparen(): U16 => 5
  fun rparen(): U16 => 6
  fun lsquare(): U16 => 7
  fun rsquare(): U16 => 8
  fun lbrace(): U16 => 9
  fun rbrace(): U16 => 10
  fun comma(): U16 => 11
  fun dot(): U16 => 12
  fun tilde(): U16 => 13
  fun chain(): U16 => 14         // .>
  fun colon(): U16 => 15
  fun semi(): U16 => 16
  fun assign(): U16 => 17        // =
  fun arrow(): U16 => 18         // ->
  fun dblarrow(): U16 => 19      // =>
  fun subtype(): U16 => 20       // <:
  fun at(): U16 => 21            // @
  fun atlbrace(): U16 => 22      // @{
  fun pipe(): U16 => 23          // |
  fun amp(): U16 => 24           // &
  fun ephemeral(): U16 => 25     // ^
  fun aliased(): U16 => 26       // !
  fun question(): U16 => 27      // ?
  fun constant(): U16 => 28      // #
  fun backslash(): U16 => 29
  fun ellipsis(): U16 => 30

  // Binary operators
  fun plus(): U16 => 40
  fun minus(): U16 => 41
  fun multiply(): U16 => 42
  fun divide(): U16 => 43
  fun rem(): U16 => 44           // %
  fun mod(): U16 => 45           // %%
  fun plus_tilde(): U16 => 46
  fun minus_tilde(): U16 => 47
  fun multiply_tilde(): U16 => 48
  fun divide_tilde(): U16 => 49
  fun rem_tilde(): U16 => 50
  fun mod_tilde(): U16 => 51
  fun lshift(): U16 => 52
  fun rshift(): U16 => 53
  fun lshift_tilde(): U16 => 54
  fun rshift_tilde(): U16 => 55
  fun op_eq(): U16 => 56
  fun op_ne(): U16 => 57
  fun op_lt(): U16 => 58
  fun op_le(): U16 => 59
  fun op_ge(): U16 => 60
  fun op_gt(): U16 => 61
  fun eq_tilde(): U16 => 62
  fun ne_tilde(): U16 => 63
  fun lt_tilde(): U16 => 64
  fun le_tilde(): U16 => 65
  fun ge_tilde(): U16 => 66
  fun gt_tilde(): U16 => 67
  fun k_and(): U16 => 68
  fun k_or(): U16 => 69
  fun k_xor(): U16 => 70
  fun k_is(): U16 => 71
  fun k_isnt(): U16 => 72

  // Keywords
  fun k_use(): U16 => 80
  fun k_type(): U16 => 81
  fun k_interface(): U16 => 82
  fun k_trait(): U16 => 83
  fun k_primitive(): U16 => 84
  fun k_struct(): U16 => 85
  fun k_class(): U16 => 86
  fun k_actor(): U16 => 87
  fun k_object(): U16 => 88
  fun k_as(): U16 => 89
  fun k_var(): U16 => 90
  fun k_let(): U16 => 91
  fun k_embed(): U16 => 92
  fun k_new(): U16 => 93
  fun k_fun(): U16 => 94
  fun k_be(): U16 => 95
  fun c_iso(): U16 => 96
  fun c_trn(): U16 => 97
  fun c_ref(): U16 => 98
  fun c_val(): U16 => 99
  fun c_box(): U16 => 100
  fun c_tag(): U16 => 101
  fun cap_read(): U16 => 102     // #read
  fun cap_send(): U16 => 103
  fun cap_share(): U16 => 104
  fun cap_alias(): U16 => 105
  fun cap_any(): U16 => 106
  fun k_this(): U16 => 107
  fun k_return(): U16 => 108
  fun k_break(): U16 => 109
  fun k_continue(): U16 => 110
  fun k_consume(): U16 => 111
  fun k_recover(): U16 => 112
  fun k_if(): U16 => 113
  fun k_ifdef(): U16 => 114
  fun k_iftype(): U16 => 115
  fun k_then(): U16 => 116
  fun k_else(): U16 => 117
  fun k_elseif(): U16 => 118
  fun k_end(): U16 => 119
  fun k_while(): U16 => 120
  fun k_do(): U16 => 121
  fun k_repeat(): U16 => 122
  fun k_until(): U16 => 123
  fun k_for(): U16 => 124
  fun k_in(): U16 => 125
  fun k_match(): U16 => 126
  fun k_where(): U16 => 127
  fun k_try(): U16 => 128
  fun k_with(): U16 => 129
  fun k_error(): U16 => 130
  fun k_compile_intrinsic(): U16 => 131
  fun k_compile_error(): U16 => 132
  fun k_not(): U16 => 133
  fun k_digestof(): U16 => 134
  fun k_addressof(): U16 => 135
  fun loc(): U16 => 136          // __loc
  fun k_true(): U16 => 137
  fun k_false(): U16 => 138

  // Tree nodes
  fun none(): U16 => 150
  fun program(): U16 => 151
  fun package(): U16 => 152
  fun module(): U16 => 153
  fun ffidecl(): U16 => 154
  fun members(): U16 => 155
  fun fvar(): U16 => 156
  fun flet(): U16 => 157
  fun fembed(): U16 => 158
  fun params(): U16 => 159
  fun param(): U16 => 160
  fun typeparams(): U16 => 161
  fun typeparam(): U16 => 162
  fun typeargs(): U16 => 163
  fun nominal(): U16 => 164
  fun uniontype(): U16 => 165
  fun isecttype(): U16 => 166
  fun tupletype(): U16 => 167
  fun arrowtype(): U16 => 168
  fun thistype(): U16 => 169
  fun lambdatype(): U16 => 170
  fun barelambdatype(): U16 => 171
  fun seq(): U16 => 172
  fun reference(): U16 => 173
  fun tuple(): U16 => 174
  fun array(): U16 => 175
  fun lambda(): U16 => 176
  fun barelambda(): U16 => 177
  fun lambdacaptures(): U16 => 178
  fun lambdacapture(): U16 => 179
  fun fficall(): U16 => 180
  fun call(): U16 => 181
  fun qualify(): U16 => 182
  fun positionalargs(): U16 => 183
  fun namedargs(): U16 => 184
  fun namedarg(): U16 => 185
  fun neg(): U16 => 186          // unary -
  fun neg_tilde(): U16 => 187    // unary -~
  fun cases(): U16 => 188
  fun k_case(): U16 => 189
  fun withelems(): U16 => 190
  fun withelem(): U16 => 191
  fun idseq(): U16 => 192
  fun dontcare(): U16 => 193     // _
  fun provides(): U16 => 194
  fun question_mark(): U16 => 195 // marks a partial method or call

  fun name(k: U16): String =>
    """
    The source spelling of a token, or a node kind's name.
    """
    match k
    | eof() => "end of file"
    | id() => "identifier"
    | int() => "integer literal"
    | float() => "float literal"
    | string() => "string literal"
    | lparen() => "("
    | rparen() => ")"
    | lsquare() => "["
    | rsquare() => "]"
    | lbrace() => "{"
    | rbrace() => "}"
    | comma() => ","
    | dot() => "."
    | tilde() => "~"
    | chain() => ".>"
    | colon() => ":"
    | semi() => ";"
    | assign() => "="
    | arrow() => "->"
    | dblarrow() => "=>"
    | subtype() => "<:"
    | at() => "@"
    | atlbrace() => "@{"
    | pipe() => "|"
    | amp() => "&"
    | ephemeral() => "^"
    | aliased() => "!"
    | question() => "?"
    | constant() => "#"
    | backslash() => "\\"
    | ellipsis() => "..."
    else
      for (s, t) in Lexemes.symbols().values() do
        if t == k then return s end
      end
      for (s2, t2) in Lexemes.keywords().values() do
        if t2 == k then return s2 end
      end
      "node " + k.string()
    end

  fun is_cap(k: U16): Bool =>
    (k >= c_iso()) and (k <= c_tag())

  fun is_gencap(k: U16): Bool =>
    (k >= cap_read()) and (k <= cap_any())

  fun is_binop(k: U16): Bool =>
    ((k >= plus()) and (k <= k_isnt()))

primitive Lexemes
  fun symbols(): Array[(String, U16)] val =>
    """
    Operator spellings, longest first so the lexer can take the first
    that matches.
    """
    [ ("...", Tk.ellipsis())
      ("==~", Tk.eq_tilde()); ("!=~", Tk.ne_tilde())
      ("<=~", Tk.le_tilde()); (">=~", Tk.ge_tilde())
      ("<<~", Tk.lshift_tilde()); (">>~", Tk.rshift_tilde())
      ("%%~", Tk.mod_tilde())
      ("->", Tk.arrow()); ("=>", Tk.dblarrow()); ("<:", Tk.subtype())
      (".>", Tk.chain()); ("@{", Tk.atlbrace())
      ("+~", Tk.plus_tilde()); ("-~", Tk.minus_tilde())
      ("*~", Tk.multiply_tilde()); ("/~", Tk.divide_tilde())
      ("%~", Tk.rem_tilde()); ("<~", Tk.lt_tilde()); (">~", Tk.gt_tilde())
      ("%%", Tk.mod()); ("<<", Tk.lshift()); (">>", Tk.rshift())
      ("==", Tk.op_eq()); ("!=", Tk.op_ne()); ("<=", Tk.op_le()); (">=", Tk.op_ge())
      ("{", Tk.lbrace()); ("}", Tk.rbrace()); ("(", Tk.lparen())
      (")", Tk.rparen()); ("[", Tk.lsquare()); ("]", Tk.rsquare())
      (",", Tk.comma()); (".", Tk.dot()); ("~", Tk.tilde())
      (":", Tk.colon()); (";", Tk.semi()); ("=", Tk.assign())
      ("+", Tk.plus()); ("-", Tk.minus()); ("*", Tk.multiply())
      ("/", Tk.divide()); ("%", Tk.rem()); ("@", Tk.at())
      ("<", Tk.op_lt()); (">", Tk.op_gt()); ("|", Tk.pipe()); ("&", Tk.amp())
      ("^", Tk.ephemeral()); ("!", Tk.aliased()); ("?", Tk.question())
      ("#", Tk.constant()); ("\\", Tk.backslash())
    ]

  fun keywords(): Array[(String, U16)] val =>
    [ ("compile_intrinsic", Tk.k_compile_intrinsic())
      ("compile_error", Tk.k_compile_error())
      ("use", Tk.k_use()); ("type", Tk.k_type())
      ("interface", Tk.k_interface()); ("trait", Tk.k_trait())
      ("primitive", Tk.k_primitive()); ("struct", Tk.k_struct())
      ("class", Tk.k_class()); ("actor", Tk.k_actor())
      ("object", Tk.k_object()); ("as", Tk.k_as()); ("is", Tk.k_is())
      ("isnt", Tk.k_isnt()); ("var", Tk.k_var()); ("let", Tk.k_let())
      ("embed", Tk.k_embed()); ("new", Tk.k_new()); ("fun", Tk.k_fun())
      ("be", Tk.k_be()); ("iso", Tk.c_iso()); ("trn", Tk.c_trn())
      ("ref", Tk.c_ref()); ("val", Tk.c_val()); ("box", Tk.c_box())
      ("tag", Tk.c_tag()); ("this", Tk.k_this()); ("return", Tk.k_return())
      ("break", Tk.k_break()); ("continue", Tk.k_continue())
      ("consume", Tk.k_consume()); ("recover", Tk.k_recover())
      ("if", Tk.k_if()); ("ifdef", Tk.k_ifdef()); ("iftype", Tk.k_iftype())
      ("then", Tk.k_then()); ("else", Tk.k_else())
      ("elseif", Tk.k_elseif()); ("end", Tk.k_end())
      ("while", Tk.k_while()); ("do", Tk.k_do()); ("repeat", Tk.k_repeat())
      ("until", Tk.k_until()); ("for", Tk.k_for()); ("in", Tk.k_in())
      ("match", Tk.k_match()); ("where", Tk.k_where()); ("try", Tk.k_try())
      ("with", Tk.k_with()); ("error", Tk.k_error()); ("not", Tk.k_not())
      ("and", Tk.k_and()); ("or", Tk.k_or()); ("xor", Tk.k_xor())
      ("digestof", Tk.k_digestof()); ("addressof", Tk.k_addressof())
      ("__loc", Tk.loc()); ("true", Tk.k_true()); ("false", Tk.k_false())
    ]
