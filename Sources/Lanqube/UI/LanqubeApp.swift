import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct LanqubeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState()

    var body: some Scene {
        Window("Lanqube", id: "main") {
            ContentView()
                .environmentObject(state)
                #if DEBUG
                .onAppear { DebugSnapshot.schedule(state: state) }
                #endif
        }
        .defaultSize(width: 1480, height: 860)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Scan") {
                Button("Scan starten") { state.startScan() }
                    .keyboardShortcut("r")
                    .disabled(state.isScanning)
                Button(state.isPaused ? "Fortsetzen" : "Pausieren") { state.togglePause() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(!state.isScanning)
                Button("Scan stoppen") { state.stopScan() }
                    .keyboardShortcut(".")
                    .disabled(!state.isScanning)
                Divider()
                Button("Ausgewähltes Gerät als Favorit") {
                    for id in state.selection { if let d = state.device(id) { state.toggleFavorite(d) } }
                }
                .keyboardShortcut("d")
                .disabled(state.selection.isEmpty)
            }
            CommandGroup(replacing: .help) {
                Button("IT-Hilfe von weSolve-IT (wesolve-it.de)") { state.openWebsite() }
            }
            CommandGroup(replacing: .appInfo) {
                Button("Über Lanqube") {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .credits: NSAttributedString(
                            string: "Ein kostenloses Werkzeug von weSolve-IT.\nIT-Service für Betriebe: wesolve-it.de",
                            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]),
                    ])
                }
            }
            CommandGroup(after: .saveItem) {
                Button("Als JSON exportieren …") { state.exportJSON() }
                    .keyboardShortcut("e")
                Button("Auswahl als JSON exportieren …") { state.exportJSON(onlySelected: true) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Als CSV exportieren …") { state.exportCSV() }
                Divider()
                Button("JSON-Scan importieren …") { state.importJSON() }
                    .keyboardShortcut("o")
            }
        }

        Settings {
            SettingsView()
        }
    }
}
