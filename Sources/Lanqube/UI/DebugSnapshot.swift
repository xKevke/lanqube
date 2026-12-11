#if DEBUG
import AppKit

/// Developer aid (debug builds only): LANQUBE_SNAPSHOT=/path/file.png makes the app capture
/// its own window and quit. Combine with LANQUBE_DEMO=1 for screenshots with fictional data.
enum DebugSnapshot {
    @MainActor static func schedule(state: AppState) {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LANQUBE_SNAPSHOT"] else { return }
        if env["LANQUBE_APPEARANCE"] == "dark" { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if env["LANQUBE_APPEARANCE"] == "light" { NSApp.appearance = NSAppearance(named: .aqua) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if let win = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) {
                let size = (env["LANQUBE_SIZE"] ?? "1360x820").split(separator: "x").compactMap { Double($0) }
                if size.count == 2 { win.setContentSize(NSSize(width: size[0], height: size[1])); win.center() }
            }
            if let ip = env["LANQUBE_DEMO_SELECT"] { state.demoSelect(ip) }
            if env["LANQUBE_VIEW"] == "favorites" { state.sidebar = .favorites }
            if env["LANQUBE_AUTOSCAN"] != nil { state.startScan() }
            DispatchQueue.main.asyncAfter(deadline: .now() + (Double(env["LANQUBE_DELAY"] ?? "") ?? 2.0)) {
                capture(path)
                NSApp.terminate(nil)
            }
        }
    }

    private typealias CreateImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    static func capture(_ path: String) {
        guard let win = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { return }
        // CGWindowListCreateImage is hidden from the macOS 15+ SDK; own windows need no permission.
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let fn = unsafeBitCast(sym, to: CreateImageFn.self)
        // kCGWindowListOptionIncludingWindow = 8, kCGWindowImageBoundsIgnoreFraming = 1, BestResolution = 8
        guard let img = fn(.null, 8, UInt32(win.windowNumber), 1 | 8)?.takeRetainedValue() else { return }
        let rep = NSBitmapImageRep(cgImage: img)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
