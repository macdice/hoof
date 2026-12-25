"""
hoof's runtime: what ponyc 0.78's process package asks of libponyrt
(lang/process.c) to start and watch children: fork with the signals put
back, the child's descriptors, and pidfds (on Linux; elsewhere the
pidfd calls say the system call isn't there).
"""

use @fork[I32]()
use @sigfillset[I32](set: USize)
use @pthread_sigmask[I32](how: I32, set: USize, old: USize)
use @sigaction[I32](sig: I32, act: USize, old: USize)
use @fcntl[I32](fd: I32, cmd: I32, ...)
use @dup2[I32](fd: I32, fd2: I32)
use @close[I32](fd: I32)
use @getrlimit[I32](res: I32, rl: USize)
use @waitid[I32](idtype: I32, id: U32, info: USize, options: I32)
use @waitpid[I32](pid: I32, status: USize, options: I32)

primitive _SigInfo
  """
  A siginfo_t from waitid, the fields read (Linux and FreeBSD agree on
  them for a child's state).
  """
  // 8: si_code: CLD_EXITED, CLD_KILLED, ...
  fun code(info: USize): U32 => _Hoof.load32(info + 8)
  fun set_code(info: USize, v: U32) => _Hoof.store32(info + 8, v)
  // 16: si_pid (0: no child changed)
  fun pid(info: USize): U32 => _Hoof.load32(info + 16)
  fun set_pid(info: USize, v: U32) => _Hoof.store32(info + 16, v)
  // 24: si_status
  fun status(info: USize): U32 => _Hoof.load32(info + 24)
  fun set_status(info: USize, v: U32) => _Hoof.store32(info + 24, v)

