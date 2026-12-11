import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 320)
        } detail: {
            DetailView()
        }
        .inspector(isPresented: $state.showInspector) {
            InspectorContainer()
                .inspectorColumnWidth(min: 290, ideal: 320, max: 460)
        }
        .toolbar { MainToolbar() }
        .searchable(text: $state.searchText, placement: .toolbar, prompt: "Name, IP, Hersteller, Port …")
        .overlay(alignment: .bottom) {
            if let t = state.toast {
                Toast(text: t).padding(.bottom, 44).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: state.toast)
        .alert("Hinweis", isPresented: Binding(get: { state.errorMessage != nil }, set: { if !$0 { state.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(state.errorMessage ?? "") }
        .confirmationDialog("Öffentliche Adressen scannen?", isPresented: $state.confirmPublicScan) {
            Button("Trotzdem scannen") { state.startScan(confirmedPublic: true) }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Der Bereich enthält Adressen außerhalb privater Netzwerke. Scanne nur Systeme, die dir gehören oder für die du eine ausdrückliche Erlaubnis hast.")
        }
        .sheet(item: $state.renaming) { d in RenameSheet(device: d) }
        .frame(minWidth: 980, minHeight: 560)
    }
}

// MARK: - Toolbar

struct MainToolbar: ToolbarContent {
    @EnvironmentObject var state: AppState

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            RangeField()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if state.isScanning {
                Button { state.togglePause() } label: {
                    Label(state.isPaused ? "Fortsetzen" : "Pause", systemImage: state.isPaused ? "play.fill" : "pause.fill")
                }
                .help(state.isPaused ? "Scan fortsetzen" : "Scan pausieren")
                Button { state.stopScan() } label: { Label("Stopp", systemImage: "stop.fill") }
                    .help("Scan abbrechen (⌘.)")
            } else {
                Button { state.startScan() } label: { Label("Scannen", systemImage: "play.fill") }
                    .help("Scan starten (⌘R)")
                    .buttonStyle(.borderedProminent)
                    .tint(.accentColor)
            }
            Menu {
                Button("Als JSON exportieren …") { state.exportJSON() }
                Button("Auswahl als JSON exportieren …") { state.exportJSON(onlySelected: true) }
                    .disabled(state.selection.isEmpty)
                Button("Als CSV exportieren …") { state.exportCSV() }
                Divider()
                Button("JSON-Scan importieren …") { state.importJSON() }
            } label: {
                Label("Exportieren", systemImage: "square.and.arrow.up")
            }
            .help("Exportieren / Importieren")
            Button { state.showInspector.toggle() } label: { Label("Details", systemImage: "sidebar.right") }
                .help("Details ein-/ausblenden")
        }
    }
}

