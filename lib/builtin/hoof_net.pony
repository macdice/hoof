"""
hoof's runtime: sockets, for ponyc's `net` package.  The functions have
libponyrt's names and behaviour (lang/socket.c): sockets are
non-blocking, listening and connecting create I/O events for the owner,
and `pony_os_recv` and `pony_os_writev` raise a Pony error where
libponyrt calls pony_error() (the peer closed, or the call failed).

Hosts and services are looked up by the C library (getaddrinfo, and
getnameinfo for names).  A node of getaddrinfo's list: its address
length at byte 16, the address at 24 (32 on FreeBSD, which puts the
canonical name first), the next node at 40.
"""

use @getaddrinfo[I32](node: USize, service: USize, hints: USize, res: USize)
use @getnameinfo[I32](sa: USize, salen: U32, host: USize, hostlen: U32,
  serv: USize, servlen: U32, flags: I32)
use @inet_pton[I32](af: I32, src: USize, dst: USize)
use @freeaddrinfo[None](ai: USize)
use @inet_ntop[USize](af: I32, src: USize, dst: USize, size: U32)

primitive _Net
  fun errno(): I32 => _Os.errno()
  fun set_errno(e: I32) => _Os.set_errno(e)

  fun _eagain(r: USize): Bool => (USize(0) - r) == _Os.eagain()

  fun _nonblock(): USize =>
    // SOCK_NONBLOCK | SOCK_CLOEXEC
    ifdef freebsd then 0x30000000 else 0x80800 end

  fun close(fd: USize) => _Os.close(fd)

  // ---- Addresses ----

  fun af6(): U8 => ifdef freebsd then 28 else 10 end

  fun _family(sa: USize): U8 =>
    ifdef freebsd then _Hoof.load8(sa + 1) else _Hoof.load8(sa) end

  fun sockaddr_len(sa: USize): USize =>
    let f = _family(sa)
    if f == 2 then 16 elseif f == af6() then 28 else 0 end

  fun _any_to_loopback(sa: USize) =>
    """As libponyrt does: the any address means loopback (127.0.0.1, ::1)."""
    let f = _family(sa)
    if (f == 2) and (_Hoof.load32(sa + 4) == 0) then
      _Hoof.store8(sa + 4, 127)
      _Hoof.store8(sa + 7, 1)
    elseif (f == af6()) and (_Hoof.load64(sa + 8) == 0)
      and (_Hoof.load64(sa + 16) == 0)
    then
      _Hoof.store8(sa + 23, 1)
    end

  fun addrinfo(family: U32, kind: U32, host: USize, service: USize,
    passive: Bool): USize
  =>
    """
    getaddrinfo's list for a host and service (either may be null or
    empty), or 0.  family: 0 any, 4 or 6; kind: 0 any, 1 stream, 2
    datagram.
    """
    let hints = _Rt.alloc(48)
    _Hoof.store32(hints, if passive then 1 else 0 end)          // AI_PASSIVE
    _Hoof.store32(hints + 4, match family
      | 4 => 2 | 6 => af6().u32() else 0 end)
    _Hoof.store32(hints + 8, kind)
    let res = _Rt.alloc(8)
    let h = if (host != 0) and (_Hoof.load8(host) != 0) then host else 0 end
    let s = if (service != 0) and (_Hoof.load8(service) != 0) then service else 0 end
    let r = @getaddrinfo(h, s, hints, res)
    let list = if r == 0 then _Hoof.load64(res) else 0 end
    _Rt.free(hints)
    _Rt.free(res)
    list

  fun addr(node: USize): USize =>
    _Hoof.load64(node + (ifdef freebsd then 32 else 24 end))

  fun next(node: USize): USize => _Hoof.load64(node + 40)

  fun parse(af: U8, host: USize, out: USize): Bool =>
    """A numeric IPv4 or IPv6 address, into out (4 or 16 bytes)."""
    (host != 0) and (@inet_pton(af.i32(), host, out) == 1)

  // ---- TCP and UDP ----

  fun _socket_for(sa: USize, kind: USize): USize =>
    _Os.socket(_family(sa).usize(), kind or _nonblock(), 0)

  fun _reuse(fd: USize) =>
    let one = _Hoof.state() + 3792
    _Hoof.store32(one, 1)
    ifdef freebsd then _Os.setsockopt(fd, 0xFFFF, 4, one, 4)      // SO_REUSEADDR
    else _Os.setsockopt(fd, 1, 2, one, 4) end

  fun listen(owner: USize, host: USize, service: USize, family: U32,
    kind: USize): USize
  =>
    """Listen (stream) or bind (datagram) on the first address that works."""
    let list = addrinfo(family, kind.u32(), host, service, true)
    var node = list
    var ev: USize = 0
    while (node != 0) and (ev == 0) do
      let sa = addr(node)
      let fd = _socket_for(sa, kind)
      if not _Os.failed(fd) then
        _reuse(fd)
        if not _Os.failed(_Os.bind(fd, sa, sockaddr_len(sa)))
          and ((kind != 1) or not _Os.failed(_Os.listen(fd, 128)))
        then
          ev = _Asio.create(owner, fd, _AsioFlags.read(), 0, true)
        else
          close(fd)
        end
      end
      node = next(node)
    end
    if list != 0 then @freeaddrinfo(list) end
    ev

  fun listen_tcp(owner: USize, host: USize, service: USize, family: U32 = 0)
    : USize
  =>
    listen(owner, host, service, family, 1)

  fun listen_udp(owner: USize, host: USize, service: USize, family: U32 = 0)
    : USize
  =>
    listen(owner, host, service, family, 2)

  fun connect_tcp(owner: USize, host: USize, service: USize, from: USize,
    flags: U32, family: U32 = 0, events: USize = 0, max: I32 = I32.max_value())
    : U32
  =>
    """
    Start connecting to each address (as libponyrt does); how many.  The
    events go to `events` too if given (at most `max`).
    """
    var count: U32 = 0
    let list = addrinfo(family, 1, host, service, false)
    var node = list
    while node != 0 do
      let sa = addr(node)
      _any_to_loopback(sa)
      let fd = _socket_for(sa, 1)
      if not _Os.failed(fd) and _bind_from(fd, from, _family(sa)) then
        let r = _Os.connect(fd, sa, sockaddr_len(sa))
        let in_progress = (not _Os.failed(r)) or
          ((USize(0) - r) == (ifdef freebsd then 36 else 115 end))  // EINPROGRESS
        if in_progress and (count.i32() < max) then
          let ev = _Asio.create(owner, fd, flags, 0, true)
          if events != 0 then _Hoof.store64(events + (count.usize() * 8), ev) end
          count = count + 1
        else
          close(fd)
        end
      elseif not _Os.failed(fd) then
        close(fd)
      end
      node = next(node)
    end
    if list != 0 then @freeaddrinfo(list) end
    count

  fun _bind_from(fd: USize, from: USize, fam: U8): Bool =>
    """Bind to a local address first, if one was given."""
    if (from == 0) or (_Hoof.load8(from) == 0) then return true end
    let list = addrinfo(if fam == 2 then 4 else 6 end, 1, from, 0, true)
    var node = list
    var ok = false
    while (node != 0) and not ok do
      let sa = addr(node)
      ok = not _Os.failed(_Os.bind(fd, sa, sockaddr_len(sa)))
      node = next(node)
    end
    if list != 0 then @freeaddrinfo(list) end
    ok

  fun accept(ev: USize): I32 =>
    """A new socket, 0 if none is waiting, -1 on error."""
    if ev == 0 then return -1 end
    let r = _Os.accept4(_Hoof.load64(ev + 16), 0, 0, _nonblock())
    if _Os.failed(r) then
      if _eagain(r) then 0 else -1 end
    else
      r.i32()
    end

  fun recv(ev: USize, buf: USize, len: USize): USize ? =>
    """
    Called without the I/O lock (only the event's owner reads its
    socket); a socket hoof_sockio manages is read under it.
    """
    let s = _SockIO.managed(ev)
    if s != 0 then
      _Sched.io_lock()
      let r = try _SockIO.recv(s, buf, len)? else USize.max_value() end
      _Sched.io_unlock()
      if r == USize.max_value() then error end
      return r
    end
    let r = _Os.recvfrom(_Hoof.load64(ev + 16), buf, len, 0, 0, 0)
    if _Os.failed(r) then
      if _eagain(r) then return 0 end
      error
    end
    if r == 0 then error end                                 // closed
    r

  fun writev(ev: USize, iov: USize, count: USize): USize ? =>
    """As recv: the I/O lock only for a socket hoof_sockio manages."""
    let s = _SockIO.managed(ev)
    if s != 0 then
      _Sched.io_lock()
      let r = try _SockIO.writev(s, iov, count)? else USize.max_value() end
      _Sched.io_unlock()
      if r == USize.max_value() then error end
      return r
    end
    let r = _Os.writev(_Hoof.load64(ev + 16), iov, count)
    if _Os.failed(r) then
      if _eagain(r) then return 0 end
      error
    end
    r

  fun recvfrom(ev: USize, buf: USize, len: USize, ipaddr: USize): USize ? =>
    let lenp = _Hoof.state() + 3792
    _Hoof.store32(lenp, 28)
    let r = _Os.recvfrom(_Hoof.load64(ev + 16), buf, len, 0, ipaddr + 8, lenp)
    if _Os.failed(r) then
      if _eagain(r) then return 0 end
      error
    end
    if r == 0 then error end
    r

  fun sendto(fd: USize, buf: USize, len: USize, ipaddr: USize): USize ? =>
    let alen = sockaddr_len(ipaddr + 8)
    if alen == 0 then error end
    let r = _Os.sendto(fd, buf, len, 0, ipaddr + 8, alen)
    if _Os.failed(r) then
      if _eagain(r) then return 0 end
      error
    end
    r

  fun getaddr(node: USize, ipaddr: USize) =>
    let sa = addr(node)
    _Rt.memmove(ipaddr + 8, sa, sockaddr_len(sa))
    _any_to_loopback(ipaddr + 8)

  fun address_length(ipaddr: USize): U32 =>
    let l = sockaddr_len(ipaddr + 8)
    if l == 0 then U32.max_value() else l.u32() end

  fun broadcast(fd: USize, state: Bool) =>
    let v = _Hoof.state() + 3792
    _Hoof.store32(v, if state then 1 else 0 end)
    ifdef freebsd then _Os.setsockopt(fd, 0xFFFF, 0x20, v, 4)    // SO_BROADCAST
    else _Os.setsockopt(fd, 1, 6, v, 4) end

  fun multicast(fd: USize, group: USize, to: USize, join: Bool) =>
    """IPv4 groups: IP_ADD_MEMBERSHIP or IP_DROP_MEMBERSHIP."""
    let m = _Hoof.state() + 3800
    _Hoof.store64(m, 0)
    if not parse(2, group, m) then return end
    if (to != 0) and (_Hoof.load8(to) != 0) then
      if not parse(2, to, m + 4) then return end
    end
    let opt: USize = ifdef freebsd then (if join then 12 else 13 end)
      else (if join then 35 else 36 end) end
    _Os.setsockopt(fd, 0, opt, m, 8)

  fun multicast_interface(fd: USize, from: USize) =>
    let a = _Hoof.state() + 3800
    if not parse(2, from, a) then return end
    _Os.setsockopt(fd, 0, ifdef freebsd then 9 else 32 end, a, 4)   // IP_MULTICAST_IF

  fun shutdown(fd: USize) =>
    let s = _SockIO.of_fd(fd)
    if s != 0 then _SockIO.shutdown(s, fd)
    else _Os.shutdown(fd, 1) end                             // SHUT_WR

  fun close_socket(fd: USize) =>
    let s = _SockIO.of_fd(fd)
    if s != 0 then _SockIO.close(s, fd) else close(fd) end

  fun sockname(fd: USize, ipaddr: USize): Bool =>
    // The address goes where NetAddress keeps it: after the descriptor.
    let lenp = _Hoof.state() + 3792
    _Hoof.store32(lenp, 28)
    if _Os.failed(_Os.getsockname(fd, ipaddr + 8, lenp)) then return false end
    _any_to_loopback(ipaddr + 8)
    true

  fun peername(fd: USize, ipaddr: USize): Bool =>
    let lenp = _Hoof.state() + 3792
    _Hoof.store32(lenp, 28)
    if _Os.failed(_Os.getpeername(fd, ipaddr + 8, lenp)) then return false end
    _any_to_loopback(ipaddr + 8)
    true

  // ---- ponyc after 0.78.2 ----

  fun owner(): USize =>
    """The running actor, whose events new ones are."""
    let c = _Sched.ctx()
    if c == 0 then 0 else _Hoof.load64(c + 8) end

  fun dontwait(): USize => ifdef freebsd then 0x80 else 0x40 end   // MSG_DONTWAIT

  fun result(r: USize, count: USize): U8 =>
    """
    A count (0: try again), or an error (all ones): the result code, and
    the count written.
    """
    if r == USize.max_value() then _Hoof.store64(count, 0); return 2 end
    _Hoof.store64(count, r)
    if r == 0 then 1 else 0 end

  fun sent(r: USize, count: USize): U8 =>
    """A system call's result as a result code (ENOBUFS retries too)."""
    if _Os.failed(r) then
      _Hoof.store64(count, 0)
      let e = USize(0) - r
      if (e == _Os.eagain()) or (e == (ifdef freebsd then 55 else 105 end)) then 1
      else 2 end
    else
      _Hoof.store64(count, r)
      0
    end

  fun udp_connect(fd: USize, host: USize, service: USize, family: U32): I32 =>
    let list = addrinfo(family, 2, host, service, false)
    var node = list
    var r: I32 = -1
    while (node != 0) and (r != 0) do
      let sa = addr(node)
      _any_to_loopback(sa)
      if not _Os.failed(_Os.connect(fd, sa, sockaddr_len(sa))) then r = 0 end
      node = next(node)
    end
    if list != 0 then @freeaddrinfo(list) end
    r

  fun connected(fd: USize): Bool =>
    let v = _Hoof.state() + 3880
    let len = _Hoof.state() + 3888
    _Hoof.store32(v, 1)
    _Hoof.store32(len, 4)
    let lvl: USize = ifdef freebsd then 0xFFFF else 1 end
    let so_error: USize = ifdef freebsd then 0x1007 else 4 end
    (not _Os.failed(_Os.getsockopt(fd, lvl, so_error, v, len))) and (_Hoof.load32(v) == 0)

  fun _int_opt(fd: USize, lvl: USize, opt: USize, value: I32) =>
    let v = _Hoof.state() + 3880
    _Hoof.store32(v, value.u32())
    _Os.setsockopt(fd, lvl, opt, v, 4)

  fun keepalive(fd: USize, secs: I32) =>
    // SO_KEEPALIVE, then TCP_KEEPCNT and TCP_KEEPIDLE at secs / 2 and
    // TCP_KEEPINTVL 1, as libponyrt.
    _int_opt(fd, ifdef freebsd then 0xFFFF else 1 end, ifdef freebsd then 8 else 9 end,
      if secs > 0 then 1 else 0 end)
    if secs <= 0 then return end
    ifdef freebsd then
      _int_opt(fd, 6, 1024, secs / 2)
      _int_opt(fd, 6, 256, secs / 2)
      _int_opt(fd, 6, 512, 1)
    else
      _int_opt(fd, 6, 6, secs / 2)
      _int_opt(fd, 6, 4, secs / 2)
      _int_opt(fd, 6, 5, 1)
    end

  fun nodelay(fd: USize, state: Bool) =>
    _int_opt(fd, 6, 1, if state then 1 else 0 end)                 // TCP_NODELAY

  fun multicast_byte(fd: USize, opt: USize, v: U8) =>
    let p = _Hoof.state() + 3880
    _Hoof.store8(p, v)
    _Os.setsockopt(fd, 0, opt, p, 1)

  fun ip_string(src: USize, len: I32): USize =>
    """An IPv4 (4 bytes) or IPv6 (16) address as text, or 0."""
    let af: U8 = match len | 4 => 2 | 16 => af6() else return 0 end
    let dst = _Rt.alloc(64)
    if @inet_ntop(af.i32(), src, dst, 64) == 0 then
      _Rt.free(dst)
      return 0
    end
    dst

  // ---- Names ----

  fun nameinfo(ipaddr: USize, rhost: USize, rserv: USize, reverse: Bool,
    service: Bool): Bool
  =>
    """The host and service, as names if asked (as libponyrt's)."""
    let sa = ipaddr + 8
    let len = sockaddr_len(sa)
    if len == 0 then return false end
    // NI_NUMERICHOST and NI_NUMERICSERV
    var flags: I32 = 0
    if not reverse then flags = flags or (ifdef freebsd then 2 else 1 end) end
    if not service then flags = flags or (ifdef freebsd then 8 else 2 end) end
    let host = _Rt.alloc(1025)
    let serv = _Rt.alloc(32)
    if @getnameinfo(sa, len.u32(), host, 1025, serv, 32, flags) != 0 then
      _Rt.free(host)
      _Rt.free(serv)
      return false
    end
    _Hoof.store64(rhost, host)
    _Hoof.store64(rserv, serv)
    true

  // ---- Options ----

  fun level(option: I32): I32 =>
    """ponyc's numbering of option levels (net/ossockopt.pony) to the OS's."""
    match option
    | 4138 => ifdef freebsd then 0xFFFF else 1 end   // SOL_SOCKET
    | 4109 => 6                                       // IPPROTO_TCP
    else -1
    end

  fun option(option': I32): I32 =>
    """ponyc's numbering of options to the OS's."""
    match option'
    | 827 => ifdef freebsd then 0x1007 else 4 end    // SO_ERROR
    | 835 => ifdef freebsd then 0x0008 else 9 end    // SO_KEEPALIVE
    | 884 => ifdef freebsd then 0x1002 else 8 end    // SO_RCVBUF
    | 903 => ifdef freebsd then 0x1001 else 7 end    // SO_SNDBUF
    | 889 => ifdef freebsd then 0x0004 else 2 end    // SO_REUSEADDR
    | 1019 => 1                                       // TCP_NODELAY
    else -1
    end

  fun getsockopt(fd: USize, lvl: USize, opt: USize, value: USize, len: USize)
    : I32
  =>
    if _Os.failed(_Os.getsockopt(fd, lvl, opt, value, len)) then -1 else 0 end

  fun setsockopt(fd: USize, lvl: USize, opt: USize, value: USize, len: USize)
    : I32
  =>
    if _Os.failed(_Os.setsockopt(fd, lvl, opt, value, len)) then -1 else 0 end