primitive _Process
  fun _enosys(): I32 =>
    _Net.set_errno(38)
    -1

  fun wnohang(): I32 => 1

  fun fd_limit(): I32 =>
    """RLIMIT_NOFILE's soft limit, at most 2^20."""
    let cap: I32 = 1 << 20
    let rl = _Rt.alloc(16)
    if @getrlimit(ifdef freebsd then 8 else 7 end, rl) != 0 then return cap end
    let cur = _Hoof.load64(rl)
    if cur > (1 << 20) then cap else cur.i32() end

  fun fork(): I32 =>
    """
    fork with every signal blocked; in the child, the handlers the runtime
    set go back to SIG_DFL before the signals are let through again.
    """
    let all = _Rt.alloc(128)
    let old = _Rt.alloc(128)
    @sigfillset(all)
    @pthread_sigmask(2, all, old)        // SIG_SETMASK
    let pid = @fork()
    if pid != 0 then
      @pthread_sigmask(2, old, 0)
      return pid
    end
    let cur = _Rt.alloc(160)
    let dfl = _Rt.alloc(160)
    var sig: I32 = 1
    while sig <= 64 do
      if @sigaction(sig, 0, cur) == 0 then
        let h = _Hoof.load64(cur)
        // A handler (not SIG_DFL, 0, or SIG_IGN, 1): back to the default.
        if h > 1 then @sigaction(sig, dfl, 0) end
      end
      sig = sig + 1
    end
    @pthread_sigmask(2, old, 0)
    0

  fun dup_std_fds(in_fd: U32, out_fd: U32, err_out_fd: U32, err_pipe: U32): I32 =>
    """
    In the child: the pipes' far ends on 0, 1 and 2 (without
    close-on-exec), moving any in the way; the error pipe's number.
    """
    let fds: Array[I32] = [in_fd.i32(); out_fd.i32(); err_out_fd.i32(); err_pipe.i32()]
    try
      var target: I32 = 0
      while target < 3 do
        var i = target.usize() + 1
        while i < 4 do
          if fds(i)? == target then
            let moved = @fcntl(fds(i)?, 1030, I32(3))   // F_DUPFD_CLOEXEC
            if moved < 0 then return -1 end
            fds(i)? = moved
          end
          i = i + 1
        end
        if fds(target.usize())? == target then
          if @fcntl(target, 2, I32(0)) < 0 then return -1 end   // F_SETFD
        else
          while @dup2(fds(target.usize())?, target) < 0 do
            if _Net.errno() != 4 then return -1 end           // EINTR
          end
        end
        target = target + 1
      end
      fds(3)?
    else
      -1
    end

  fun close_fds(err_fd: U32, fd_limit': I32): I32 =>
    """In the child: every descriptor from 3 up but err_fd closed."""
    let keep = err_fd.i32()
    if @fcntl(keep, 2, I32(1)) < 0 then return -1 end         // FD_CLOEXEC
    ifdef linux then
      let above: I64 = if keep >= 3 then (keep + 1).i64() else 3 end
      let low_ok = (keep <= 3) or
        (@syscall(436, I64(3), (keep - 1).i64(), I64(0)) == 0)  // close_range
      if low_ok and (@syscall(436, above, I64(0xFFFFFFFF), I64(0)) == 0) then
        return 0
      end
    end
    var fd: I32 = 3
    while fd < fd_limit' do
      if fd != keep then @close(fd) end
      fd = fd + 1
    end
    0

  fun pidfd_open(pid: I32): I32 =>
    ifdef linux then
      @syscall(434, pid.i64(), I64(0)).i32()
    else
      _enosys()
    end

  fun _is_child(pid: I32): Bool =>
    """True unless pid is certainly not a child; it is not reaped."""
    let info = _Rt.alloc(128)
    // P_PID, WEXITED | WNOHANG | WNOWAIT.
    (@waitid(1, pid.u32(), info, 4 or 1 or 0x01000000) == 0) or
      (_Net.errno() != 10)                                    // ECHILD

  fun child_pidfd_open(pid: I32): I32 =>
    let fd = pidfd_open(pid)
    let err = _Net.errno()
    if not _is_child(pid) then
      if fd >= 0 then @close(fd) end
      _Net.set_errno(3)                                         // ESRCH
      return -1
    end
    _Net.set_errno(err)
    fd

  fun pidfd_wait(pidfd: I32, pid: I32, wstatus: USize): I32 =>
    """
    Without blocking: the child's pid and a waitpid-style status, 0 if it
    hasn't changed, or -1.  Kernels without pidfd waits: waitpid.
    """
    if pidfd < 0 then
      _Net.set_errno(9)                                       // EBADF
      return -1
    end
    let info = _Rt.alloc(128)
    if @waitid(3, pidfd.u32(), info, 4 or 1) != 0 then      // P_PIDFD
      let e = _Net.errno()
      if (e == 22) or (e == 1) or (e == 38) then
        return @waitpid(pid, wstatus, 1)
      end
      return -1
    end
    let si_pid = _SigInfo.pid(info).i32()
    if si_pid == 0 then return 0 end
    let status = _SigInfo.status(info)
    let ws: U32 = match _SigInfo.code(info)
      | 1 => (status and 0xff) << 8                  // CLD_EXITED
      | 2 => status and 0x7f                         // CLD_KILLED
      | 3 => (status and 0x7f) or 0x80               // CLD_DUMPED
      | 4 | 5 => ((status and 0xffff) << 8) or 0x7f  // trapped, stopped
      else
        _Net.set_errno(22)
        return -1
      end
    _Hoof.store32(wstatus, ws)
    si_pid

  fun pidfd_send_signal(pidfd: I32, sig: U32): I32 =>
    ifdef linux then
      if @syscall(424, pidfd.i64(), sig.i64(), I64(0), I64(0)) == 0 then return 0 end
      var err = _Net.errno()
      // A filter that refuses the call refuses it with no fd too.
      if (@syscall(424, I64(-1), sig.i64(), I64(0), I64(0)) < 0) and
        (_Net.errno() != 9)
      then
        err = 38
      end
      _Net.set_errno(err)
      -1
    else
      _enosys()
    end
