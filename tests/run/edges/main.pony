// Where machine words behave unlike the mathematics: shifting by the
// width or more (the count is taken as the width less one), and
// comparing with NaN (!= is false, as every other comparison).
actor Main
  new create(env: Env) =>
    var n: U8 = 8
    var m: U8 = 9
    env.out.print((U8(1) << n).string() + " " + (U8(200) >> n).string() + " "
      + (I8(-100) >> n).string() + " " + (I8(1) << m).string() + " "
      + (U8(255) << m).string())
    var w: U32 = 40
    var w2: U32 = 64
    env.out.print((U32(3) << w).string() + " " + (U32(0x80000000) >> w).string()
      + " " + (I64(-5) >> w2.u64()).string() + " " + (U64(1) << w2.u64()).string()
      + " " + (U128(1) << (w * 5).u128()).string())
    let nan = F64(0) / F64(0)
    let fnan = F32(0) / F32(0)
    env.out.print((nan != nan).string() + " " + (nan == nan).string() + " "
      + (nan != 1.0).string() + " " + (fnan != F32(1)).string() + " "
      + (nan < 1.0).string() + " " + (nan >= 1.0).string() + " "
      + (F64(1) != F64(2)).string() + " " + (F32(1) != F32(1)).string())
