import Foundation

enum DeviceKind: String, Codable, CaseIterable {
    case thisMac, router, computer, mac, windows, linux, server, nas, printer
    case phone, tv, camera, iot, networkGear, unknown

    var symbol: String {
        switch self {
        case .thisMac: return "laptopcomputer"
        case .router: return "wifi.router"
        case .computer: return "desktopcomputer"
        case .mac: return "macmini"
        case .windows: return "pc"
        case .linux: return "terminal"
        case .server: return "server.rack"
        case .nas: return "externaldrive.connected.to.line.below"
        case .printer: return "printer"
        case .phone: return "iphone"
        case .tv: return "appletv"
        case .camera: return "video"
        case .iot: return "sensor"
        case .networkGear: return "point.3.connected.trianglepath.dotted"
        case .unknown: return "questionmark.circle"
        }
    }

    var label: String {
        switch self {
        case .thisMac: return "Dieser Mac"
        case .router: return "Router / Gateway"
        case .computer: return "Computer"
        case .mac: return "Mac"
        case .windows: return "Windows-PC"
        case .linux: return "Linux / Unix"
        case .server: return "Server"
        case .nas: return "NAS"
        case .printer: return "Drucker"
        case .phone: return "Smartphone / Tablet"
        case .tv: return "TV / Medien"
        case .camera: return "Kamera"
        case .iot: return "IoT-Gerät"
        case .networkGear: return "Netzwerkgerät"
        case .unknown: return "Unbekannt"
        }
    }
}

struct OpenPort: Codable, Hashable, Identifiable {
    var port: UInt16
    var proto: String = "tcp"
    var service: String
    var banner: String?
    var httpTitle: String?
    var httpServer: String?

    var id: UInt16 { port }

    enum CodingKeys: String, CodingKey {
        case port, proto = "protocol", service, banner, httpTitle, httpServer
    }
}

struct Device: Codable, Identifiable, Hashable {
    var ip: String
    var ipValue: UInt32            // host byte order, for sorting
    var alive: Bool = false
    var latencyMs: Double?
    var detectedBy: [String] = []  // icmp, tcp, arp

    var mac: String?
    var vendor: String?
    var randomizedMAC: Bool = false

    var dnsName: String?
    var mdnsName: String?
    var netbiosName: String?
    var llmnrName: String?
    var workgroup: String?
    var customName: String?        // set by the user ("Umbenennen")
    var rememberedName: String?    // learned in an earlier scan for this MAC

    var ports: [OpenPort] = []
    var shares: [String] = []
    var kind: DeviceKind = .unknown
    var isGateway: Bool = false
    var isSelf: Bool = false
    var lastSeen: Date?

    var id: UInt32 { ipValue }

    var displayName: String {
        if let n = customName, !n.isEmpty { return n }
        return discoveredName.isEmpty ? (rememberedName ?? "") : discoveredName
    }

    /// Name reported by the device itself in this scan.
    var discoveredName: String {
        if let n = netbiosName, !n.isEmpty { return n }
        if let n = llmnrName, !n.isEmpty { return n }
        if let n = mdnsName, !n.isEmpty { return n.replacingOccurrences(of: ".local", with: "") }
        if let n = dnsName, !n.isEmpty { return n }
        return ""
    }

    var nameOrIP: String { displayName.isEmpty ? ip : displayName }

    var portSummary: String { ports.map { String($0.port) }.joined(separator: ", ") }

    /// Stable key for favourites: MAC when known (and not randomised), otherwise IP.
    var favoriteKey: String {
        if let mac, !randomizedMAC { return mac }
        return ip
    }

    enum CodingKeys: String, CodingKey {
        case ip, ipValue, alive, latencyMs, detectedBy, mac, vendor, randomizedMAC
        case dnsName, mdnsName, netbiosName, llmnrName, workgroup, customName, rememberedName, ports, shares, kind
        case isGateway, isSelf, lastSeen
    }
}

struct ScanStats: Codable, Hashable {
    var scanned: Int = 0
    var alive: Int = 0
    var dead: Int = 0
    var openPorts: Int = 0
}

struct ScanRecord: Codable, Identifiable, Hashable {
    var id = UUID()
    var app = "Lanqube"
    var formatVersion = 1
    var range: String
    var startedAt: Date
    var finishedAt: Date?
    var host: String = ComputerName.value ?? ""
    var stats = ScanStats()
    var devices: [Device]

    var title: String {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f.string(from: startedAt)
    }
}

struct ScanOptions {
    var ports: [UInt16] = PortCatalog.defaultPorts
    var pingTimeout: TimeInterval = 0.8
    var pingAttempts: Int = 2
    var portTimeout: TimeInterval = 0.8
    var concurrency: Int = 64
    var resolveDNS = true
    var resolveNetBIOS = true
    var resolveMDNS = true
    var grabBanners = true
    var fetchHTTPTitles = true
    var listSMBShares = true
    var useARP = true
}
