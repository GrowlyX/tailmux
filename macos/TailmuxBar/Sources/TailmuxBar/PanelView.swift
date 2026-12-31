import ServiceManagement
import SwiftUI

/// The dropdown: header, live throughput chart, one row per tailnet with
/// an on/off switch, and the exit node. Everything is plain SwiftUI (no
/// AppKit-backed controls) so it also renders in snapshot mode.
struct PanelView: View {
    @ObservedObject var store: Store
    @ObservedObject var service = Service.shared
    var snapshot = false
    // Not @State: see TailnetRow.
    @StateObject private var size = Size()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let u = store.status?.update, u.available || u.state == "installing" || u.state == "failed" {
                UpdateBanner(info: u, store: store)
            }
            if store.offline != nil || service.foreignDaemon {
                StartView(service: service, offline: store.offline != nil)
            }
            if store.offline == nil {
                ThroughputChart(store: store)
                VStack(spacing: 2) {
                    ForEach(Array(store.tailnets.enumerated()), id: \.element.id) { i, t in
                        TailnetRow(tailnet: t, color: Palette.color(i), store: store)
                    }
                    if !store.exitNodes.isEmpty || store.exitNode != nil {
                        Divider().padding(.horizontal, 8).padding(.vertical, 4)
                        ExitNodeRow(store: store, snapshot: snapshot)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 372)
        .onGeometryChange(for: CGSize.self, of: \.size) { size.value = $0 }
        .background(FitWindow(size: size.value))
        .onAppear { Task { await store.refreshExitNodes() } }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(nsImage: DotsIcon.image(lit: store.runningCount, reachable: store.offline == nil, size: 26))
                .renderingMode(.template)
                .foregroundStyle(.primary)
            VStack(alignment: .leading, spacing: 1) {
                Wordmark(size: 17)
                if store.offline != nil {
                    Text("Not running").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 2) {
                HeaderButton(symbol: "gearshape.fill", help: "Open tailmux") {
                    if !snapshot { MainWindowController.shared.show(store: store) }
                }
                HeaderButton(symbol: "door.left.hand.open", help: "Quit the menu bar app") {
                    if !snapshot { NSApp.terminate(nil) }
                }
            }
        }
    }

}

final class Size: ObservableObject {
    @Published var value = CGSize.zero
}

/// MenuBarExtra's window keeps its first size, so the panel resizes it when
/// its content changes, keeping the top edge under the menu bar.
struct FitWindow: NSViewRepresentable {
    var size: CGSize

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = view.window, size != .zero else { return }
            let content = window.contentRect(forFrameRect: window.frame)
            guard content.size != size else { return }
            var frame = window.frameRect(forContentRect: NSRect(origin: content.origin, size: size))
            frame.origin.y = window.frame.maxY - frame.height
            window.setFrame(frame, display: true)
        }
    }
}

/// Two minutes of per-tailnet throughput, drawn straight into a Canvas.
/// Swift Charts used to draw this, but it leaked memory on every one-second
/// refresh (its weak signal lists only ever grew), so the menu bar app
/// crept up to hundreds of MB over a few days.
struct ThroughputChart: View {
    @ObservedObject var store: Store
    var height: CGFloat = 96
    var embedded = false

    private struct Line {
        var color: Color
        var values: [Double]
    }

    private static let historyLen = 120
    private static let xTicks = [-120, -90, -60, -30, 0]
    private static let yLabelWidth: CGFloat = 46
    private static let xLabelHeight: CGFloat = 12
    private static let topInset: CGFloat = 5 // room for the top y label
    private static let minTop = 2048.0

    var body: some View {
        let lines = makeLines()
        VStack(alignment: .leading, spacing: 4) {
            if !embedded {
                Text("Throughput").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            Canvas { ctx, size in draw(lines, in: &ctx, size: size) }
                .frame(height: height)
        }
        .padding(embedded ? 0 : 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(embedded ? 0 : 0.04)))
    }

    private func makeLines() -> [Line] {
        store.tailnets.enumerated().compactMap { i, t in
            t.enabled ? Line(color: Palette.color(i), values: store.series(t.name)) : nil
        }
    }