struct RangeField: View {
    @EnvironmentObject var state: AppState
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "network")
                .foregroundStyle(.secondary)
            TextField("z. B. 192.168.121.0 - 192.168.121.255", text: $state.rangeText)
                .textFieldStyle(.plain)
                .font(.system(.body, design: .monospaced))
                .focused($focused)
                .onSubmit { state.startScan() }
                .disabled(state.isScanning)
            Menu {
                Button {
                    state.detectNetwork(announce: true, force: true)
                } label: { Label("Aktuelles Netzwerk erkennen", systemImage: "location.viewfinder") }
                Section("Lokale Netzwerke") {
                    ForEach(state.interfaces) { i in
                        Button {
                            state.rangeText = i.suggestedRange
                        } label: {
                            Text("\(IPv4.string(i.network))/\(i.prefixLength) — \(i.displayName)")
                        }
                    }
                }
                Section("Beispiele") {
                    Button("192.168.0.1 - 192.168.0.254") { state.rangeText = "192.168.0.1 - 192.168.0.254" }
                    Button("10.0.0.0/24") { state.rangeText = "10.0.0.0/24" }
                    Button("192.168.1.1-50, 192.168.1.200") { state.rangeText = "192.168.1.1-50, 192.168.1.200" }
                }
            } label: {
                Image(systemName: "chevron.down.circle.fill")
                    .symbolRenderingMode(.hierarchical)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Lokales Netzwerk wählen")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minWidth: 340, idealWidth: 420, maxWidth: 520)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .overlay(Capsule().strokeBorder(focused ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1.5))
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        List(selection: $state.sidebar) {
            Section("Netzwerk") {
                Label {
                    Text("Ergebnisse")
                } icon: {
                    Image(systemName: state.isScanning ? "dot.radiowaves.left.and.right" : "list.bullet.rectangle")
                        .symbolEffect(.variableColor.iterative, isActive: state.isScanning)
                }
                .badge(state.devices.count)
                .tag(SidebarItem.current)

                Label("Favoriten", systemImage: "star")
                    .badge(state.favorites.count)
                    .tag(SidebarItem.favorites)
            }

            if !state.history.isEmpty {
                Section("Verlauf") {
                    ForEach(state.history) { rec in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(rec.title)
                            Text(verbatim: "\(rec.range) · \(rec.devices.count) Geräte")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .tag(SidebarItem.history(rec.id))
                        .contextMenu {
                            Button("Bereich übernehmen") { state.rangeText = rec.range }
                            Divider()
                            Button("Löschen", role: .destructive) { state.deleteHistory(rec.id) }
                        }
                    }
                }
            }

            Section("Aktuelles Netzwerk") {
                if let net = state.currentNetwork {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: "\(IPv4.string(net.network))/\(net.prefixLength)").monospacedDigit()
                            Text(verbatim: "Dieser Mac: \(IPv4.string(net.address))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            if let gw = state.currentGateway {
                                Text(verbatim: "Router: \(IPv4.string(gw))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    } icon: {
                        Image(systemName: "dot.radiowaves.up.forward").foregroundStyle(.green)
                    }
                    .selectionDisabled()
                    .help("Automatisch erkannt (\(net.name)). Wird beim Wechsel des Netzwerks aktualisiert.")
                } else {
                    Label("Nicht verbunden", systemImage: "wifi.slash")
                        .foregroundStyle(.secondary)
                        .selectionDisabled()
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { SponsorCard() }
    }
}

/// Small, static note about the makers. No tracking, nothing is loaded from the network.
struct SponsorCard: View {
    @EnvironmentObject var state: AppState
    @State private var hovering = false

    var body: some View {
        Button { state.openWebsite() } label: {
            HStack(spacing: 10) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("IT, die einfach läuft.").font(.caption.weight(.semibold))
                    Text("von weSolve-IT")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    Text("wesolve-it.de").font(.caption2.weight(.medium)).foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.forward").font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(10)
            .background(.quaternary.opacity(hovering ? 0.9 : 0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(10)
        // Opaque strip with a hairline: a long history scrolls *under* the card, never through it.
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .help("wesolve-it.de im Browser öffnen")
        .accessibilityLabel("Anzeige: weSolve-IT, IT-Service. Öffnet wesolve-it.de")
    }
}

// MARK: - Detail

struct DetailView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let list = state.filtered(state.sourceDevices)
        VStack(spacing: 0) {
            if state.sidebar == .current || state.sidebar == nil {
                SummaryHeader()
            } else if let rec = state.viewingHistory {
                HistoryHeader(record: rec)
            }

            if list.isEmpty {
                EmptyStateView(hasSearch: !state.searchText.isEmpty)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DeviceTable(devices: list)
            }
            StatusBar()
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
    }

    private var title: String {
        switch state.sidebar {
        case .favorites: return "Favoriten"
        case .history: return "Verlauf"
        default: return "Lanqube"
        }
    }

    private var subtitle: String {
        if let rec = state.viewingHistory { return rec.range }
        if state.isScanning { return "Scanne \(state.rangeText) …" }
        return state.lastRecord?.range ?? ""
    }
}

struct SummaryHeader: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let devs = Array(state.devices.values)
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                StatTile(title: "Online", value: "\(devs.count)", symbol: "checkmark.circle.fill", tint: .green)
                StatTile(title: "Offene Ports", value: "\(devs.reduce(0) { $0 + $1.ports.count })", symbol: "door.left.hand.open", tint: .blue)
                StatTile(title: "Geprüft", value: state.progressTotal == 0 ? "–" : "\(state.progressDone)/\(state.progressTotal)", symbol: "scope", tint: .purple)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    StatTile(title: "Dauer", value: duration, symbol: "timer", tint: .orange)
                }
            }
            if state.isScanning {
                ProgressView(value: state.progress)
                    .progressViewStyle(.linear)
                    .tint(state.isPaused ? .orange : .accentColor)
                    .animation(.easeOut, value: state.progress)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .animation(.snappy, value: state.isScanning)
    }

    private var duration: String {
        guard let start = state.scanStart else { return "–" }
        let end = state.isScanning ? Date() : (state.lastRecord?.finishedAt ?? Date())
        let s = Int(end.timeIntervalSince(start))
        return s < 60 ? "\(s) s" : "\(s / 60) min \(s % 60) s"
    }
}

struct HistoryHeader: View {
    @EnvironmentObject var state: AppState
    var record: ScanRecord

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.title2)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Gespeicherter Scan vom \(record.title)").font(.headline)
                Text(verbatim: "\(record.range) · \(record.devices.count) Geräte · \(record.stats.openPorts) offene Ports")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Erneut scannen") {
                state.rangeText = record.range
                state.startScan()
            }
            .disabled(state.isScanning)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.background.secondary)
    }
}

