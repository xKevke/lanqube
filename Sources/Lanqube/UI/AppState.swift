import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Network

enum SidebarItem: Hashable {
    case current, favorites, history(UUID)
}

struct FavoriteDevice: Codable, Identifiable, Hashable {
    var key: String
    var customName: String?
    var device: Device
    var id: String { key }
}

@MainActor
final class AppState: ObservableObject {
    // Input
    @AppStorage("rangeText") var rangeText: String = ""
    @Published var searchText = ""
    @Published var sidebar: SidebarItem? = .current
    @Published var selection = Set<Device.ID>()
    @Published var showInspector = true
    @Published var errorMessage: String?
    @Published var toast: String?

    // Scan
    @Published private(set) var devices: [UInt32: Device] = [:]
    @Published private(set) var isScanning = false
    @Published private(set) var isPaused = false
    @Published private(set) var progressDone = 0
    @Published private(set) var progressTotal = 0
    @Published private(set) var scanStart: Date?
    @Published private(set) var lastRecord: ScanRecord?
    @Published private(set) var rescanning = Set<UInt32>()

    @Published private(set) var history: [ScanRecord] = []
    @Published private(set) var favorites: [FavoriteDevice] = []

    @Published private(set) var interfaces = LocalInterface.all()
    /// The network this Mac is connected to right now (nil when offline).
    @Published private(set) var currentNetwork: LocalInterface?
    @Published private(set) var currentGateway: UInt32?
    @Published var confirmPublicScan = false
    private var autoRange: String?          // the range Lanqube filled in itself
    private let pathMonitor = NWPathMonitor()
    private var engine: ScanEngine?

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["LANQUBE_DEMO"] != nil { loadDemo(); return }
        #endif
        detectNetwork(announce: false, force: true)
        if rangeText.isEmpty { rangeText = "192.168.1.1 - 192.168.1.254" }
        loadFavorites()
        loadHistory()
        // Re-detect when the Mac joins another network (new Wi-Fi, cable plugged in, VPN …)
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self?.detectNetwork(announce: true, force: false) }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    // MARK: Network detection

    /// Finds the network the Mac is in and proposes it as scan range.
    /// `force` replaces whatever is in the field (app start, "detect" button); otherwise the
    /// field is only updated while it still holds the range Lanqube filled in itself.
    func detectNetwork(announce: Bool, force: Bool) {
        let list = LocalInterface.all()
        if list != interfaces { interfaces = list }
        let net = CurrentNetwork.primary(in: list)
        let gw = CurrentNetwork.global().router
        let changed = net?.network != currentNetwork?.network || net?.netmask != currentNetwork?.netmask
        if net != currentNetwork { currentNetwork = net }
        if gw != currentGateway { currentGateway = gw }
        guard let net else { return }
        let suggestion = net.suggestedRange
        guard !isScanning, rangeText != suggestion else { autoRange = suggestion; return }
        if force || (changed && (rangeText == autoRange || rangeText.isEmpty)) {
            rangeText = suggestion
            autoRange = suggestion
            if announce { flash("Netzwerk erkannt: \(IPv4.string(net.network))/\(net.prefixLength)") }
        }
    }

    private(set) var isDemo = false

    // MARK: Derived data

    var sourceDevices: [Device] {
        switch sidebar {
        case .favorites:
            return favorites.map { fav in
                let key = fav.key
                if var live = devices.values.first(where: { $0.favoriteKey == key }) {
                    return live
                }
                var d = fav.device
                d.alive = false
                annotate(&d)
                return d
            }
        case .history(let id):
            return history.first { $0.id == id }?.devices ?? []
        default:
            return Array(devices.values)
        }
    }

    func filtered(_ list: [Device]) -> [Device] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter { Self.searchText(for: $0).contains(q) }
    }

    private static func searchText(for d: Device) -> String {
        var parts: [String] = [d.ip, d.displayName, d.kind.label, d.portSummary]
        let optional: [String?] = [d.dnsName, d.mdnsName, d.llmnrName, d.netbiosName, d.vendor, d.mac, d.workgroup]
        parts += optional.compactMap { $0 }
        for p in d.ports {
            parts.append(p.service)
            if let t = p.httpTitle { parts.append(t) }
            if let b = p.banner { parts.append(b) }
        }
        parts += d.shares
        return parts.joined(separator: " ").lowercased()
    }

    func device(_ id: Device.ID) -> Device? {
        sourceDevices.first { $0.id == id }
    }

    var progress: Double { progressTotal == 0 ? 0 : Double(progressDone) / Double(progressTotal) }

    var viewingHistory: ScanRecord? {
        if case .history(let id) = sidebar { return history.first { $0.id == id } }
        return nil
    }

    // MARK: Scanning

    func startScan(confirmedPublic: Bool = false) {
        guard !isScanning else { return }
        let addrs: [UInt32]
        do { addrs = try IPRangeParser.parse(rangeText) } catch {
            errorMessage = error.localizedDescription
            return
        }
        // Scanning other people's systems without permission can be illegal – ask first.
        if !confirmedPublic, addrs.contains(where: { !IPv4.isPrivate($0) }) {
            confirmPublicScan = true
            return
        }
        sidebar = .current
        devices = [:]
        selection = []
        progressDone = 0
        progressTotal = addrs.count
        scanStart = Date()
        isScanning = true
        isPaused = false

        let buffer = EventBuffer()
        let e = ScanEngine(range: rangeText, addresses: addrs, options: SettingsStore.options()) { [weak self] ev in
            if buffer.push(ev) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self?.apply(buffer.drain()) }
            }
        }
        engine = e
        e.start()
    }

    /// Applies a batch of coalesced engine events with a single state mutation.
    private func apply(_ batch: EventBuffer.Batch) {
        guard isScanning else { return }
        if !batch.devices.isEmpty {
            var copy = devices
            for var d in batch.devices { learnAndAnnotate(&d); copy[d.ipValue] = d }
            devices = copy
        }
        if let p = batch.progress { progressDone = p.0; progressTotal = p.1 }
        if let rec = batch.finished {
            isScanning = false
            isPaused = false
            engine = nil
            lastRecord = rec
            addHistory(rec)
            updateFavoriteSnapshots(rec.devices)
        }
    }

    func stopScan() {
        engine?.cancel()
    }

    func togglePause() {
        guard isScanning else { return }
        isPaused.toggle()
        engine?.setPaused(isPaused)
    }

    func rescan(_ d: Device) {
        guard !isScanning else { return }
        rescanning.insert(d.ipValue)
        let e = ScanEngine(range: d.ip, addresses: [d.ipValue], options: SettingsStore.options()) { [weak self] ev in
            DispatchQueue.main.async {
                guard let self else { return }
                switch ev {
                case .device(var nd): self.learnAndAnnotate(&nd); self.devices[nd.ipValue] = nd
                case .finished(let rec):
                    if rec.devices.isEmpty, var old = self.devices[d.ipValue] { old.alive = false; self.devices[d.ipValue] = old }
                    self.rescanning.remove(d.ipValue)
                default: break
                }
            }
        }
        e.start()
    }

    // MARK: Record for export

    func currentRecord() -> ScanRecord? {
        if let h = viewingHistory { return h }
        let list = devices.values.sorted { $0.ipValue < $1.ipValue }
        guard !list.isEmpty else { return nil }
        var rec = lastRecord ?? ScanRecord(range: rangeText, startedAt: scanStart ?? Date(), finishedAt: Date(), devices: list)
        rec.devices = list
        rec.stats.alive = list.count
        rec.stats.openPorts = list.reduce(0) { $0 + $1.ports.count }
        return rec
    }

    func exportJSON(onlySelected: Bool = false) {
        guard var rec = currentRecord() else { flash("Keine Scan-Daten zum Exportieren"); return }
        if onlySelected && !selection.isEmpty { rec.devices = rec.devices.filter { selection.contains($0.id) } }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = fileBaseName(rec) + ".json"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ScanExport.json(rec).write(to: url)
            flash("Exportiert: \(url.lastPathComponent)")
        } catch { errorMessage = error.localizedDescription }
    }

    func exportCSV() {
        guard let rec = currentRecord() else { flash("Keine Scan-Daten zum Exportieren"); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = fileBaseName(rec) + ".csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ScanExport.csv(rec).data(using: .utf8)?.write(to: url)
            flash("Exportiert: \(url.lastPathComponent)")
        } catch { errorMessage = error.localizedDescription }
    }

    func importJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var rec = try ScanExport.load(contentsOf: url)
            if history.contains(where: { $0.id == rec.id }) { rec.id = UUID() }
            addHistory(rec)
            sidebar = .history(rec.id)
        } catch {
            errorMessage = "Datei konnte nicht gelesen werden: \(error.localizedDescription)"
        }
    }

    private func fileBaseName(_ rec: ScanRecord) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm"
        return "Lanqube-Scan_\(f.string(from: rec.startedAt))"
    }

    func flash(_ text: String) {
        toast = text
        let current = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.toast == current { self?.toast = nil }
        }
    }

    // MARK: Names (custom + remembered, keyed by MAC or IP)

    @Published private(set) var customNames: [String: String] = UserDefaults.standard.dictionary(forKey: "customNames") as? [String: String] ?? [:]
    private var knownNames: [String: String] = UserDefaults.standard.dictionary(forKey: "knownNames") as? [String: String] ?? [:]
    @Published var renaming: Device?

    private func annotate(_ d: inout Device) {
        d.customName = customNames[d.favoriteKey]
        if d.discoveredName.isEmpty, let mac = d.mac, !d.randomizedMAC { d.rememberedName = knownNames[mac] }
    }

    private func learnAndAnnotate(_ d: inout Device) {
        if let mac = d.mac, !d.randomizedMAC, !d.discoveredName.isEmpty, knownNames[mac] != d.discoveredName {
            knownNames[mac] = d.discoveredName
            UserDefaults.standard.set(knownNames, forKey: "knownNames")
        }
        annotate(&d)
    }

    func setCustomName(_ name: String, for d: Device) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        customNames[d.favoriteKey] = trimmed.isEmpty ? nil : trimmed
        UserDefaults.standard.set(customNames, forKey: "customNames")
        for (k, var v) in devices where v.favoriteKey == d.favoriteKey {
            annotate(&v); devices[k] = v
        }
        for i in favorites.indices where favorites[i].key == d.favoriteKey { annotate(&favorites[i].device) }
    }

    // MARK: Favorites

    func isFavorite(_ d: Device) -> Bool { favorites.contains { $0.key == d.favoriteKey } }

    func toggleFavorite(_ d: Device) {
        if let i = favorites.firstIndex(where: { $0.key == d.favoriteKey }) {
            favorites.remove(at: i)
        } else {
            favorites.append(FavoriteDevice(key: d.favoriteKey, device: d))
        }
        saveFavorites()
    }

    private func updateFavoriteSnapshots(_ list: [Device]) {
        var changed = false
        for i in favorites.indices {
            if let d = list.first(where: { $0.favoriteKey == favorites[i].key }) { favorites[i].device = d; changed = true }
        }
        if changed { saveFavorites() }
    }

    private func saveFavorites() {
        if isDemo { return }
        if let data = try? ScanExport.encoder.encode(favorites) { UserDefaults.standard.set(data, forKey: "favorites") }
    }

    private func loadFavorites() {
        if let data = UserDefaults.standard.data(forKey: "favorites"),
           let f = try? ScanExport.decoder.decode([FavoriteDevice].self, from: data) { favorites = f }
    }

    // MARK: History

    private var historyDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Lanqube/History", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func addHistory(_ rec: ScanRecord) {
        history.insert(rec, at: 0)
        if isDemo { return }
        try? ScanExport.json(rec).write(to: historyDir.appendingPathComponent("\(rec.id.uuidString).json"))
        while history.count > 30 { deleteHistory(history[history.count - 1].id) }
    }

    func deleteHistory(_ id: UUID) {
        history.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: historyDir.appendingPathComponent("\(id.uuidString).json"))
        if sidebar == .history(id) { sidebar = .current }
    }

    private func loadHistory() {
        let files = (try? FileManager.default.contentsOfDirectory(at: historyDir, includingPropertiesForKeys: nil)) ?? []
        history = files.filter { $0.pathExtension == "json" }
            .compactMap { try? ScanExport.load(contentsOf: $0) }.sorted { $0.startedAt > $1.startedAt }
    }

    // MARK: Actions

    static let allowedSchemes: Set<String> = ["http", "https", "smb", "afp", "ssh", "vnc", "rdp", "ftp", "telnet"]
    static let websiteURL = "https://www.wesolve-it.de/"

    /// Opens a device in the matching app. Only a fixed set of schemes is ever handed to the system.
    func open(_ urlString: String) {
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
              Self.allowedSchemes.contains(scheme) else { return }
        if !NSWorkspace.shared.open(url) { flash("Keine App für \(scheme) gefunden") }
    }

    func openShare(_ share: String, on d: Device) {
        guard IPv4.parse(d.ip) != nil else { return }
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let enc = share.addingPercentEncoding(withAllowedCharacters: safe), !enc.isEmpty else { return }
        open("smb://\(d.ip)/\(enc)")
    }

    func openWebsite() { open(Self.websiteURL) }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        flash("In die Zwischenablage kopiert")
    }

    func wake(_ d: Device) {
        guard let mac = d.mac else { return }
        var bc = "255.255.255.255"
        if let iface = interfaces.first(where: { d.ipValue & $0.netmask == $0.network }) { bc = IPv4.string(iface.broadcast) }
        let ok = WakeOnLAN.send(mac: mac, broadcast: bc)
        flash(ok ? "Wake-on-LAN an \(mac) gesendet" : "Wake-on-LAN fehlgeschlagen")
    }
}

