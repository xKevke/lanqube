import Foundation
import Darwin
import CNetHelpers

// MARK: - Low level helpers

private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

private func withSockaddr<T>(_ addr: inout sockaddr_in, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
}

private func waitReadable(_ fd: Int32, timeout: TimeInterval) -> Bool {
    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    let ms = Int32(max(0, timeout * 1000))
    return poll(&pfd, 1, ms) > 0 && pfd.revents & Int16(POLLIN) != 0
}

// MARK: - ICMP

/// One shared ICMP socket with a receiver thread; avoids replies being
/// consumed by the wrong socket when many hosts are pinged in parallel.
final class Pinger {
    static let shared = Pinger()

    private let fd: Int32
    private let ident = UInt16.random(in: 1...0xFFFE)
    private let lock = NSLock()
    private var seqCounter: UInt16 = 0

    private init() {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        var size: Int32 = 1 << 20
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        let t = Thread { [unowned self] in self.receiveLoop() }
        t.qualityOfService = .userInitiated
        t.name = "Lanqube.ICMP"
        t.start()
    }

    private static func checksum(_ data: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < data.count { sum += UInt32(data[i]) << 8 | UInt32(data[i + 1]); i += 2 }
        if i < data.count { sum += UInt32(data[i]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }

    private func key(_ ip: UInt32, _ seq: UInt16) -> UInt64 { UInt64(ip) << 16 | UInt64(seq) }
    private var table: [UInt64: DispatchSemaphore] = [:]

    private func receiveLoop() {
        var buf = [UInt8](repeating: 0, count: 2048)
        while fd >= 0 {
            var from = sockaddr_in()
            var flen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = buf.withUnsafeMutableBytes { b in
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, b.baseAddress, b.count, 0, $0, &flen) }
                }
            }
            if n <= 0 { if errno == EINTR { continue }; usleep(10_000); continue }
            var off = 0
            if buf[0] >> 4 == 4 { off = Int(buf[0] & 0x0F) * 4 }
            guard n >= off + 8, buf[off] == 0 else { continue }
            let seq = UInt16(buf[off + 6]) << 8 | UInt16(buf[off + 7])
            let ip = UInt32(bigEndian: from.sin_addr.s_addr)
            lock.lock()
            let sem = table.removeValue(forKey: key(ip, seq))
            lock.unlock()
            sem?.signal()
        }
    }

    /// Returns round-trip time in ms, or nil.
    func ping(_ ip: UInt32, timeout: TimeInterval, attempts: Int) -> Double? {
        guard fd >= 0 else { return nil }
        var addr = IPv4.sockaddr(ip)
        for _ in 0..<max(1, attempts) {
            lock.lock()
            seqCounter &+= 1
            let seq = seqCounter
            let sem = DispatchSemaphore(value: 0)
            table[key(ip, seq)] = sem
            lock.unlock()

            var pkt: [UInt8] = [8, 0, 0, 0, UInt8(ident >> 8), UInt8(ident & 0xFF), UInt8(seq >> 8), UInt8(seq & 0xFF)]
            pkt += Array("Lanqube-ping-v1!".utf8)
            let ck = Self.checksum(pkt)
            pkt[2] = UInt8(ck >> 8); pkt[3] = UInt8(ck & 0xFF)

            let start = now()
            let sent = pkt.withUnsafeBytes { buf in withSockaddr(&addr) { sendto(fd, buf.baseAddress, buf.count, 0, $0, $1) } }
            if sent > 0, sem.wait(timeout: .now() + timeout) == .success {
                return (now() - start) * 1000
            }
            lock.lock(); table.removeValue(forKey: key(ip, seq)); lock.unlock()
        }
        return nil
    }

    static func ping(_ ip: UInt32, timeout: TimeInterval, attempts: Int) -> Double? {
        shared.ping(ip, timeout: timeout, attempts: attempts)
    }
}

// MARK: - TCP

enum PortState { case open, closed, filtered }

