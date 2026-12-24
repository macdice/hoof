use "collections"
use "../syntax"

class FieldConsume
  """
  One consumed field and the assignment that gives it its new value
  (`f = g(consume f)`), as ponyc's verify pass checks it: until the
  assignment stores, nothing on its right side, nor in any method that
  calls, may read a var field of that name on an object of that type,
  call a method of a trait or interface, or reassign or consume what
  holds the field.
  """
  let assign: Node
  let consume_node: Node
  let path: Array[String] val     // root (a local's name or "this"), fields
  let name: String                // the field
  let owner: (Entity | None)      // the type whose field it is
  // The fields on the way to it, each with the type it is a field of.
  let parents: Array[(String, (Entity | None))] =
    Array[(String, (Entity | None))]

  new create(assign': Node, consume_node': Node, path': Array[String] val,
    owner': (Entity | None))
  =>
    assign = assign'
    consume_node = consume_node'
    path = path'
    name = try path'(path'.size() - 1)? else "" end
    owner = owner'

class FieldConsumeCheck
  """Walks an assignment's right side, and the methods it calls."""
  let prog: Program
  let fc: FieldConsume
  let _visited: Set[String] = Set[String]
  var failed: Bool = false

  new create(prog': Program, fc': FieldConsume) =>
    prog = prog'
    fc = fc'

  fun ref _fail(n: Node, msg: String) =>
    if not failed then
      prog.err(n, msg)
      failed = true
    end

  fun _is_parent(field_name: String, of: (Entity | None)): Bool =>
    """
    A field on the path to the consumed one: the same name, on an object of
    the same type (or one not known).
    """
    for (pn, po) in fc.parents.values() do
      if pn == field_name then
        match (po, of)
        | (let a: Entity box, let b: Entity box) => if a is b then return true end
        else return true
        end
      end
    end
    false

  fun ref walk(n: Node, t: Typer, in_callee: Bool) =>
    if failed then return end
    if (not in_callee) and (n is fc.consume_node) then return end
    // Lambdas and object literals are methods of their own.
    if (n.id == Tk.lambda()) or (n.id == Tk.k_object()) then return end
    match try t.targets(n)? end
    | let tg: Target =>
      if (tg.kind == TargetKind.call()) or (tg.kind == TargetKind.ctor()) then
        _call(n, tg, t)
        // `f.create()` on the consumed field uses only its type (ponyc's
        // is_consumed_field_ctor_receiver): skip that receiver.
        if (not in_callee) and (n.id == Tk.call()) and
          (match tg.meth | let cm: Method => cm.kind == Tk.k_new() else false end)
        then
          try
            let d = n(0)?
            if (d.id == Tk.dot()) and _is_consumed_path(d(0)?, t) then
              var i: USize = 1
              while i < n.size() do walk(n(i)?, t, in_callee); i = i + 1 end
              return
            end
          end
        end
      elseif (tg.kind == TargetKind.field_read()) then
        match tg.field
        | let f: Field if (f.kind == Tk.fvar()) and (f.name == fc.name) =>
          let same = match (tg.self_ty, fc.owner)
            | (let st: TNominal, let o: Entity) => st.ent is o
            else true
            end
          if same then
            _fail(n, "Cannot reference consumed field or a field of the same "
              + "type after consume or in any function called.")
            return
          end
        end
      end
    end
    if n.id == Tk.k_consume() then _consume(n, t, in_callee) end
    for c in n.children.values() do walk(c, t, in_callee) end
    // Assignments' targets after their values, as ponyc.
    if n.id == Tk.assign() then
      match try t.targets(n)? end
      | let tg: Target if tg.kind == TargetKind.field_write() =>
        match tg.field
        | let f: Field if (f.kind == Tk.fvar()) and _is_parent(f.name,
            match tg.self_ty | let st: TNominal => st.ent else None end) =>
          _fail(n, "Cannot reassign parent object of a consumed field before "
            + "the field is reassigned.")
        end
      | let tg: Target if (tg.kind == TargetKind.local_write()) and
          (not in_callee) =>
        match tg.local
        | let l: Local if (try fc.path(0)? == l.name else false end) =>
          _fail(n, "Cannot reassign parent object of a consumed field before "
            + "the field is reassigned.")
        end
      end
    end

  fun ref _consume(n: Node, t: Typer, in_callee: Bool) =>
    """Consuming what holds the consumed field, before it is reassigned."""
    let e = try _unwrap(n(1)?) else return end
    if not in_callee then
      // The root: a local, or this.
      let root = try fc.path(0)? else "" end
      if fc.path.size() > 1 then
        if (e.id == Tk.k_this()) and (root == "this") then
          _fail(n, "Cannot consume parent object of a consumed field before "
            + "the field is reassigned.")
          return
        end
        match try t.locals(e)? end
        | let l: Local if l.name == root =>
          _fail(n, "Cannot consume parent object of a consumed field before "
            + "the field is reassigned.")
          return
        end
        match try t.targets(e)? end
        | let tg: Target if tg.kind == TargetKind.local_read() =>
          match tg.local
          | let l: Local if l.name == root =>
            _fail(n, "Cannot consume parent object of a consumed field before "
              + "the field is reassigned.")
            return
          end
        end
      end
    end
    // A field on the way to the consumed one.
    match try t.targets(e)? end
    | let tg: Target if tg.kind == TargetKind.field_read() =>
      match tg.field
      | let f: Field if _is_parent(f.name,
          match tg.self_ty | let st: TNominal => st.ent else None end) =>
        _fail(n, if in_callee then
            "Cannot consume parent object of a consumed field in function call tree."
          else
            "Cannot consume parent object of a consumed field before the field is reassigned."
          end)
      end
    end

  fun _unwrap(n: Node): Node =>
    var x = n
    while (x.id == Tk.seq()) and (x.size() == 1) do
      x = try x(0)? else return x end
    end
    x

  fun ref tuple_lhs(l: Node, t: Typer) =>
    """`(p, p.f) = (q, g(consume p.f))`: the tuple also reassigns a parent."""
    if failed then return end
    let lhs = _unwrap(l)
    if lhs.id != Tk.tuple() then return end
    let root = try fc.path(0)? else "" end
    let flat = Array[Node]
    _flatten(lhs, flat)
    for c in flat.values() do
      // Parents written after the consumed field's own place are fine.
      match try t.targets(c)? end
      | let tg: Target if tg.kind == TargetKind.field_write() =>
        match tg.field | let f: Field if f.name == fc.name => return end
      end
      match try t.locals(c)? end
      | let lo: Local if (lo.name == root) and (fc.path.size() > 1) =>
        _fail(c, "Cannot reassign parent object of a consumed field before "
          + "the field is reassigned.")
        return
      end
      if c.id == Tk.k_this() then continue end
      match try t.targets(c)? end
      | let tg: Target if tg.kind == TargetKind.field_write() =>
        match tg.field
        | let f: Field if (f.name != fc.name) and _is_parent(f.name,
            match tg.self_ty | let st: TNominal => st.ent else None end) =>
          _fail(c, "Cannot reassign parent object of a consumed field before "
            + "the field is reassigned.")
          return
        end
      end
    end

  fun _flatten(n: Node, out: Array[Node]) =>
    let x = _unwrap(n)
    if x.id == Tk.tuple() then
      for c in x.children.values() do _flatten(c, out) end
    else out.push(x)
    end

  fun ref _is_consumed_path(r: Node, t: Typer): Bool =>
    """The node reads the consumed field itself (of the same object path)."""
    match try t.targets(r)? end
    | let tg: Target if tg.kind == TargetKind.field_read() =>
      match tg.field
      | let f: Field => (f.name == fc.name) and (fc.path.size() == 2)
      else false
      end
    else false
    end

  fun ref _call(n: Node, tg: Target, t: Typer) =>
    let m = match tg.meth | let m': Method => m' else return end
    // A behaviour, or an actor's constructor, runs later.
    if m.kind == Tk.k_be() then return end
    if (m.kind == Tk.k_new()) and (m.owner.kind == Tk.k_actor()) then return end
    let members = match Types.lit(tg.recv)
      | let u: TUnion => u.types
      else [tg.recv]
      end
    for r in members.values() do
      match Types.lit(r)
      | let rn: TNominal if (rn.ent.kind == Tk.k_trait()) or
          (rn.ent.kind == Tk.k_interface()) =>
        _fail(n, "Cannot call functions on traits or interfaces after field "
          + "consume or in any function called.")
        return
      end
    end
    if not m.has_body() then return end
    let self_ty = match tg.self_ty
      | let st: TNominal => st
      else
        match Types.lit(tg.recv)
        | let rn: TNominal => rn
        | let tr: TTypeRef => tr.ty
        else return
        end
      end
    var key: String = Types.string(self_ty) + "." + m.name + "." + m.spec_index.string()
    for a in tg.meth_args.values() do key = key + "," + Types.string(a) end
    if _visited.contains(key) then return end
    _visited.set(key)
    // Type the callee quietly, for what its nodes do.
    let before = prog.errors.size()
    let ct = Typer(prog, Inst(self_ty, m, tg.meth_args))
    ct.run()
    prog.errors.truncate(before)
    try walk(m.body()?, ct, true) end