#if DEBUG
extension AppState {
    /// Fictional network for screenshots (LANQUBE_DEMO=1). Nothing is read from or written to disk.
    fileprivate func loadDemo() {
        isDemo = true
        let me = LocalInterface(name: "en0", address: IPv4.parse("192.168.10.24")!, netmask: 0xFFFF_FF00, mac: "3C:22:FB:4A:10:7E")
        interfaces = [me]; currentNetwork = me; currentGateway = IPv4.parse("192.168.10.1")
        rangeText = me.suggestedRange
        customNames = [:]
        let devs = DemoData.devices()
        let start = Date().addingTimeInterval(-42)
        var rec = ScanRecord(range: rangeText, startedAt: start, finishedAt: start.addingTimeInterval(19), devices: devs)
        rec.host = "Demo"
        rec.stats = ScanStats(scanned: 254, alive: devs.count, dead: 254 - devs.count, openPorts: devs.reduce(0) { $0 + $1.ports.count })
        if ProcessInfo.processInfo.environment["LANQUBE_DEMO"] != "empty" {
            devices = Dictionary(uniqueKeysWithValues: devs.map { ($0.ipValue, $0) })
            lastRecord = rec; scanStart = start; progressDone = 254; progressTotal = 254
            favorites = devs.filter { ["192.168.10.5", "192.168.10.40"].contains($0.ip) }.map { FavoriteDevice(key: $0.favoriteKey, device: $0) }
            var older = rec; older.id = UUID(); older.startedAt = start.addingTimeInterval(-86_400 * 2); older.devices = Array(devs.dropLast(3))
            var oldest = rec; oldest.id = UUID(); oldest.startedAt = start.addingTimeInterval(-86_400 * 9); oldest.devices = Array(devs.dropLast(5))
            history = [rec, older, oldest]
            if ProcessInfo.processInfo.environment["LANQUBE_DEMO"] == "long" {
                history = (0..<24).map { i in
                    var r = rec; r.id = UUID(); r.startedAt = start.addingTimeInterval(-86_400 * Double(i)); return r
                }
            }
        }
    }

