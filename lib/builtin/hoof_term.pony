"""
hoof's runtime: the terminal (libponyrt's lang/stdfd.c), and dates
(lang/time.c), through the C library.
"""

use @isatty[I32](fd: I32)
use @tcgetattr[I32](fd: I32, t: USize)
use @tcsetattr[I32](fd: I32, how: I32, t: USize)
use @atexit[I32](f: USize)
use @time[I64](t: USize)
use @timegm[I64](tm: USize)
use @gmtime_r[USize](t: USize, tm: USize)
use @utimes[I32](path: USize, tv: USize)
use @futimes[I32](fd: I32, tv: USize)
use @utimensat[I32](fd: I32, path: USize, ts: USize, flags: I32)

primitive _Term
  fun _saved(): USize => _Hoof.load64(_Hoof.state() + 4008)

  fun set_raw(): Bool =>
    """Stdin, a terminal, raw (no echo, no line editing), as libponyrt."""
    if @isatty(0) != 1 then return false end
    let st = _Hoof.state()
    if _saved() == 0 then
      let t = _Rt.alloc(128)
      if @tcgetattr(0, t) != 0 then
        _Rt.free(t)
        return false
      end
      _Hoof.store64(st + 4008, t)
    end
    let io = _Rt.alloc(128)
    _Rt.memmove(io, _saved(), 128)
    // c_iflag, c_cflag and c_lflag at 0, 8 and 12; c_cc at 17 (Linux) or
    // 16 (FreeBSD).
    ifdef freebsd then
      _Hoof.store32(io, _Hoof.load32(io) and not U32(0x2 or 0x10 or 0x20 or 0x200))
      _Hoof.store32(io + 8, _Hoof.load32(io + 8) or 0x300)
      _Hoof.store32(io + 12, _Hoof.load32(io + 12) and not U32(0x8 or 0x100 or 0x400))
      _Hoof.store8(io + 16 + 16, 1)       // VMIN
      _Hoof.store8(io + 16 + 17, 0)       // VTIME
    else
      _Hoof.store32(io, _Hoof.load32(io) and not U32(0x2 or 0x10 or 0x20 or 0x400))
      _Hoof.store32(io + 8, _Hoof.load32(io + 8) or 0x30)
      _Hoof.store32(io + 12, _Hoof.load32(io + 12) and not U32(0x8 or 0x2 or 0x8000))
      _Hoof.store8(io + 17 + 6, 1)        // VMIN
      _Hoof.store8(io + 17 + 5, 0)        // VTIME
    end
    @tcsetattr(0, 2, io)                  // TCSAFLUSH
    _Rt.free(io)
    true

  fun restore() =>
    let t = _saved()
    if t != 0 then @tcsetattr(0, 2, t) end

primitive _Time
  """
  A date, as the time package's PosixDate: its descriptor, then nsec,
  sec, min, hour, day of month, month (1-12), year, day of week and day
  of year, I32 each.  struct tm: sec, min, hour, mday, mon (0-11), year
  (from 1900), wday, yday and isdst, ints, then more.
  """
  fun _tm(date: USize): USize =>
    let tm = _Rt.alloc(64)
    _Hoof.store32(tm, _Hoof.load32(date + 12))
    _Hoof.store32(tm + 4, _Hoof.load32(date + 16))
    _Hoof.store32(tm + 8, _Hoof.load32(date + 20))
    _Hoof.store32(tm + 12, _Hoof.load32(date + 24))
    _Hoof.store32(tm + 16, _Hoof.load32(date + 28) - 1)
    _Hoof.store32(tm + 20, _Hoof.load32(date + 32) - 1900)
    _Hoof.store32(tm + 24, _Hoof.load32(date + 36))
    _Hoof.store32(tm + 28, _Hoof.load32(date + 40))
    _Hoof.store32(tm + 32, U32.max_value())    // isdst -1
    tm

  fun timegm(date: USize): I64 =>
    let tm = _tm(date)
    let r = @timegm(tm)
    _Rt.free(tm)
    r

  fun gmtime(date: USize, sec: I64, nsec': I64) =>
    // Whole seconds out of nsec, nsec made non-negative; clamped to
    // what gmtime can take, as libponyrt.
    var nsec = nsec'
    var over = nsec / 1_000_000_000
    nsec = nsec - (over * 1_000_000_000)
    if nsec < 0 then
      nsec = nsec + 1_000_000_000
      over = over - 1
    end
    let max: I64 = 67767976233532799
    var t: I64 = 0
    if (over > 0) and (sec > (max - over)) then t = max; nsec = 0
    elseif (over < 0) and (sec < -over) then t = 0; nsec = 0
    else t = sec + over end
    if t > max then t = max; nsec = 0 end
    let tp = _Rt.alloc(8)
    _Hoof.store64(tp, t.usize())
    let tm = _Rt.alloc(64)
    if @gmtime_r(tp, tm) == 0 then
      _Hoof.store32(tm, 0); _Hoof.store32(tm + 4, 0); _Hoof.store32(tm + 8, 0)
      _Hoof.store32(tm + 12, 1); _Hoof.store32(tm + 16, 0); _Hoof.store32(tm + 20, 70)
      _Hoof.store32(tm + 24, 4); _Hoof.store32(tm + 28, 0)
    end
    _Hoof.store32(date + 8, nsec.u32())
    _Hoof.store32(date + 12, _Hoof.load32(tm))
    _Hoof.store32(date + 16, _Hoof.load32(tm + 4))
    _Hoof.store32(date + 20, _Hoof.load32(tm + 8))
    _Hoof.store32(date + 24, _Hoof.load32(tm + 12))
    _Hoof.store32(date + 28, _Hoof.load32(tm + 16) + 1)
    _Hoof.store32(date + 32, _Hoof.load32(tm + 20) + 1900)
    _Hoof.store32(date + 36, _Hoof.load32(tm + 24))
    _Hoof.store32(date + 40, _Hoof.load32(tm + 28))
    _Rt.free(tp)
    _Rt.free(tm)

  fun timevals(asec: I64, ausec: I64, msec: I64, musec: I64): USize =>
    """Two struct timevals in scratch (seconds, microseconds)."""
    let tv = _Hoof.state() + 3936
    _Hoof.store64(tv, asec.usize())
    _Hoof.store64(tv + 8, ausec.usize())
    _Hoof.store64(tv + 16, msec.usize())
    _Hoof.store64(tv + 24, musec.usize())
    tv

  fun timespecs(asec: I64, ausec: I64, msec: I64, musec: I64): USize =>
    timevals(asec, ausec * 1000, msec, musec * 1000)
