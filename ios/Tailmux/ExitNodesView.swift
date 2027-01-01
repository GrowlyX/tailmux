import SwiftUI

/// The chosen exit node, as a row that opens the list.
struct ExitRow: View {
    @Environment(Store.self) private var store

    var body: some View {
        NavigationLink { ExitNodesView() } label: {
            HStack(spacing: 10) {
                Image(systemName: "globe").font(.footnote).foregroundStyle(Theme.fg2)
                Text("Exit node").font(.subheadline.weight(.medium)).foregroundStyle(Theme.fg)
                Spacer(minLength: 8)
                if let e = store.exitNode {
                    if !e.active { Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.orange) }
                    Text(e.label).font(.footnote).foregroundStyle(e.active ? Theme.fg : Theme.orange)
                } else {
                    Text("Direct").font(.footnote).foregroundStyle(Theme.fg2)
                }
                Chevron()
            }
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .background(Theme.pane, in: RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("exit-node")
    }
}

extension ExitStatus {
    /// A place for Mullvad ("🇸🇪 Stockholm"), else the device's name.
    var label: String {
        guard let l = location, let place = l.city ?? l.country, !place.isEmpty else { return displayName }
        return l.flag.isEmpty ? place : l.flag + " " + place
    }
}

/// The path internet traffic takes, then the ways to change it.
struct ExitNodesView: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone
    @State private var query = ""

    private static let advertise = "tailscale set --advertise-exit-node"

    var body: some View {
        let catalog = ExitCatalog(store.exitNodes, query: query)
        let searching = !store.exitNodes.isEmpty && !query.trimmingCharacters(in: .whitespaces).isEmpty
        Page(title: "Exit node", pushed: true) {
            path
            if store.mode == .phone && phone.vpnInstalled && !searching && (!store.exitNodes.isEmpty || phone.killSwitch) { killSwitch }
            if !store.exitNodes.isEmpty { SearchField(prompt: "Search devices and places", text: $query) }
            if !searching && (!store.exitNodes.isEmpty || store.exitNode != nil) || !catalog.own.isEmpty {
                Pane {
                    grid {
                        if !searching {
                            ExitTile(title: "Direct", selected: store.exitNode == nil && !store.exitNodes.contains(where: \.isSelected)) {
                                Image(systemName: "arrow.right").font(.subheadline.weight(.medium))
                            } action: { store.setExitNode(nil) }
                        }
                        ForEach(catalog.own.flatMap(\.nodes), id: \.key) { n in
                            ExitTile(title: n.name, detail: n.online ? n.tailnet : "Offline",
                                     dot: n.online ? store.color(for: n.tailnet) : Color.primary.opacity(0.2), selected: n.isSelected) {
                                OSIcon(os: store.peer(n.tailnet, n.name)?.os)
                            } action: { store.setExitNode(n) }
                        }
                    }
                }
            }
            ForEach(catalog.located) { provider in
                Pane(provider.title) {
                    grid {
                        ForEach(provider.countries) { c in
                            if searching {
                                ForEach(c.cities) { PlaceTile(country: c, city: $0) }
                            } else {
                                PlaceTile(country: c)
                            }
                        }
                    }
                }
            }
            if store.exitNodes.isEmpty { empty } else if catalog.isEmpty { EmptyNote("No matches") }
        }
    }