enum TCP {
    private static func makeSocket() -> Int32 {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return -1 }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let fl = fcntl(s, F_GETFL, 0)
        _ = fcntl(s, F_SETFL, fl | O_NONBLOCK)
        return s
    }

    /// Scans many ports in parallel with non-blocking connects and a single poll loop.
    static func scan(_ ip: UInt32, ports: [UInt16], timeout: TimeInterval, cancelled: () -> Bool = { false }) -> [UInt16: PortState] {
        var result: [UInt16: PortState] = [:]
        let chunkSize = 96
        var idx = 0
        while idx < ports.count {
            if cancelled() { break }
            let chunk = Array(ports[idx..<min(idx + chunkSize, ports.count)])
            idx += chunkSize

            var pending: [(fd: Int32, port: UInt16)] = []
            for p in chunk {
                let s = makeSocket()
                if s < 0 { result[p] = .filtered; continue }
                var addr = IPv4.sockaddr(ip, port: p)
                let r = withSockaddr(&addr) { Darwin.connect(s, $0, $1) }
                if r == 0 { result[p] = .open; close(s) }
                else if errno == EINPROGRESS { pending.append((s, p)) }
                else { result[p] = errno == ECONNREFUSED ? .closed : .filtered; close(s) }
            }

            let deadline = now() + timeout
            while !pending.isEmpty {
                let remaining = deadline - now()
                if remaining <= 0 { break }
                var pfds = pending.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
                let n = poll(&pfds, nfds_t(pfds.count), Int32(remaining * 1000))
                if n <= 0 { break }
                var still: [(fd: Int32, port: UInt16)] = []
                for (i, item) in pending.enumerated() {
                    if pfds[i].revents == 0 { still.append(item); continue }
                    var err: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(item.fd, SOL_SOCKET, SO_ERROR, &err, &len)
                    result[item.port] = err == 0 ? .open : (err == ECONNREFUSED ? .closed : .filtered)
                    close(item.fd)
                }
                pending = still
            }
            for item in pending { result[item.port] = .filtered; close(item.fd) }
        }
        return result
    }

    /// Blocking connect with timeout, returns a connected (blocking) fd.
    static func connect(_ ip: UInt32, port: UInt16, timeout: TimeInterval) -> Int32? {
        let s = makeSocket()
        guard s >= 0 else { return nil }
        var addr = IPv4.sockaddr(ip, port: port)
        let r = withSockaddr(&addr) { Darwin.connect(s, $0, $1) }
        if r != 0 {
            guard errno == EINPROGRESS else { close(s); return nil }
            var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
            guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else { close(s); return nil }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &len)
            guard err == 0 else { close(s); return nil }
        }
        return s
    }

    static func readAvailable(_ fd: Int32, timeout: TimeInterval, max: Int = 16_384, untilClose: Bool = false) -> [UInt8] {
        var out: [UInt8] = []
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = now() + timeout
        while out.count < max {
            let rem = deadline - now()
            if rem <= 0 || !waitReadable(fd, timeout: rem) { break }
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            out += buf[0..<n]
            if !untilClose { break }
        }
        return out
    }

    static func send(_ fd: Int32, _ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
    }

    /// Reads the greeting of line based protocols (SSH, FTP, SMTP, ...)
    static func banner(_ ip: UInt32, port: UInt16, timeout: TimeInterval) -> String? {
        guard let fd = connect(ip, port: port, timeout: timeout) else { return nil }
        defer { close(fd) }
        let data = readAvailable(fd, timeout: timeout * 1.5, max: 512)
        guard !data.isEmpty else { return nil }
        if port == 5900 || port == 5901, let s = String(bytes: data, encoding: .ascii), s.hasPrefix("RFB") {
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if port == 3306 { // MySQL handshake: version string at offset 5
            let tail = data.dropFirst(5).prefix { $0 != 0 }
            return String(bytes: tail, encoding: .ascii).map { "MySQL \($0)" }
        }
        let text = String(decoding: data, as: UTF8.self)
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let cleaned = line.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0.isPunctuation || $0.isSymbol || $0 == " ") }
        return cleaned.isEmpty ? nil : String(cleaned.prefix(160))
    }
}

// MARK: - HTTP

enum HTTPProbe {
    struct Info { var status: Int?; var server: String?; var title: String? }

    static func parse(_ raw: String) -> Info {
        var info = Info()
        let headerEnd = raw.range(of: "\r\n\r\n")?.lowerBound ?? raw.endIndex
        let head = raw[..<headerEnd]
        let lines = head.components(separatedBy: "\r\n")
        if let first = lines.first {
            let p = first.split(separator: " ")
            if p.count >= 2 { info.status = Int(p[1]) }
        }
        for l in lines.dropFirst() {
            if l.lowercased().hasPrefix("server:") {
                info.server = l.dropFirst(7).trimmingCharacters(in: .whitespaces)
            }
        }
        info.title = extractTitle(String(raw[headerEnd...]))
        return info
    }

