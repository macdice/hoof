"""ponyc's Time.nanos and Time.millis, for building hoof with pony2c."""

primitive Time
  fun nanos(): U64 => @rt_nanos()
  fun millis(): U64 => @rt_nanos() / 1_000_000
