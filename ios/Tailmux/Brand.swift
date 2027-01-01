import SwiftUI

/// tailmux's mark: a 3×3 dot grid with the "T" lit, as in the desktop app.
struct DotsMark: View {
    private static let lit: Set<Int> = [0, 1, 2, 4, 7]
    var size: CGFloat = 44

    var body: some View {
        let d = size * 0.235, gap = size * 0.1
        Grid(horizontalSpacing: gap, verticalSpacing: gap) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { col in
                        Circle()
                            .fill(Theme.fg.opacity(Self.lit.contains(row * 3 + col) ? 1 : 0.25))
                            .frame(width: d, height: d)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// "tail" light, "mux" bold, as in the menu bar app.
struct Wordmark: View {
    var size: CGFloat

    var body: some View {
        (Text("Tail").font(.system(size: size, weight: .light))
            + Text("mux").font(.system(size: size, weight: .bold)))
            .tracking(-0.3)
            .foregroundStyle(Theme.fg)
            .accessibilityLabel("Tailmux")
    }
}

/// How many tailnets are connected, and where tailmux runs if that isn't the
/// VPN.
struct SummaryLine: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone

    var body: some View {
        HStack(spacing: 6) {
            Dot(color: statusColor, size: 7)
            Text(summary)
                .font(.caption)
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
                .accessibilityIdentifier("summary")
        }
    }

    private var inVPN: Bool { store.mode == .phone && phone.vpnInstalled }

    private var summary: String {
        if inVPN && !phone.vpnConnected {
            switch phone.vpnStatus {
            case .connecting, .reasserting: return "Connecting…"
            case .disconnecting: return "Stopping…"
            default: return "Off"
            }
        }
        if store.status == nil {
            return store.offline != nil ? "Not reachable" : "Connecting…"
        }
        var s = "\(store.runningCount) of \(store.tailnets.count) connected"
        if inVPN { return s }
        switch store.mode {
        case .phone: s += " · " + phone.where_
        case .mac: s += " · " + (store.api.base.host ?? "Mac")
        case nil: break
        }
        return s
    }

    private var statusColor: Color {
        if inVPN && !phone.vpnConnected { return phone.vpnOn ? Theme.orange : Theme.fg2.opacity(0.5) }
        if store.status == nil { return store.offline != nil ? Theme.red : Theme.fg2.opacity(0.5) }
        return store.runningCount > 0 ? Theme.green : Theme.orange
    }
}
