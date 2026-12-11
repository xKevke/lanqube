import SwiftUI

struct DeviceTable: View {
    @EnvironmentObject var state: AppState
    var devices: [Device]
    @State private var sortOrder = [KeyPathComparator(\Device.ipValue)]

    var body: some View {
        Table(sorted, selection: $state.selection, sortOrder: $sortOrder) {
            TableColumn("", value: \.alive.sortKey) { d in
                HStack(spacing: 8) {
                    StatusDot(online: d.alive)
                    DeviceIcon(kind: d.kind, size: 22)
                }
            }
            .width(52)

            TableColumn("Name", value: \.nameOrIP) { d in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(d.displayName.isEmpty ? "–" : d.displayName)
                            .fontWeight(.medium)
                            .foregroundStyle(d.displayName.isEmpty ? .secondary : .primary)
                            .italic(d.customName == nil && d.discoveredName.isEmpty && d.rememberedName != nil)
                            .help(d.customName != nil ? "Eigener Name" : d.discoveredName.isEmpty && d.rememberedName != nil ? "Aus früherem Scan bekannt" : "")
                        if d.isGateway { Tag(text: "Gateway", color: .indigo) }
                        if state.isFavorite(d) {
                            Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                        }
                        if state.rescanning.contains(d.ipValue) {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    Text(d.kind.label).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            .width(min: 150, ideal: 210)

            TableColumn("IP-Adresse", value: \.ipValue) { d in
                Text(d.ip).monospacedDigit()
            }
            .width(min: 105, ideal: 115)

            TableColumn("Hersteller", value: \.vendor.sortKey) { d in
                Text(d.vendor ?? "–")
                    .foregroundStyle(d.vendor == nil || d.randomizedMAC ? .secondary : .primary)
                    .lineLimit(1)
                    .help(d.vendor ?? "")
            }
            .width(min: 90, ideal: 150)

            TableColumn("MAC-Adresse", value: \.mac.sortKey) { d in
                Text(d.mac ?? "–")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(d.mac == nil ? .secondary : .primary)
            }
            .width(min: 128, ideal: 132)

            TableColumn("Dienste", value: \.ports.count) { d in
                if d.ports.isEmpty {
                    Text("–").foregroundStyle(.secondary)
                } else {
                    PortChipRow(ports: d.ports, limit: 3)
                }
            }
            .width(min: 150, ideal: 210)

            TableColumn("Latenz", value: \.latencyMs.sortKey) { d in
                Text(d.latencyMs.map { $0 < 1 ? "< 1 ms" : String(format: "%.0f ms", $0) } ?? "–")
                    .monospacedDigit()
                    .foregroundStyle(latencyColor(d.latencyMs))
            }
            .width(min: 52, ideal: 60)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: Device.ID.self) { ids in
            if let id = ids.first, let d = state.device(id) {
                DeviceActionsMenu(device: d)
            }
        } primaryAction: { ids in
            if let id = ids.first, let d = state.device(id) { DeviceActions.primary(d, state: state) }
        }
    }

    private var sorted: [Device] { devices.sorted(using: sortOrder) }

    private func latencyColor(_ ms: Double?) -> Color {
        guard let ms else { return .secondary }
        return ms < 20 ? .primary : ms < 100 ? .orange : .red
    }
}

struct Tag: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

extension Optional where Wrapped == String {
    var sortKey: String { self ?? "\u{10FFFF}" }
}

extension Optional where Wrapped == Double {
    var sortKey: Double { self ?? .greatestFiniteMagnitude }
}

extension Bool {
    var sortKey: Int { self ? 0 : 1 }
}

// MARK: - Actions

enum DeviceActions {
    struct Action: Identifiable {
        var id: String { title }
        var title: String
        var symbol: String
        var url: String
    }

    static func actions(for d: Device) -> [Action] {
        var list: [Action] = []
        let ports = Set(d.ports.map(\.port))
        for p in d.ports where PortCatalog.webPorts.contains(p.port) || PortCatalog.tlsWebPorts.contains(p.port) {
            let tls = PortCatalog.tlsWebPorts.contains(p.port) || (p.port == 5000 && false)
            let scheme = tls ? "https" : "http"
            let suffix = (tls && p.port == 443) || (!tls && p.port == 80) ? "" : ":\(p.port)"
            list.append(Action(title: "Im Browser öffnen (\(p.port))", symbol: "safari", url: "\(scheme)://\(d.ip)\(suffix)"))
        }
        if ports.contains(445) || ports.contains(139) {
            list.append(Action(title: "Im Finder verbinden (SMB)", symbol: "folder", url: "smb://\(d.ip)"))
        }
        if ports.contains(548) {
            list.append(Action(title: "Im Finder verbinden (AFP)", symbol: "folder", url: "afp://\(d.ip)"))
        }
        if ports.contains(22) {
            list.append(Action(title: "SSH im Terminal", symbol: "terminal", url: "ssh://\(d.ip)"))
        }
        if ports.contains(5900) || ports.contains(5901) {
            list.append(Action(title: "Bildschirmfreigabe (VNC)", symbol: "rectangle.on.rectangle", url: "vnc://\(d.ip)"))
        }
        if ports.contains(3389) {
            list.append(Action(title: "Remotedesktop (RDP)", symbol: "display", url: "rdp://full%20address=s:\(d.ip)"))
        }
        if ports.contains(21) {
            list.append(Action(title: "FTP öffnen", symbol: "arrow.up.arrow.down", url: "ftp://\(d.ip)"))
        }
        if ports.contains(23) {
            list.append(Action(title: "Telnet", symbol: "terminal", url: "telnet://\(d.ip)"))
        }
        return list
    }

    @MainActor static func primary(_ d: Device, state: AppState) {
        if let a = actions(for: d).first { state.open(a.url) }
    }
}

struct DeviceActionsMenu: View {
    @EnvironmentObject var state: AppState
    var device: Device

    var body: some View {
        let actions = DeviceActions.actions(for: device)
        if !actions.isEmpty {
            ForEach(actions) { a in
                Button { state.open(a.url) } label: { Label(a.title, systemImage: a.symbol) }
            }
            Divider()
        }
        Button {
            state.toggleFavorite(device)
        } label: {
            Label(state.isFavorite(device) ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen",
                  systemImage: state.isFavorite(device) ? "star.slash" : "star")
        }
        Button { state.renaming = device } label: { Label("Umbenennen …", systemImage: "pencil") }
        Button { state.rescan(device) } label: { Label("Gerät erneut scannen", systemImage: "arrow.clockwise") }
            .disabled(state.isScanning)
        if device.mac != nil {
            Button { state.wake(device) } label: { Label("Wake-on-LAN senden", systemImage: "power") }
        }
        Divider()
        Menu("Kopieren") {
            Button("IP-Adresse") { state.copy(device.ip) }
            if let m = device.mac { Button("MAC-Adresse") { state.copy(m) } }
            if !device.displayName.isEmpty { Button("Name") { state.copy(device.displayName) } }
            Button("Als JSON") {
                if let data = try? ScanExport.encoder.encode(device), let s = String(data: data, encoding: .utf8) { state.copy(s) }
            }
        }
    }
}