    private var path: some View {
        Pane {
            HStack(alignment: .top, spacing: 2) {
                StartStop()
                if let exit = store.exitNode {
                    let active = exit.active && !vpnOff
                    PathLine(state: active ? .made : .failed)
                    PathStop(exit.location?.city ?? exit.location?.country ?? exit.displayName, detail: exit.location?.country ?? exit.tailnet) {
                        if let flag = exit.location?.flag, !flag.isEmpty {
                            Text(flag).font(.system(size: 26))
                        } else {
                            OSIcon(os: store.peer(exit.tailnet, exit.displayName)?.os, size: 23)
                        }
                    }
                    PathLine(state: active ? .made : .idle)
                } else {
                    PathLine(state: .idle)
                }
                PathStop("Internet") { Image(systemName: "globe").font(.system(size: 23)) }
            }
            .padding(.top, 8)
            if vpnOff, store.exitNode != nil {
                Notice(text: phone.vpnError ?? "The VPN is off.")
            } else if let exit = store.exitNode, !exit.active {
                Notice(text: "Blocked: \(exit.error ?? "the exit node isn't available")")
            }
        }
    }

    /// What tailmux said last about the exit node doesn't count then.
    private var vpnOff: Bool { store.mode == .phone && phone.vpnInstalled && !phone.vpnOn }

    private var killSwitch: some View {
        Pane {
            Card {
                Toggle(isOn: Binding(get: { phone.killSwitch }, set: { on in
                    phone.killSwitch = on
                    // Also while the VPN is off, when nobody says what the exit node is.
                    if !on { Task { await phone.setBlocking(false) } }
                })) {
                    SettingLabel("Kill switch", "Blocks the internet while the VPN connects and usually if it crashes. Turning it on or off reconnects the VPN.")
                }
                .toggleStyle(PillSwitchStyle())
                .disabled(phone.savingRules)
                .accessibilityIdentifier("kill-switch")
                .row()
                if phone.killSwitch {
                    Hairline()
                    Notice(text: "Turn it or the VPN off before you update Tailmux. Otherwise this iPhone can stay offline until you restart it.")
                }
            }
            Text("Only while an exit node is on. Your local network still works, and turning the VPN off in Tailmux ends it.")
                .font(.caption).foregroundStyle(Theme.fg2).padding(.horizontal, 9).padding(.bottom, 4)
        }
    }

    private func grid<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: Theme.inset)], spacing: Theme.inset, content: content)
    }

    private var empty: some View {
        Pane {
            VStack(spacing: 6) {
                Text("No exit nodes yet").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.fg)
                Text("Run this on a device, then approve it in its tailnet's admin console.")
                    .font(.footnote).foregroundStyle(Theme.fg2).multilineTextAlignment(.center)
                Text(Self.advertise).font(.caption.monospaced()).foregroundStyle(Theme.fg).textSelection(.enabled).padding(.top, 4)
                Button("Copy") { UIPasteboard.general.string = Self.advertise }.buttonStyle(PillButtonStyle(prominent: true))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .padding(.horizontal, 12)
        }
    }
}

/// One way out. The one in use has a ring and a check.
private struct ExitTile<Icon: View>: View {
    var title: String
    var detail: String?
    var dot: Color?
    var selected: Bool
    @ViewBuilder var icon: Icon
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                icon.frame(width: 22).foregroundStyle(Theme.fg)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline).foregroundStyle(Theme.fg)
                    if let detail {
                        HStack(spacing: 5) {
                            if let dot { Dot(color: dot, size: 6) }
                            Text(detail).font(.caption).foregroundStyle(Theme.fg2)
                        }
                    }
                }
                Spacer(minLength: 0)
                PickMark(selected: selected)
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 46)
            .tile(selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PickMark: View {
    var selected: Bool

    var body: some View {
        if selected {
            Image(systemName: "checkmark.circle.fill").font(.subheadline).foregroundStyle(Theme.accent).accessibilityHidden(true)
        }
    }
}

private extension View {
    func tile(selected: Bool) -> some View {
        background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
    }
}

/// A country, or a city of one while searching. Tapping picks its best
/// server; the chevron lists the rest.
private struct PlaceTile: View {
    @Environment(Store.self) private var store
    var country: ExitCatalog.Country
    var city: ExitCatalog.City?

    private var nodes: [ExitNodeInfo] { city?.nodes ?? country.nodes }

    var body: some View {
        let selected = nodes.contains(where: \.isSelected)
        HStack(spacing: 0) {
            Button { pickBest(nodes) } label: {
                HStack(spacing: 8) {
                    Text(country.flag.isEmpty ? "🌐" : country.flag).font(.subheadline)
                    Text(city?.name ?? country.name).font(.footnote).foregroundStyle(Theme.fg).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    PickMark(selected: selected)
                }
                .padding(.leading, 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if nodes.count > 1 {
                Menu { choices } label: {
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Theme.fg2)
                        .frame(width: 34)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Servers in \(city?.name ?? country.name)")
            } else {
                Spacer().frame(width: 10)
            }
        }
        .frame(height: 42)
        .tile(selected: selected)
    }

    private func pickBest(_ nodes: [ExitNodeInfo]) {
        if let best = ExitCatalog.best(nodes) { store.setExitNode(best) }
    }

    @ViewBuilder private var choices: some View {
        if let city {
            servers(city.nodes)
        } else if country.cities.count == 1 {
            servers(country.nodes)
        } else {
            ForEach(country.cities) { city in
                if city.nodes.count == 1 {
                    Button(city.name) { store.setExitNode(city.nodes[0]) }
                } else {
                    Menu(city.name) { servers(city.nodes) }
                }
            }
        }
    }

    @ViewBuilder private func servers(_ nodes: [ExitNodeInfo]) -> some View {
        Button("Best available") { pickBest(nodes) }
        Divider()
        ForEach(nodes, id: \.key) { n in Button(n.name) { store.setExitNode(n) } }
    }
}
