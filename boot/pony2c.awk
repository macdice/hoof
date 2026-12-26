# boot/pony2c.awk: Pony to C, for building hoof with no Pony compiler.
#
#   LC_ALL=C awk -f boot/pony2c.awk boot/rt.c FILE.pony... > out.c
#   cc -Iboot out.c boot/rt.c
#
# POSIX awk only.  Nothing is type checked: values carry their types
# (boot/rt.h), methods are found by name when called, generics are
# erased and capabilities ignored.  A type is used only where it changes
# what runs: a number's declared type fixes a literal's, and a match or
# `as` tests a value against one.  Uses GNU C's statement expressions
# (gcc, clang and tcc have them).
#
# A generic class keeps its type arguments in hidden fields, so a type
# parameter used as a value (HashMap's H.hash(k)) is the real one, when
# the arguments were primitives or the creator's own parameters.
#
# What erasing types costs (enough for hoof, not for every program):
# - iftype takes its first branch, and a method's iftype overloads
#   give way to its first definition;
# - where a type parameter's value isn't known, H.hash(k) is k.hash(),
#   as HashEq;
# - a match can't tell Array[A] from Array[B], and an untyped literal
#   passes as any number type;
# - `f.create()` on a field is its type's constructor only for create.
# Not here: partial application, FFI other than the runtime's FFI_
# functions, concurrency (behaviours run from one queue).

BEGIN {
  ntok = 0
  split("actor class primitive struct trait interface type use", a, " ")
  for (i in a) ENTITY[a[i]] = 1
  split("end else elseif then do until | ) ] } , => fun new be in where : eof ; <file>", a, " ")
  for (i in a) STOP[a[i]] = 1
  for (k in ENTITY) STOP[k] = 1
  split("iso val ref box tag trn", a, " ")
  for (i in a) CAP[a[i]] = 1
  split("+ - * / % %% << >> == != < <= > >= and or xor is isnt +~ -~ *~ /~ %~ %%~ <<~ >>~ ==~ !=~ <~ <=~ >~ >=~ +? -? *? /? %? %%?", a, " ")
  for (i in a) BINOP[a[i]] = 1
  OPFN["+"] = "rt_add"; OPFN["-"] = "rt_sub"; OPFN["*"] = "rt_mul"
  OPFN["/"] = "rt_div"; OPFN["%"] = "rt_rem"; OPFN["%%"] = "rt_mod"
  OPFN["<<"] = "rt_shl"; OPFN[">>"] = "rt_shr"
  OPFN["=="] = "rt_eq"; OPFN["!="] = "rt_ne"; OPFN["<"] = "rt_lt"
  OPFN["<="] = "rt_le"; OPFN[">"] = "rt_gt"; OPFN[">="] = "rt_ge"
  OPFN["xor"] = "rt_xor"; OPFN["is"] = "rt_is"
  # The numbers, and other builtin types a program names.
  split("U8 U16 U32 U64 U128 USize ULong I8 I16 I32 I64 I128 ISize ILong F32 F64", a, " ")
  for (i in a) NUM[a[i]] = "T_" toupper(a[i])
  BTYPE["None"] = "T_NONE"; BTYPE["Bool"] = "T_BOOL"
  BTYPE["String"] = "C_STRING"; BTYPE["Array"] = "C_ARRAY"
  for (k in NUM) BTYPE[k] = NUM[k]
  # Methods the runtime calls on objects, so every program has them.
  split("add sub mul div rem mod eq ne lt le gt ge string neg op_not op_and op_or op_xor shl shr has_next next create apply update dispose", a, " ")
  for (i in a) CALLED[a[i]] = 1
  for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i
  # A NUL byte, inside the translator: some awks' strings can't hold one.
  NUL = "\001NUL\001"
  nlab = 0; nanon = 0; ncls = 0; LV = 0
  ARCH = ARCH ? ARCH : "x86_64"
}

# ---- Input: the runtime's builtin methods, then the Pony sources ----