    static func extractTitle(_ html: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "<title[^>]*>(.*?)</title>", options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let r = Range(m.range(at: 1), in: html) else { return nil }
        var t = String(html[r])
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " ",
                        "&auml;": "ä", "&ouml;": "ö", "&uuml;": "ü", "&Auml;": "Ä", "&Ouml;": "Ö", "&Uuml;": "Ü", "&szlig;": "ß"]
        for (k, v) in entities { t = t.replacingOccurrences(of: k, with: v) }
        t = t.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return t.isEmpty ? nil : String(t.prefix(120))
    }

    static func http(_ ip: UInt32, port: UInt16, timeout: TimeInterval) -> Info? {
        guard let fd = TCP.connect(ip, port: port, timeout: timeout) else { return nil }
        defer { close(fd) }
        TCP.send(fd, "GET / HTTP/1.0\r\nHost: \(IPv4.string(ip))\r\nUser-Agent: Lanqube/1.0\r\nAccept: text/html\r\nConnection: close\r\n\r\n")
        let data = TCP.readAvailable(fd, timeout: timeout * 2.5, max: 32_768, untilClose: true)
        guard !data.isEmpty else { return nil }
        let raw = String(decoding: data, as: UTF8.self)
        guard raw.hasPrefix("HTTP/") else { return nil }
        return parse(raw)
    }

    /// Devices in a LAN almost always use self-signed certificates, so the certificate is
    /// accepted – but only to read the page title: no credentials, no cookies, no redirects.
    private final class TrustAll: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil) // never follow a device's redirect to another host
        }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 4
        c.timeoutIntervalForResource = 6
        c.httpMaximumConnectionsPerHost = 2
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c, delegate: TrustAll(), delegateQueue: nil)
    }()

    static func https(_ ip: UInt32, port: UInt16, timeout: TimeInterval) -> Info? {
        guard let url = URL(string: "https://\(IPv4.string(ip)):\(port)/") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: max(2, timeout * 3))
        req.setValue("Lanqube/1.0", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var info: Info?
        let task = session.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse {
                var i = Info(status: http.statusCode, server: http.value(forHTTPHeaderField: "Server"))
                if let data { i.title = extractTitle(String(decoding: data.prefix(65_536), as: UTF8.self)) }
                info = i
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + max(3, timeout * 4)) == .timedOut {
            task.cancel()
            sem.wait() // the completion handler always fires; wait so `info` is not written concurrently
        }
        return info
    }
}

// MARK: - Names