struct EmptyStateView: View {
    @EnvironmentObject var state: AppState
    var hasSearch: Bool

    var body: some View {
        if hasSearch {
            ContentUnavailableView.search(text: state.searchText)
        } else if state.sidebar == .favorites {
            ContentUnavailableView("Noch keine Favoriten", systemImage: "star",
                                   description: Text("Markiere Geräte mit ⌘D oder über das Kontextmenü als Favorit."))
        } else {
            VStack(spacing: 18) {
                RadarView(active: state.isScanning)
                VStack(spacing: 6) {
                    Text(state.isScanning ? "Suche nach Geräten …" : "Bereit zum Scannen")
                        .font(.title2.weight(.semibold))
                    Text(state.isScanning ? "\(state.progressDone) von \(state.progressTotal) Adressen geprüft"
                                          : "Gib oben einen IP-Bereich ein und starte den Scan.")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if !state.isScanning {
                    Button {
                        state.startScan()
                    } label: {
                        Label("\(state.rangeText) scannen", systemImage: "play.fill")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding()
        }
    }
}

struct StatusBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 14) {
            if state.isScanning {
                ProgressView().controlSize(.mini)
                Text(state.isPaused ? "Pausiert" : "Scan läuft")
            }
            let online = state.devices.count
            Label("\(online) online", systemImage: "circle.fill").foregroundStyle(.green)
                .labelStyle(DotLabelStyle())
            if state.progressTotal > 0 {
                Label("\(max(0, state.progressDone - online)) keine Reaktion", systemImage: "circle.fill").foregroundStyle(.secondary)
                    .labelStyle(DotLabelStyle())
            }
            Spacer()
            if !state.selection.isEmpty {
                Text("\(state.selection.count) ausgewählt")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .padding(.horizontal, 14)
        .frame(height: 28)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct DotLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 6))
            configuration.title.foregroundStyle(.secondary)
        }
    }
}

struct RenameSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    var device: Device
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                DeviceIcon(kind: device.kind, size: 36)
                VStack(alignment: .leading) {
                    Text("Gerät umbenennen").font(.headline)
                    Text("\(device.ip) · \(device.mac ?? "keine MAC")").font(.caption).foregroundStyle(.secondary)
                }
            }
            TextField("Name", text: $name, prompt: Text(device.discoveredName.isEmpty ? "z. B. Empfang-PC" : device.discoveredName))
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Text(device.mac != nil && !device.randomizedMAC
                 ? "Der Name wird an die MAC-Adresse gebunden und bleibt auch bei neuer IP erhalten."
                 : "Der Name wird an die IP-Adresse gebunden.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if device.customName != nil {
                    Button("Zurücksetzen", role: .destructive) { state.setCustomName("", for: device); dismiss() }
                }
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sichern", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { name = device.customName ?? "" }
    }

    private func save() {
        state.setCustomName(name, for: device)
        dismiss()
    }
}