FILENAME ~ /rt\.c$/ {
  if ($0 ~ /^V B_[a-z_0-9]+\(V [a-z]+, int n, V \*a\)/) { s = $2; sub(/\(.*/, "", s); sub(/^B_/, "", s); BUILTIN[s] = 1 }
  next
}

FNR == 1 { instr = 0; incomment = 0; if (ntok) addtok("<file>", "op"); curfile = FILENAME }
{ lex($0) }

function addtok(t, k) {
  ntok++; TK[ntok] = t; TT[ntok] = k; TN[ntok] = firstonline
  TL[ntok] = FNR; TF[ntok] = curfile; firstonline = 0
}

function lex(line,   i, n, c, rest, m, q, j) {
  firstonline = 1
  n = length(line); i = 1
  while (i <= n) {
    if (incomment) {
      rest = substr(line, i)
      if (substr(rest, 1, 2) == "*/") { incomment--; i += 2; continue }
      if (substr(rest, 1, 2) == "/*") { incomment++; i += 2; continue }
      i++; continue
    }
    if (instr == 3) {
      rest = substr(line, i)
      j = index(rest, "\"\"\"")
      if (j == 0) { strbuf = strbuf rest "\n"; return }
      while (substr(rest, j + 3, 1) == "\"") j++
      strbuf = strbuf substr(rest, 1, j - 1)
      instr = 0; addtok(dedent(strbuf), "str"); i += j + 2; continue
    }
    if (instr == 1) {
      while (i <= n) {
        c = substr(line, i, 1)
        if (c == "\\") { strbuf = strbuf substr(line, i, 2); i += 2; continue }
        if (c == "\"") break
        strbuf = strbuf c; i++
      }
      if (i > n) { strbuf = strbuf "\n"; return }
      instr = 0; addtok(unescape(strbuf), "str"); i++; continue
    }
    c = substr(line, i, 1)
    if (c == " " || c == "\t" || c == "\r") { i++; continue }
    rest = substr(line, i)
    if (substr(rest, 1, 2) == "//") return
    if (substr(rest, 1, 2) == "/*") { incomment = 1; i += 2; continue }
    if (substr(rest, 1, 3) == "\"\"\"") { instr = 3; strbuf = ""; i += 3; continue }
    if (c == "\"") { instr = 1; strbuf = ""; i++; continue }
    if (c == "\\") {   # an annotation: \nodoc\ and the like
      j = index(substr(rest, 2), "\\")
      i += (j ? j + 1 : length(rest)); continue
    }
    if (c == "'") {
      j = 2
      while (j <= length(rest) && substr(rest, j, 1) != "'") j += (substr(rest, j, 1) == "\\" ? 2 : 1)
      addtok(charval(unescape(substr(rest, 2, j - 2))), "num"); i += j; continue
    }
    if (match(rest, /^0[xX][0-9a-fA-F_]+/) || match(rest, /^0[bB][01_]+/)) {
      addtok(substr(rest, 1, RLENGTH), "num"); i += RLENGTH; continue
    }
    if (match(rest, /^[0-9][0-9_]*(\.[0-9][0-9_]*)?([eE][-+]?[0-9]+)?/)) {
      m = substr(rest, 1, RLENGTH)
      addtok(m, (m ~ /[.eE]/) ? "flt" : "num"); i += RLENGTH; continue
    }
    if (match(rest, /^[A-Za-z_][A-Za-z0-9_']*/)) {
      addtok(substr(rest, 1, RLENGTH), "id"); i += RLENGTH; continue
    }
    if (c == "#" && match(rest, /^#[a-z]+/)) { addtok(substr(rest, 1, RLENGTH), "id"); i += RLENGTH; continue }
    q = substr(rest, 1, 3)
    if (q == "<<~" || q == ">>~" || q == "==~" || q == "!=~" || q == "<=~" || q == ">=~" || q == "%%~" || q == "%%?") { addtok(q, "op"); i += 3; continue }
    q = substr(rest, 1, 2)
    if (q ~ /^(<:|=>|->|==|!=|<=|>=|<<|>>|\.>|%%|\+~|-~|\*~|\/~|%~|<~|>~|\+\?|-\?|\*\?|\/\?|%\?)$/) { addtok(q, "op"); i += 2; continue }
    addtok(c, "op"); i++
  }
}

function dedent(s,   n, lines, i, ind, m, out, l) {
  sub(/^[ \t]*\n/, "", s)
  n = split(s, lines, "\n")
  ind = -1
  for (i = 1; i <= n; i++) {
    l = lines[i]
    if (l ~ /^[ \t]*$/) continue
    match(l, /^[ \t]*/)
    if (ind < 0 || RLENGTH < ind) ind = RLENGTH
  }
  if (ind < 0) ind = 0
  out = ""
  for (i = 1; i <= n; i++) {
    l = lines[i]
    out = out (i > 1 ? "\n" : "") substr(l, ind + 1)
  }
  return unescape(out)
}

# Pony's escapes, to the bytes they stand for.
function unescape(s,   out, i, n, c, d, h) {
  out = ""; n = length(s)
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (c != "\\") { out = out c; continue }
    d = substr(s, ++i, 1)
    if (d == "n") out = out "\n"
    else if (d == "t") out = out "\t"
    else if (d == "r") out = out "\r"
    else if (d == "0") out = out NUL
    else if (d == "a") out = out "\007"
    else if (d == "b") out = out "\010"
    else if (d == "f") out = out "\014"
    else if (d == "v") out = out "\013"
    else if (d == "e") out = out "\033"
    else if (d == "x") { out = out byte(hexval(substr(s, i + 1, 2))); i += 2 }
    else if (d == "u") { out = out utf8(hexval(substr(s, i + 1, 4))); i += 4 }
    else if (d == "U") { out = out utf8(hexval(substr(s, i + 1, 6))); i += 6 }
    else out = out d
  }
  return out
}

function hexval(h,   v, i, c) {
  v = 0; h = tolower(h)
  for (i = 1; i <= length(h); i++) { c = index("0123456789abcdef", substr(h, i, 1)); v = v * 16 + c - 1 }
  return v
}

function byte(c) { return c == 0 ? NUL : sprintf("%c", c) }

function utf8(c) {
  if (c < 128) return byte(c)
  if (c < 2048) return sprintf("%c%c", 192 + int(c / 64), 128 + c % 64)
  if (c < 65536) return sprintf("%c%c%c", 224 + int(c / 4096), 128 + int(c / 64) % 64, 128 + c % 64)
  return sprintf("%c%c%c%c", 240 + int(c / 262144), 128 + int(c / 4096) % 64, 128 + int(c / 64) % 64, 128 + c % 64)
}

function charval(s,   v, i) {
  gsub(NUL, "\001", s)   # (then counted as 0 below)
  v = 0
  for (i = 1; i <= length(s); i++) v = v * 256 + (substr(s, i, 1) == "\001" ? 0 : ORD[substr(s, i, 1)])
  return v ""
}

# ---- Tokens ----

function tok() { return TK[p] }
function istok(x) { return TK[p] == x && TT[p] != "str" }
function adv() { p++ }
function expect(x) {
  if (!istok(x)) die("expected '" x "', found '" TK[p] "'")
  p++
}
function die(msg) {
  printf("%s:%d: pony2c: %s\n", TF[p], TL[p], msg) > "/dev/stderr"
  exit 1
}
function stops() { return TT[p] != "str" && (TK[p] in STOP) }
function newl() { return "_t" (++nlab) }

# ---- Output: C names ----

function cname(s) { gsub(/'/, "_q", s); gsub(/[^A-Za-z0-9_]/, "_", s); return s }
function cstr(s,   out, i, n, c, o, len) {
  out = ""; n = length(s); len = 0
  for (i = 1; i <= n; i++) {
    len++
    if (substr(s, i, length(NUL)) == NUL) { out = out "\\000"; i += length(NUL) - 1; continue }
    c = substr(s, i, 1); o = ORD[c]
    if (c == "\"" || c == "\\") out = out "\\" c
    else if (c == "?") out = out "\\?"
    else if (o >= 32 && o < 127) out = out c
    else out = out sprintf("\\%03o", o)
  }
  return "rt_str(\"" out "\", " len ")"
}

# ---- Parsing ----

END {
  if (exitcode) exit exitcode
  addtok("eof", "eof")
  prescan()
  p = 1
  while (!istok("eof")) top()
  emit()
}

# Which package defines which types: a package is a directory, known by
# its last name ("collections", "sema").
function prescan(   i, j, pk) {
  for (i = 1; i < ntok; i++) {
    if (TT[i] != "id" || !TN[i] || !(TK[i] in ENTITY) || TK[i] == "use") continue
    j = i + 1
    while (TK[j] in CAP) j++
    pk = pkgof(TF[i])
    DEF[pk, TK[j]] = 1
    if (!index(" " NAMEPKGS[TK[j]] " ", " " pk " ")) NAMEPKGS[TK[j]] = NAMEPKGS[TK[j]] " " pk
  }
}

function pkgof(f) { sub(/\/[^\/]*$/, "", f); sub(/.*\//, "", f); return f }

# A type's name as written, to the program's key for it (PKG.Name): its
# own package's, else a package the file uses, else the one package
# that has it; a builtin type keeps its name.
function qualify(name,   f, n, list, i) {
  if ((CURPKG, name) in DEF) return CURPKG "." name
  f = TF[p]
  n = split(USES[f], list, " ")
  for (i = 1; i <= n; i++) if ((list[i], name) in DEF) return list[i] "." name
  if (split(NAMEPKGS[name], list, " ") == 1 && !(name in BTYPE)) return list[1] "." name
  return name
}

function top(   k, u) {
  if (istok("<file>")) { adv(); return }
  CURPKG = pkgof(TF[p])
  if (TT[p] == "str") { adv(); return }   # a package's docstring
  k = tok()
  if (k == "use") {
    adv()
    if (TT[p] == "id" && TK[p + 1] == "=") { adv(); adv() }   # use x = "pkg"
    if (TT[p] == "str") { u = tok(); sub(/.*\//, "", u); USES[TF[p]] = USES[TF[p]] " " u }
    skip_to_entity(); return
  }
  if (k == "type") { adv(); alias(); return }
  if (k in ENTITY) { entity(); return }
  die("unexpected '" k "' at the top")
}

function skip_to_entity() {
  while (!istok("eof") && !istok("<file>") && !(TT[p] == "id" && TN[p] && (TK[p] in ENTITY))) adv()
}

function alias(   name, t, saved_tp) {
  name = CURPKG "." tok(); adv()
  saved_tp = TP
  TP = typeparams_skip()
  ALIASTP[name] = TP
  expect("is")
  TYNOMQ = ""; LASTTA = ""
  t = ptype()
  ALIAS[name] = t; KIND[name] = "alias"
  if (TYNOMQ != "") { ALIASNOM[name] = TYNOMQ; ALIASTA[name] = LASTTA }
  TP = saved_tp
  if (TT[p] == "str") adv()
}

function typeparams_skip(   names) {
  names = ""
  if (!istok("[")) return ""
  adv()
  while (!istok("]")) {
    names = names " " tok(); adv()
    if (istok(":")) { adv(); ptype() }
    if (istok("=")) { adv(); ptype() }
    if (istok(",")) adv()
  }
  adv()
  return names
}

# class Name[A] is T: its fields, then its methods.
function entity(   kind, name, saved_tp, n, tps, i) {
  kind = tok(); adv()
  if (kind == "struct") kind = "class"
  while (tok() in CAP) adv()
  name = CURPKG "." tok(); adv()
  saved_tp = TP
  TP = typeparams_skip()
  newclass(name, kind)
  # Its type arguments, at run time: a hidden field for each parameter
  # (so HashMap's H.hash(k) is HashKey's, HashIs's or HashEq's).
  if (kind == "class" || kind == "actor") {
    CLSTP[name] = TP
    n = split(TP, tps, " ")
    for (i = 1; i <= n; i++) { TPIDX[name, tps[i]] = NFLD[name]; FIDX[name, "$" tps[i]] = NFLD[name]++ }
  }
  if (istok("is")) { adv(); provides(name) }
  if (TT[p] == "str") adv()
  members(name)
  TP = saved_tp
}

function newclass(name, kind) {
  ncls++; CLS[ncls] = name; KIND[name] = kind; NFLD[name] = 0
  if (kind != "trait" && kind != "interface") CID[name] = "C_" cname(name)
}

function provides(name,   t) {
  PROVNAMES = ""
  t = ptype()
  # The nominal names in what was parsed are the provided types.
  PROV[name] = PROVNAMES
}

function members(cls,   k) {
  while (1) {
    k = tok()
    if (TT[p] == "id" && (k == "var" || k == "let" || k == "embed")) { field(cls); continue }
    if (TT[p] == "id" && (k == "fun" || k == "new" || k == "be")) { method(cls); continue }
    if (istok("end") || istok("eof") || istok("<file>") || (TT[p] == "id" && (k in ENTITY) && TN[p])) return
    die("unexpected '" k "' in " cls)
  }
}

function field(cls,   name, k, init, t) {
  adv()
  name = tok(); adv()
  expect(":")
  TYNOMQ = ""; LASTTA = ""
  ptype()
  t = TYNUM
  FTYNOM[cls, name] = TYNOMQ
  FTA[cls, name] = tacode(LASTTA, cls)
  k = NFLD[cls]++
  FIDX[cls, name] = k; FTYPE[cls, name] = t; FNAMES[name] = 1
  FIELDS[cls] = FIELDS[cls] " " name
  if (istok("=")) {
    adv()
    init = field_init(cls)
    FINIT[cls] = FINIT[cls] "  SF(" k ") = " conv(init, t) ";\n"
  }
  if (TT[p] == "str") adv()
}

# A field's initialiser, compiled where the constructors will run it.
function field_init(cls,   c) {
  enter_fn(cls, "fun", "")
  c = pexpr()
  leave_fn()
  return c
}

# A method: a C function CLS__NAME(self, n, args).
function method(cls,   kind, name, saved_tp, params, ret, body, f, i, np, pre, ptypes, hasbody, pc, over) {
  kind = tok(); adv()
  while (tok() in CAP || TK[p] == "@") adv()
  name = tok(); adv()
  saved_tp = TP
  TP = TP typeparams_skip()
  enter_fn(cls, kind, "")
  np = params_list(cls, name)
  pc = PARAMCODE
  ret = ""
  if (istok(":")) { adv(); ptype(); ret = TYNUM }
  LVRET[LV] = ret
  if (istok("?")) adv()
  # An iftype overload: generics are erased, so the first one stays.
  over = 0
  if (istok("iftype")) {
    adv(); iftype_cond()
    over = ((cls, name) in METH)
  }
  hasbody = 0
  if (istok("=>")) {
    adv(); hasbody = 1
    # A docstring: a string first, with more of the body after it.
    if (TT[p] == "str" && TN[p + 1] && (TT[p + 1] == "str" || !(TK[p + 1] in STOP))) adv()
    body = pseq()
  }
  f = cname(cls) "__" cname(name)
  if (over) f = f "__over" (++nlab)
  if (hasbody) {
    if (!over) defmethod(cls, name, kind, f)
    finish_fn(f, pc, body, ret, kind, cls)
  } else {
    if (TT[p] == "str") adv()   # its docstring
    leave_fn()
    ABSTRACT[cls, name] = 1
  }
  TP = saved_tp
}

function defmethod(cls, name, kind, f) {
  METH[cls, name] = f; MKIND[cls, name] = kind
  MNAMES[name] = 1
  if (kind == "new") CTORS[cls] = CTORS[cls] " " name
}

# (a: T, b: U = d): locals from the arguments, PARAMCODE their C.
function params_list(cls, mname,   i, name, t, d, code) {
  code = ""; i = 0
  expect("(")
  while (!istok(")")) {
    name = tok(); adv()
    t = ""
    if (istok(":")) { adv(); ptype(); t = TYNUM }
    d = "NONE"
    if (istok("=")) { adv(); d = pexpr() }
    if (!((mname, name) in PIDX)) PIDX[mname, name] = i
    code = code "  " declare(name, t) " = " conv("ARG(" i ", " d ")", t) ";\n"
    i++
    if (istok(",")) adv()
  }
  adv()
  PARAMCODE = code
  return i
}

# s with every pat replaced by r, literally (gsub would read & in r).
function repl(s, pat, r,   out, i, n) {
  out = ""; n = length(pat)
  while ((i = index(s, pat)) > 0) { out = out substr(s, 1, i - 1) r; s = substr(s, i + n) }
  return out s
}

function conv(c, t) { return t == "" ? c : "rt_conv(" c ", " t ")" }

# ---- Functions being compiled: locals, captures, loops and trys ----

function enter_fn(cls, kind, ret) {
  LV++
  LVCLS[LV] = cls; LVKIND[LV] = kind; LVRET[LV] = ret
  NLOC[LV] = 0; BD[LV] = 0; NTRY[LV] = 0; NLOOP[LV] = 0; HASTRY[LV] = 0
  NCAP[LV] = 0; LAMBDA[LV] = 0
}

function leave_fn() { LV-- }

function finish_fn(f, pre, body, ret, kind, cls,   code, vl) {
  vl = HASTRY[LV] ? "volatile V" : "V"
  code = "V " f "(V self, int n, V *a) {\n  (void)n; (void)a;\n" pre
  if (kind == "new") code = code FINIT[cls]
  if (kind == "new") code = code "  " body ";\n  return self;\n}\n"
  else code = code "  return " conv(body, ret) ";\n}\n"
  gsub(/@VL@/, vl, code)
  FN[++NFN] = code
  PR[++NPR] = "V " f "(V self, int n, V *a);"
  leave_fn()
}

function declare(name, t,   c) {
  c = "v_" cname(name) "_" (++nlab)
  NLOC[LV]++
  LOCN[LV, NLOC[LV]] = name; LOCC[LV, NLOC[LV]] = c
  LOCD[LV, NLOC[LV]] = BD[LV]; LOCT[LV, NLOC[LV]] = t
  return "@VL@ " c
}

function block_in() { BD[LV]++ }
function block_out() {
  while (NLOC[LV] > 0 && LOCD[LV, NLOC[LV]] >= BD[LV]) NLOC[LV]--
  BD[LV]--
}

# The C for a name at level lv: a local, a field, or a capture.
function lookup(name, lv,   i, k, r) {
  if (lv < 1) return ""
  for (i = NLOC[lv]; i >= 1; i--) if (LOCN[lv, i] == name) { LOOKT = LOCT[lv, i]; return LOCC[lv, i] }
  if ((LVCLS[lv], name) in FIDX) { LOOKT = FTYPE[LVCLS[lv], name]; LOOKNOM = FTYNOM[LVCLS[lv], name]; LOOKTA = FTA[LVCLS[lv], name]; return "SF(" FIDX[LVCLS[lv], name] ")" }
  if (ANONFN[lv]) return lookup(name, lv - 1)
  if (!LAMBDA[lv]) return ""
  for (i = 1; i <= NCAP[lv]; i++) if (CAPN[lv, i] == name) { LOOKT = ""; return "SF(" (NFLD[LVCLS[lv]] + i - 1) ")" }
  r = lookup(name, lv - 1)
  if (r == "") return ""
  k = ++NCAP[lv]; CAPN[lv, k] = name; CAPC[lv, k] = r
  LOOKT = ""
  return "SF(" (NFLD[LVCLS[lv]] + k - 1) ")"
}

# ---- Sequences and expressions ----

# Expressions to a terminator, each its own statement: ({ a; b; c; }).
function pseq(   items, n, c, saved, last) {
  saved = PD
  block_in()
  items = ""; n = 0; last = "NONE"
  while (1) {
    while (istok(";")) adv()
    if (stops()) break
    PD = ""
    c = pexpr()
    if (n > 0) items = items last "; "
    items = items PD
    last = c; n++
  }
  block_out()
  PD = saved
  if (n == 0) return "NONE"
  if (n == 1 && items == "") return last
  return "({ " items last "; })"
}

# An assignment's target leaves LVA, the C that stores @R@ in it, and
# LVX, the C it was parsed as (so a target is known as one only if
# nothing followed it).  `a = b` gives a's old value.
function pexpr(   lhs, rhs, k, kind, c, t, a) {
  LVK = ""
  lhs = pbinary()
  if (!istok("=")) return lhs
  if (LVX != lhs || LVK == "") die("can't assign to this")
  kind = LVK; c = LVC; a = LVA
  adv()
  rhs = pexpr()
  if (kind == "var") {
    k = newl()
    return "({ V " k " = " rhs "; V " k "o = " c "; " repl(a, "@R@", k) "; " k "o; })"
  }
  return repl(a, "@R@", rhs)
}

function pbinary(   l, op, r, k) {
  l = punary()
  while (TT[p] == "op" || TT[p] == "id") {
    op = tok()
    if (!(op in BINOP)) break
    if ((op == "-" || op == "-~") && TN[p]) break
    adv()
    r = punary()
    LVK = ""
    sub(/[~?]$/, "", op)
    if (op == "and" || op == "or") {
      # Bools short-circuit; numbers are bitwise.  r appears once.
      k = newl()
      l = "({ V " k " = " l "; int " k "b = " k ".t == T_BOOL; V " k "r = (" k "b && " (op == "and" ? "!" : "") k ".v.u) ? " (op == "and" ? "FALSE_" : "TRUE_") " : " r "; " k "b ? " k "r : rt_" op "(" k ", " k "r); })"
    } else if (op == "isnt") l = "rt_not(rt_is(" l ", " r "))"
    else l = OPFN[op] "(" l ", " r ")"
  }
  return l
}

function punary(   k, e) {
  k = tok()
  if (TT[p] == "id" && k == "not") { adv(); return "rt_not(" punary() ")" }
  if ((k == "-" || k == "-~") && TT[p] == "op") { adv(); return "rt_neg(" punary() ")" }
  if (TT[p] == "id" && k == "consume") {
    adv(); if (tok() in CAP) adv()
    return punary()
  }
  if (TT[p] == "id" && (k == "addressof" || k == "digestof")) {
    adv(); e = punary()
    return "({ V " (k = newl()) " = " e "; rt_num(T_USIZE, (u128)(uintptr_t)" k ".v.o); })"
  }
  return ppostfix(pterm())
}

# Calls, fields, type arguments and `as` after a term.  A type, still
# the placeholder @TY:Name@, may be called or have a method called.
function ppostfix(e,   name, args, k, ty, tyname, tav) {
  while (1) {
    tyname = (e ~ /^@TY:[^@ ]+@$/) ? substr(e, 5, length(e) - 5) : ""
    tav = "NULL"
    if (tyname ~ /#/) { tav = TACODE[substr(tyname, index(tyname, "#") + 1)]; tyname = substr(tyname, 1, index(tyname, "#") - 1) }
    if (istok(".") || istok(".>")) {
      k = tok(); adv()
      name = tok(); adv()
      if (istok("[") && !TN[p]) skip_typeargs()
      if (tyname != "") {
        args = (istok("(") && !TN[p]) ? pargs(name) : "0, NULL"
        e = "TYM_" cname(tyname) "__" cname(name) "(" tav ", " args ")"
        TYM[tyname, name] = 1; CALLED[name] = 1
        LVK = ""
        continue
      }
      if (istok("(") && !TN[p] && FIELDNOM != "" && FIELDNOMX == e && e ~ /^SF\(/ && name == "create") {
        # f.create() on a field: its type's constructor, if it has one
        # (as `_map = _map.create(n)` in a constructor).
        ty = FIELDNOM
        e = "TYX_" cname(ty) "__" cname(name) "(" (FIELDTA == "" ? "NULL" : FIELDTA) ", " e ", " pargs(name) ")"
        TYX[ty, name] = 1; CALLED[name] = 1; TYM[ty, name] = 1
        FIELDNOM = ""; LVK = ""
        continue
      }
      if (istok("(") && !TN[p]) {
        args = pargs(name)
        if (istok("?") && TK[p + 1] == "=" && TT[p + 1] == "op") adv()
        if (istok("=") && k == ".") {
          # o.f(i) = v: a field's update.
          CALLED_F[name] = 1
          ty = newl()
          CALLED["update"] = 1
          LVK = "call"
          LVA = "({ V " ty "[" (ARGN + 1) "]; V " ty "r = F_" cname(name) "(" e "); " ARGFILL(ty) ty "[" ARGN "] = @R@; M_update(" ty "r, " (ARGN + 1) ", " ty "); })"
          e = call(e, name, args, 0); LVX = e
          continue
        }
        e = call(e, name, args, k == ".>")
        LVK = ""
      } else if (name ~ /^_[0-9]+$/) {
        e = "rt_tget(" e ", " (substr(name, 2) - 1) ")"
        LVK = ""
      } else {
        CALLED_F[name] = 1
        LVK = "dot"; LVA = "FS_" cname(name) "(" e ", @R@)"
        e = "F_" cname(name) "(" e ")"
        LVX = e
      }
      continue
    }
    if (istok("(") && !TN[p]) {
      if (tyname != "") {
        e = "TYC_" cname(tyname) "(" tav ", " pargs("create") ")"
        TYC[tyname] = 1
        LVK = ""
        continue
      }
      args = pargs("apply")
      if (istok("?") && TK[p + 1] == "=" && TT[p + 1] == "op") adv()
      if (istok("=")) {
        # a(i) = v: a.update(i, v)
        k = newl()
        CALLED["update"] = 1
        LVK = "call"
        LVA = "({ V " k "[" (ARGN + 1) "]; V " k "r = " e "; " ARGFILL(k) k "[" ARGN "] = @R@; M_update(" k "r, " (ARGN + 1) ", " k "); })"
        e = call(e, "apply", args, 0); LVX = e
        continue
      }
      e = call(e, "apply", args, 0)
      LVK = ""
      continue
    }
    if (istok("[") && !TN[p]) { skip_typeargs(); continue }
    if (istok("?")) { adv(); continue }
    if (istok("~")) die("partial application isn't supported")
    if (TT[p] == "id" && tok() == "as") {
      adv(); TYKEEP = ""; ty = ptype()
      k = newl()
      gsub(/@V@/, k, ty)
      e = "({ V " k " = " e "; if (!(" ty ")) rt_error(); " askeep(k, TYKEEP) "; })"
      LVK = ""
      continue
    }
    return e
  }
}

# Arguments: positional, then `where name = value` (whose places are
# @P:method:name@ until the end, when the methods are all known).
function pargs(mname,   n, name, av, nk, nv, nn, i) {
  expect("(")
  n = 0; nn = 0
  while (!istok(")") && !istok("where")) {
    av[n++] = pseq()
    if (istok(",")) adv()
  }
  if (istok("where")) {
    adv()
    while (!istok(")")) {
      name = tok(); adv(); expect("=")
      nn++; nk[nn] = "@P:" mname ":" name "@"; nv[nn] = pseq()
      PUSED[mname, name] = 1
      if (istok(",")) adv()
    }
  }
  adv()
  ARGN = n; NAMEDN = nn
  for (i = 0; i < n; i++) ARGV0[i] = av[i]
  for (i = 1; i <= nn; i++) { NAMEDK[i] = nk[i]; NAMEDV[i] = nv[i] }
  return argarray()
}

# The arguments just parsed as (n, array) for a C call.
function argarray(   k, c, i) {
  if (ARGN == 0 && NAMEDN == 0) return "0, NULL"
  k = newl()
  if (NAMEDN == 0) {
    c = ""
    for (i = 0; i < ARGN; i++) c = c (i ? ", " : "") ARGV0[i]
    return ARGN ", (V[]){" c "}"
  }
  c = "({ V *" k " = rt_unset16(); "
  for (i = 0; i < ARGN; i++) c = c k "[" i "] = " ARGV0[i] "; "
  for (i = 1; i <= NAMEDN; i++) c = c k "[" NAMEDK[i] "] = " NAMEDV[i] "; "
  return "16, " c k "; })"
}

function ARGFILL(k,   c, i) {
  c = ""
  for (i = 0; i < ARGN; i++) c = c k "[" i "] = " ARGV0[i] "; "
  return c
}

# x as (_, T): the places of the tuple that aren't _, alone or as a
# tuple.
function askeep(k, keep,   n, list, i, c) {
  if (keep == "") return k
  n = split(keep, list, " ")
  if (n == 1) return "rt_tget(" k ", " list[1] ")"
  c = ""
  for (i = 1; i <= n; i++) c = c (i > 1 ? ", " : "") "rt_tget(" k ", " list[i] ")"
  return "rt_tuple(" n ", (V[]){" c "})"
}

function call(recv, name, args, chain,   k) {
  CALLED[name] = 1
  if (chain) { k = newl(); return "({ V " k " = " recv "; M_" cname(name) "(" k ", " args "); " k "; })" }
  return "M_" cname(name) "(" recv ", " args ")"
}

# [A, B]: read past, giving what each is as a token: tp:NAME (a type
# parameter), nom:PKG.Name (a nominal type) or none.
function skip_typeargs(   saved, savedn, toks) {
  saved = PROVNAMES; savedn = TYNUM
  expect("[")
  toks = ""
  while (!istok("]")) {
    TYTP = ""; TYNOMQ = ""
    ptype()
    toks = toks " " (TYTP != "" ? "tp:" TYTP : TYNOMQ != "" ? "nom:" TYNOMQ : "none")
    if (istok(",")) adv()
  }
  adv()
  PROVNAMES = saved; TYNUM = savedn
  return toks
}

# Type argument tokens to C: an array of their values, where a value is
# known (a primitive, or a type parameter of cls, in its methods).
function tacode(toks, cls,   n, list, i, c, k, any) {
  n = split(toks, list, " ")
  c = ""; any = 0
  for (i = 1; i <= n; i++) {
    k = list[i]
    if (k ~ /^tp:/ && (cls, substr(k, 4)) in TPIDX) { k = "SF(" TPIDX[cls, substr(k, 4)] ")"; any = 1 }
    else if (k ~ /^nom:/) { k = "@TP:" substr(k, 5) "@"; any = 1 }
    else k = "NONE"
    c = c (i > 1 ? ", " : "") k
  }
  return any ? "(V[]){" c "}" : "NULL"
}

function pterm(   k, c, t, name, n, i, e, items, kk, ta) {
  k = tok()
  if (TT[p] == "num") { adv(); return numlit(k) }
  if (TT[p] == "flt") { adv(); gsub(/_/, "", k); return "rt_litf(" k ")" }
  if (TT[p] == "str") { adv(); return cstr(k) }
  if (TT[p] == "op") {
    if (k == "(") return ptuple()
    if (k == "[") return parray()
    if (k == "{") return plambda()
    if (k == "@") return pffi()
    die("unexpected '" k "'")
  }
  if (k == "this") { adv(); return "self" }
  if (k == "true") { adv(); return "TRUE_" }
  if (k == "false") { adv(); return "FALSE_" }
  if (k == "let" || k == "var" || k == "embed") return pdecl()
  if (k == "if") return pif()
  if (k == "ifdef") return pifdef()
  if (k == "iftype") return piftype()
  if (k == "while") return pwhile()
  if (k == "repeat") return prepeat()
  if (k == "for") return pfor()
  if (k == "match") return pmatch()
  if (k == "try") return ptry()
  if (k == "with") return pwith()
  if (k == "recover") { adv(); if (tok() in CAP) adv(); c = pseq(); expect("end"); return c }
  if (k == "object") return pobject()
  if (k == "return") return pjump("return")
  if (k == "break") return pjump("break")
  if (k == "continue") return pjump("continue")
  if (k == "error") { adv(); return "({ rt_error(); NONE; })" }
  if (k == "compile_error" || k == "compile_intrinsic") { adv(); if (TT[p] == "str") adv(); return "({ rt_fail(\"" k "\", NONE); NONE; })" }
  if (k == "__loc") { adv(); return "NONE" }
  if (TT[p] != "id") die("unexpected '" k "'")
  adv()
  if (k == "_") { LVK = "decl"; LVX = "@DONTCARE@"; LVA = "(@R@)"; return LVX }
  if (k ~ /^_?[A-Z]/) {
    # A type: a value, called, or a method of it.
    name = k
    if (istok(".") && TK[p + 1] ~ /^[A-Z]/) { adv(); name = tok(); adv() }   # pkg.Type
    ta = ""
    if (istok("[") && !TN[p]) ta = skip_typeargs()
    k = ++nta
    if (index(" " TP " ", " " name " ")) {
      TACODE[k] = ((LVCLS[LV], name) in TPIDX) ? "(V[]){SF(" TPIDX[LVCLS[LV], name] ")}" : "NULL"
      return "@TY:_TPARAM#" k "@"
    }
    TACODE[k] = tacode(ta, LVCLS[LV])
    return "@TY:" qualify(name) "#" k "@"
  }
  LOOKNOM = ""
  c = lookup(k, LV)
  FIELDNOM = LOOKNOM; FIELDNOMX = c; FIELDTA = LOOKTA
  if (c != "") {
    LVK = "var"; LVC = c; LVX = c; LVA = c " = " conv("@R@", LOOKT)
    return c
  }
  if (istok("(") && !TN[p]) return call("self", k, pargs(k), 0)
  # A field of what a trait's method runs on.
  CALLED_F[k] = 1
  LVK = "dot"; LVX = "F_" cname(k) "(self)"; LVA = "FS_" cname(k) "(self, @R@)"
  return LVX
}

function numlit(k,   h) {
  gsub(/_/, "", k)
  if (k ~ /^0[bB]/) k = bin2hex(substr(k, 3))
  if (k ~ /^[0-9]+$/ && length(k) > 19) k = dec2hex(k)
  if (k ~ /^0[xX]/ && length(k) > 18) {
    h = substr(k, 3)
    return "rt_num(T_LIT, ((u128)0x" substr(h, 1, length(h) - 16) "ULL << 64) | 0x" substr(h, length(h) - 15) "ULL)"
  }
  return "rt_litu(" k "ULL)"
}

# A decimal too big for C's unsigned long long, in hex (by long
# division on the digits: awk's numbers are doubles).
function dec2hex(d,   h, q, r, i, x, digit) {
  h = ""
  while (d != "" && d != "0") {
    q = ""; r = 0
    for (i = 1; i <= length(d); i++) {
      x = r * 10 + substr(d, i, 1)
      digit = int(x / 16); r = x % 16
      if (q != "" || digit) q = q digit
    }
    h = substr("0123456789abcdef", r + 1, 1) h
    d = q
  }
  return "0x" (h == "" ? "0" : h)
}

function bin2hex(b,   h, i, n, d) {
  while (length(b) % 4) b = "0" b
  h = "0x"
  for (i = 1; i <= length(b); i += 4) {
    d = substr(b, i, 4)
    n = substr(d, 1, 1) * 8 + substr(d, 2, 1) * 4 + substr(d, 3, 1) * 2 + substr(d, 4, 1)
    h = h substr("0123456789abcdef", n + 1, 1)
  }
  return h
}

# (a), (a, b): a value or a tuple; (let a, let b) can be assigned to.
function ptuple(   n, items, c, i, k, simple, ta) {
  expect("(")
  n = 0; simple = 1
  while (!istok(")")) {
    LVK = ""
    items[++n] = pexpr()
    if (LVK != "" && LVX == items[n]) ta[n] = LVA
    else simple = 0
    if (istok(";")) {
      # (a; b): a sequence (its declarations go to the enclosing block).
      c = items[n]
      while (istok(";")) { adv(); c = c "; " pexpr() }
      items[n] = "({ " c "; })"; simple = 0
    }
    if (istok(",")) adv()
  }
  adv()
  if (n == 1) return items[1]
  c = ""
  for (i = 1; i <= n; i++) c = c (i > 1 ? ", " : "") items[i]
  c = "rt_tuple(" n ", (V[]){" c "})"
  if (simple) {
    k = newl()
    LVA = "({ V " k " = @R@; "
    for (i = 1; i <= n; i++) LVA = LVA repl(ta[i], "@R@", "rt_tget(" k ", " (i - 1) ")") "; "
    LVA = LVA k "; })"
    LVK = "tuple"; LVX = c
  } else LVK = ""
  return c
}

function parray(   n, c, saved, t) {
  expect("[")
  t = ""
  if (TT[p] == "id" && tok() == "as") { adv(); ptype(); t = TYNUM; expect(":") }
  n = 0; c = ""
  while (!istok("]")) {
    while (istok(";")) adv()
    if (istok("]")) break
    saved = PD; PD = ""
    e = pexpr()
    if (PD != "") e = "({ " PD e "; })"
    PD = saved
    c = c (n ? ", " : "") conv(e, t); n++
  }
  adv()
  if (n == 0) return "rt_array(0, NULL)"
  return "rt_array(" n ", (V[]){" c "})"
}

function pdecl(   name, t, c) {
  adv()
  name = tok(); adv()
  if (name == "_") { LVK = "decl"; LVX = "@DONTCARE@"; LVA = "(@R@)"; return LVX }
  t = ""
  if (istok(":")) { adv(); ptype(); t = TYNUM }
  c = declare(name, t)
  PD = PD c " = NONE; "
  c = substr(c, 6)
  LVK = "decl"; LVC = c; LVX = c; LVA = "(" c " = " conv("@R@", t) ")"
  return c
}

function pif(   cond, th, el, k) {
  adv()
  cond = pseq(); expect("then")
  th = pseq()
  if (istok("elseif")) el = pif()
  else if (istok("else")) { adv(); el = pseq(); expect("end") }
  else { el = "NONE"; expect("end") }
  return "(rt_truthy(" cond ") ? " th " : " el ")"
}

# ifdef: decided here, the branch not taken skipped.
function pifdef(   c, r) {
  adv()
  c = defcond()
  expect("then")
  if (c) {
    r = pseq()
    skip_rest()
    return r
  }
  skip_branch()
  if (istok("elseif")) return pifdef()
  if (istok("else")) { adv(); r = pseq(); expect("end"); return r }
  expect("end")
  return "NONE"
}

function defcond(   v, k) {
  v = defatom()
  while (istok("and") || istok("or")) {
    k = tok(); adv()
    if (k == "and") v = defatom() && v
    else v = defatom() || v
  }
  return v
}

function defatom(   k, v) {
  k = tok(); adv()
  if (k == "not") return !defatom()
  if (k == "(") { v = defcond(); expect(")"); return v }
  if (TT[p - 1] == "str") return 0
  if (k == "linux" || k == "posix" || k == "unix" || k == "lp64") return 1
  if (k == "x86") return ARCH == "x86_64"
  if (k == "arm") return ARCH == "aarch64"
  if (k == "llvm_ir" || k == "debug") return 0
  return 0
}

# Skip the branches after the one taken, to the end.
function skip_rest() {
  while (istok("elseif") || istok("else")) { adv(); skip_branch() }
  expect("end")
}

# Skip to this branch's elseif, else or end.
function skip_branch(   d, k) {
  d = 0
  while (1) {
    k = tok()
    if (TT[p] == "id" || TT[p] == "op") {
      if (d == 0 && (k == "elseif" || k == "else" || k == "end")) return
      if (k == "if" || k == "ifdef" || k == "iftype" || k == "while" || k == "for" || k == "repeat" || k == "match" || k == "try" || k == "with" || k == "recover" || k == "object") d++
      else if (k == "(" || k == "[" || k == "{") d++
      else if (k == "end" || k == ")" || k == "]" || k == "}") d--
    }
    if (k == "eof") die("unterminated branch")
    adv()
  }
}

# A <: T and B <: U or not ...: an iftype's condition, read past.
function iftype_cond() {
  while (1) {
    if (istok("not")) { adv(); continue }
    ptype(); expect("<:"); ptype()
    if (istok("and") || istok("or")) { adv(); continue }
    return
  }
}

# iftype: generics are erased, so the first branch is taken.
function piftype(   r) {
  adv()
  iftype_cond()
  expect("then")
  r = pseq()
  skip_rest()
  return r
}

function loop_in(k) { NLOOP[LV]++; LOOPV[LV, NLOOP[LV]] = k; LOOPT[LV, NLOOP[LV]] = NTRY[LV] }
function loop_out() { NLOOP[LV]-- }

function pwhile(   k, cond, body, el) {
  adv(); k = newl()
  cond = pseq(); expect("do")
  loop_in(k); body = pseq(); loop_out()
  el = "NONE"
  if (istok("else")) { adv(); el = pseq() }
  expect("end")
  return "({ V " k " = " el "; while (rt_truthy(" cond ")) { " k " = " body "; } " k "; })"
}

function prepeat(   k, body, cond, el, saved) {
  adv(); k = newl()
  loop_in(k)
  saved = PD
  block_in()
  body = pseq_open()
  expect("until")
  cond = pseq()
  block_out()
  loop_out()
  el = "NONE"
  if (istok("else")) { adv(); el = pseq() }
  expect("end")
  return "({ V " k " = NONE; for (;;) { " body "; if (rt_truthy(" cond ")) break; } " k "; })"
}

# A repeat's body, whose locals the condition sees: statements, the last
# one's value to the loop's result.
function pseq_open(   items, c, n, last, saved, k) {
  k = LOOPV[LV, NLOOP[LV]]
  saved = PD; items = ""; n = 0; last = "NONE"
  while (1) {
    while (istok(";")) adv()
    if (stops()) break
    PD = ""
    c = pexpr()
    if (n > 0) items = items last "; "
    items = items PD
    last = c; n++
  }
  PD = saved
  return items k " = " last
}

function pfor(   k, it, body, pat, el, bind, i, n) {
  adv(); k = newl()
  block_in()
  bind = forpat(k "x")
  expect("in")
  it = pseq()
  expect("do")
  loop_in(k); body = pseq(); loop_out()
  block_out()
  el = "NONE"
  if (istok("else")) { adv(); el = pseq() }
  expect("end")
  return "({ V " k " = " el "; V " k "i = " it "; while (rt_truthy(M_has_next(" k "i, 0, NULL))) { V " k "x = M_next(" k "i, 0, NULL); " bind k " = " body "; } " k "; })"
}

# for x in, for (a, b) in: declarations from the element.
function forpat(v,   c, n, name) {
  if (istok("(")) {
    adv(); c = ""; n = 0
    while (!istok(")")) {
      c = c forpat("rt_tget(" v ", " n ")"); n++
      if (istok(",")) adv()
    }
    adv()
    return c
  }
  if (istok("let")) adv()
  name = tok(); adv()
  if (istok(":")) { adv(); ptype() }
  if (name == "_") return ""
  return declare(name, "") " = " v "; "
}

function pmatch(   k, subj, c, test, guard, body, el, lab, saved, pb) {
  adv(); k = newl()
  subj = pseq()
  lab = k "end"
  c = "({ V " k "s = " subj "; V " k " = NONE; "
  while (istok("|")) {
    adv()
    block_in()
    saved = PD; PD = ""
    PB = ""
    test = pattern(k "s")
    while (istok("|")) { adv(); test = "(" test ") || (" pattern(k "s") ")" }
    pb = PB
    guard = ""
    if (istok("if")) { adv(); guard = pseq() }
    expect("=>")
    body = pseq()
    c = c "if (" test ") { " pb (guard != "" ? "if (rt_truthy(" guard ")) " : "") "{ " k " = " body "; goto " lab "; } } "
    PD = saved
    block_out()
  }
  el = "NONE"
  if (istok("else")) { adv(); el = pseq() }
  expect("end")
  return c k " = " el "; " lab ":; " k "; })"
}

# A pattern against v: its test, and its bindings appended to PB.
function pattern(v,   name, t, n, c, e, saved) {
  if (istok("let")) {
    adv()
    name = tok(); adv()
    expect(":")
    t = ptype()
    gsub(/@V@/, v, t)
    if (name != "_") PB = PB declare(name, TYNUM) " = " conv(v, TYNUM) "; "
    return t
  }
  if (istok("(")) {
    adv(); n = 0; c = ""
    while (!istok(")")) {
      c = c " && (" pattern("rt_tget(" v ", " n ")") ")"
      n++
      if (istok(",")) adv()
    }
    adv()
    if (n == 1) return substr(c, 5)
    return "rt_truthy(rt_istuple(" v ", " n "))" c
  }
  if (istok("_")) { adv(); return "1" }
  saved = PD
  e = pbinary()
  PD = saved
  return "rt_truthy(rt_eq(" e ", " v "))"
}

function ptry(   k, body, el, th, s) {
  adv(); k = newl()
  HASTRY[LV] = 1
  NTRY[LV]++; TRYS[LV, NTRY[LV]] = k
  body = pseq()
  NTRY[LV]--
  el = "NONE"; th = ""
  if (istok("else")) { adv(); el = pseq() }
  if (istok("then")) { adv(); th = pseq() }
  expect("end")
  s = "({ V " k "; jmp_buf " k "jb; jmp_buf *" k "js = rt_jb; rt_jb = &" k "jb; "
  s = s "if (!setjmp(" k "jb)) { " k " = " body "; rt_jb = " k "js; } else { rt_jb = " k "js; " k " = " el "; } "
  if (th != "") s = s th "; "
  return s k "; })"
}

# Leaving trys on the way out: back to the handler before the first one
# left.
function untry(depth) {
  if (NTRY[LV] <= depth) return ""
  return "rt_jb = " TRYS[LV, depth + 1] "js; "
}

function pjump(k,   v, c) {
  adv()
  v = ""
  if (!stops() && !TN[p]) v = pexpr()
  if (k == "return") {
    if (LVKIND[LV] == "new") return "({ " untry(0) "return self; NONE; })"
    return "({ V _rv = " (v == "" ? "NONE" : v) "; " untry(0) "return " conv("_rv", LVRET[LV]) "; NONE; })"
  }
  if (NLOOP[LV] == 0) die(k " outside a loop")
  c = untry(LOOPT[LV, NLOOP[LV]])
  if (k == "break") return "({ " (v != "" ? LOOPV[LV, NLOOP[LV]] " = " v "; " : "") c "break; NONE; })"
  return "({ " c "continue; NONE; })"
}

# with a = x, b = y do body end: y, then x, are made (as ponyc), and
# disposed of after the body, the last named first, an error passing
# through.
function pwith(   c, d, names, inits, n, i, body, k) {
  adv(); n = 0
  block_in()
  while (!istok("do")) {
    k = tok(); adv(); expect("=")
    names[++n] = declare(k, "")
    inits[n] = pexpr()
    if (istok(",")) adv()
  }
  adv()
  body = pseq()
  expect("end")
  block_out()
  k = newl()
  HASTRY[LV] = 1
  CALLED["dispose"] = 1
  c = "({ "
  for (i = n; i >= 1; i--) c = c names[i] " = " inits[i] "; "
  d = ""
  for (i = n; i >= 1; i--) d = d "M_dispose(" substr(names[i], 6) ", 0, NULL); "
  c = c "V " k "; jmp_buf " k "jb; jmp_buf *" k "js = rt_jb; rt_jb = &" k "jb; "
  c = c "if (!setjmp(" k "jb)) { " k " = " body "; rt_jb = " k "js; " d "} "
  c = c "else { rt_jb = " k "js; " d "rt_error(); } "
  return c k "; })"
}

# @f[R](args): the runtime's FFI_f, for the few C functions a program
# calls.
function pffi(   name, args) {
  expect("@")
  name = tok(); adv()
  if (istok("[")) skip_typeargs()
  args = pargs("@" name)
  FFI[name] = 1
  return "FFI_" name "(" args ")"
}

# ---- Object literals and lambdas: classes of their own ----

function pobject(   name, kind, outer) {
  adv()
  if (tok() in CAP) adv()
  name = CURPKG ".Anon" (++nanon); ANON[name] = 1
  kind = "class"
  newclass(name, kind)
  if (istok("is")) { adv(); provides(name) }
  return anon_body(name, "object")
}

# The members of an object literal or lambda class, then the C that
# makes one: its fields' initialisers here, its captures from here.
function anon_body(name, how,   outer, k, c, i, inits, lv, f, saved_pd) {
  outer = LV
  saved_pd = PD
  inits = ""
  LV++; LVCLS[LV] = name; LAMBDA[LV] = 1; NCAP[LV] = 0; NLOC[LV] = 0; BD[LV] = 0
  lv = LV
  if (how == "object") {
    while (istok("var") || istok("let") || istok("embed")) {
      adv()
      f = tok(); adv(); expect(":"); ptype()
      FIDX[name, f] = NFLD[name]++; FTYPE[name, f] = TYNUM; FNAMES[f] = 1
      if (istok("=")) {
        adv()
        LV = outer
        inits = inits "SF_OF(@O@, " FIDX[name, f] ") = " conv(pexpr(), FTYPE[name, f]) "; "
        LV = lv
      }
    }
    while (istok("fun") || istok("be") || istok("new")) {
      if (istok("be")) KIND[name] = "actor"
      anon_method(name, lv)
    }
    expect("end")
  } else anon_method(name, lv)
  # Methods were compiled at levels above; the captures are this level's.
  LV = outer
  PD = saved_pd
  k = newl()
  c = "({ V " k " = rt_obj(" CID[name] ", " (NFLD[name] + NCAP[lv]) "); "
  gsub(/@O@/, k, inits)
  c = c inits
  for (i = 1; i <= NCAP[lv]; i++) c = c "SF_OF(" k ", " (NFLD[name] + i - 1) ") = " CAPC[lv, i] "; "
  NFX[name] = NFLD[name] + NCAP[lv]
  return c k "; })"
}

# A method of an object literal: compiled one level in, where the
# literal's level lv resolves names outside it as captures.
function anon_method(cls, lv,   kind, mname, ret, body, f, pc) {
  kind = tok(); adv()
  while (tok() in CAP) adv()
  mname = tok(); adv()
  TP = TP typeparams_skip()
  anon_fn_enter(cls, kind)
  params_list(cls, mname)
  pc = PARAMCODE
  ret = ""
  if (istok(":")) { adv(); ptype(); ret = TYNUM }
  LVRET[LV] = ret
  if (istok("?")) adv()
  expect("=>")
  body = pseq()
  f = cname(cls) "__" cname(mname)
  defmethod(cls, mname, kind, f)
  anon_fn_finish(f, pc, body, ret, kind, cls)
}

# A function inside a literal at level lv: its own level, which shares
# the literal's fields and captures (a lookup that misses goes to lv's
# captures, then outward).
function anon_fn_enter(cls, kind) {
  LV++
  LVCLS[LV] = cls; LVKIND[LV] = kind; LVRET[LV] = ""
  NLOC[LV] = 0; BD[LV] = 0; NTRY[LV] = 0; NLOOP[LV] = 0; HASTRY[LV] = 0
  NCAP[LV] = 0; LAMBDA[LV] = 0
  ANONFN[LV] = 1
}

function anon_fn_finish(f, pc, body, ret, kind, cls) {
  ANONFN[LV] = 0
  finish_fn(f, pc, body, ret, kind, cls)
}

# {(a: T)(captures): R => body}: a class with one method, apply.
function plambda(   name, mname, ret, body, f, lv, outer, saved_pd, k, c, i, cap, capv, pc) {
  expect("{")
  if (tok() in CAP) adv()
  mname = "apply"
  if (TT[p] == "id" && !istok("(")) { mname = tok(); adv() }
  TP = TP typeparams_skip()
  name = CURPKG ".Lambda" (++nanon); ANON[name] = 1
  newclass(name, "class")
  outer = LV; saved_pd = PD
  LV++; LVCLS[LV] = name; LAMBDA[LV] = 1; NCAP[LV] = 0; NLOC[LV] = 0; BD[LV] = 0
  lv = LV
  anon_fn_enter(name, "fun")
  params_list(name, mname)
  pc = PARAMCODE
  if (istok("(")) {
    # Explicit captures: (x, y = e) evaluated outside.
    adv()
    while (!istok(")")) {
      cap = tok(); adv()
      if (istok(":")) { adv(); ptype() }
      if (istok("=")) {
        adv(); LV = outer; capv = pexpr(); LV = lv + 1
      } else {
        capv = lookup(cap, outer)
        if (capv == "") die("can't capture " cap)
      }
      k = ++NCAP[lv]; CAPN[lv, k] = cap; CAPC[lv, k] = capv
      if (istok(",")) adv()
    }
    adv()
  }
  ret = ""
  if (istok(":")) { adv(); ptype(); ret = TYNUM }
  LVRET[LV] = ret
  if (istok("?")) adv()
  expect("=>")
  body = pseq()
  expect("}")
  if (tok() in CAP) adv()
  f = cname(name) "__" cname(mname)
  defmethod(name, mname, "fun", f)
  anon_fn_finish(f, pc, body, ret, "fun", name)
  LV = outer; PD = saved_pd
  k = newl()
  c = "({ V " k " = rt_obj(" CID[name] ", " NCAP[lv] "); "
  for (i = 1; i <= NCAP[lv]; i++) c = c "SF_OF(" k ", " (i - 1) ") = " CAPC[lv, i] "; "
  NFX[name] = NCAP[lv]
  return c k "; })"
}

# ---- Types: the test a value passes, with @V@ for the value ----
# TYNUM is a plain number type's tag (for converting to it), else "".
# PROVNAMES collects the nominal names seen.

function ptype(   t, r) {
  t = ptype1()
  while (istok("->")) { adv(); t = ptype1() }
  return t
}

function ptype1(   t, k, op, parts, n, c, name, i, num, ta) {
  TYNUM = ""
  k = tok()
  if (istok("(")) {
    TYNOMQ = ""; LASTTA = ""
    adv()
    n = 0; op = ""
    parts[++n] = ptype()
    while (istok("|") || istok("&") || istok(",")) {
      op = tok(); adv()
      parts[++n] = ptype()
    }
    expect(")")
    caps_after()
    TYNUM = (n == 1) ? TYNUM : ""
    if (n == 1) return parts[1]
    if (op == ",") {
      # Which places aren't _ (for `as`).
      TYKEEP = ""; t = 0
      for (i = 1; i <= n; i++) if (parts[i] != "@DC@") TYKEEP = TYKEEP " " (i - 1); else { t = 1; parts[i] = "1" }
      if (!t) TYKEEP = ""
      c = "rt_truthy(rt_istuple(@V@, " n "))"
      for (i = 1; i <= n; i++) { t = parts[i]; gsub(/@V@/, "rt_tget(@V@, " (i - 1) ")", t); c = c " && (" t ")" }
      return c
    }
    c = ""
    for (i = 1; i <= n; i++) c = c (i > 1 ? (op == "|" ? " || " : " && ") : "") "(" parts[i] ")"
    return c
  }
  if (istok("{")) {    # a lambda type
    n = 1; adv()
    while (n > 0) { if (istok("{")) n++; if (istok("}")) n--; adv() }
    caps_after()
    return "1"
  }
  if (istok("@") && TK[p + 1] == "{") { adv(); return ptype1() }
  if (k == "this" || (k in CAP) || k ~ /^#/) { adv(); caps_after(); return "1" }
  name = k; adv()
  if (name == "_") return "@DC@"
  if (istok(".") && TK[p + 1] ~ /^[A-Z]/) { adv(); name = tok(); adv() }
  ta = ""
  if (istok("[")) ta = skip_typeargs()
  caps_after()
  LASTTA = ta
  TYNUM = ""
  PROVNAMES = PROVNAMES " " qualify(name)
  TYNOMQ = (index(" " TP " ", " " name " ")) ? "" : qualify(name)
  TYTP = (index(" " TP " ", " " name " ")) ? name : ""
  # A literal no type fixed passes as any number type (erased types
  # leave some untyped).
  if (name in NUM) { TYNUM = NUM[name]; return "(@V@.t == " NUM[name] " || @V@.t == " (NUM[name] ~ /T_F/ ? "T_LITF" : "T_LIT") ")" }
  if (index(" " TP " ", " " name " ")) return "1"
  if (name == "None") return "(@V@.t == T_NONE)"
  if (name == "Bool") return "(@V@.t == T_BOOL)"
  if (name == "String") return "(rt_cls(@V@) == C_STRING)"
  if (name == "Array") return "(rt_cls(@V@) == C_ARRAY)"
  if (name == "Any") return "1"
  name = qualify(name)
  ISA[name] = 1
  return "ISA_" cname(name) "(@V@)"
}

function caps_after() {
  while (1) {
    if (tok() in CAP || TK[p] ~ /^#[a-z]+$/) { adv(); continue }
    if (istok("^") || istok("!")) { adv(); continue }
    return
  }
}

# ---- The generated parts ----

function emit(   i, c, k, m, n, f, name, list, code, kind, ok, j, t) {
  print "/* Generated by boot/pony2c.awk. */"
  print "#include \"rt.h\""
  print "#define SF_OF(x, k) ((x).v.o->f[k])"
  # Class numbers.
  n = 0
  for (i = 1; i <= ncls; i++) if (CLS[i] in CID) {
    print "#define " CID[CLS[i]] " " (100 + n)
    CNAMES = CNAMES (n ? ", " : "") "\"" CLS[i] "\""
    CNUM[n++] = CLS[i]
  }
  print "const char *rt_classname[] = { " CNAMES " };"
  for (i = 1; i <= ncls; i++) if (CLS[i] ~ /\.Main$/ && KIND[CLS[i]] == "actor") { mainc = CLS[i]; break }
  print "uint32_t rt_main_class = " CID[mainc] ", rt_main_fields = " NFLD[mainc] ";"
  PR[++NPR] = "V rt_main_create(V self, int n, V *a) { return " cname(mainc) "__create(self, n, a); }"
  # Classes without a constructor have create().
  for (i = 1; i <= ncls; i++) {
    c = CLS[i]
    if (!(c in CID) || CTORS[c] != "" || (c in ANON)) continue
    f = cname(c) "__create"
    METH[c, "create"] = f; MKIND[c, "create"] = "new"; MNAMES["create"] = 1
    PR[++NPR] = "V " f "(V self, int n, V *a);"
    FN[++NFN] = "V " f "(V self, int n, V *a) {\n  (void)n; (void)a;\n" FINIT[c] "  return self;\n}"
  }
  # The placeholders left in the functions, resolved now that every
  # type and method is known (each function by itself: one string of
  # them all would make this quadratic in some awks).
  for (i = 1; i <= NFN; i++) FN[i] = resolve(FN[i])
  for (i = 1; i <= ncls; i++) if ((KIND[CLS[i]] == "class" || KIND[CLS[i]] == "actor") && !(CLS[i] in ANON) && (CTORS[CLS[i]] == "" || index(CTORS[CLS[i]] " ", " create "))) TYC[CLS[i]] = 1
  # Dispatchers' and type helpers' prototypes.
  for (m in MNAMES) CALLED[m] = 1
  NK_CALLED = sorted(CALLED, SK_CALLED)
  for (I_CALLED = 1; I_CALLED <= NK_CALLED; I_CALLED++) { m = SK_CALLED[I_CALLED]; print "V M_" cname(m) "(V self, int n, V *a);" }
  NK_BUILTIN = sorted(BUILTIN, SK_BUILTIN)
  for (I_BUILTIN = 1; I_BUILTIN <= NK_BUILTIN; I_BUILTIN++) { m = SK_BUILTIN[I_BUILTIN]; print "V B_" m "(V self, int n, V *a);" }
  NK_CALLED_F = sorted(CALLED_F, SK_CALLED_F)
  for (I_CALLED_F = 1; I_CALLED_F <= NK_CALLED_F; I_CALLED_F++) { f = SK_CALLED_F[I_CALLED_F]; print "V F_" cname(f) "(V self);"; print "V FS_" cname(f) "(V self, V v);" }
  NK_FFI = sorted(FFI, SK_FFI)
  for (I_FFI = 1; I_FFI <= NK_FFI; I_FFI++) { t = SK_FFI[I_FFI]; print "V FFI_" t "(int n, V *a);" }
  NK_ISA = sorted(ISA, SK_ISA)
  for (I_ISA = 1; I_ISA <= NK_ISA; I_ISA++) { t = SK_ISA[I_ISA]; print "int ISA_" cname(t) "(V v);" }
  NK_TYC = sorted(TYC, SK_TYC)
  for (I_TYC = 1; I_TYC <= NK_TYC; I_TYC++) { t = SK_TYC[I_TYC]; print "V TYC_" cname(t) "(V *ta, int n, V *a);" }
  NK_TYV = sorted(TYV, SK_TYV)
  for (I_TYV = 1; I_TYV <= NK_TYV; I_TYV++) { t = SK_TYV[I_TYV]; print "V TYV_" cname(t) "(V *ta);" }
  NK_TYM = sorted(TYM, SK_TYM)
  for (I_TYM = 1; I_TYM <= NK_TYM; I_TYM++) { k = SK_TYM[I_TYM]; split(k, list, SUBSEP); print "V TYM_" cname(list[1]) "__" cname(list[2]) "(V *ta, int n, V *a);" }
  NK_TYX = sorted(TYX, SK_TYX)
  for (I_TYX = 1; I_TYX <= NK_TYX; I_TYX++) { k = SK_TYX[I_TYX]; split(k, list, SUBSEP); print "V TYX_" cname(list[1]) "__" cname(list[2]) "(V *ta, V r, int n, V *a);" }
  for (i = 1; i <= NPR; i++) print PR[i]
  for (i = 1; i <= NFN; i++) print FN[i] "\n"
  provided_all()
  # Method dispatch: by the receiver's class, else the runtime's.
  NK_CALLED = sorted(CALLED, SK_CALLED)
  for (I_CALLED = 1; I_CALLED <= NK_CALLED; I_CALLED++) { m = SK_CALLED[I_CALLED];
    print "V M_" cname(m) "(V self, int n, V *a) {"
    print "  switch (rt_cls(self)) {"
    for (j = 0; j < n; j++) {
      c = CNUM[j]
      f = impl(c, m)
      if (f == "" && (c, m) in FIDX) { print "  case " CID[c] ": return M_apply(SF(" FIDX[c, m] "), n, a);"; continue }
      if (f == "") continue
      if (MKIND[IMPLC, m] == "be") print "  case " CID[c] ": rt_send(self, " f ", n, a); return NONE;"
      else print "  case " CID[c] ": return " f "(self, n, a);"
    }
    print "  }"
    if (m in BUILTIN) print "  return B_" m "(self, n, a);"
    else if (m == "eq") print "  return rt_is(self, a[0]);"
    else if (m == "ne") print "  return rt_not(M_eq(self, n, a));"
    else print "  rt_fail(\"no method " m "\", self);"
    print "}"
  }
  # Fields by name.
  NK_CALLED_F = sorted(CALLED_F, SK_CALLED_F)
  for (I_CALLED_F = 1; I_CALLED_F <= NK_CALLED_F; I_CALLED_F++) { f = SK_CALLED_F[I_CALLED_F];
    print "V F_" cname(f) "(V self) {"
    print "  switch (rt_cls(self)) {"
    for (j = 0; j < n; j++) { c = CNUM[j]; if ((c, f) in FIDX) print "  case " CID[c] ": return SF(" FIDX[c, f] ");" }
    print "  }"
    print "  return B_field(self, \"" f "\");"
    print "}"
    print "V FS_" cname(f) "(V self, V v) {"
    print "  V o;"
    print "  switch (rt_cls(self)) {"
    for (j = 0; j < n; j++) { c = CNUM[j]; if ((c, f) in FIDX) print "  case " CID[c] ": o = SF(" FIDX[c, f] "); SF(" FIDX[c, f] ") = " conv("v", FTYPE[c, f]) "; return o;" }
    print "  }"
    print "  return B_setfield(self, \"" f "\", v);"
    print "}"
  }
  # Type tests.
  NK_ISA = sorted(ISA, SK_ISA)
  for (I_ISA = 1; I_ISA <= NK_ISA; I_ISA++) { t = SK_ISA[I_ISA];
    print "int ISA_" cname(t) "(V v) {"
    if (KIND[t] == "alias") { c = ALIAS[t]; gsub(/@V@/, "v", c); print "  return " c ";" }
    else if (t in CID) print "  return rt_cls(v) == " CID[t] ";"
    else if (KIND[t] == "trait" || KIND[t] == "interface") {
      print "  switch (rt_cls(v)) {"
      for (j = 0; j < n; j++) if (provides_t(CNUM[j], t)) print "  case " CID[CNUM[j]] ":"
      print "    return 1;"
      print "  }"
      print "  return rt_cls(v) < C_USER && " (KIND[t] == "interface" && builtin_has_all(t) ? 1 : 0) ";"
    } else print "  return " (t == "Stringable" ? "rt_cls(v) < C_USER" : "1") "; /* " t ": not in the program */"
    print "}"
  }
  # Types used as values, called, or with methods called, with their
  # type arguments (ta, or NULL).
  NK_TYV = sorted(TYV, SK_TYV)
  for (I_TYV = 1; I_TYV <= NK_TYV; I_TYV++) { t = SK_TYV[I_TYV]; print "V TYV_" cname(t) "(V *ta) {"; t = prelude(t); print "  " tyval(t); print "}" }
  NK_TYC = sorted(TYC, SK_TYC)
  for (I_TYC = 1; I_TYC <= NK_TYC; I_TYC++) { t = SK_TYC[I_TYC];
    print "V TYC_" cname(t) "(V *ta, int n, V *a) {"
    t = prelude(t)
    if (KIND[t] == "class" || KIND[t] == "actor") print "  return " cname(t) "__create(" newobj(t) ", n, a);"
    else if (KIND[t] == "primitive") print "  return M_apply(" prim(t) ", n, a);"
    else if (t in BTYPE) print "  return B_create(rt_type(" BTYPE[t] "), n, a);"
    else print "  rt_fail(\"no type " t "\", NONE);"
    print "}"
  }
  NK_TYX = sorted(TYX, SK_TYX)
  for (I_TYX = 1; I_TYX <= NK_TYX; I_TYX++) { k = SK_TYX[I_TYX];
    split(k, list, SUBSEP); t = list[1]; m = list[2]
    print "V TYX_" cname(t) "__" cname(m) "(V *ta, V r, int n, V *a) {"
    if (MKIND[target(t), m] == "new") print "  return TYM_" cname(t) "__" cname(m) "(ta, n, a);"
    else print "  return M_" cname(m) "(r, n, a);"
    print "}"
  }
  NK_TYM = sorted(TYM, SK_TYM)
  for (I_TYM = 1; I_TYM <= NK_TYM; I_TYM++) { k = SK_TYM[I_TYM];
    split(k, list, SUBSEP); t = list[1]; m = list[2]
    print "V TYM_" cname(t) "__" cname(m) "(V *ta, int n, V *a) {"
    if (t == "_TPARAM") {
      # H.hash(x), H a type parameter: its value's method; if that isn't
      # known, x.hash(), as HashEq.
      print "  if (ta && ta[0].t != T_NONE) return M_" cname(m) "(ta[0], n, a);"
      if (m == "eq") print "  return rt_eq(a[0], a[1]);"
      else if (m == "ne") print "  return rt_ne(a[0], a[1]);"
      else print "  return M_" cname(m) "(a[0], n - 1, a + 1);"
      print "}"; continue
    }
    t = prelude(t)
    if ((KIND[t] == "class" || KIND[t] == "actor") && MKIND[t, m] == "new") print "  return " cname(t) "__" cname(m) "(" newobj(t) ", n, a);"
    else if (KIND[t] == "class" || KIND[t] == "actor") print "  return M_" cname(m) "(TYC_" cname(t) "(ta, 0, NULL), n, a);"
    else if (KIND[t] == "primitive") print "  return M_" cname(m) "(" prim(t) ", n, a);"
    else if (t in BTYPE) print "  return M_" cname(m) "(rt_type(" BTYPE[t] "), n, a);"
    else print "  rt_fail(\"no type " t "\", NONE);"
    print "}"
  }
}

# Through aliases to the type they name, printing the C that makes ta
# the target's type arguments from the alias's: the target, returned.
function prelude(t,   n, k, toks, params, i, j, c, v, np, pl) {
  n = 0
  while (KIND[t] == "alias" && (t in ALIASNOM) && n++ < 10) {
    k = split(ALIASTA[t], toks, " ")
    np = split(ALIASTP[t], params, " ")
    c = ""
    for (i = 1; i <= k; i++) {
      v = "NONE"
      if (toks[i] ~ /^tp:/) { for (j = 1; j <= np; j++) if (params[j] == substr(toks[i], 4)) v = "(ta ? ta[" (j - 1) "] : NONE)" }
      else if (toks[i] ~ /^nom:/ && KIND[target(substr(toks[i], 5))] == "primitive") v = prim(target(substr(toks[i], 5)))
      c = c (i > 1 ? ", " : "") v
    }
    if (k) print "  V ta" n "[" k "] = {" c "}; ta = ta" n ";"
    else print "  ta = NULL;"
    t = ALIASNOM[t]
  }
  return t
}

# A new object of class t, its type arguments from ta.
function newobj(t,   n, list, i, c) {
  n = split(CLSTP[t], list, " ")
  if (!n) return "rt_obj(" CID[t] ", " nfields(t) ")"
  c = "({ V o_ = rt_obj(" CID[t] ", " nfields(t) "); if (ta) { "
  for (i = 1; i <= n; i++) c = c "SF_OF(o_, " TPIDX[t, list[i]] ") = ta[" (i - 1) "]; "
  return c "} o_; })"
}

# The keys of A in K, sorted (so every awk prints the same C): how many.
function sorted(A, K,   n, k, i, j, gap, t) {
  split("", K)
  n = 0
  for (k in A) K[++n] = k
  for (gap = int(n / 2); gap > 0; gap = int(gap / 2))
    for (i = gap + 1; i <= n; i++) {
      t = K[i]
      for (j = i; j > gap && K[j - gap] > t; j -= gap) K[j] = K[j - gap]
      K[j] = t
    }
  return n
}

# A function's placeholders to C: @TY:Name#k@ a type used as a value,
# @TP:Name@ a type argument's value, @P:method:name@ a named argument's
# place.
function resolve(code,   out, t, k, c, kind) {
  out = ""
  while (match(code, /@(TY|TP|P):[^@ ]+@/)) {
    out = out substr(code, 1, RSTART - 1)
    t = substr(code, RSTART + 1, RLENGTH - 2)
    code = substr(code, RSTART + RLENGTH)
    kind = substr(t, 1, index(t, ":") - 1); t = substr(t, index(t, ":") + 1)
    if (kind == "TY") {
      k = (t ~ /#/) ? TACODE[substr(t, index(t, "#") + 1)] : "NULL"
      c = (t ~ /#/) ? substr(t, 1, index(t, "#") - 1) : t
      TYV[c] = 1
      code = "TYV_" cname(c) "(" k ")" code   # k may hold @TP placeholders
    } else if (kind == "TP") {
      out = out (KIND[target(t)] == "primitive" ? prim(target(t)) : "NONE")
    } else {
      c = substr(t, 1, index(t, ":") - 1); t = substr(t, index(t, ":") + 1)
      if (!((c, t) in PIDX)) { out = out "0 /* no parameter " t " of " c " */"; continue }
      out = out PIDX[c, t]
    }
  }
  return out code
}

# A type alias's target, followed.
function target(t,   n) {
  n = 0
  while (KIND[t] == "alias" && (t in ALIASNOM) && n++ < 10) t = ALIASNOM[t]
  return t
}

function nfields(t) { return (t in NFX) ? NFX[t] : NFLD[t] }

function tyval(t) {
  if (t == "None") return "return NONE;"
  if (KIND[t] == "primitive") return "return " prim(t) ";"
  if (KIND[t] == "class" || KIND[t] == "actor") return "return TYC_" cname(t) "(ta, 0, NULL);"
  if (t in BTYPE) return "return B_create(rt_type(" BTYPE[t] "), 0, NULL);"
  return "rt_fail(\"no type " t "\", NONE);"
}

function prim(t) {
  return "({ static V p_; static int i_; if (!i_) { p_ = rt_obj(" CID[t] ", 0); gc_root(&p_, sizeof p_); i_ = 1; } p_; })"
}

# The function a class runs for a method: its own, else a default from
# a trait or interface it provides.
function impl(c, m,   q, i, n, list) {
  IMPLC = c
  if ((c, m) in METH) return METH[c, m]
  n = split(PROVALL[c], list, " ")
  for (i = 1; i <= n; i++) if ((list[i], m) in METH) { IMPLC = list[i]; return METH[list[i], m] }
  return ""
}

function provided_all(   i, c) {
  for (i = 1; i <= ncls; i++) { c = CLS[i]; PROVALL[c] = provclose(c, "") }
}

function provclose(c, seen,   n, list, i, s) {
  n = split(PROV[c], list, " ")
  s = ""
  for (i = 1; i <= n; i++) {
    if (index(" " seen " ", " " list[i] " ")) continue
    seen = seen " " list[i]
    s = s " " list[i] provclose(list[i], seen)
  }
  return s
}

function provides_t(c, t,   m, k, list, has) {
  if (index(" " PROVALL[c] " ", " " t " ")) return 1
  if (KIND[t] != "interface") return 0
  # Structurally: every method of the interface.
  has = 0
  for (k in MKIND) {
    split(k, list, SUBSEP)
    if (list[1] != t) continue
    if (impl(c, list[2]) == "") return 0
    has = 1
  }
  for (k in ABSTRACT) {
    split(k, list, SUBSEP)
    if (list[1] != t) continue
    if (impl(c, list[2]) == "") return 0
    has = 1
  }
  return has
}

function builtin_has_all(t,   k, list) {
  for (k in ABSTRACT) { split(k, list, SUBSEP); if (list[1] == t && !(list[2] in BUILTIN)) return 0 }
  return 1
}