enum NameResolver {
    static func reverseDNS(_ ip: UInt32) -> String? {
        var addr = IPv4.sockaddr(ip)
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard r == 0 else { return nil }
        let name = String(cString: host)
        return name == IPv4.string(ip) ? nil : name.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    /// Sends a UDP datagram to `dest` (unicast or multicast) and waits for a reply whose
    /// source is `ip`. Retries `attempts` times. `localIf` selects the multicast interface.
    private static func udpExchange(_ ip: UInt32, dest: UInt32? = nil, port: UInt16, payload: [UInt8],
                                    timeout: TimeInterval, attempts: Int = 1, localIf: UInt32? = nil) -> [UInt8]? {
        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard s >= 0 else { return nil }
        defer { close(s) }
        if let localIf {
            var ifaddr = in_addr(s_addr: localIf.bigEndian)
            setsockopt(s, IPPROTO_IP, IP_MULTICAST_IF, &ifaddr, socklen_t(MemoryLayout<in_addr>.size))
            var ttl: UInt8 = 1
            setsockopt(s, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        }
        var addr = IPv4.sockaddr(dest ?? ip, port: port)
        var buf = [UInt8](repeating: 0, count: 2048)
        let perTry = timeout / Double(max(1, attempts))
        for _ in 0..<max(1, attempts) {
            let sent = payload.withUnsafeBytes { b in withSockaddr(&addr) { sendto(s, b.baseAddress, b.count, 0, $0, $1) } }
            guard sent > 0 else { return nil }
            let deadline = now() + perTry
            while now() < deadline {
                guard waitReadable(s, timeout: deadline - now()) else { break }
                var from = sockaddr_in()
                var flen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = buf.withUnsafeMutableBytes { b in
                    withUnsafeMutablePointer(to: &from) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, b.baseAddress, b.count, 0, $0, &flen) }
                    }
                }
                if n > 0 && UInt32(bigEndian: from.sin_addr.s_addr) == ip { return Array(buf[0..<n]) }
            }
        }
        return nil
    }

    /// DNS-format PTR question for x.x.x.x.in-addr.arpa
    private static func ptrQuery(_ ip: UInt32, qclass: UInt16 = 1, recursion: Bool = false) -> [UInt8] {
        let tid = UInt16.random(in: 1...0xFFFF)
        var q: [UInt8] = [UInt8(tid >> 8), UInt8(tid & 0xFF), recursion ? 0x01 : 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        let labels = [String(ip & 255), String(ip >> 8 & 255), String(ip >> 16 & 255), String(ip >> 24 & 255), "in-addr", "arpa"]
        for l in labels { q.append(UInt8(l.utf8.count)); q += Array(l.utf8) }
        q += [0, 0x00, 0x0C, UInt8(qclass >> 8), UInt8(qclass & 0xFF)]
        return q
    }

    private static func parsePTR(_ r: [UInt8]) -> String? {
        guard r.count > 12 else { return nil }
        let qd = Int(r[4]) << 8 | Int(r[5])
        let an = Int(r[6]) << 8 | Int(r[7])
        guard an > 0 else { return nil }
        var off = 12
        for _ in 0..<qd { off = skipName(r, off) + 4 }
        for _ in 0..<an {
            off = skipName(r, off)
            guard off + 10 <= r.count else { return nil }
            let type = Int(r[off]) << 8 | Int(r[off + 1])
            let rdlen = Int(r[off + 8]) << 8 | Int(r[off + 9])
            off += 10
            if type == 12, let name = readName(r, off) {
                let n = name.hasSuffix(".") ? String(name.dropLast()) : name
                return n.isEmpty ? nil : n
            }
            off += rdlen
        }
        return nil
    }

    /// LLMNR reverse lookup (UDP 5355). Windows answers this even with NetBIOS over TCP/IP disabled.
    static func llmnr(_ ip: UInt32, localIf: UInt32?, timeout: TimeInterval) -> String? {
        let q = ptrQuery(ip)
        if let r = udpExchange(ip, dest: 0xE000_00FC, port: 5355, payload: q, timeout: timeout, attempts: 2, localIf: localIf),
           let n = parsePTR(r) { return n }
        return nil
    }

    /// Asks a specific DNS server (e.g. the domain controller) for the PTR record.
    static func dnsPTR(_ ip: UInt32, server: UInt32, timeout: TimeInterval) -> String? {
        let q = ptrQuery(ip, recursion: true)
        guard let r = udpExchange(server, port: 53, payload: q, timeout: timeout, attempts: 2) else { return nil }
        guard r.count > 3, r[3] & 0x0F == 0 else { return nil }
        return parsePTR(r)
    }

    struct NetBIOSInfo { var name: String?; var workgroup: String?; var mac: String? }

    /// NetBIOS node status request (UDP 137) – returns Windows/Samba computer name.
    static func netbios(_ ip: UInt32, timeout: TimeInterval) -> NetBIOSInfo? {
        let tid = UInt16.random(in: 1...0xFFFF)
        var q: [UInt8] = [UInt8(tid >> 8), UInt8(tid & 0xFF), 0x00, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0, 0x20]
        // "*" padded with NULs, first-level encoded
        let raw: [UInt8] = [0x2A] + [UInt8](repeating: 0, count: 15)
        for b in raw { q.append(0x41 + (b >> 4)); q.append(0x41 + (b & 0x0F)) }
        q += [0x00, 0x00, 0x21, 0x00, 0x01]

        guard let r = udpExchange(ip, port: 137, payload: q, timeout: timeout, attempts: 2), r.count > 57 else { return nil }
        let count = Int(r[56])
        var info = NetBIOSInfo()
        var off = 57
        for _ in 0..<count {
            guard off + 18 <= r.count else { break }
            let nameBytes = r[off..<off + 15]
            let suffix = r[off + 15]
            let flags = UInt16(r[off + 16]) << 8 | UInt16(r[off + 17])
            let name = String(decoding: nameBytes, as: UTF8.self).trimmingCharacters(in: .whitespaces.union(.controlCharacters))
            let isGroup = flags & 0x8000 != 0
            if suffix == 0x00 && !isGroup && info.name == nil { info.name = name }
            if suffix == 0x00 && isGroup && info.workgroup == nil { info.workgroup = name }
            off += 18
        }
        if off + 6 <= r.count {
            let mac = Array(r[off..<off + 6])
            if mac.contains(where: { $0 != 0 }) { info.mac = MAC.format(mac) }
        }
        return info.name == nil && info.workgroup == nil ? nil : info
    }

    /// mDNS PTR query: first unicast to the host, then multicast with the QU bit.
    static func mdns(_ ip: UInt32, localIf: UInt32?, timeout: TimeInterval) -> String? {
        let q = ptrQuery(ip, qclass: 0x8001)
        if let r = udpExchange(ip, port: 5353, payload: q, timeout: timeout / 2), let n = parsePTR(r) { return n }
        if let r = udpExchange(ip, dest: 0xE000_00FB, port: 5353, payload: q, timeout: timeout / 2, localIf: localIf),
           let n = parsePTR(r) { return n }
        return nil
    }

    private static func skipName(_ b: [UInt8], _ start: Int) -> Int {
        var o = start
        while o < b.count {
            let len = Int(b[o])
            if len == 0 { return o + 1 }
            if len & 0xC0 == 0xC0 { return o + 2 }
            o += len + 1
        }
        return o
    }

    private static func readName(_ b: [UInt8], _ start: Int) -> String? {
        var parts: [String] = []
        var o = start
        var jumps = 0
        while o < b.count {
            let len = Int(b[o])
            if len == 0 { break }
            if len & 0xC0 == 0xC0 {
                guard o + 1 < b.count, jumps < 16 else { return nil }
                o = (len & 0x3F) << 8 | Int(b[o + 1])
                jumps += 1
                continue
            }
            guard o + 1 + len <= b.count else { return nil }
            parts.append(String(decoding: b[(o + 1)...(o + len)], as: UTF8.self))
            o += len + 1
        }
        return parts.isEmpty ? nil : parts.joined(separator: ".")
    }
}

