use "collections"

primitive Sorted
  """
  A map's or set's string keys in order.  hoof's output must not depend
  on the order hashing puts them in: ponyc's runtime hashes strings
  differently from hoof's, and a hoof each built must give the same.
  """
  fun keys[V](m: Map[String, V] box): Array[String] =>
    let ks = Array[String](m.size())
    for k in m.keys() do ks.push(k) end
    Sort[Array[String], String](ks)

  fun set(s: Set[String] box): Array[String] =>
    let ks = Array[String](s.size())
    for k in s.values() do ks.push(k) end
    Sort[Array[String], String](ks)
