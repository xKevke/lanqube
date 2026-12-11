import Foundation
import CNetHelpers

/// Thread-safe, UI independent scan engine. Callbacks arrive on a background queue.
final class ScanEngine {
    enum Event {
        case progress(done: Int, total: Int)
        case device(Device)          // alive device, may be sent several times as details arrive
        case finished(ScanRecord)
    }

    private let options: ScanOptions
    private let addresses: [UInt32]
    private let rangeText: String
    private let onEvent: (Event) -> Void

    private let lock = NSLock()
    private var _cancelled = false
    private var _paused = false
    private let pauseCond = NSCondition()
    private var devices: [UInt32: Device] = [:]
    private var done = 0

    private let interfaces = LocalInterface.all()
    private var gateway: UInt32?
    private var arpBefore: [UInt32: ARPEntry] = [:]
    private let queue: OperationQueue

    init(range: String, addresses: [UInt32], options: ScanOptions, onEvent: @escaping (Event) -> Void) {
        self.rangeText = range
        self.addresses = addresses
        self.options = options
        self.onEvent = onEvent
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(1, options.concurrency)
        queue.qualityOfService = .userInitiated
        _ = cn_raise_fd_limit(16_384)
    }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }

    func cancel() {
        lock.lock(); _cancelled = true; lock.unlock()
        setPaused(false)
        queue.cancelAllOperations()
    }

    func setPaused(_ p: Bool) {
        pauseCond.lock(); _paused = p; pauseCond.broadcast(); pauseCond.unlock()
    }

    private func waitIfPaused() {
        pauseCond.lock()
        while _paused { pauseCond.wait() }
        pauseCond.unlock()
    }

    func start() {
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            gateway = Gateway.defaultGateway()
            if options.useARP { arpBefore = ARPTable.snapshot() }

            for ip in addresses {
                queue.addOperation { [weak self] in self?.probe(ip) }
            }
            queue.waitUntilAllOperationsAreFinished()

            // Final ARP sweep catches hosts that block ping and all probed ports
            if options.useARP && !isCancelled { lateARPPass() }
            if !isCancelled { lateNamePass() }

            lock.lock()
            let list = devices.values.sorted { $0.ipValue < $1.ipValue }
            let scanned = done
            lock.unlock()

            var rec = ScanRecord(range: rangeText, startedAt: started, finishedAt: Date(), devices: list)
            rec.stats = ScanStats(scanned: scanned, alive: list.count, dead: scanned - list.count,
                                  openPorts: list.reduce(0) { $0 + $1.ports.count })
            onEvent(.finished(rec))
        }
    }

    private func isFreshARP(_ ip: UInt32, _ entry: ARPEntry) -> Bool {
        let nowS = ARPTable.nowSeconds
        guard entry.expire == 0 || Int64(entry.expire) > nowS else { return false }
        if let before = arpBefore[ip] { return before.expire != entry.expire || entry.expire == 0 }
        return true
    }

    private func localInterface(for ip: UInt32) -> LocalInterface? {
        interfaces.first { ip & $0.netmask == $0.network }
    }

    private func report(_ d: Device) {
        lock.lock(); devices[d.ipValue] = d; lock.unlock()
        onEvent(.device(d))
    }

    private func finishOne() {
        lock.lock(); done += 1; let d = done; lock.unlock()
        onEvent(.progress(done: d, total: addresses.count))
    }

    // MARK: Per-host pipeline

    private func probe(_ ip: UInt32) {
        defer { finishOne() }
        waitIfPaused()
        if isCancelled { return }

        var d = Device(ip: IPv4.string(ip), ipValue: ip)
        let iface = localInterface(for: ip)

        // Network/broadcast addresses of attached networks are never hosts
        if let iface, iface.prefixLength <= 30, ip == iface.network || ip == iface.broadcast { return }

        if let own = interfaces.first(where: { $0.address == ip }) {
            d.alive = true
            d.isSelf = true
            d.detectedBy = ["local"]
            d.mac = own.mac
            d.mdnsName = ComputerName.value
            d.latencyMs = 0
        }

        // 1) Discovery: ICMP, then a handful of TCP ports (RST counts as alive)
        if !d.alive, let rtt = Pinger.ping(ip, timeout: options.pingTimeout, attempts: options.pingAttempts) {
            d.alive = true
            d.latencyMs = rtt
            d.detectedBy.append("icmp")
        }
        if isCancelled { return }

        var portStates: [UInt16: PortState] = [:]
        if !d.alive {
            let t0 = ProcessInfo.processInfo.systemUptime
            portStates = TCP.scan(ip, ports: PortCatalog.discoveryPorts, timeout: options.portTimeout)
            if portStates.values.contains(where: { $0 != .filtered }) {
                d.alive = true
                d.detectedBy.append("tcp")
                d.latencyMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
            }
        }

        // 2) ARP (only meaningful on directly attached networks)
        if iface != nil, options.useARP, d.mac == nil, let entry = ARPTable.snapshot()[ip] {
            if d.alive || isFreshARP(ip, entry) {
                d.mac = entry.mac
                if !d.alive { d.alive = true; d.detectedBy.append("arp") }
            }
        }

        guard d.alive, !isCancelled else { return }
        d.lastSeen = Date()
        d.isGateway = ip == gateway
        enrichVendor(&d)
        report(d)

        waitIfPaused()
        if isCancelled { return }

        // 3) Names (run concurrently – each may block for up to its timeout)
        let group = DispatchGroup()
        let nameLock = NSLock()
        var dns: String?, nb: NameResolver.NetBIOSInfo?, md: String?, ll: String?
        let localIf = iface?.address
        if options.resolveDNS {
            group.enter(); DispatchQueue.global().async { let v = NameResolver.reverseDNS(ip); nameLock.lock(); dns = v; nameLock.unlock(); group.leave() }
        }
        if options.resolveNetBIOS {
            group.enter(); DispatchQueue.global().async { let v = NameResolver.netbios(ip, timeout: 2.0); nameLock.lock(); nb = v; nameLock.unlock(); group.leave() }
            group.enter(); DispatchQueue.global().async { let v = NameResolver.llmnr(ip, localIf: localIf, timeout: 1.6); nameLock.lock(); ll = v; nameLock.unlock(); group.leave() }
        }
        if options.resolveMDNS && !d.isSelf {
            group.enter(); DispatchQueue.global().async { let v = NameResolver.mdns(ip, localIf: localIf, timeout: 1.6); nameLock.lock(); md = v; nameLock.unlock(); group.leave() }
        }

        // 4) Full port scan meanwhile
        let remaining = options.ports.filter { portStates[$0] == nil }
        let full = TCP.scan(ip, ports: remaining, timeout: options.portTimeout, cancelled: { [weak self] in self?.isCancelled ?? true })
        portStates.merge(full) { a, _ in a }
        let wanted = Set(options.ports)
        let openPorts = portStates.filter { $0.value == .open && wanted.contains($0.key) }.keys.sorted()

        _ = group.wait(timeout: .now() + 8)
        nameLock.lock()
        d.dnsName = dns
        if let nb { d.netbiosName = nb.name; d.workgroup = nb.workgroup; if d.mac == nil { d.mac = nb.mac } }
        if let md { d.mdnsName = md }
        if let ll { d.llmnrName = ll }
        nameLock.unlock()

        d.ports = openPorts.map { OpenPort(port: $0, service: PortCatalog.name(for: $0)) }
        if d.mac == nil, iface != nil, let entry = ARPTable.snapshot()[ip] { d.mac = entry.mac }
        enrichVendor(&d)
        d.kind = DeviceClassifier.classify(d)
        report(d)
        if isCancelled { return }

        // 5) Service details: banners, HTTP titles, SMB shares
        var changed = false
        for i in d.ports.indices {
            if isCancelled { return }
            let p = d.ports[i].port
            if options.fetchHTTPTitles && PortCatalog.webPorts.contains(p) {
                if let info = HTTPProbe.http(ip, port: p, timeout: 1.5) {
                    d.ports[i].httpTitle = info.title; d.ports[i].httpServer = info.server; changed = true
                } else if let info = HTTPProbe.https(ip, port: p, timeout: 1.5) { // e.g. 5000 on some NAS
                    d.ports[i].httpTitle = info.title; d.ports[i].httpServer = info.server; changed = true
                }
            } else if options.fetchHTTPTitles && PortCatalog.tlsWebPorts.contains(p) {
                if let info = HTTPProbe.https(ip, port: p, timeout: 1.5) {
                    d.ports[i].httpTitle = info.title; d.ports[i].httpServer = info.server; changed = true
                }
            } else if options.grabBanners && PortCatalog.bannerPorts.contains(p) {
                if let b = TCP.banner(ip, port: p, timeout: 1.5) { d.ports[i].banner = b; changed = true }
            }
        }
        if options.listSMBShares, d.ports.contains(where: { $0.port == 445 }), !d.isSelf {
            let s = SMB.shares(ip)
            if !s.isEmpty { d.shares = s; changed = true }
        }
        if changed {
            d.kind = DeviceClassifier.classify(d)
            report(d)
        }
    }

    private func enrichVendor(_ d: inout Device) {
        guard let mac = d.mac else { return }
        d.randomizedMAC = MAC.isRandomized(mac)
        if d.vendor == nil {
            d.vendor = OUIDatabase.shared.vendor(for: mac) ?? (d.randomizedMAC ? "Private (zufällige) Adresse" : nil)
        }
    }

    /// Second chance for devices without a name: retry Windows name services and ask
    /// DNS servers found during the scan (domain controllers keep the PTR records).
    private func lateNamePass() {
        lock.lock()
        let all = Array(devices.values)
        lock.unlock()
        let dnsServers = all.filter { d in
            let p = Set(d.ports.map(\.port))
            return p.contains(53) && (p.contains(88) || p.contains(389) || d.isGateway)
        }.map(\.ipValue)
        let unnamed = all.filter { $0.displayName.isEmpty && !$0.isSelf }
        guard !unnamed.isEmpty else { return }

        let q = OperationQueue()
        q.maxConcurrentOperationCount = 16
        for var d in unnamed {
            q.addOperation { [self] in
                if isCancelled { return }
                let ip = d.ipValue
                let localIf = localInterface(for: ip)?.address
                var changed = false
                if options.resolveNetBIOS, let nb = NameResolver.netbios(ip, timeout: 2.5) {
                    d.netbiosName = nb.name; d.workgroup = d.workgroup ?? nb.workgroup; changed = true
                }
                if d.displayName.isEmpty, options.resolveNetBIOS, let n = NameResolver.llmnr(ip, localIf: localIf, timeout: 2.0) {
                    d.llmnrName = n; changed = true
                }
                if d.displayName.isEmpty, options.resolveDNS {
                    for server in dnsServers where server != ip {
                        if let n = NameResolver.dnsPTR(ip, server: server, timeout: 1.5) { d.dnsName = n; changed = true; break }
                    }
                }
                if changed {
                    d.kind = DeviceClassifier.classify(d)
                    report(d)
                }
            }
        }
        q.waitUntilAllOperationsAreFinished()
    }

    private func lateARPPass() {
        let table = ARPTable.snapshot()
        lock.lock()
        let known = Set(devices.keys)
        lock.unlock()
        for ip in addresses where !known.contains(ip) {
            guard let entry = table[ip], localInterface(for: ip) != nil, isFreshARP(ip, entry) else { continue }
            var d = Device(ip: IPv4.string(ip), ipValue: ip, alive: true, detectedBy: ["arp"], mac: entry.mac)
            d.lastSeen = Date()
            d.isGateway = ip == gateway
            enrichVendor(&d)
            if options.resolveDNS { d.dnsName = NameResolver.reverseDNS(ip) }
            d.kind = DeviceClassifier.classify(d)
            report(d)
        }
    }
}

