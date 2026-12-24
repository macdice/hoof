"""
hoof's runtime: files, as libponyrt's lang/stat.c and lang/directory.c
give them to ponyc's files package, through the C library.

pony_os_stat and its kin fill a FileInfo object directly, as libponyrt
does: its fields at the offsets of libponyrt's pony_stat_t (which match
how Pony lays out the class), and those of its FileMode at pony_mode_t's.
    FileInfo: 8 path, 16 mode, 24 hard links (u32), 32 device, 40 inode,
      48 uid (u32), 52 gid (u32), 56 size, 64/72 access time (s, ns),
      80/88 modified, 96/104 changed, 112 file, 113 directory, 114 pipe,
      115 symlink, 116 broken (bools)
    FileMode: 8 setuid, 9 setgid, 10 sticky, 11-13 owner rwx,
      14-16 group rwx, 17-19 other rwx (bools)
The C library's struct stat (Linux, x86_64): 0 dev, 8 ino, 16 nlink,
24 mode (u32), 28 uid, 32 gid, 48 size, 72/80 atime, 88/96 mtime,
104/112 ctime.  FreeBSD: 0 dev, 8 ino, 16 nlink, 24 mode (u16), 28 uid,
32 gid, 48/56 atime, 64/72 mtime, 80/88 ctime, 112 size.
"""

use @lstat[I32](path: USize, buf: USize)
use @stat[I32](path: USize, buf: USize)
use @fstat[I32](fd: I32, buf: USize)
use @fstatat[I32](fd: I32, path: USize, buf: USize, flags: I32)
use @lseek[I64](fd: I32, offset: I64, whence: I32)
use @getcwd[USize](buf: USize, size: USize)
use @clock_gettime[I32](clock: U32, ts: USize)
use @ftruncate[I32](fd: I32, len: I64)
use @readdir[USize](dir: USize)
use @strlen[USize](s: USize)

