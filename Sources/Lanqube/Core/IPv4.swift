import Foundation
import Darwin
import SystemConfiguration

enum IPv4 {
    /// Parses dotted quad into host-order UInt32.
    static func parse(_ s: String) -> UInt32? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var v: UInt32 = 0
        for p in parts {
            guard let o = UInt32(p), o <= 255 else { return nil }
            v = v << 8 | o
        }
        return v
    }

    static func string(_ v: UInt32) -> String {
        "\(v >> 24 & 255).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)"
    }

    /// RFC 1918 / link-local / CGNAT / loopback – i.e. not routed on the public internet.
    static func isPrivate(_ v: UInt32) -> Bool {
        v >> 24 == 10 || v >> 20 == 0xAC1 || v >> 16 == 0xC0A8 || v >> 16 == 0xA9FE
            || v >> 22 == 0x191 /* 100.64/10 */ || v >> 24 == 127
    }

    static func sockaddr(_ v: UInt32, port: UInt16 = 0) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = v.bigEndian
        return a
    }
}

enum IPRangeError: LocalizedError {
    case invalid(String), tooLarge(Int), empty

    var errorDescription: String? {
        switch self {
        case .invalid(let t): return "Ungültiger Bereich: „\(t)“"
        case .tooLarge(let n): return "Bereich zu groß (\(n) Adressen, max. 65.536)"
        case .empty: return "Bitte einen IP-Bereich eingeben"
        }
    }
}

enum IPRangeParser {
    static let maxAddresses = 65_536

    /// Accepts e.g. "192.168.121.0 - 192.168.121.255", "192.168.1.1-100",
    /// "10.0.0.0/24", "192.168.0.5" and comma separated combinations.
    static func parse(_ text: String) throws -> [UInt32] {
        var result: [UInt32] = []
        var seen = Set<UInt32>()
        let tokens = text.split(whereSeparator: { ",;\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { throw IPRangeError.empty }

        for tok in tokens {
            let (lo, hi) = try bounds(tok)
            let count = Int(hi) - Int(lo) + 1
            if result.count + count > maxAddresses { throw IPRangeError.tooLarge(result.count + count) }
            var v = lo
            while true {
                if seen.insert(v).inserted { result.append(v) }
                if v == hi { break }
                v += 1
            }
        }
        return result
    }

    static func bounds(_ tok: String) throws -> (UInt32, UInt32) {
        if tok.contains("/") {
            let p = tok.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
            guard p.count == 2, let base = IPv4.parse(p[0]), let bits = Int(p[1]), (0...32).contains(bits) else {
                throw IPRangeError.invalid(tok)
            }
            let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << (32 - bits)
            let net = base & mask
            let bc = net | ~mask
            if bits <= 30 { return (net + 1, bc - 1) }
            return (net, bc)
        }
        if tok.contains("-") {
            let p = tok.split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard p.count == 2, let lo = IPv4.parse(p[0]) else { throw IPRangeError.invalid(tok) }
            var hi: UInt32
            if let full = IPv4.parse(p[1]) {
                hi = full
            } else {
                // Partial end like "100" or "121.255": fill leading octets from start
                let tail = p[1].split(separator: ".")
                guard (1...3).contains(tail.count) else { throw IPRangeError.invalid(tok) }
                var octs = [lo >> 24 & 255, lo >> 16 & 255, lo >> 8 & 255, lo & 255]
                for (i, t) in tail.enumerated() {
                    guard let o = UInt32(t), o <= 255 else { throw IPRangeError.invalid(tok) }
                    octs[4 - tail.count + i] = o
                }
                hi = octs.reduce(0) { $0 << 8 | $1 }
            }
            guard hi >= lo else { throw IPRangeError.invalid(tok) }
            return (lo, hi)
        }
        guard let v = IPv4.parse(tok) else { throw IPRangeError.invalid(tok) }
        return (v, v)
    }
}

struct LocalInterface: Hashable, Identifiable {
    var name: String
    var address: UInt32
    var netmask: UInt32
    var mac: String?

    var id: String { name + IPv4.string(address) }
    var prefixLength: Int { netmask.nonzeroBitCount }
    var network: UInt32 { address & netmask }
    var broadcast: UInt32 { network | ~netmask }

    var displayName: String {
        switch name {
        case let n where n.hasPrefix("en"): return "\(n) · Ethernet/WLAN"
        case let n where n.hasPrefix("bridge"): return "\(n) · Bridge"
        case let n where n.hasPrefix("utun"): return "\(n) · VPN"
        default: return name
        }
    }

    /// Suggested scan range like "192.168.121.1 - 192.168.121.254"
    var suggestedRange: String {
        if prefixLength >= 31 { return IPv4.string(address) }
        var lo = network + 1, hi = broadcast - 1
        // Cap very large networks to the /24 around our own address
        if hi - lo > 1022 {
            lo = (address & 0xFFFF_FF00) + 1
            hi = (address & 0xFFFF_FF00) + 254
        }
        return "\(IPv4.string(lo)) - \(IPv4.string(hi))"
    }

    static func all() -> [LocalInterface] {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }

        var macs: [String: String] = [:]
        var list: [LocalInterface] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr else { continue }
            let name = String(cString: ifa.ifa_name)
            let flags = Int32(ifa.ifa_flags)
            if sa.pointee.sa_family == UInt8(AF_LINK) {
                sa.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { sdl in
                    if sdl.pointee.sdl_alen == 6 {
                        let base = UnsafeRawPointer(sdl).advanced(by: 8 + Int(sdl.pointee.sdl_nlen))
                        let bytes = (0..<6).map { base.load(fromByteOffset: $0, as: UInt8.self) }
                        macs[name] = MAC.format(bytes)
                    }
                }
                continue
            }
            guard sa.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let nm = ifa.ifa_netmask else { continue }
            let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            list.append(LocalInterface(name: name, address: addr, netmask: mask))
        }
        for i in list.indices { list[i].mac = macs[list[i].name] }
        // Physical interfaces first
        return list.sorted { a, b in
            func rank(_ n: String) -> Int { n.hasPrefix("en") ? 0 : n.hasPrefix("bridge") ? 2 : n.hasPrefix("utun") ? 3 : 1 }
            return (rank(a.name), a.name) < (rank(b.name), b.name)
        }
    }
}

