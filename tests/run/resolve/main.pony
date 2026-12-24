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
    TCPListener(TCPListenAuth(env.root), Listen(env.out,
      TCPConnectAuth(env.root)), "localhost", "0")

  fun show(what: String, addrs: Array[NetAddress] val) =>
    // Distinct names (libcs differ in how many socket types they list).
    let seen = Array[String]
    for a in addrs.values() do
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

class Listen is TCPListenNotify
  let _out: OutStream
  let _auth: TCPConnectAuth
  new iso create(out: OutStream, auth: TCPConnectAuth) =>
    _out = out
    _auth = auth

  fun ref listening(listen: TCPListener ref) =>
    try
      (let h, let port) = listen.local_address().name()?
      _out.print("listening on " + h)
      TCPConnection(_auth, Hello(_out, listen), "localhost", port)
    end

  fun ref not_listening(listen: TCPListener ref) => _out.print("not listening")

  fun ref connected(listen: TCPListener ref): TCPConnectionNotify iso^ =>
    Quiet

class Quiet is TCPConnectionNotify
  fun ref received(conn: TCPConnection ref, data: Array[U8] iso,
    times: USize): Bool => true
  fun ref connect_failed(conn: TCPConnection ref) => None

class Hello is TCPConnectionNotify
  let _out: OutStream
  let _listener: TCPListener
  new iso create(out: OutStream, listener: TCPListener) =>
    _out = out
    _listener = listener

  fun ref connected(conn: TCPConnection ref) =>
    _out.print("connected to localhost by name")
    conn.close()
    _listener.dispose()

  fun ref connect_failed(conn: TCPConnection ref) =>
    _out.print("connect failed")
    _listener.dispose()