enum DeviceClassifier {
    static func classify(_ d: Device) -> DeviceKind {
        if d.isSelf { return .thisMac }
        if d.isGateway { return .router }
        let ports = Set(d.ports.map(\.port))
        let v = (d.vendor ?? "").lowercased()
        let name = (d.displayName + " " + (d.dnsName ?? "")).lowercased()
        let titles = d.ports.compactMap { ($0.httpTitle ?? "") + " " + ($0.httpServer ?? "") }.joined(separator: " ").lowercased()

        func any(_ words: [String], in s: String) -> Bool { words.contains { s.contains($0) } }

        if ports.contains(9100) || ports.contains(515) || any(["printer", "laserjet", "officejet", "drucker", "brother", "epson", "kyocera", "canon", "lexmark", "ricoh", "xerox"], in: name + " " + titles) {
            return .printer
        }
        if any(["synology", "qnap", "diskstation", "nas", "truenas", "unraid", "asustor", "wd my cloud"], in: v + " " + name + " " + titles) || ports.contains(5000) && ports.contains(5001) {
            return .nas
        }
        if ports.contains(554) || any(["hikvision", "dahua", "axis comm", "reolink", "camera", "kamera", "ubiquiti protect"], in: v + " " + name + " " + titles) {
            return .camera
        }
        if ports.contains(62078) || any(["iphone", "ipad", "android", "galaxy", "pixel"], in: name) { return .phone }
        if any(["appletv", "apple-tv", "sonos", "roku", "chromecast", "fire tv", "samsung tv", "lg webos", "bravia"], in: name + " " + titles) || ports.contains(8009) {
            return .tv
        }
        if any(["cisco", "juniper", "aruba", "netgear", "tp-link", "ubiquiti", "mikrotik", "zyxel", "d-link", "lancom", "hewlett packard enterprise", "avm", "fritz", "switch", "access point"], in: v + " " + name + " " + titles) {
            return .networkGear
        }
        if any(["espressif", "tuya", "shelly", "sonoff", "raspberry", "arduino", "philips lighting", "signify", "homematic", "nest", "ecobee"], in: v + " " + name) {
            return v.contains("raspberry") ? .linux : .iot
        }
        if ports.contains(3389) || ports.contains(135) || (ports.contains(445) && d.netbiosName != nil && !v.contains("apple")) {
            return ports.contains(1433) || ports.contains(88) || ports.contains(389) ? .server : .windows
        }
        if v.contains("apple") || ports.contains(548) || (d.mdnsName?.hasSuffix(".local") ?? false) && ports.contains(22) && ports.contains(5900) {
            return .mac
        }
        if ports.contains(22) {
            return ports.count >= 4 ? .server : .linux
        }
        if ports.contains(80) || ports.contains(443) { return .iot }
        if v.contains("vmware") || v.contains("parallels") || v.contains("proxmox") { return .server }
        return d.ports.isEmpty ? .unknown : .computer
    }
}