// MARK: - System helpers

enum Shell {
    /// Runs a tool with a hard timeout, returning stdout.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()
        return String(data: data, encoding: .utf8)
    }
}

enum SMB {
    /// Lists disk shares via the built-in smbutil using guest access (no prompts).
    static func shares(_ ip: UInt32) -> [String] {
        guard let out = Shell.run("/usr/bin/smbutil", ["view", "-N", "-G", "//guest@\(IPv4.string(ip))"], timeout: 6) else { return [] }
        var list: [String] = []
        var inTable = false
        for line in out.split(separator: "\n") {
            if line.hasPrefix("---") { inTable = true; continue }
            guard inTable else { continue }
            let cols = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let typeIdx = cols.firstIndex(where: { $0 == "Disk" }) else { continue }
            let name = cols[..<typeIdx].joined(separator: " ")
            if !name.hasSuffix("$") { list.append(name) }
        }
        return list
    }
}

struct ARPEntry { var mac: String; var expire: Int32 }

enum ARPTable {
    static func snapshot() -> [UInt32: ARPEntry] {
        var buf = [cn_arp_entry](repeating: cn_arp_entry(), count: 8192)
        let n = cn_arp_table(&buf, Int32(buf.count))
        guard n > 0 else { return [:] }
        var map: [UInt32: ARPEntry] = [:]
        for e in buf[0..<Int(n)] {
            let mac = withUnsafeBytes(of: e.mac) { MAC.format(Array($0)) }
            if mac == "FF:FF:FF:FF:FF:FF" || mac == "00:00:00:00:00:00" || mac.hasPrefix("01:00:5E") { continue }
            map[UInt32(bigEndian: e.ip)] = ARPEntry(mac: mac, expire: e.expire)
        }
        return map
    }

    static var nowSeconds: Int64 { cn_now_seconds() }
}

enum Gateway {
    static func defaultGateway() -> UInt32? { CurrentNetwork.global().router }
}

enum WakeOnLAN {
    @discardableResult
    static func send(mac: String, broadcast: String = "255.255.255.255") -> Bool {
        guard let m = MAC.bytes(mac) else { return false }
        var pkt = [UInt8](repeating: 0xFF, count: 6)
        for _ in 0..<16 { pkt += m }
        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard s >= 0 else { return false }
        defer { close(s) }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        var ok = false
        for port: UInt16 in [9, 7] {
            var addr = IPv4.sockaddr(IPv4.parse(broadcast) ?? 0xFFFF_FFFF, port: port)
            let r = pkt.withUnsafeBytes { b in withSockaddr(&addr) { sendto(s, b.baseAddress, b.count, 0, $0, $1) } }
            ok = ok || r > 0
        }
        return ok
    }
}
