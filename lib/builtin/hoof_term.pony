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

primitive _Termios
  """A struct termios, the C library's (Linux and FreeBSD)."""
  fun iflag(io: USize): U32 => _Hoof.load32(io)
  fun set_iflag(io: USize, v: U32) => _Hoof.store32(io, v)
  fun cflag(io: USize): U32 => _Hoof.load32(io + 8)
  fun set_cflag(io: USize, v: U32) => _Hoof.store32(io + 8, v)
  fun lflag(io: USize): U32 => _Hoof.load32(io + 12)
  fun set_lflag(io: USize, v: U32) => _Hoof.store32(io + 12, v)
  // c_cc: at 17 on Linux (VMIN 6, VTIME 5), 16 on FreeBSD (16, 17).
  fun vmin_at(io: USize): USize => ifdef freebsd then io + 32 else io + 23 end
  fun vtime_at(io: USize): USize => ifdef freebsd then io + 33 else io + 22 end

primitive _Term
  fun _saved(): USize => _State.term_saved(_Hoof.state())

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
      _State.set_term_saved(st, t)
    end
    let io = _Rt.alloc(128)
    _Rt.memmove(io, _saved(), 128)
    // Off: BRKINT, INPCK, ISTRIP, IXON; on: CS8; off: ECHO, ICANON,
    // IEXTEN; reads return a byte at a time, at once.
    ifdef freebsd then
      _Termios.set_iflag(io, _Termios.iflag(io) and not U32(0x2 or 0x10 or 0x20 or 0x200))
      _Termios.set_cflag(io, _Termios.cflag(io) or 0x300)
      _Termios.set_lflag(io, _Termios.lflag(io) and not U32(0x8 or 0x100 or 0x400))
    else
      _Termios.set_iflag(io, _Termios.iflag(io) and not U32(0x2 or 0x10 or 0x20 or 0x400))
      _Termios.set_cflag(io, _Termios.cflag(io) or 0x30)
      _Termios.set_lflag(io, _Termios.lflag(io) and not U32(0x8 or 0x2 or 0x8000))
    end
    _Hoof.store8(_Termios.vmin_at(io), 1)
    _Hoof.store8(_Termios.vtime_at(io), 0)
    @tcsetattr(0, 2, io)                  // TCSAFLUSH
    _Rt.free(io)
    true

  fun restore() =>
    let t = _saved()
    if t != 0 then @tcsetattr(0, 2, t) end

primitive _Tm
  """
  A struct tm, the C library's: ints, then more.
  """
  fun sec(tm: USize): U32 => _Hoof.load32(tm)
  fun set_sec(tm: USize, v: U32) => _Hoof.store32(tm, v)
  fun min(tm: USize): U32 => _Hoof.load32(tm + 4)
  fun set_min(tm: USize, v: U32) => _Hoof.store32(tm + 4, v)
  fun hour(tm: USize): U32 => _Hoof.load32(tm + 8)
  fun set_hour(tm: USize, v: U32) => _Hoof.store32(tm + 8, v)
  // 12: day of the month
  fun mday(tm: USize): U32 => _Hoof.load32(tm + 12)
  fun set_mday(tm: USize, v: U32) => _Hoof.store32(tm + 12, v)
  // 16: month, 0 to 11
  fun mon(tm: USize): U32 => _Hoof.load32(tm + 16)
  fun set_mon(tm: USize, v: U32) => _Hoof.store32(tm + 16, v)
  // 20: year, from 1900
  fun year(tm: USize): U32 => _Hoof.load32(tm + 20)
  fun set_year(tm: USize, v: U32) => _Hoof.store32(tm + 20, v)
  // 24: day of the week
  fun wday(tm: USize): U32 => _Hoof.load32(tm + 24)
  fun set_wday(tm: USize, v: U32) => _Hoof.store32(tm + 24, v)
  // 28: day of the year
  fun yday(tm: USize): U32 => _Hoof.load32(tm + 28)
  fun set_yday(tm: USize, v: U32) => _Hoof.store32(tm + 28, v)
  // 32: daylight saving (-1: not known)
  fun isdst(tm: USize): U32 => _Hoof.load32(tm + 32)
  fun set_isdst(tm: USize, v: U32) => _Hoof.store32(tm + 32, v)

