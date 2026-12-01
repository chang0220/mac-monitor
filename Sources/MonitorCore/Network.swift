import Foundation
import Darwin
import SystemConfiguration

public struct InterfaceReading: Sendable {
    public var name: String          // 系统里的短名，例如 en0
    public var displayName: String   // 例如 Wi‑Fi
    public var ipv4: String
    public var rateIn: Double        // 字节 / 秒
    public var rateOut: Double
    public var totalIn: Double       // 本 App 启动以来累计字节
    public var totalOut: Double
}

public struct NetReading: Sendable {
    /// 物理网卡（en 开头：Wi‑Fi、有线）合计。VPN 之类的隧道接口会把同一份流量再算一遍，所以不计入合计。
    public var rateIn: Double
    public var rateOut: Double
    /// 本 App 启动以来的累计字节。
    public var totalIn: Double
    public var totalOut: Double
    /// 有 IPv4 地址的接口（不含本机回环）。
    public var interfaces: [InterfaceReading]
}

public final class NetworkReader {
    private var last: [String: (i: UInt64, o: UInt64)] = [:]
    private var names: [String: String] = [:]
    private var addrs: [String: String] = [:]
    private var slowTick = 0

    public init() {}

    /// 每个接口开机以来的收 / 发字节数（64 位计数，不会像旧接口那样 4 GB 就回绕）。
    /// 接口编号 → 短名。查名字的系统调用很慢（实测占后台采样的六成），所以查过的记下来。
    private var indexNames: [UInt16: String] = [:]

    func counters() -> [String: (i: UInt64, o: UInt64)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return [:] }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return [:] }
        var out: [String: (i: UInt64, o: UInt64)] = [:]
        var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
        buf.withUnsafeBytes { raw in
            var off = 0
            while off + MemoryLayout<if_msghdr>.size <= len {
                let h = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr.self)
                let msgLen = Int(h.ifm_msglen)
                guard msgLen > 0 else { break }
                if Int32(h.ifm_type) == RTM_IFINFO2, off + MemoryLayout<if_msghdr2>.size <= len {
                    let h2 = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr2.self)
                    var name = indexNames[h2.ifm_index]
                    if name == nil, if_indextoname(UInt32(h2.ifm_index), &nameBuf) != nil {
                        name = String(cString: nameBuf)
                        indexNames[h2.ifm_index] = name
                    }
                    if let name { out[name] = (h2.ifm_data.ifi_ibytes, h2.ifm_data.ifi_obytes) }
                }
                off += msgLen
            }
        }
        return out
    }

    /// 每个接口的 IPv4 地址。
    static func ipv4Addresses() -> [String: String] {
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0 else { return [:] }
        defer { freeifaddrs(ifa) }
        var out: [String: String] = [:]
        var p = ifa
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        while let a = p {
            defer { p = a.pointee.ifa_next }
            guard let addr = a.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                out[String(cString: a.pointee.ifa_name)] = String(cString: host)
            }
        }
        return out
    }

    /// 接口短名 → 系统显示的名字（en0 → Wi‑Fi）。
    static func displayNames() -> [String: String] {
        var out: [String: String] = [:]
        for itf in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? [] {
            if let bsd = SCNetworkInterfaceGetBSDName(itf) as String?,
               let name = SCNetworkInterfaceGetLocalizedDisplayName(itf) as String? {
                out[bsd] = name
            }
        }
        return out
    }

    /// 计数器前后两次的差。新版 macOS 把这个计数截成了 32 位（本机实测：netstat 显示 108.8 GB，这里读到的是它除以 4 GB 的余数），
    /// 所以变小了就按 32 位回绕处理；因此也给不出“开机以来”的累计，只能自己从启动起累加。
    static func delta(_ now: UInt64, _ old: UInt64) -> Double {
        if now >= old { return Double(now - old) }
        if old <= UInt64(UInt32.max) { return Double(now + (UInt64(UInt32.max) + 1) - old) }
        return 0
    }

    private var session: [String: (i: Double, o: Double)] = [:]

    public func read(dt: Double?) -> NetReading? {
        // 地址和名字很少变，每 5 次采样刷新一次。
        if slowTick % 5 == 0 {
            addrs = Self.ipv4Addresses()
            if names.isEmpty || slowTick % 30 == 0 {
                names = Self.displayNames()
                indexNames = [:]    // 接口增减后编号可能换人，隔一阵重查一次
            }
        }
        slowTick += 1

        let now = counters()
        guard !now.isEmpty else { return nil }
        defer { last = now }
        var r = NetReading(rateIn: 0, rateOut: 0, totalIn: 0, totalOut: 0, interfaces: [])
        for (name, v) in now {
            var ri = 0.0, ro = 0.0
            if let o = last[name] {
                let di = Self.delta(v.i, o.i), dout = Self.delta(v.o, o.o)
                var acc = session[name] ?? (0, 0)
                acc.i += di; acc.o += dout
                session[name] = acc
                if let dt, dt > 0 { ri = di / dt; ro = dout / dt }
            }
            let acc = session[name] ?? (0, 0)
            if name.hasPrefix("en") {
                r.rateIn += ri; r.rateOut += ro
                r.totalIn += acc.i; r.totalOut += acc.o
            }
            if let ip = addrs[name], !name.hasPrefix("lo") {
                let shown = names[name] ?? (name.hasPrefix("utun") ? "隧道（VPN 等）" : name)
                r.interfaces.append(InterfaceReading(name: name, displayName: shown, ipv4: ip,
                                                     rateIn: ri, rateOut: ro, totalIn: acc.i, totalOut: acc.o))
            }
        }
        r.interfaces.sort { $0.name < $1.name }
        return r
    }
}
