"""
The reference capability rules.  They're written once, as inference
rules, in Shanks's spec/pony-0.78.2/pony-0.78.2.rules (copied as is);
tools/rules2pony turns the capability judgments into CapRules
(cap_rules.pony, generated).  Everything else in the
checker (subtyping, viewpoint adaptation of field reads and method
results, consume, recover, sending) is built on them.
"""

primitive Move
  """Which way a value moves, for safe-to-move (⇝ in rules/caps.rules)."""
  fun neither(): U8 => 0
  fun write(): U8 => 1
  fun extract(): U8 => 2

primitive Caps
  """
  The capability rules as the checker asks them, on top of CapRules
  (generated from rules/caps.rules): normalising first, and with
  `Cap.none` (no capability given) accepted everywhere.
  """
  fun aliasing(cap: U8, eph: U8): (U8, U8) =>
    """
    Normalise a capability with an ephemeral or aliased mark, as ponyc's
    cap_aliasing (an operation of the rules, not a judgment): an alias of
    iso is tag and of trn box; only unique capabilities stay ephemeral.
    """
    if eph == Eph.ephemeral() then
      match cap
      | Cap.ciso() | Cap.ctrn() | Cap.send() | Cap.any() => (cap, eph)
      else (cap, Eph.none())
      end
    elseif eph == Eph.aliased() then
      let c = match cap
        | Cap.ciso() => Cap.ctag()
        | Cap.ctrn() => Cap.cbox()
        | Cap.send() => Cap.share()
        | Cap.any() => Cap.alias()
        else cap
        end
      (c, Eph.none())
    else
      (cap, eph)
    end

  fun sub(sub_cap: U8, sub_eph: U8, sup_cap: U8, sup_eph: U8): Bool =>
    """Subcapability with ephemerality (⊑)."""
    if (sub_cap == Cap.none()) or (sup_cap == Cap.none()) then return true end
    (let a, let ae) = aliasing(sub_cap, sub_eph)
    (let b, let be') = aliasing(sup_cap, sup_eph)
    CapRules.subcap_eph(a, ae, b, be')

  fun view(left: U8, left_eph: U8, right: U8, right_eph: U8): (U8, U8) =>
    """
    Viewpoint adaptation, as `left->right` (▷).  Where the origin can't be
    read through (tag), the result is tag.
    """
    if (left == Cap.none()) or (right == Cap.none()) then return (right, right_eph) end
    (let l, let le) = aliasing(left, left_eph)
    (let r, let re) = aliasing(right, right_eph)
    match CapRules.view_cap(l, le, r, re)
    | (let c: U8, let e: U8) => (c, e)
    else (Cap.ctag(), Eph.none())
    end

  fun cap_norm(cap: U8, eph: U8): ((U8, U8) | None) =>
    """The rules' ≐, for the generated CapRules: aliasing, always defined."""
    aliasing(cap, eph)

  fun sendable(cap: U8): Bool =>
    """Sendable capabilities (the rules' sendable-cap operation)."""
    match cap
    | Cap.ciso() | Cap.cval() | Cap.ctag() | Cap.send() | Cap.share() => true
    else false
    end

  fun compatible(a: U8, ae: U8, b: U8, be': U8): Bool =>
    """Compatible capabilities (⊓), asked both ways round, normalised."""
    (let x, let xe) = aliasing(a, ae)
    (let y, let ye) = aliasing(b, be')
    CapRules.compatible_caps(x, xe, y, ye) or CapRules.compatible_caps(y, ye, x, xe)

  fun safe_to_move(into: U8, cap: U8, dir: U8): Bool =>
    """May a value of `cap` move into an object reached through `into` (⇝)?"""
    CapRules.safe_to_move(into, cap, dir)

  fun alias(cap: U8, eph: U8): (U8, U8) =>
    """The capability of an alias of a value of this capability."""
    match eph
    | Eph.ephemeral() => (cap, Eph.none())
    | Eph.none() =>
      match cap
      | Cap.ciso() | Cap.ctrn() | Cap.send() | Cap.any() => (cap, Eph.aliased())
      else (cap, Eph.none())
      end
    else (cap, eph)
    end

  fun recover_cap(cap: U8, to: U8): U8 =>
    """The capability a value has after `recover to`."""
    match cap
    | Cap.ciso() | Cap.ctrn() | Cap.cref() => to
    | Cap.cval() | Cap.cbox() =>
      if (to == Cap.ciso()) or (to == Cap.ctrn()) or (to == Cap.cref()) then
        Cap.cval() else to end
    else cap
    end

  fun members(c: U8): Array[U8] val =>
    """The capabilities a capability set stands for (or c alone)."""
    match c
    | Cap.read() => [Cap.cref(); Cap.cval(); Cap.cbox()]
    | Cap.send() => [Cap.ciso(); Cap.cval(); Cap.ctag()]
    | Cap.share() => [Cap.cval(); Cap.ctag()]
    | Cap.alias() => [Cap.cref(); Cap.cval(); Cap.cbox(); Cap.ctag()]
    | Cap.any() => [Cap.ciso(); Cap.ctrn(); Cap.cref(); Cap.cval(); Cap.cbox(); Cap.ctag()]
    else [c]
    end

  fun can_be_tag(cap: U8, eph: U8): Bool =>
    """Whether a reference κε may turn out to be a tag (ponyc's cap_can_be_tag)."""
    (let c, _) = aliasing(cap, eph)
    members(c).contains(Cap.ctag())

  fun can_be_unique(cap: U8, eph: U8): Bool =>
    """Whether a reference κε may be an unaliased iso or trn."""
    (let c, let e) = aliasing(cap, eph)
    (e != Eph.aliased()) and
      (members(c).contains(Cap.ciso()) or members(c).contains(Cap.ctrn()))
