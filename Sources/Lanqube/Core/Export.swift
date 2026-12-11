import Foundation

enum ScanExport {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    static func json(_ rec: ScanRecord) throws -> Data { try encoder.encode(rec) }
    static let maxImportBytes = 64 * 1024 * 1024

    /// Decodes a scan file and normalises everything in it. Files may come from anywhere,
    /// so nothing in them is trusted: addresses are re-parsed, strings are length-limited.
    static func load(_ data: Data) throws -> ScanRecord {
        guard data.count <= maxImportBytes else { throw CocoaError(.fileReadTooLarge) }
        return sanitize(try decoder.decode(ScanRecord.self, from: data))
    }

    static func load(contentsOf url: URL) throws -> ScanRecord {
        let size = (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
        guard size <= maxImportBytes else { throw CocoaError(.fileReadTooLarge) }
        return try load(Data(contentsOf: url))
    }

    private static func clean(_ s: String?, max: Int = 200) -> String? {
        guard let s else { return nil }
        let t = String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(max).map(Character.init))
        return t.isEmpty ? nil : t
    }

    static func sanitize(_ record: ScanRecord) -> ScanRecord {
        var rec = record
        rec.app = clean(rec.app, max: 40) ?? "Lanqube"
        rec.range = clean(rec.range, max: 400) ?? ""
        rec.host = clean(rec.host, max: 120) ?? ""
        var seen = Set<UInt32>()
        rec.devices = rec.devices.prefix(IPRangeParser.maxAddresses).compactMap { dev in
            guard let v = IPv4.parse(dev.ip), seen.insert(v).inserted else { return nil }
            var d = dev
            d.ipValue = v
            d.ip = IPv4.string(v)
            d.mac = d.mac.flatMap { MAC.isValid($0) ? $0.uppercased().replacingOccurrences(of: "-", with: ":") : nil }
            d.vendor = clean(d.vendor); d.dnsName = clean(d.dnsName); d.mdnsName = clean(d.mdnsName)
            d.netbiosName = clean(d.netbiosName); d.llmnrName = clean(d.llmnrName); d.workgroup = clean(d.workgroup)
            d.customName = clean(d.customName); d.rememberedName = clean(d.rememberedName)
            d.detectedBy = d.detectedBy.prefix(8).compactMap { clean($0, max: 20) }
            d.shares = d.shares.prefix(200).compactMap { clean($0, max: 120) }
            var ports = Set<UInt16>()
            d.ports = d.ports.filter { $0.port > 0 && ports.insert($0.port).inserted }.map { p in
                var p = p
                p.proto = clean(p.proto, max: 8) ?? "tcp"
                p.service = clean(p.service, max: 60) ?? PortCatalog.name(for: p.port)
                p.banner = clean(p.banner); p.httpTitle = clean(p.httpTitle); p.httpServer = clean(p.httpServer)
                return p
            }.sorted { $0.port < $1.port }
            return d
        }
        return rec
    }

    static func csv(_ rec: ScanRecord) -> String {
        // Names, banners and titles come from the scanned devices. A leading = + - @ would be
        // executed as a formula by Excel/Numbers ("CSV injection"), so such cells are defused.
        func q(_ s: String?) -> String {
            var v = (s ?? "").replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            if let f = v.first, "=+-@\t".contains(f) { v = "'" + v }
            return "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var out = "Status;Name;IP;Hersteller;MAC;Typ;Latenz (ms);Offene Ports;DNS;NetBIOS;LLMNR;mDNS;Arbeitsgruppe;Freigaben\n"
        for d in rec.devices {
            out += [q("online"), q(d.displayName), q(d.ip), q(d.vendor), q(d.mac), q(d.kind.label),
                    q(d.latencyMs.map { String(format: "%.1f", $0) }), q(d.portSummary), q(d.dnsName),
                    q(d.netbiosName), q(d.llmnrName), q(d.mdnsName), q(d.workgroup), q(d.shares.joined(separator: ", "))].joined(separator: ";") + "\n"
        }
        return out
    }
}