    private func draw(_ lines: [Line], in ctx: inout GraphicsContext, size: CGSize) {
        let plot = CGRect(x: 0, y: Self.topInset, width: size.width - Self.yLabelWidth,
                          height: size.height - Self.xLabelHeight - Self.topInset)
        let peak = lines.lazy.flatMap(\.values).max() ?? 0
        let top = max(peak * 1.15, Self.minTop)
        let gridStyle = StrokeStyle(lineWidth: 0.5, dash: [2, 3])
        let grid = GraphicsContext.Shading.color(.secondary.opacity(0.4))

        for t in Self.xTicks {
            let x = plot.width * CGFloat(t + Self.historyLen) / CGFloat(Self.historyLen)
            ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: plot.minY)); $0.addLine(to: CGPoint(x: x, y: plot.maxY)) }, with: grid, style: gridStyle)
            let anchor: UnitPoint = t == Self.xTicks.first ? .topLeading : t == Self.xTicks.last ? .topTrailing : .top
            ctx.draw(label(timeLabel(t)), at: CGPoint(x: x, y: plot.maxY + 1), anchor: anchor)
        }
        for v in yTicks(top: top) {
            let y = plot.maxY - plot.height * CGFloat(v / top)
            ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: plot.width, y: y)) }, with: grid, style: gridStyle)
            ctx.draw(label(formatRate(v)), at: CGPoint(x: plot.width + 4, y: y), anchor: .leading)
        }

        ctx.clip(to: Path(plot))
        for line in lines where !line.values.isEmpty {
            let last = line.values.count - 1
            let points = line.values.enumerated().map { i, v in
                CGPoint(x: plot.width * CGFloat(Self.historyLen - (last - i)) / CGFloat(Self.historyLen),
                        y: plot.maxY - plot.height * CGFloat(v / top))
            }
            var area = Path()
            area.move(to: CGPoint(x: points[0].x, y: plot.maxY))
            points.forEach { area.addLine(to: $0) }
            area.addLine(to: CGPoint(x: points[last].x, y: plot.maxY))
            ctx.fill(area, with: .color(line.color.opacity(0.08)))
            ctx.stroke(Path { $0.addLines(points) }, with: .color(line.color),
                       style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
    }

    private func label(_ text: String) -> Text {
        Text(text).font(.system(size: 9)).foregroundColor(.secondary)
    }

    /// Gridlines at 0 and round numbers (1, 2 or 5 times a power of ten),
    /// about three of them.
    private func yTicks(top: Double) -> [Double] {
        let raw = top / 3
        let magnitude = pow(10, floor(log10(raw)))
        let step = [1.0, 2, 5, 10].map { $0 * magnitude }.first { $0 >= raw } ?? 10 * magnitude
        return Array(stride(from: 0, through: top, by: step))
    }
}

struct TailnetRow: View {
    var tailnet: TailnetStatus
    var color: Color
    @ObservedObject var store: Store
    // Plain ObservableObjects instead of @State: on recent SDKs @State is a
    // macro whose plugin ships only with Xcode, and this must build with
    // just the Command Line Tools (Homebrew).
    @StateObject private var hover = Flag()

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(tailnet.running ? color : Color.secondary.opacity(0.35))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(tailnet.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(detail).font(.system(size: 11)).foregroundStyle(detailColor).lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            if tailnet.running {
                Sparkline(values: store.series(tailnet.name).suffix(40).map { $0 }, color: color)
                    .frame(width: 40, height: 16)
                Text(formatRate(sum(store.rate(tailnet.name))))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
            }
            PillSwitch(isOn: tailnet.enabled, tint: color) {
                store.setEnabled(tailnet.name, !tailnet.enabled)
            }
            .opacity(store.pending.contains(tailnet.name) ? 0.5 : 1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hover.on ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hover.on = $0 }
        .onTapGesture {
            if let u = tailnet.authUrl, !u.isEmpty, let url = URL(string: u) {
                NSWorkspace.shared.open(url)
            } else if tailnet.needsSignature, let cmd = tailnet.lock?.signCommand {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cmd, forType: .string)
            }
        }
        .help(help)
    }

    private func sum(_ r: (rx: Double, tx: Double)) -> Double { r.rx + r.tx }

    private var detail: String {
        if !tailnet.enabled { return "Off" }
        if let u = tailnet.authUrl, !u.isEmpty { return "Needs login · click to sign in" }
        if tailnet.needsSignature { return "Needs signing · click to copy command" }
        if tailnet.problem != nil { return "Error · hover for details" }
        switch tailnet.state {
        case "Running":
            var s = "\(tailnet.online)/\(tailnet.peers) online"
            let routes = tailnet.routes?.count ?? 0
            if routes > 0 { s += " · \(routes) route\(routes == 1 ? "" : "s")" }
            return s
        case "Starting", "NoState", nil, "": return "Connecting…"
        case let st?: return st
        }
    }

    private var detailColor: Color {
        if let u = tailnet.authUrl, !u.isEmpty, tailnet.enabled { return .orange }
        if tailnet.needsSignature, tailnet.enabled { return .orange }
        if tailnet.problem != nil, tailnet.enabled { return .orange }
        return .secondary
    }

    private var help: String {
        var lines = [tailnet.name + (tailnet.suffix.map { " (\($0))" } ?? "")]
        if tailnet.needsSignature, let cmd = tailnet.lock?.signCommand {
            lines.append("This tailnet uses Tailnet Lock. Its devices ignore this one until a signing device runs:")
            lines.append(cmd)
        }
        if let e = tailnet.problem { lines.append(e) }
        if let ips = tailnet.selfIps, !ips.isEmpty { lines.append("this device: " + ips.joined(separator: ", ")) }
        lines += tailnet.routes ?? []
        if let s = store.stats[tailnet.name] {
            lines.append("\(formatBytes(Double(s.rxTotal))) in, \(formatBytes(Double(s.txTotal))) out, \(s.conns) open")
        }
        return lines.joined(separator: "\n")
    }
}

