import SwiftUI

/// Every tailnet at a glance: its devices as dots, its traffic as a line.
struct TailnetsPage: View {
    @ObservedObject var store: Store
    @ObservedObject var manager: Manager
    @StateObject private var confirm = Pending()

    var body: some View {
        VStack(spacing: Dashboard.gap) {
            PageHeader(title: "Tailnets", subtitle: "\(store.runningCount) of \(store.tailnets.count) connected") {
                Button { manager.showAdd = true } label: { Label("Add tailnet", systemImage: "plus") }
                    .buttonStyle(CapsuleButton(prominent: true))
            }
            ScrollView {
                let columns = Array(repeating: GridItem(.flexible(), spacing: Dashboard.gap), count: 2)
                LazyVGrid(columns: columns, spacing: Dashboard.gap) {
                    ForEach(Array(store.tailnets.enumerated()), id: \.element.id) { i, t in
                        TailnetCard(tailnet: t, color: Palette.color(i), store: store, manager: manager,
                                    onLogout: { confirm.ask(t.name, .logout) },
                                    onRemove: { confirm.ask(t.name, .remove) })
                    }
                }
                if store.tailnets.isEmpty {
                    Text("No tailnets yet").foregroundStyle(.secondary).padding(40)
                }
            }
        }
        .confirmationDialog(confirm.title, isPresented: Binding(get: { confirm.name != nil }, set: { if !$0 { confirm.name = nil } })) {
            Button(confirm.kind == .logout ? "Log out" : "Remove", role: .destructive) {
                if let n = confirm.name {
                    if confirm.kind == .logout { manager.logout(n) } else { manager.remove(n) }
                }
                confirm.name = nil
            }
        } message: {
            if confirm.kind == .logout {
                Text("This device leaves the tailnet; you'll need to log in again.")
            } else {
                Text("Removes \(confirm.name ?? "") and signs this device out of it. Adding it back needs a new login.")
            }
        }
    }
}

struct TailnetCard: View {
    var tailnet: TailnetStatus
    var color: Color
    @ObservedObject var store: Store
    @ObservedObject var manager: Manager
    var onLogout: () -> Void
    var onRemove: () -> Void
    @StateObject private var routesShown = Flag()

    private static let figures: CGFloat = 78

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.frame(height: 24)
            Group {
                if let trouble {
                    notice(trouble)
                } else if connecting && tailnet.peers == 0 {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Connecting…").font(.system(size: 12)).foregroundStyle(Dashboard.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    picture
                }
            }
            .frame(height: 82)
            footer.frame(height: 20)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .pane()
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(tailnet.running ? color : Color.secondary.opacity(0.35)).frame(width: 9, height: 9)
            Text(tailnet.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).help(tailnet.name)
                .foregroundStyle(tailnet.enabled ? Dashboard.ink : Dashboard.muted)
            if connecting && tailnet.peers > 0 { ProgressView().controlSize(.small).scaleEffect(0.7).help("Connecting") }
            Spacer(minLength: 6)
            PillSwitch(isOn: tailnet.enabled, tint: color) { store.setEnabled(tailnet.name, !tailnet.enabled) }
            Menu {
                if let s = tailnet.suffix, !s.isEmpty { Button("Copy \(s)") { manager.copy(s) } }
                Divider()
                if login == nil { Button("Log out…", action: onLogout) }
                Button("Remove…", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    private var picture: some View {
        VStack(spacing: 10) {
            Button { show(tailnet.name) } label: {
                HStack(spacing: 12) {
                    DeviceDots(online: tailnet.running ? tailnet.online : 0, total: tailnet.peers, color: color)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(tailnet.running ? tailnet.online : 0)").font(.system(size: 17, weight: .semibold))
                        Text("of \(tailnet.peers)").font(.system(size: 11)).foregroundStyle(Dashboard.muted)
                    }
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: Self.figures, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).frame(height: 33)
            .help("Show the devices in \(tailnet.name)")
            HStack(spacing: 12) {
                Sparkline(values: store.series(tailnet.name), color: tailnet.running ? color : .secondary.opacity(0.4), floor: 20_000)
                VStack(alignment: .trailing, spacing: 1) {
                    let rate = store.rate(tailnet.name)
                    Text("\(formatRate(rate.rx)) ↓")
                    Text("\(formatRate(rate.tx)) ↑")
                }
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(Dashboard.muted).lineLimit(1)
                .frame(width: Self.figures, alignment: .trailing)
            }
            .frame(height: 28)
        }
        .opacity(tailnet.enabled ? 1 : 0.45)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let ip = tailnet.selfIps?.first {
                CopyText(text: ip, symbol: "desktopcomputer", help: "This Mac in \(tailnet.name)", manager: manager)
            }
            if let routes = tailnet.routes, !routes.isEmpty {
                Button { routesShown.on = true } label: {
                    Label(routes.count == 1 ? "1 route" : "\(routes.count) routes", systemImage: "arrow.triangle.branch")
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $routesShown.on, arrowEdge: .bottom) { RouteList(routes: routes) }
            }
            Spacer(minLength: 0)
            if let s = store.stats[tailnet.name], s.rxTotal + s.txTotal > 0 {
                Text(formatBytes(Double(s.rxTotal + s.txTotal))).help("Transferred since tailmux started")
            }
        }
        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Dashboard.muted).lineLimit(1)
        .labelStyle(TightLabel())
    }

