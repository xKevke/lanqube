import SwiftUI

extension DeviceKind {
    var tint: Color {
        switch self {
        case .thisMac: return .blue
        case .router: return .indigo
        case .computer, .windows: return .cyan
        case .mac: return .gray
        case .linux: return .orange
        case .server: return .purple
        case .nas: return .teal
        case .printer: return .pink
        case .phone: return .green
        case .tv: return .mint
        case .camera: return .red
        case .iot: return .yellow
        case .networkGear: return .indigo
        case .unknown: return .secondary
        }
    }
}

struct DeviceIcon: View {
    var kind: DeviceKind
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(kind.tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: kind.symbol)
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .shadow(color: kind.tint.opacity(0.25), radius: size * 0.08, y: size * 0.04)
    }
}

struct StatusDot: View {
    var online: Bool
    var body: some View {
        Circle()
            .fill(online ? Color.green : Color.secondary.opacity(0.4))
            .frame(width: 8, height: 8)
            .overlay { if online { Circle().stroke(Color.green.opacity(0.35), lineWidth: 3).blur(radius: 1) } }
            .help(online ? "Online" : "Offline")
    }
}

struct PortChip: View {
    var port: OpenPort
    var compact = true

    var body: some View {
        Text(compact ? shortName : "\(port.port)")
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
            .fixedSize()
            .help("\(port.port)/tcp · \(port.service)")
    }

    private var shortName: String {
        switch port.port {
        case 80, 81, 8000, 8008, 8080, 8081, 8888, 9000, 3000: return "HTTP"
        case 443, 8443, 4443, 9443: return "HTTPS"
        case 139, 445: return "SMB"
        case 5900, 5901: return "VNC"
        case 3389: return "RDP"
        case 9100, 515, 631: return "Druck"
        default:
            let s = port.service.split(separator: " ").first.map(String.init) ?? port.service
            return s.count > 8 ? "\(port.port)" : s
        }
    }

    private var color: Color {
        switch port.port {
        case 80, 81, 443, 8000, 8008, 8080, 8081, 8443, 8888, 9000, 3000, 4443, 9443: return .blue
        case 22, 23: return .orange
        case 139, 445, 548, 2049: return .teal
        case 3389, 5900, 5901, 5985: return .purple
        case 9100, 515, 631: return .pink
        case 21: return .brown
        default: return .secondary
        }
    }
}

/// Deduplicates chips that map to the same short name (e.g. 139 + 445 = SMB)
struct PortChipRow: View {
    var ports: [OpenPort]
    var limit = 4

    var body: some View {
        let unique = deduped
        HStack(spacing: 4) {
            ForEach(unique.prefix(limit)) { PortChip(port: $0) }
            if unique.count > limit {
                Text("+\(unique.count - limit)")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var deduped: [OpenPort] {
        var seen = Set<String>()
        var out: [OpenPort] = []
        for p in ports {
            let key: String
            switch p.port {
            case 80, 81, 8000, 8008, 8080, 8081, 8888, 9000, 3000: key = "http"
            case 443, 8443, 4443, 9443: key = "https"
            case 139, 445: key = "smb"
            case 9100, 515, 631: key = "print"
            default: key = String(p.port)
            }
            if seen.insert(key).inserted { out.append(p) }
        }
        return out
    }
}

struct Toast: View {
    var text: String
    var body: some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.callout.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }
}

/// Pulsing radar used for empty / scanning states.
struct RadarView: View {
    var active: Bool
    @State private var phase = false

    var body: some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle()
                    .stroke(Color.accentColor.opacity(0.35), lineWidth: 1.5)
                    .scaleEffect(active ? (phase ? 1.0 : 0.25) : 0.4 + Double(i) * 0.25)
                    .opacity(active ? (phase ? 0 : 1) : 0.6 - Double(i) * 0.15)
                    .animation(active ? .easeOut(duration: 2.4).repeatForever(autoreverses: false).delay(Double(i) * 0.8) : .default, value: phase)
            }
            Circle().fill(Color.accentColor.gradient).frame(width: 54, height: 54)
                .overlay(Image(systemName: "network").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white))
                .shadow(color: .accentColor.opacity(0.35), radius: 12, y: 4)
        }
        .frame(width: 180, height: 180)
        .onAppear { phase = true }
    }
}

struct StatTile: View {
    var title: String
    var value: String
    var symbol: String
    var tint: Color

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(.title3, design: .rounded).weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText())
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