/// The exit node: what's chosen and whether it works. Clicking opens the
/// picker menu.
struct ExitNodeRow: View {
    @ObservedObject var store: Store
    var snapshot = false
    @StateObject private var hover = Flag()

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text("Exit node").font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(detail).font(.system(size: 11)).foregroundStyle(detailColor).lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hover.on ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hover.on = $0 }
        .onTapGesture { if !snapshot { ExitMenu.popUp(store: store) } }
        .opacity(store.exitPending ? 0.5 : 1)
        .help(help)
    }

    private var detail: String {
        if let e = store.exitError { return e }
        guard let x = store.exitNode else { return "None" }
        if !x.active { return x.error ?? "Not available" }
        return x.place + " · " + (x.location == nil ? x.tailnet : x.displayName)
    }

    private var dotColor: Color {
        guard let x = store.exitNode else { return Color.secondary.opacity(0.35) }
        return x.active ? .green : .orange
    }

    private var detailColor: Color {
        if store.exitError != nil || store.exitNode?.active == false { return .orange }
        return .secondary
    }

    private var help: String {
        guard let x = store.exitNode else { return "Off: traffic no tailnet claims goes direct." }
        var lines = ["\(x.fqdn ?? x.node) in \(x.tailnet)"]
        lines.append("Everything no tailnet claims leaves through it; the local network stays direct.")
        lines.append(store.status?.tun != nil ? "Covers every app (TUN mode)." : "Covers only apps using the tailmux proxy.")
        if !x.active { lines.append((x.error ?? "Not available") + ". That traffic is blocked, not sent direct.") }
        return lines.joined(separator: "\n")
    }
}

/// The exit node picker, as a native menu like the official app's: None,
/// your own exit nodes per tailnet, then Mullvad by country and city, each
/// with "Best available".
@MainActor
enum ExitMenu {
    static func popUp(store: Store) {
        menu(store: store).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    static func menu(store: Store) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let catalog = ExitCatalog(store.exitNodes)
        if let x = store.exitNode, !x.active {
            let warn = NSMenuItem(title: x.error ?? "Not available", action: nil, keyEquivalent: "")
            warn.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            warn.isEnabled = false
            m.addItem(warn)
            m.addItem(.separator())
        }
        m.addItem(ActionItem("None", checked: store.exitNode == nil) { store.setExitNode(nil) })
        for g in catalog.own {
            m.addItem(.separator())
            m.addItem(header(g.tailnet))
            for n in g.nodes { m.addItem(item(n, title: n.name + (n.online ? "" : " (offline)"), store: store)) }
        }
        for p in catalog.located {
            m.addItem(.separator())
            m.addItem(header(p.title))
            for c in p.countries {
                let sub = NSMenu()
                sub.autoenablesItems = false
                sub.addItem(best(c.nodes, store: store))
                sub.addItem(.separator())
                // One city: its nodes go straight in the country's menu.
                if c.cities.count == 1 {
                    for n in c.nodes { sub.addItem(item(n, title: n.name, store: store)) }
                }
                for city in c.cities where c.cities.count > 1 {
                    if city.nodes.count == 1 {
                        sub.addItem(item(city.nodes[0], title: city.name, store: store))
                        continue
                    }
                    let cm = NSMenu()
                    cm.autoenablesItems = false
                    cm.addItem(best(city.nodes, store: store))
                    cm.addItem(.separator())
                    for n in city.nodes { cm.addItem(item(n, title: n.name, store: store)) }
                    sub.addItem(parent(city.name, cm, selected: city.nodes.contains(where: \.isSelected)))
                }
                m.addItem(parent(c.title, sub, selected: c.nodes.contains(where: \.isSelected)))
            }
        }
        if catalog.isEmpty {
            let none = NSMenuItem(title: "No device offers itself as an exit node", action: nil, keyEquivalent: "")
            none.isEnabled = false
            m.addItem(none)
        }
        m.addItem(.separator())
        m.addItem(ActionItem("Show All Exit Nodes…") { MainWindowController.shared.show(store: store, page: .exitNode) })
        return m
    }