primitive _Files
  fun ftruncate(fd: I32, len: I64): I32 => @ftruncate(fd, len)

  fun readdir(dir: USize): USize =>
    """
    The next entry's name but . and .., copied to the actor's heap; 0 at
    the end (libponyrt's ponyint_unix_readdir).  struct dirent's name is
    at 19 (Linux) or 24 (FreeBSD).
    """
    while true do
      let d = @readdir(dir)
      if d == 0 then return 0 end
      let name = ifdef freebsd then d + 24 else d + 19 end
      let len = @strlen(name)
      if (len == 1) and (_Hoof.load8(name) == '.') then continue end
      if (len == 2) and (_Hoof.load8(name) == '.') and (_Hoof.load8(name + 1) == '.') then
        continue
      end
      let s = _Rt.pony_alloc(_Rt.pony_ctx(), len + 1)
      _Rt.memmove(s, name, len + 1)
      return s
    end
    0

  fun _mode(st: USize): U32 =>
    ifdef freebsd then _Hoof.load32(st + 24) and 0xFFFF
    else _Hoof.load32(st + 24) end

  fun _type(info: USize, st: USize) =>
    let m = _mode(st) and 0xF000
    _Hoof.store8(info + 112, if m == 0x8000 then 1 else 0 end)   // S_IFREG
    _Hoof.store8(info + 113, if m == 0x4000 then 1 else 0 end)   // S_IFDIR
    _Hoof.store8(info + 114, if m == 0x1000 then 1 else 0 end)   // S_IFIFO

  fun fill(info: USize, st: USize) =>
    """unix_stat: a FileInfo from a struct stat."""
    _Hoof.store32(info + 24, _Hoof.load64(st + 16).u32())
    _Hoof.store64(info + 32, _Hoof.load64(st))
    _Hoof.store64(info + 40, _Hoof.load64(st + 8))
    _Hoof.store32(info + 48, _Hoof.load32(st + 28))
    _Hoof.store32(info + 52, _Hoof.load32(st + 32))
    ifdef freebsd then
      _Hoof.store64(info + 56, _Hoof.load64(st + 112))
      _Hoof.store64(info + 64, _Hoof.load64(st + 48))
      _Hoof.store64(info + 72, _Hoof.load64(st + 56))
      _Hoof.store64(info + 80, _Hoof.load64(st + 64))
      _Hoof.store64(info + 88, _Hoof.load64(st + 72))
      _Hoof.store64(info + 96, _Hoof.load64(st + 80))
      _Hoof.store64(info + 104, _Hoof.load64(st + 88))
    else
      _Hoof.store64(info + 56, _Hoof.load64(st + 48))
      _Hoof.store64(info + 64, _Hoof.load64(st + 72))
      _Hoof.store64(info + 72, _Hoof.load64(st + 80))
      _Hoof.store64(info + 80, _Hoof.load64(st + 88))
      _Hoof.store64(info + 88, _Hoof.load64(st + 96))
      _Hoof.store64(info + 96, _Hoof.load64(st + 104))
      _Hoof.store64(info + 104, _Hoof.load64(st + 112))
    end
    _type(info, st)
    let m = _mode(st)
    _Hoof.store8(info + 115, if (m and 0xF000) == 0xA000 then 1 else 0 end)
    _Hoof.store8(info + 116, 0)
    let mode = _Hoof.load64(info + 16)
    if mode != 0 then
      var bit: U32 = 0x800          // S_ISUID, then down to S_IXOTH
      var off: USize = 8
      while off < 20 do
        _Hoof.store8(mode + off, if (m and bit) != 0 then 1 else 0 end)
        bit = bit >> 1
        off = off + 1
      end
    end

  fun symlink(info: USize, ok: Bool, st: USize) =>
    """unix_symlink: a broken link, or its target's type."""
    if not ok then
      _Hoof.store8(info + 116, 1)
      _Hoof.store64(info + 56, 0)
    else
      _type(info, st)
    end

  fun stat(path: USize, info: USize): Bool =>
    let st = _Rt.alloc(256)
    let r = @lstat(path, st) == 0
    if r then
      fill(info, st)
      if _Hoof.load8(info + 115) != 0 then symlink(info, @stat(path, st) == 0, st) end
    end
    @free(st)
    r

  fun fstat(fd: I32, path: USize, info: USize): Bool =>
    let st = _Rt.alloc(256)
    let r = @fstat(fd, st) == 0
    if r then fill(info, st) end
    @free(st)
    r

  fun fstatat(fd: I32, path: USize, info: USize): Bool =>
    let st = _Rt.alloc(256)
    let nofollow: I32 = ifdef freebsd then 0x200 else 0x100 end
    let r = @fstatat(fd, path, st, nofollow) == 0
    if r then
      fill(info, st)
      if _Hoof.load8(info + 115) != 0 then
        symlink(info, @fstatat(fd, path, st, 0) == 0, st)
      end
    end
    @free(st)
    r

  fun cwd(): USize =>
    """The working directory, in memory the caller keeps."""
    let buf = _Rt.alloc(4096)
    if @getcwd(buf, 4096) == 0 then _Hoof.store8(buf, 0) end
    buf

  fun clock(clock': U32, sec: USize, nsec: USize): Bool =>
    let ts = _Rt.alloc(16)
    let r = @clock_gettime(clock', ts) == 0
    if r then
      _Hoof.store64(sec, _Hoof.load64(ts))
      _Hoof.store64(nsec, _Hoof.load64(ts + 8))
    end
    @free(ts)
    r

  // open(2)'s flags, as libponyrt's ponyint_o_* give them.
  fun o_rdonly(): I32 => 0
  fun o_wronly(): I32 => 1
  fun o_rdwr(): I32 => 2
  fun o_creat(): I32 => ifdef freebsd then 0x200 else 0x40 end
  fun o_trunc(): I32 => ifdef freebsd then 0x400 else 0x200 end
  fun o_excl(): I32 => ifdef freebsd then 0x800 else 0x80 end
  fun o_append(): I32 => ifdef freebsd then 0x8 else 0x400 end
  fun o_directory(): I32 => ifdef freebsd then 0x20000 else 0x10000 end
  fun o_nofollow(): I32 => ifdef freebsd then 0x100 else 0x20000 end
  fun o_nonblock(): I32 => ifdef freebsd then 0x4 else 0x800 end
  fun o_cloexec(): I32 => ifdef freebsd then 0x100000 else 0x80000 end
  fun o_fsync(): I32 => ifdef freebsd then 0x80 else 0x101000 end
  fun o_fdatasync(): I32 => ifdef freebsd then 0x1000000 else 0x1000 end
  fun o_symlink(): I32 => 0
