import SwiftUI

// The Mac app's pictures: what a device runs, how many are up, and the
// path traffic takes.

/// What a device runs, as a mark: the system's own logo, or a phone or TV.
struct OSIcon: View {
    var os: String?
    var size: CGFloat = 15

    /// Simple Icons 9.21.0 (CC0), for the systems SF Symbols has no logo for.
    private static let logos: Set<String> = ["linux", "windows", "android", "freebsd"]

    var body: some View {
        let key = os?.lowercased() ?? ""
        Group {
            if Self.logos.contains(key) {
                Image("os-" + key).resizable().scaledToFit().frame(width: size, height: size)
            } else {
                Image(systemName: key == "macos" ? "apple.logo" : key == "ios" ? "iphone" : key == "tvos" ? "appletv" : "desktopcomputer")
                    .font(.system(size: size))
            }
        }
        .frame(width: size * 1.3)
        .accessibilityHidden(true)
    }
}

/// One dot per device, the online ones lit. Dots shrink as a tailnet
/// grows; past what fits, it's a bar.
struct DeviceDots: View {
    var online: Int
    var total: Int
    var color: Color

    var body: some View {
        Canvas { context, size in
            guard total > 0 else { return }
            let off = GraphicsContext.Shading.color(.primary.opacity(0.13))
            for (dot, gap) in [(8.0, 4.0), (6, 3), (5, 2), (4, 1.5)] {
                let perRow = Int((size.width + gap) / (dot + gap)), rows = Int((size.height + gap) / (dot + gap))
                guard perRow * rows >= total else { continue }
                let used = (total + perRow - 1) / perRow
                let top = (size.height - Double(used) * (dot + gap) + gap) / 2
                for i in 0..<total {
                    let rect = CGRect(x: Double(i % perRow) * (dot + gap), y: top + Double(i / perRow) * (dot + gap), width: dot, height: dot)
                    context.fill(Path(ellipseIn: rect), with: i < online ? .color(color) : off)
                }
                return
            }
            let bar = CGRect(x: 0, y: size.height / 2 - 4, width: size.width, height: 8)
            context.fill(Path(roundedRect: bar, cornerRadius: 4), with: off)
            if online > 0 {
                let lit = CGRect(x: 0, y: bar.minY, width: max(8, size.width * Double(online) / Double(total)), height: 8)
                context.fill(Path(roundedRect: lit, cornerRadius: 4), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A stop on a path: an icon, its name, and a word under it.
struct PathStop<Icon: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var icon: Icon

    init(_ title: String, detail: String? = nil, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.detail = detail
        self.icon = icon()
    }

    var body: some View {
        VStack(spacing: 1) {
            icon.frame(height: 32).foregroundStyle(Theme.fg)
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Theme.fg).padding(.top, 2)
            Text(detail ?? " ").font(.caption).foregroundStyle(Theme.fg2)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(width: 88)
        .accessibilityElement(children: .combine)
    }
}

/// What joins two stops: grey when idle, green when used, red when blocked.
struct PathLine: View {
    enum State { case idle, made, failed }
    var state: State

    var body: some View {
        ZStack {
            Line().stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 5]))
            if state != .idle {
                Image(systemName: state == .made ? "checkmark" : "xmark")
                    .font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(color, in: Circle())
                    .padding(3)
                    .background(Theme.pane, in: Circle())
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .accessibilityElement()
        .accessibilityLabel(state == .made ? "connected" : state == .failed ? "blocked" : "not connected")
    }

    private var color: Color {
        switch state {
        case .idle: return Color(uiColor: .systemGray3)
        case .made: return Color(red: 0.13, green: 0.70, blue: 0.40)
        case .failed: return Color(red: 0.93, green: 0.26, blue: 0.27)
        }
    }

    private struct Line: Shape {
        func path(in r: CGRect) -> Path {
            Path { $0.move(to: CGPoint(x: 1, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX - 1, y: r.midY)) }
        }
    }
}

/// Where the path starts: the iPhone, or the Mac it controls.
struct StartStop: View {
    @Environment(Store.self) private var store

    var body: some View {
        if store.mode == .mac {
            PathStop("Mac") { Image(systemName: "laptopcomputer").font(.system(size: 23)) }
        } else {
            PathStop("This iPhone") { Image(systemName: "iphone").font(.system(size: 24)) }
        }
    }
}

extension Store {
    func peer(_ tailnet: String, _ name: String) -> PeerInfo? {
        peers.first { $0.tailnet == tailnet && $0.name == name }
    }
}