/// The network this Mac is currently using (default route), read from the system configuration.
enum CurrentNetwork {
    static func global() -> (interface: String?, router: UInt32?) {
        guard let store = SCDynamicStoreCreate(nil, "Lanqube" as CFString, nil, nil),
              let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return (nil, nil) }
        return (dict["PrimaryInterface"] as? String, (dict["Router"] as? String).flatMap(IPv4.parse))
    }

    /// Picks the interface to scan: the default-route interface if it is a real LAN,
    /// otherwise (VPN active, no default route) the first Ethernet/Wi-Fi interface.
    static func primary(in list: [LocalInterface]) -> LocalInterface? {
        let (name, router) = global()
        if let name, !name.hasPrefix("utun"), !name.hasPrefix("ppp"), !name.hasPrefix("ipsec") {
            let candidates = list.filter { $0.name == name }
            if let router, let hit = candidates.first(where: { router & $0.netmask == $0.network }) { return hit }
            if let first = candidates.first { return first }
        }
        return list.first { $0.name.hasPrefix("en") } ?? list.first
    }
}

enum MAC {
    static func isValid(_ mac: String) -> Bool {
        mac.count == 17 && bytes(mac) != nil
    }


    static func format(_ b: [UInt8]) -> String {
        b.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// Locally administered bit => randomised / private address
    static func isRandomized(_ mac: String) -> Bool {
        guard let first = UInt8(mac.prefix(2), radix: 16) else { return false }
        return first & 0x02 != 0
    }

    static func bytes(_ mac: String) -> [UInt8]? {
        let parts = mac.split(whereSeparator: { $0 == ":" || $0 == "-" })
        guard parts.count == 6 else { return nil }
        let b = parts.compactMap { UInt8($0, radix: 16) }
        return b.count == 6 ? b : nil
    }
}
