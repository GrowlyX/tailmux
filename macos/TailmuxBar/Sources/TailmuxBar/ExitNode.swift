import SwiftUI

/// The path internet traffic takes, then the ways to change it.
struct ExitNodePage: View {
    @ObservedObject var store: Store
    @ObservedObject var manager: Manager

    // Without exit nodes the search field is gone, and what was typed in it
    // mustn't keep Direct hidden.
    private var searching: Bool { !store.exitNodes.isEmpty && !manager.exitQuery.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let catalog = ExitCatalog(store.exitNodes, query: manager.exitQuery)
        VStack(spacing: Dashboard.gap) {
            PageHeader(title: "Exit node", subtitle: store.status?.tun != nil ? "Applies to every app" : "Applies to apps using the proxy") {
                if !store.exitNodes.isEmpty {
                    FilterField(prompt: "Search devices and places", query: $manager.exitQuery).frame(width: 225)
                }
            }
            ExitPath(store: store, manager: manager)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !searching && (!store.exitNodes.isEmpty || store.exitNode != nil) || !catalog.own.isEmpty {
                        grid(minimum: 215) {
                            if !searching {
                                ExitTile(title: "Direct", selected: store.exitNode == nil, picking: manager.exitPicking == "") {
                                    Image(systemName: "arrow.right").font(.system(size: 15, weight: .medium))
                                } action: { manager.setExitNode(nil) }
                            }
                            ForEach(catalog.own.flatMap(\.nodes), id: \.key) { node in
                                ExitTile(title: node.name, detail: node.online ? node.tailnet : "\(node.tailnet) · offline",
                                         dot: node.online ? tailnetColor(node.tailnet) : .secondary.opacity(0.4),
                                         selected: node.isSelected, picking: manager.exitPicking == node.key) {
                                    OSIcon(os: manager.os(of: node), size: 17)
                                } action: { manager.setExitNode(node) }
                            }
                        }
                    }
                    ForEach(catalog.located) { provider in
                        VStack(alignment: .leading, spacing: 9) {
                            Text(provider.title).font(.system(size: 13, weight: .semibold))
                            grid(minimum: 165) {
                                if searching {
                                    ForEach(provider.countries) { c in
                                        ForEach(c.cities) { PlaceTile(country: c, city: $0, manager: manager) }
                                    }
                                } else {
                                    ForEach(provider.countries) { PlaceTile(country: $0, manager: manager) }
                                }
                            }
                        }
                    }
                    if catalog.isEmpty { empty }
                }
                .padding(14)
            }
            .pane()
        }
    }

    private func grid<C: View>(minimum: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 8)], alignment: .leading, spacing: 8, content: content)
    }

    private func tailnetColor(_ name: String) -> Color {
        Palette.color(store.tailnets.firstIndex { $0.name == name } ?? 0)
    }

    private static let advertise = "tailscale set --advertise-exit-node"

    @ViewBuilder private var empty: some View {
        if store.exitNodes.isEmpty {
            VStack(spacing: 12) {
                Text("No exit nodes yet").font(.system(size: 14, weight: .semibold))
                Text("Run this on a device, then approve it in its tailnet's admin console.").foregroundStyle(Dashboard.muted)
                HStack(spacing: 10) {
                    Text(Self.advertise).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    Button(manager.copied == Self.advertise ? "Copied" : "Copy") { manager.copy(Self.advertise) }
                        .buttonStyle(CapsuleButton(prominent: true))
                }
                .padding(.leading, 14).padding(6).pane(Dashboard.surface, radius: 21)
            }
            .font(.system(size: 12)).frame(maxWidth: .infinity).padding(.vertical, 34)
        } else {
            Text("No matches").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(40)
        }
    }
}

/// This Mac, the exit node if there is one, and the internet, joined by
/// what's between them: grey when direct, green when used, red when blocked.
private struct ExitPath: View {
    @ObservedObject var store: Store
    @ObservedObject var manager: Manager

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 4) {
                stop("This Mac", detail: nil) { Image(systemName: "laptopcomputer").font(.system(size: 25)) }
                if let exit = store.exitNode {
                    PathLine(state: exit.active ? .made : .failed)
                    stop(exit.location?.city ?? exit.location?.country ?? exit.displayName,
                         detail: exit.location?.country ?? exit.tailnet) {
                        if let flag = exit.location?.flag, !flag.isEmpty {
                            Text(flag).font(.system(size: 29))
                        } else {
                            OSIcon(os: manager.os(tailnet: exit.tailnet, name: exit.displayName), size: 25)
                        }
                    }
                    PathLine(state: exit.active ? .made : .idle)
                } else {
                    PathLine(state: .idle)
                }
                stop("Internet", detail: nil) { Image(systemName: "globe").font(.system(size: 25)) }
            }
            if let exit = store.exitNode, !exit.active {
                Label("Blocked: \(exit.error ?? "the exit node isn't available")", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(.orange).lineLimit(2)
            }
        }
        .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 10).frame(maxWidth: .infinity).pane()
    }

    private func stop<I: View>(_ title: String, detail: String?, @ViewBuilder icon: () -> I) -> some View {
        VStack(spacing: 2) {
            icon().frame(height: 34)
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).help(title).padding(.top, 4)
            Text(detail ?? " ").font(.system(size: 11)).foregroundStyle(Dashboard.muted).lineLimit(1)
        }
        .frame(width: 132)
    }
}

