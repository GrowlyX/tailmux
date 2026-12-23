import SwiftUI

/// tailmux's mark: a 3×3 dot grid with one dot lit per connected tailnet,
/// in that tailnet's color. Dots light in the order that draws the "T"
/// (top row, then down the middle), like the menu bar icon.
struct DotsMark: View {
    static let fillOrder = [0, 1, 2, 4, 7, 3, 5, 6, 8]

    /// Colors of the lit dots, in fill order. nil lights the "T" in the
    /// first five tailnet colors, like the app icon.
    var lit: [Color]? = nil
    var size: CGFloat = 44
    var tile = true

    var body: some View {
        let colors = lit ?? Array(tailnetColors.prefix(5))
        let d = size * 0.175, gap = size * 0.07
        ZStack {
            if tile {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.18, blue: 0.25), Color(red: 0.05, green: 0.06, blue: 0.09)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            Grid(horizontalSpacing: gap, verticalSpacing: gap) {
                ForEach(0..<3, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { col in
                            let k = Self.fillOrder.firstIndex(of: row * 3 + col)!
                            Circle()
                                .fill(k < colors.count ? colors[k] : Color.white.opacity(tile ? 0.13 : 0.18))
                                .frame(width: d, height: d)
                                .shadow(color: k < colors.count ? colors[k].opacity(0.5) : .clear, radius: d * 0.25)
                        }
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .animation(.spring(duration: 0.4), value: colors.count)
        .accessibilityHidden(true)
    }
}

/// "tail" light, "mux" bold, as in the menu bar app.
struct Wordmark: View {
    var size: CGFloat

    var body: some View {
        (Text("tail").font(.system(size: size, weight: .light))
            + Text("mux").font(.system(size: size, weight: .bold)))
            .tracking(-0.3)
            .accessibilityLabel("tailmux")
    }
}

/// The top of the Tailnets tab: the mark lit for what's connected, the
/// wordmark, and where tailmux is running.
struct BrandHeader: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone

    var body: some View {
        HStack(spacing: 14) {
            DotsMark(lit: store.tailnets.filter(\.running).map { store.color(for: $0.name) }, size: 54)
            VStack(alignment: .leading, spacing: 3) {
                Wordmark(size: 30)
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("summary")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }

    private var subtitle: String {
        if store.status == nil {
            return store.offline != nil ? "Not reachable" : "Connecting…"
        }
        let n = store.tailnets.count
        var s = "\(store.runningCount) of \(n) connected"
        switch store.mode {
        case .phone: s += " · " + phone.where_
        case .mac: s += " · " + (store.api.base.host ?? "Mac")
        case nil: break
        }
        return s
    }

    private var statusColor: Color {
        if store.status == nil { return store.offline != nil ? .red : .secondary }
        if store.mode == .phone && phone.vpnInstalled && !phone.vpnConnected { return .orange }
        return store.runningCount > 0 ? .green : .orange
    }
}

/// A smaller wordmark for other screens' navigation bars.
struct BrandToolbar: ViewModifier {
    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 6) {
                    DotsMark(size: 22)
                    Wordmark(size: 17)
                }
                .fixedSize()
                .padding(.horizontal, 6)
            }
        }
    }
}

extension View {
    func brandToolbar() -> some View { modifier(BrandToolbar()) }
}
