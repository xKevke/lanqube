import SwiftUI

enum PortPreset: String, CaseIterable, Identifiable {
    case standard, web, wellKnown, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: return "Standard (\(PortCatalog.defaultPorts.count) Ports)"
        case .web: return "Nur Web & Fernzugriff"
        case .wellKnown: return "Well-Known (1–1024)"
        case .custom: return "Benutzerdefiniert"
        }
    }
    var ports: [UInt16] {
        switch self {
        case .standard: return PortCatalog.defaultPorts
        case .web: return [22, 80, 443, 445, 3389, 5900, 8080, 8443]
        case .wellKnown: return Array(1...1024)
        case .custom: return PortCatalog.parse(UserDefaults.standard.string(forKey: "customPorts") ?? "")
        }
    }
}

enum SettingsStore {
    static func options() -> ScanOptions {
        let d = UserDefaults.standard
        var o = ScanOptions()
        let preset = PortPreset(rawValue: d.string(forKey: "portPreset") ?? "") ?? .standard
        o.ports = preset.ports.isEmpty ? PortCatalog.defaultPorts : preset.ports
        if d.object(forKey: "concurrency") != nil { o.concurrency = max(4, d.integer(forKey: "concurrency")) }
        if d.object(forKey: "pingTimeout") != nil { o.pingTimeout = d.double(forKey: "pingTimeout") }
        if d.object(forKey: "portTimeout") != nil { o.portTimeout = d.double(forKey: "portTimeout") }
        if d.object(forKey: "pingAttempts") != nil { o.pingAttempts = max(1, d.integer(forKey: "pingAttempts")) }
        func flag(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
        o.resolveDNS = flag("resolveDNS", true)
        o.resolveNetBIOS = flag("resolveNetBIOS", true)
        o.resolveMDNS = flag("resolveMDNS", true)
        o.grabBanners = flag("grabBanners", true)
        o.fetchHTTPTitles = flag("fetchHTTPTitles", true)
        o.listSMBShares = flag("listSMBShares", true)
        o.useARP = flag("useARP", true)
        return o
    }
}

struct SettingsView: View {
    var body: some View {
        TabView {
            ScanSettings().tabItem { Label("Scan", systemImage: "dot.radiowaves.left.and.right") }
            PortSettings().tabItem { Label("Ports", systemImage: "door.left.hand.open") }
            DetectionSettings().tabItem { Label("Erkennung", systemImage: "sparkle.magnifyingglass") }
            MCPSettings().tabItem { Label("KI (MCP)", systemImage: "sparkles") }
        }
        .frame(width: 520)
        .scenePadding()
    }
}

private struct ScanSettings: View {
    @AppStorage("concurrency") private var concurrency = 64.0
    @AppStorage("pingTimeout") private var pingTimeout = 0.8
    @AppStorage("pingAttempts") private var pingAttempts = 2
    @AppStorage("portTimeout") private var portTimeout = 0.8

    var body: some View {
        Form {
            Section {
                LabeledContent("Parallele Hosts") {
                    HStack {
                        Slider(value: $concurrency, in: 8...256, step: 8)
                        Text("\(Int(concurrency))").monospacedDigit().frame(width: 36, alignment: .trailing)
                    }
                }
                Stepper("Ping-Versuche: \(pingAttempts)", value: $pingAttempts, in: 1...5)
            } footer: {
                Text("Mehr parallele Hosts beschleunigen große Scans, können aber Firewalls oder schwache WLANs belasten.")
                    .foregroundStyle(.secondary)
            }
            Section("Zeitlimits") {
                LabeledContent("Ping-Timeout") {
                    HStack {
                        Slider(value: $pingTimeout, in: 0.2...3, step: 0.1)
                        Text(String(format: "%.1f s", pingTimeout)).monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
                LabeledContent("Port-Timeout") {
                    HStack {
                        Slider(value: $portTimeout, in: 0.2...3, step: 0.1)
                        Text(String(format: "%.1f s", portTimeout)).monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 330)
    }
}

private struct PortSettings: View {
    @AppStorage("portPreset") private var preset = PortPreset.standard.rawValue
    @AppStorage("customPorts") private var customPorts = PortCatalog.format(PortCatalog.defaultPorts)

    var body: some View {
        Form {
            Picker("Portliste", selection: $preset) {
                ForEach(PortPreset.allCases) { Text($0.label).tag($0.rawValue) }
            }
            if preset == PortPreset.custom.rawValue {
                Section {
                    TextEditor(text: $customPorts)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 110)
                } header: {
                    Text("Eigene Ports")
                } footer: {
                    Text("\(PortCatalog.parse(customPorts).count) Ports · Kommagetrennt, Bereiche mit Bindestrich, z. B. 22, 80-90, 443")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Enthalten") {
                    Text(PortCatalog.format((PortPreset(rawValue: preset) ?? .standard).ports))
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 330)
    }
}

/// Explains how to connect an AI assistant. Lanqube itself stores nothing and opens no port for this.
private struct MCPSettings: View {
    @State private var copied = false

    private var executable: String { Bundle.main.executablePath ?? "/Applications/Lanqube.app/Contents/MacOS/Lanqube" }
    private var config: String {
        let path = executable.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        {
          "mcpServers": {
            "lanqube": {
              "command": "\(path)",
              "args": ["--mcp"]
            }
          }
        }
        """
    }

    var body: some View {
        Form {
            Section {
                Text("Lanqube kann als MCP-Server von KI-Assistenten wie Claude genutzt werden. Der Assistent kann dann auf deine Bitte hin das Netzwerk scannen und die Ergebnisse auswerten.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Konfiguration (z. B. Claude Desktop)") {
                Text(verbatim: config)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(copied ? "Kopiert" : "Konfiguration kopieren") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(config, forType: .string)
                    copied = true
                }
            }
            Section {
                Text("Die Verbindung läuft nur lokal über Standard-Ein-/Ausgabe. Es wird kein Netzwerk-Port geöffnet. Öffentliche Adressen scannt Lanqube über MCP nur nach ausdrücklicher Freigabe.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(height: 330)
    }
}

private struct DetectionSettings: View {
    @AppStorage("resolveDNS") private var resolveDNS = true
    @AppStorage("resolveNetBIOS") private var resolveNetBIOS = true
    @AppStorage("resolveMDNS") private var resolveMDNS = true
    @AppStorage("useARP") private var useARP = true
    @AppStorage("fetchHTTPTitles") private var fetchHTTPTitles = true
    @AppStorage("grabBanners") private var grabBanners = true
    @AppStorage("listSMBShares") private var listSMBShares = true

    var body: some View {
        Form {
            Section("Gerätenamen") {
                Toggle("DNS-Rückwärtsauflösung", isOn: $resolveDNS)
                Toggle("NetBIOS & LLMNR (Windows-Namen, Arbeitsgruppe)", isOn: $resolveNetBIOS)
                Toggle("mDNS / Bonjour", isOn: $resolveMDNS)
            }
            Section("Erkennung & Dienste") {
                Toggle("ARP-Tabelle (findet Geräte, die Ping blockieren)", isOn: $useARP)
                Toggle("Webseiten-Titel lesen (HTTP/HTTPS)", isOn: $fetchHTTPTitles)
                Toggle("Dienst-Banner lesen (SSH, FTP, …)", isOn: $grabBanners)
                Toggle("SMB-Freigaben auflisten (Gastzugriff)", isOn: $listSMBShares)
            }
        }
        .formStyle(.grouped)
        .frame(height: 330)
    }
}
