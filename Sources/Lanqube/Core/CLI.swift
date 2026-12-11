import Foundation

/// Headless mode: `Lanqube --scan "192.168.1.1-254" [--ports 22,80] [--out file.json]`
enum CLI {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        if args.contains("--mcp") { MCPServer.run() }
        if args.contains("--version") { print("Lanqube \(MCPServer.version)"); exit(0) }
        guard let i = args.firstIndex(of: "--scan"), i + 1 < args.count else { return false }
        let range = args[i + 1]
        var options = ScanOptions()
        if let p = args.firstIndex(of: "--ports"), p + 1 < args.count { options.ports = PortCatalog.parse(args[p + 1]) }
        let outPath = args.firstIndex(of: "--out").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }

        let addrs: [UInt32]
        do { addrs = try IPRangeParser.parse(range) } catch {
            FileHandle.standardError.write("\(error.localizedDescription)\n".data(using: .utf8)!)
            exit(2)
        }
        let sem = DispatchSemaphore(value: 0)
        var record: ScanRecord?
        let engine = ScanEngine(range: range, addresses: addrs, options: options) { ev in
            switch ev {
            case .progress(let d, let t):
                if d % 16 == 0 || d == t { FileHandle.standardError.write("\r\(d)/\(t)".data(using: .utf8)!) }
            case .finished(let r): record = r; sem.signal()
            case .device: break
            }
        }
        engine.start()
        sem.wait()
        FileHandle.standardError.write("\n".data(using: .utf8)!)
        guard let record, let data = try? ScanExport.json(record) else { exit(1) }
        if let outPath { try? data.write(to: URL(fileURLWithPath: outPath)) } else { FileHandle.standardOutput.write(data) }
        exit(0)
    }
}
