// Floating point: the n-body simulation of the benchmarks game.
class Body
  var x: F64
  var y: F64
  var z: F64
  var vx: F64
  var vy: F64
  var vz: F64
  let mass: F64
  new create(x': F64, y': F64, z': F64, vx': F64, vy': F64, vz': F64,
    mass': F64)
  =>
    x = x'; y = y'; z = z'; vx = vx'; vy = vy'; vz = vz'; mass = mass'

actor Main
  new create(env: Env) =>
    let pi: F64 = 3.141592653589793
    let solar = 4 * pi * pi
    let dpy: F64 = 365.24
    let bodies = [
      Body(0, 0, 0, 0, 0, 0, solar)
      Body(4.84143144246472090e+00, -1.16032004402742839e+00,
        -1.03622044471123109e-01, 1.66007664274403694e-03 * dpy,
        7.69901118419740425e-03 * dpy, -6.90460016972063023e-05 * dpy,
        9.54791938424326609e-04 * solar)
      Body(8.34336671824457987e+00, 4.12479856412430479e+00,
        -4.03523417114321381e-01, -2.76742510726862411e-03 * dpy,
        4.99852801234917238e-03 * dpy, 2.30417297573763929e-05 * dpy,
        2.85885980666130812e-04 * solar)
      Body(1.28943695621391310e+01, -1.51111514016986312e+01,
        -2.23307578892655734e-01, 2.96460137564761618e-03 * dpy,
        2.37847173959480950e-03 * dpy, -2.96589568540237556e-05 * dpy,
        4.36624404335156298e-05 * solar)
      Body(1.53796971148509165e+01, -2.59193146099879641e+01,
        1.79258772950371181e-01, 2.68067772490389322e-03 * dpy,
        1.62824170038242295e-03 * dpy, -9.51592254519715870e-05 * dpy,
        5.15138902046611451e-05 * solar)
    ]
    var px: F64 = 0
    var py: F64 = 0
    var pz: F64 = 0
    for b in bodies.values() do
      px = px + (b.vx * b.mass); py = py + (b.vy * b.mass); pz = pz + (b.vz * b.mass)
    end
    try
      let sun = bodies(0)?
      sun.vx = -px / solar; sun.vy = -py / solar; sun.vz = -pz / solar
    end
    var n: USize = 0
    while n < 5_000_000 do
      advance(bodies, 0.01)
      n = n + 1
    end
    env.out.print((energy(bodies) * 1e9).round().i64().string())

  fun advance(bodies: Array[Body], dt: F64) =>
    let n = bodies.size()
    var i: USize = 0
    while i < n do
      try
        let a = bodies(i)?
        var j = i + 1
        while j < n do
          let b = bodies(j)?
          let dx = a.x - b.x
          let dy = a.y - b.y
          let dz = a.z - b.z
          let d2 = (dx * dx) + (dy * dy) + (dz * dz)
          let mag = dt / (d2 * d2.sqrt())
          a.vx = a.vx - (dx * b.mass * mag)
          a.vy = a.vy - (dy * b.mass * mag)
          a.vz = a.vz - (dz * b.mass * mag)
          b.vx = b.vx + (dx * a.mass * mag)
          b.vy = b.vy + (dy * a.mass * mag)
          b.vz = b.vz + (dz * a.mass * mag)
          j = j + 1
        end
      end
      i = i + 1
    end
    for b in bodies.values() do
      b.x = b.x + (dt * b.vx); b.y = b.y + (dt * b.vy); b.z = b.z + (dt * b.vz)
    end

  fun energy(bodies: Array[Body]): F64 =>
    var e: F64 = 0
    let n = bodies.size()
    var i: USize = 0
    while i < n do
      try
        let a = bodies(i)?
        e = e + (0.5 * a.mass * ((a.vx * a.vx) + (a.vy * a.vy) + (a.vz * a.vz)))
        var j = i + 1
        while j < n do
          let b = bodies(j)?
          let dx = a.x - b.x
          let dy = a.y - b.y
          let dz = a.z - b.z
          e = e - ((a.mass * b.mass) / ((dx * dx) + (dy * dy) + (dz * dz)).sqrt())
          j = j + 1
        end
      end
      i = i + 1
    end
    e
