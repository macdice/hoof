// Floating point loops: points of the Mandelbrot set on a grid.
actor Main
  new create(env: Env) =>
    let size: USize = 1600
    var inside: USize = 0
    var y: USize = 0
    while y < size do
      let ci = ((2.0 * y.f64()) / size.f64()) - 1.0
      var x: USize = 0
      while x < size do
        let cr = ((2.0 * x.f64()) / size.f64()) - 1.5
        var zr: F64 = 0
        var zi: F64 = 0
        var k: USize = 0
        while (k < 50) and (((zr * zr) + (zi * zi)) <= 4.0) do
          let t = ((zr * zr) - (zi * zi)) + cr
          zi = (2.0 * zr * zi) + ci
          zr = t
          k = k + 1
        end
        if k == 50 then inside = inside + 1 end
        x = x + 1
      end
      y = y + 1
    end
    env.out.print(inside.string())
