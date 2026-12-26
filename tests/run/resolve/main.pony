// Finding addresses: ponyc's DNS primitive over /etc/hosts, numeric
// addresses and /etc/services, and a TCP connection made by name.
use "net"

actor Main
  let _out: OutStream
  new create(env: Env) =>
    _out = env.out
    let auth = DNSAuth(env.root)
    show("localhost http", DNS.ip4(auth, "localhost", "http"))
    show("127.0.0.1 7", DNS.ip4(auth, "127.0.0.1", "7"))
    show("localhost 0 (any family)", DNS(auth, "localhost", "0"))
    for h in ["127.0.0.1"; "1.2.3"; "256.0.0.1"; "::1"; "fe80::1:2"
      "2001:db8::8:800:200c:417a"; "::ffff:10.0.0.1"; "1::2::3"; "localhost"
    ].values() do
      _out.print(h + ": ip4 " + DNS.is_ip4(h).string() + ", ip6 "
        + DNS.is_ip6(h).string())
    end
    Listen(TCPListenAuth(env.root), TCPConnectAuth(env.root), env.out)

  fun show(what: String, addrs: Array[NetAddress] val) =>
    // Distinct IPv4 names: libcs differ in how many socket types they
    // list, and hosts in whether localhost is ::1 too.
    let seen = Array[String]
    for a in addrs.values() do
      if not a.ip4() then continue end
      try
        (let h, let s) = a.name()?
        let n: String = h + " port " + s
        var dup = false
        for m in seen.values() do if m == n then dup = true end end
        if not dup then seen.push(n) end
      end
    end
    _out.print(what + ": " + (if seen.size() == 0 then "none" else
      ", ".join(seen.values()) end))

actor Listen is TCPListenerActor
  var _tcp_listener: TCPListener = TCPListener.none()
  let _out: OutStream
  let _server_auth: TCPServerAuth
  let _connect_auth: TCPConnectAuth

  new create(auth: TCPListenAuth, connect_auth: TCPConnectAuth, out: OutStream) =>
    _out = out
    _server_auth = TCPServerAuth(auth)
    _connect_auth = connect_auth
    // IPv4: hosts differ in whether localhost is ::1 first.
    _tcp_listener = TCPListener(auth, "localhost", "0", this where ip_version = IP4)

  fun ref _listener(): TCPListener => _tcp_listener

  fun ref _on_accept(fd: U32): Quiet => Quiet(_server_auth, fd)

  fun ref _on_listening() =>
    try
      (let h, let port) = _tcp_listener.local_address().name()?
      _out.print("listening on " + h)
      Hello(_connect_auth, port, _out, this)
    end

  fun ref _on_listen_failure() => _out.print("not listening")

actor Quiet is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  new create(auth: TCPServerAuth, fd: U32) =>
    _tcp = TCPConnection.server(auth, fd, this, this)
  fun ref _connection(): TCPConnection => _tcp
  fun ref _on_start_failure(reason: StartFailureReason) => None

actor Hello is (TCPConnectionActor & ClientLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _out: OutStream
  let _listener: Listen

  new create(auth: TCPConnectAuth, port: String, out: OutStream, listener: Listen) =>
    _out = out
    _listener = listener
    _tcp = TCPConnection.client(auth, "localhost", port, "", this, this)

  fun ref _connection(): TCPConnection => _tcp

  fun ref _on_connected() =>
    _out.print("connected to localhost by name")
    _tcp.close()
    _listener.dispose()

  fun ref _on_connection_failure(reason: ConnectionFailureReason) =>
    _out.print("connect failed")
    _listener.dispose()