    private static func item(_ n: ExitNodeInfo, title: String, store: Store) -> NSMenuItem {
        let i = ActionItem(title, checked: n.isSelected) { store.setExitNode(n) }
        i.toolTip = ([n.fqdn] + (n.ips ?? [])).joined(separator: "\n")
        return i
    }

    private static func best(_ nodes: [ExitNodeInfo], store: Store) -> NSMenuItem {
        let n = ExitCatalog.best(nodes)
        let i = ActionItem("Best Available") { if let n { store.setExitNode(n) } }
        i.toolTip = n.map { "Picks \($0.name) now" }
        return i
    }

    private static func parent(_ title: String, _ sub: NSMenu, selected: Bool) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.submenu = sub
        i.state = selected ? .on : .off
        return i
    }

    private static func header(_ title: String) -> NSMenuItem {
        if #available(macOS 14, *) { return .sectionHeader(title: title) }
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, checked: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

struct Sparkline: View {
    var values: [Double]
    var color: Color
    /// The least the full height stands for, so idle chatter stays flat.
    var floor: Double = 1

    var body: some View {
        GeometryReader { geo in
            let peak = max(values.max() ?? 0, floor)
            Path { p in
                guard values.count > 1 else { return }
                for (i, v) in values.enumerated() {
                    let x = geo.size.width * CGFloat(i) / CGFloat(values.count - 1)
                    let y = geo.size.height * (1 - CGFloat(v / peak)) * 0.9 + geo.size.height * 0.05
                    i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        }
    }
}

/// A macOS-style switch drawn in SwiftUI.
struct PillSwitch: View {
    var isOn: Bool
    var tint: Color
    var action: () -> Void

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? tint : Color.primary.opacity(0.15))
            Circle()
                .fill(.white)
                .shadow(color: .black.opacity(0.25), radius: 0.8, y: 0.5)
                .padding(2)
        }
        .frame(width: 30, height: 18)
        .animation(.easeOut(duration: 0.15), value: isOn)
        .contentShape(Capsule())
        .onTapGesture(perform: action)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "on" : "off")
    }
}

struct StartView: View {
    @ObservedObject var service: Service
    var offline: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(offline ? "tailmux isn't running" : "Another copy runs tailmux")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                StartButton(service: service, label: offline ? "Start tailmux" : "Replace")
            }
            if let error = service.error {
                Text(error).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(3)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

struct StartButton: View {
    @ObservedObject var service: Service
    var label = "Start tailmux"

    var body: some View {
        Button(label) { service.install() }
            .buttonStyle(CapsuleButton(prominent: true))
            .disabled(service.starting)
    }
}

final class Flag: ObservableObject {
    @Published var on: Bool
    init(_ on: Bool = false) { self.on = on }
}

struct UpdateBanner: View {
    var info: UpdateInfo
    @ObservedObject var store: Store

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(info.state == "failed" ? Color.orange : Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 6)
            if info.state != "installing" && info.state != "installed" {
                Text(info.state == "failed" ? "Retry" : "Update")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.accentColor))
                    .contentShape(Capsule())
                    .onTapGesture { store.startUpdate() }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
    }

    private var icon: String {
        switch info.state {
        case "installing": return "arrow.triangle.2.circlepath"
        case "failed": return "exclamationmark.triangle"
        default: return "arrow.down.circle"
        }
    }

    private var title: String {
        let v = info.latest ?? "?"
        switch info.state {
        case "installing": return "Updating to \(v)…"
        case "installed": return "Restarting on \(v)…"
        case "failed": return "Update to \(v) failed"
        default: return "tailmux \(v) is available"
        }
    }

    private var detail: String {
        if info.state == "failed" { return info.error ?? "" }
        if info.state == "installing" { return "Homebrew builds it from source; this takes a minute or two." }
        return "You have \(info.current)." + (info.auto ? " It installs itself automatically too." : "")
    }
}

/// "tail" light, "mux" bold.
struct Wordmark: View {
    var size: CGFloat

    var body: some View {
        (Text("tail").font(.system(size: size, weight: .light))
            + Text("mux").font(.system(size: size, weight: .bold)))
            .tracking(-0.2)
    }
}

private func timeLabel(_ secondsAgo: Int) -> String {
    switch -secondsAgo {
    case 0: return "now"
    case let s where s % 60 == 0: return "\(s / 60)m"
    case let s: return "\(s)s"
    }
}

/// A small icon button for the panel header, with a hover highlight.
struct HeaderButton: View {
    var symbol: String
    var help: String
    var action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(hover.on ? Color.primary : Color.secondary)
            .frame(width: 28, height: 28)
            .background(Circle().fill(Color.primary.opacity(hover.on ? 0.1 : 0)))
            .contentShape(Circle())
            .onHover { hover.on = $0 }
            .onTapGesture(perform: action)
            .help(help)
    }
}
