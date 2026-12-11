import SwiftUI

struct InspectorContainer: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Group {
            if state.selection.count == 1, let id = state.selection.first, let d = state.device(id) {
                DeviceInspector(device: d)
            } else if state.selection.count > 1 {
                ContentUnavailableView("\(state.selection.count) Geräte ausgewählt", systemImage: "square.stack.3d.up",
                                       description: Text("Mit ⇧⌘E kannst du die Auswahl als JSON exportieren."))
            } else {
                ContentUnavailableView("Kein Gerät ausgewählt", systemImage: "cursorarrow.click.2",
                                       description: Text("Wähle ein Gerät aus der Liste, um Details, Dienste und Aktionen zu sehen."))
            }
        }
    }
}

struct DeviceInspector: View {
    @EnvironmentObject var state: AppState
    var device: Device

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                quickActions
                InfoCard(title: "Netzwerk") {
                    InfoRow("IP-Adresse", device.ip, mono: true, copy: true)
                    InfoRow("MAC-Adresse", device.mac, mono: true, copy: true)
                    InfoRow("Hersteller", device.vendor)
                    InfoRow("Antwortzeit", device.latencyMs.map { String(format: "%.1f ms", $0) })
                    InfoRow("Erkannt über", device.detectedBy.map(detectLabel).joined(separator: ", "))
                    if let seen = device.lastSeen {
                        InfoRow("Zuletzt gesehen", seen.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                InfoCard(title: "Namen") {
                    HStack {
                        Text("Eigener Name").foregroundStyle(.secondary)
                        Spacer()
                        Text(device.customName ?? "–").foregroundStyle(device.customName == nil ? .tertiary : .primary)
                        Button { state.renaming = device } label: { Image(systemName: "pencil").font(.caption) }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Umbenennen")
                    }
                    .padding(.vertical, 5)
                    if device.discoveredName.isEmpty, let r = device.rememberedName {
                        InfoRow("Früher bekannt als", r, copy: true)
                    }
                    InfoRow("NetBIOS", device.netbiosName, copy: true)
                    InfoRow("LLMNR", device.llmnrName, copy: true)
                    InfoRow("Arbeitsgruppe", device.workgroup)
                    InfoRow("Bonjour / mDNS", device.mdnsName, copy: true)
                    InfoRow("DNS", device.dnsName, copy: true)
                }
                servicesCard
                if !device.shares.isEmpty {
                    InfoCard(title: "Freigaben") {
                        ForEach(device.shares, id: \.self) { s in
                            Button {
                                state.openShare(s, on: device)
                            } label: {
                                HStack {
                                    Image(systemName: "folder.fill").foregroundStyle(.teal)
                                    Text(verbatim: s)
                                    Spacer()
                                    Image(systemName: "arrow.up.forward").font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .padding(16)
        }
        .scrollContentBackground(.hidden)
    }

    private func detectLabel(_ s: String) -> String {
        switch s {
        case "icmp": return "Ping"
        case "tcp": return "TCP-Port"
        case "arp": return "ARP"
        case "local": return "Lokale Schnittstelle"
        default: return s
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            DeviceIcon(kind: device.kind, size: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text(device.displayName.isEmpty ? device.ip : device.displayName)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(device.kind.label).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    StatusDot(online: device.alive)
                    Text(device.alive ? "Online" : "Offline").font(.caption).foregroundStyle(.secondary)
                    if device.isGateway { Tag(text: "Gateway", color: .indigo) }
                    if device.randomizedMAC { Tag(text: "Private MAC", color: .orange) }
                }
            }
            Spacer(minLength: 0)
            Button { state.toggleFavorite(device) } label: {
                Image(systemName: state.isFavorite(device) ? "star.fill" : "star")
                    .font(.title3)
                    .foregroundStyle(state.isFavorite(device) ? .yellow : .secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help("Favorit")
        }
    }

    private var quickActions: some View {
        let acts = DeviceActions.actions(for: device)
        return VStack(alignment: .leading, spacing: 8) {
            if !acts.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(acts.prefix(6)) { a in
                        Button { state.open(a.url) } label: {
                            Label(shortTitle(a.title), systemImage: a.symbol)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .help(a.title)
                    }
                }
            }
            HStack(spacing: 8) {
                Button { state.rescan(device) } label: { Label("Erneut scannen", systemImage: "arrow.clockwise") }
                    .disabled(state.isScanning || state.rescanning.contains(device.ipValue))
                if device.mac != nil {
                    Button { state.wake(device) } label: { Label("Wake-on-LAN", systemImage: "power") }
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private func shortTitle(_ t: String) -> String {
        t.replacingOccurrences(of: "Im Browser öffnen", with: "Web")
            .replacingOccurrences(of: "Im Finder verbinden", with: "Finder")
            .replacingOccurrences(of: " im Terminal", with: "")
            .replacingOccurrences(of: "Bildschirmfreigabe", with: "Bildschirm")
    }

    private var servicesCard: some View {
        InfoCard(title: "Offene Ports (\(device.ports.count))") {
            if device.ports.isEmpty {
                Text("Keine offenen Ports aus der Portliste gefunden.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }
            ForEach(device.ports) { p in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(p.port)")
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .frame(width: 48, alignment: .trailing)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.service).fontWeight(.medium)
                        if let t = p.httpTitle { Text(verbatim: "„\(t)“").font(.caption).foregroundStyle(.secondary) }
                        if let s = p.httpServer { Text(s).font(.caption).foregroundStyle(.tertiary) }
                        if let b = p.banner { Text(b).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary) }
                    }
                    .textSelection(.enabled)
                    Spacer(minLength: 0)
                    if let url = portURL(p) {
                        Button { state.open(url) } label: { Image(systemName: "arrow.up.forward.app") }
                            .buttonStyle(.borderless)
                            .help("Öffnen")
                    }
                }
                .padding(.vertical, 4)
                if p.id != device.ports.last?.id { Divider() }
            }
        }
    }

    private func portURL(_ p: OpenPort) -> String? {
        switch p.port {
        case _ where PortCatalog.tlsWebPorts.contains(p.port): return "https://\(device.ip):\(p.port)"
        case _ where PortCatalog.webPorts.contains(p.port): return "http://\(device.ip):\(p.port)"
        case 22: return "ssh://\(device.ip)"
        case 139, 445: return "smb://\(device.ip)"
        case 548: return "afp://\(device.ip)"
        case 5900, 5901: return "vnc://\(device.ip):\(p.port)"
        case 3389: return "rdp://full%20address=s:\(device.ip)"
        case 21: return "ftp://\(device.ip)"
        case 631: return "http://\(device.ip):631"
        default: return nil
        }
    }
}

struct InfoCard<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

struct InfoRow: View {
    @EnvironmentObject var state: AppState
    var label: String
    var value: String?
    var mono = false
    var copy = false

    init(_ label: String, _ value: String?, mono: Bool = false, copy: Bool = false) {
        self.label = label
        self.value = (value?.isEmpty ?? true) ? nil : value
        self.mono = mono
        self.copy = copy
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value ?? "–")
                .font(mono ? .system(.body, design: .monospaced) : .body)
                .foregroundStyle(value == nil ? .tertiary : .primary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            if copy, let value {
                Button { state.copy(value) } label: { Image(systemName: "doc.on.doc").font(.caption) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Kopieren")
            }
        }
        .padding(.vertical, 5)
    }
}