    func demoSelect(_ ip: String) { if let v = IPv4.parse(ip) { selection = [v] } }
}

enum DemoData {
    static func devices() -> [Device] {
        func dev(_ ip: String, _ name: String?, _ mac: String, _ vendor: String, _ kind: DeviceKind, _ ms: Double,
                 _ ports: [UInt16], nb: Bool = false, mdns: Bool = false, title: [UInt16: (String, String?)] = [:],
                 banner: [UInt16: String] = [:], shares: [String] = [], gateway: Bool = false, isSelf: Bool = false) -> Device {
            var d = Device(ip: ip, ipValue: IPv4.parse(ip)!, alive: true, latencyMs: ms, detectedBy: isSelf ? ["local"] : ["icmp"])
            d.mac = mac; d.vendor = vendor; d.kind = kind; d.isGateway = gateway; d.isSelf = isSelf; d.lastSeen = Date()
            if nb { d.netbiosName = name; d.workgroup = "BUERO" } else if mdns { d.mdnsName = name.map { $0 + ".local" } } else { d.dnsName = name }
            d.ports = ports.sorted().map { p in
                var o = OpenPort(port: p, service: PortCatalog.name(for: p))
                if let t = title[p] { o.httpTitle = t.0; o.httpServer = t.1 }
                o.banner = banner[p]
                return o
            }
            d.shares = shares
            return d
        }
        return [
            dev("192.168.10.1", "fritz.box", "2C:91:AB:10:22:01", "AVM Audiovisuelles Marketing und Computersysteme GmbH", .router, 1.2, [53, 80, 443, 5060],
                title: [80: ("FRITZ!Box", nil), 443: ("FRITZ!Box", nil)], gateway: true),
            dev("192.168.10.5", "DATEN-NAS", "00:11:32:C4:5A:90", "Synology Incorporated", .nas, 0.6, [22, 80, 139, 443, 445, 548, 5000, 5001],
                nb: true, title: [5000: ("Synology DiskStation", "nginx"), 5001: ("Synology DiskStation", "nginx")],
                banner: [22: "SSH-2.0-OpenSSH_8.2"], shares: ["Buchhaltung", "Projekte", "Scans", "Vorlagen"]),
            dev("192.168.10.10", "SRV-BUERO01", "D4:F5:EF:31:0B:6C", "Hewlett Packard Enterprise", .server, 0.4, [53, 88, 135, 139, 389, 445, 3389, 5985], nb: true),
            dev("192.168.10.21", "EMPFANG-PC", "A4:BB:6D:52:77:1E", "Dell Inc.", .windows, 0.8, [135, 139, 445, 3389], nb: true),
            dev("192.168.10.22", "BUCHHALTUNG-PC", "A4:BB:6D:52:81:F3", "Dell Inc.", .windows, 0.9, [135, 139, 445], nb: true),
            dev("192.168.10.24", "MacBook-Pro", "3C:22:FB:4A:10:7E", "Apple, Inc.", .thisMac, 0, [22, 5900], mdns: true, isSelf: true),
            dev("192.168.10.27", "iMac-Grafik", "F0:18:98:6E:C2:44", "Apple, Inc.", .mac, 2.1, [22, 445, 5900], mdns: true, banner: [22: "SSH-2.0-OpenSSH_9.8"]),
            dev("192.168.10.31", "iPhone-von-Anna", "8A:3C:11:9D:52:07", "Private (zufällige) Adresse", .phone, 18.0, [62078], mdns: true),
            dev("192.168.10.40", "Drucker-Flur", "00:17:C8:8B:1F:D2", "KYOCERA Display Corporation", .printer, 3.4, [80, 443, 515, 631, 9100],
                title: [80: ("KYOCERA Command Center RX", "KM-MFP-http")]),
            dev("192.168.10.41", "Etikettendrucker", "00:80:92:5A:E0:13", "Brother Industries, LTD.", .printer, 4.0, [80, 9100], title: [80: ("Brother QL-820NWB", nil)]),
            dev("192.168.10.50", "switch-keller", "B4:FB:E4:27:90:AA", "Ubiquiti Inc", .networkGear, 1.0, [22, 80, 443], title: [443: ("UniFi Switch", nil)]),
            dev("192.168.10.51", "ap-buero", "B4:FB:E4:8C:13:5D", "Ubiquiti Inc", .networkGear, 1.4, [22]),
            dev("192.168.10.60", "kamera-eingang", "44:19:B6:0F:A7:21", "Hangzhou Hikvision Digital Technology Co.,Ltd.", .camera, 2.8, [80, 554, 8000]),
            dev("192.168.10.70", "homeassistant", "DC:A6:32:1B:44:E9", "Raspberry Pi Trading Ltd", .linux, 1.9, [22, 8123],
                mdns: true, title: [8123: ("Home Assistant", nil)], banner: [22: "SSH-2.0-OpenSSH_9.2p1 Debian-2"]),
            dev("192.168.10.80", "Besprechung-TV", "64:E4:A5:33:9B:02", "LG Electronics", .tv, 6.5, [8008, 8009]),
            dev("192.168.10.90", "telefonanlage", "00:04:13:7A:2C:55", "snom technology GmbH", .iot, 2.2, [80, 443, 5060], title: [80: ("Telefonanlage", nil)]),
            dev("192.168.10.112", nil, "7C:DF:A1:5E:30:C8", "Espressif Inc.", .iot, 24.0, [80]),
        ]
    }
}
#endif

/// Thread-safe collector so the UI is refreshed a few times per second, not per packet.
final class EventBuffer {
    struct Batch {
        var devices: [Device] = []
        var progress: (Int, Int)?
        var finished: ScanRecord?
    }

    private let lock = NSLock()
    private var batch = Batch()
    private var scheduled = false

    /// Returns true when the caller should schedule a drain.
    func push(_ ev: ScanEngine.Event) -> Bool {
        lock.lock(); defer { lock.unlock() }
        switch ev {
        case .device(let d): batch.devices.append(d)
        case .progress(let done, let total): batch.progress = (done, total)
        case .finished(let r): batch.finished = r
        }
        if scheduled { return false }
        scheduled = true
        return true
    }

    func drain() -> Batch {
        lock.lock(); defer { lock.unlock() }
        let b = batch
        batch = Batch()
        scheduled = false
        return b
    }
}