primitive _PosixDate
  """
  The time package's PosixDate: its descriptor, then I32s.
  """
  fun nsec(date: USize): U32 => _Hoof.load32(date + 8)
  fun set_nsec(date: USize, v: U32) => _Hoof.store32(date + 8, v)
  fun sec(date: USize): U32 => _Hoof.load32(date + 12)
  fun set_sec(date: USize, v: U32) => _Hoof.store32(date + 12, v)
  fun min(date: USize): U32 => _Hoof.load32(date + 16)
  fun set_min(date: USize, v: U32) => _Hoof.store32(date + 16, v)
  fun hour(date: USize): U32 => _Hoof.load32(date + 20)
  fun set_hour(date: USize, v: U32) => _Hoof.store32(date + 20, v)
  fun day_of_month(date: USize): U32 => _Hoof.load32(date + 24)
  fun set_day_of_month(date: USize, v: U32) => _Hoof.store32(date + 24, v)
  // 28: 1 to 12
  fun month(date: USize): U32 => _Hoof.load32(date + 28)
  fun set_month(date: USize, v: U32) => _Hoof.store32(date + 28, v)
  fun year(date: USize): U32 => _Hoof.load32(date + 32)
  fun set_year(date: USize, v: U32) => _Hoof.store32(date + 32, v)
  fun day_of_week(date: USize): U32 => _Hoof.load32(date + 36)
  fun set_day_of_week(date: USize, v: U32) => _Hoof.store32(date + 36, v)
  fun day_of_year(date: USize): U32 => _Hoof.load32(date + 40)
  fun set_day_of_year(date: USize, v: U32) => _Hoof.store32(date + 40, v)

primitive _Time
  """
  Dates: the time package's PosixDate (_PosixDate) to and from the C
  library's struct tm (_Tm).
  """
  fun _tm(date: USize): USize =>
    let tm = _Rt.alloc(64)
    _Tm.set_sec(tm, _PosixDate.sec(date))
    _Tm.set_min(tm, _PosixDate.min(date))
    _Tm.set_hour(tm, _PosixDate.hour(date))
    _Tm.set_mday(tm, _PosixDate.day_of_month(date))
    _Tm.set_mon(tm, _PosixDate.month(date) - 1)
    _Tm.set_year(tm, _PosixDate.year(date) - 1900)
    _Tm.set_wday(tm, _PosixDate.day_of_week(date))
    _Tm.set_yday(tm, _PosixDate.day_of_year(date))
    _Tm.set_isdst(tm, U32.max_value())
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
      _Tm.set_sec(tm, 0); _Tm.set_min(tm, 0); _Tm.set_hour(tm, 0)
      _Tm.set_mday(tm, 1); _Tm.set_mon(tm, 0); _Tm.set_year(tm, 70)
      _Tm.set_wday(tm, 4); _Tm.set_yday(tm, 0)
    end
    _PosixDate.set_nsec(date, nsec.u32())
    _PosixDate.set_sec(date, _Tm.sec(tm))
    _PosixDate.set_min(date, _Tm.min(tm))
    _PosixDate.set_hour(date, _Tm.hour(tm))
    _PosixDate.set_day_of_month(date, _Tm.mday(tm))
    _PosixDate.set_month(date, _Tm.mon(tm) + 1)
    _PosixDate.set_year(date, _Tm.year(tm) + 1900)
    _PosixDate.set_day_of_week(date, _Tm.wday(tm))
    _PosixDate.set_day_of_year(date, _Tm.yday(tm))
    _Rt.free(tp)
    _Rt.free(tm)

  fun timevals(asec: I64, ausec: I64, msec: I64, musec: I64): USize =>
    """Two struct timevals in scratch (seconds, microseconds)."""
    let tv = _State.timeval_at(_Hoof.state())
    _Hoof.store64(tv, asec.usize())
    _Hoof.store64(tv + 8, ausec.usize())
    _Hoof.store64(tv + 16, msec.usize())
    _Hoof.store64(tv + 24, musec.usize())
    tv

  fun timespecs(asec: I64, ausec: I64, msec: I64, musec: I64): USize =>
    timevals(asec, ausec * 1000, msec, musec * 1000)