private struct PathLine: View {
    enum State { case idle, made, failed }
    var state: State

    var body: some View {
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 17))
                p.addLine(to: CGPoint(x: 1000, y: 17))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 6]))
            .clipped()
            if state != .idle {
                Image(systemName: state == .made ? "checkmark" : "xmark")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 20, height: 20).background(Circle().fill(color))
                    .padding(4).background(Circle().fill(Dashboard.pane))
            }
        }
        .frame(maxWidth: .infinity).frame(height: 34)
        .accessibilityLabel(state == .made ? "connected" : state == .failed ? "blocked" : "direct")
    }

    private var color: Color {
        switch state {
        case .idle: return .secondary.opacity(0.45)
        case .made: return Color(red: 0.13, green: 0.70, blue: 0.40)
        case .failed: return Color(red: 0.93, green: 0.26, blue: 0.27)
        }
    }
}

/// One way out. The one in use has a blue ring and a check.
private struct ExitTile<Icon: View>: View {
    var title: String
    var detail: String?
    var dot: Color?
    var selected: Bool
    var picking: Bool
    @ViewBuilder var icon: Icon
    var action: () -> Void
    @StateObject private var hover = Flag()

    init(title: String, detail: String? = nil, dot: Color? = nil, selected: Bool, picking: Bool,
         @ViewBuilder icon: () -> Icon, action: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.dot = dot
        self.selected = selected
        self.picking = picking
        self.icon = icon()
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                icon.frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if let detail {
                        HStack(spacing: 5) {
                            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
                            Text(detail).font(.system(size: 11)).foregroundStyle(Dashboard.muted).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
                PickMark(selected: selected, picking: picking)
            }
            .padding(.horizontal, 12).frame(height: 50)
            .modifier(TileSurface(selected: selected, hover: hover.on))
        }
        .buttonStyle(.plain).onHover { hover.on = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PickMark: View {
    var selected: Bool
    var picking: Bool

    var body: some View {
        if picking {
            ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 16, height: 16)
        } else if selected {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(Color.accentColor)
        }
    }
}

private struct TileSurface: ViewModifier {
    var selected: Bool
    var hover: Bool

    func body(content: Content) -> some View {
        content.pane(Dashboard.surface, radius: 10)
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(hover ? 0.16 : 0), lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(Rectangle())
    }
}

/// A country, or a city of one while searching. Clicking picks its best
/// server; the chevron lists the rest.
private struct PlaceTile: View {
    var country: ExitCatalog.Country
    var city: ExitCatalog.City?
    @ObservedObject var manager: Manager
    @StateObject private var hover = Flag()

    private var nodes: [ExitNodeInfo] { city?.nodes ?? country.nodes }

    var body: some View {
        let selected = nodes.contains(where: \.isSelected)
        let picking = nodes.contains { $0.key == manager.exitPicking }
        HStack(spacing: 0) {
            Button { if let best = ExitCatalog.best(nodes) { manager.setExitNode(best) } } label: {
                HStack(spacing: 0) {
                    Text(country.flag.isEmpty ? "🌐" : country.flag).font(.system(size: 17)).padding(.trailing, 9)
                    Text(city?.name ?? country.name).font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 2)
                    PickMark(selected: selected, picking: picking)
                }
                .padding(.leading, 11).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(nodes.count == 1 ? nodes[0].name : "Best available in \(city?.name ?? country.name)")
            if nodes.count > 1 {
                Menu { choices } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .frame(width: 28).accessibilityLabel("Cities and servers")
            } else {
                Spacer().frame(width: 11)
            }
        }
        .frame(height: 40)
        .modifier(TileSurface(selected: selected, hover: hover.on))
        .onHover { hover.on = $0 }
    }

    @ViewBuilder private var choices: some View {
        if let city {
            servers(city.nodes)
        } else if country.cities.count == 1 {
            servers(country.nodes)
        } else {
            ForEach(country.cities) { city in
                if city.nodes.count == 1 {
                    Button(city.name) { manager.setExitNode(city.nodes[0]) }
                } else {
                    Menu(city.name) { servers(city.nodes) }
                }
            }
        }
    }

    @ViewBuilder private func servers(_ nodes: [ExitNodeInfo]) -> some View {
        Button("Best available") { if let best = ExitCatalog.best(nodes) { manager.setExitNode(best) } }
        Divider()
        ForEach(nodes, id: \.key) { node in Button(node.name) { manager.setExitNode(node) } }
    }
}

extension Manager {
    func os(tailnet: String, name: String) -> String? {
        peers.first { $0.tailnet == tailnet && $0.name == name }?.os
    }

    func os(of node: ExitNodeInfo) -> String? { os(tailnet: node.tailnet, name: node.name) }
}