    private func show(_ name: String) {
        manager.query = ""
        manager.deviceTailnet = name
        manager.page = .devices
    }

    // MARK: what needs doing

    private struct Trouble {
        var text: String
        var action: String?
        var run: () -> Void = {}
    }

    private var login: String? { tailnet.authUrl.flatMap { $0.isEmpty ? nil : $0 } }

    private var connecting: Bool {
        tailnet.enabled && !tailnet.running && trouble == nil
    }

    private var trouble: Trouble? {
        guard tailnet.enabled else { return nil }
        if let login { return Trouble(text: "This Mac is signed out", action: "Log in") { manager.openLogin(login) } }
        if tailnet.needsSignature {
            let command = tailnet.lock?.signCommand
            return Trouble(text: "Tailnet Lock is on. Run this on a signing device to let this Mac in.",
                           action: command == nil ? nil : manager.copied == command ? "Copied" : "Copy command") {
                if let command { manager.copy(command) }
            }
        }
        if let problem = tailnet.problem { return Trouble(text: problem) }
        return nil
    }

    private func notice(_ t: Trouble) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(t.text).font(.system(size: 12)).lineLimit(4).help(t.text).textSelection(.enabled)
            Spacer(minLength: 0)
            if let action = t.action {
                Button(action, action: t.run).buttonStyle(CapsuleButton(prominent: true)).fixedSize()
            }
        }
        .padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
        .pane(Dashboard.surface, radius: 10).padding(.vertical, 8)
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
        .accessibilityLabel("\(online) of \(total) devices online")
    }
}

/// The subnets a tailnet brings, and the device each goes through.
private struct RouteList: View {
    var routes: [String]

    var body: some View {
        ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                ForEach(routes, id: \.self) { route in
                    let parts = route.components(separatedBy: " via ")
                    GridRow {
                        Text(parts[0]).font(.system(size: 12, design: .monospaced))
                        Text(parts.count > 1 ? parts[1] : "").font(.system(size: 12)).foregroundStyle(Dashboard.muted)
                    }
                }
            }
            .textSelection(.enabled).padding(14)
        }
        .frame(maxHeight: 320).fixedSize(horizontal: true, vertical: routes.count < 12)
    }
}

struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 10))
            configuration.title
        }
    }
}

/// Text that copies itself, with a green check in its icon's place after.
struct CopyText: View {
    var text: String
    var symbol: String
    var help: String
    @ObservedObject var manager: Manager
    @StateObject private var hover = Flag()

    var body: some View {
        let copied = manager.copied == text
        Button { manager.copy(text) } label: {
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : symbol).font(.system(size: 10)).frame(width: 13)
                Text(text)
            }
            .foregroundStyle(copied ? Dashboard.green : hover.on ? Dashboard.ink : Dashboard.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover.on = $0 }
        .help("\(help). Click to copy.")
    }
}
