import Foundation

final class OUIDatabase {
    static let shared = OUIDatabase()

    private var table24: [String: String] = [:]
    private var table28: [String: String] = [:]
    private var table36: [String: String] = [:]
    private let lock = NSLock()
    private var loaded = false

    private func loadIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        if loaded { return }
        loaded = true
        guard let url = Self.locate(), let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let key = String(line[..<tab])
            let name = String(line[line.index(after: tab)...])
            switch key.count {
            case 6: table24[key] = name
            case 7: table28[key] = name
            case 9: table36[key] = name
            default: break
            }
        }
    }

    private static func locate() -> URL? {
        if let u = Bundle.main.url(forResource: "oui", withExtension: "tsv") { return u }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        var candidates = [
            exe.appendingPathComponent("oui.tsv"),
            exe.appendingPathComponent("../Resources/oui.tsv"),
        ]
        #if DEBUG
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Sources/Lanqube/Resources/oui.tsv"))
        #endif
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func vendor(for mac: String) -> String? {
        loadIfNeeded()
        let hex = mac.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "").uppercased()
        guard hex.count == 12 else { return nil }
        if let v = table36[String(hex.prefix(9))] { return v }
        if let v = table28[String(hex.prefix(7))] { return v }
        return table24[String(hex.prefix(6))]
    }
}
