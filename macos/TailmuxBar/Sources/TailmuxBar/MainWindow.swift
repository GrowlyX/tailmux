import AppKit
import SwiftUI

/// The full app: sidebar with Overview, Tailnets, Devices, Exit node,
/// Settings, Logs.
struct MainWindow: View {
    @ObservedObject var store: Store
    @ObservedObject var manager: Manager
    @ObservedObject var service = Service.shared

    var body: some View {
        // Reading the safe area lays this out again when the title bar changes.
        GeometryReader { proxy in
            content(toolbarHeight: proxy.safeAreaInsets.top > 0 ? MainWindowController.shared.buttonRowHeight : nil)
        }
        .sheet(isPresented: $manager.showAdd) { AddTailnetSheet(manager: manager) }
    }

    private func content(toolbarHeight: CGFloat?) -> some View {
        VStack(spacing: 0) {
            DashboardToolbar(store: store, manager: manager, height: toolbarHeight ?? DashboardToolbar.minHeight)
            HStack(spacing: Dashboard.gap) {
                Sidebar(store: store, manager: manager)
                    .frame(width: 190)
                    .pane()
                VStack(spacing: Dashboard.gap) {
                    if let offline = store.offline {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("The tailmux service is offline", systemImage: "exclamationmark.triangle")
                                .font(.system(size: 17, weight: .semibold))
                            Text(offline).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                            if let error = service.error { Text(error).font(.callout).foregroundStyle(.orange).lineLimit(3) }
                            StartButton(service: service)
                        }.padding(24).frame(maxWidth: 440).pane()
                    } else if store.status == nil {
                        ProgressView("Connecting to tailmux…")
                    } else {
                        switch manager.page {
                        case .overview: OverviewPage(store: store, manager: manager)
                        case .tailnets: TailnetsPage(store: store, manager: manager)
                        case .devices: DevicesPage(store: store, manager: manager)
                        case .exitNode: ExitNodePage(store: store, manager: manager)
                        case .settings: SettingsPage(store: store, manager: manager)
                        case .logs: LogsPage(manager: manager)
                        }
                    }
                    StatusLine(manager: manager)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding([.horizontal, .bottom], Dashboard.gap)
        }
        .background(Dashboard.canvas)
        .ignoresSafeArea(.container, edges: .top)
    }
}

struct Sidebar: View {
    @ObservedObject var store: Store
    @ObservedObject var manager: Manager

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            group("Network", pages: [.overview, .tailnets, .devices, .exitNode])
            group("System", pages: [.settings, .logs])
            Spacer()
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer")
                VStack(alignment: .leading, spacing: 3) {
                    Text(hostname).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text("tailmux \(store.status?.version ?? "")").font(.system(size: 11)).foregroundStyle(Dashboard.muted)
                }
            }
            .padding(10)
        }
        .padding(.horizontal, 10).padding(.vertical, 16)
    }

    private var hostname: String {
        if let name = manager.config?.config.hostname, !name.isEmpty { return name }
        return Host.current().localizedName ?? "This Mac"
    }

    private func group(_ title: String, pages: [Page]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).fontWeight(.semibold).padding(.leading, 10).padding(.bottom, 6)
            ForEach(pages) { page in
                SidebarRow(page: page, store: store, manager: manager)
            }
        }
    }
}

private struct SidebarRow: View {
    var page: Page
    @ObservedObject var store: Store
    @ObservedObject var manager: Manager
    @StateObject private var hover = Flag()

    var body: some View {
        let selected = manager.page == page
        Button { manager.page = page } label: {
            HStack(spacing: 10) {
                Image(systemName: page.icon).frame(width: 17)
                Text(page.title).fontWeight(selected ? .semibold : .regular)
                Spacer()
                if store.status != nil {
                    if page == .tailnets { Text("\(store.tailnets.count)").font(.caption) }
                    if page == .devices { Text("\(manager.peers.count)").font(.caption) }
                    if page == .exitNode, let node = store.exitNode {
                        Circle().fill(node.active ? Dashboard.green : Color.orange).frame(width: 7, height: 7)
                    }
                }
            }
            .foregroundStyle(selected ? Dashboard.ink : Dashboard.muted)
            .padding(.horizontal, 10).frame(height: 34)
            .background(Capsule().fill(selected ? Dashboard.surface : Color.primary.opacity(hover.on ? 0.03 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover.on = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct StatusLine: View {
    @ObservedObject var manager: Manager

    var body: some View {
        if manager.busy || manager.error != nil || manager.message != nil {
            HStack(spacing: 8) {
                if manager.busy { ProgressView().controlSize(.small) }
                if let e = manager.error {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(e).lineLimit(2)
                } else if let m = manager.message {
                    Text(m).foregroundStyle(.secondary)
                }
                Spacer()
                if !manager.busy {
                    Button { manager.message = nil; manager.error = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).help("Dismiss")
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 20).padding(.vertical, 8)
            .pane()
            .task(id: manager.message) {
                guard let message = manager.message else { return }
                do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
                if manager.message == message { manager.message = nil }
            }
        }
    }
}

struct PageHeader<Trailing: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 21, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 17).padding(.vertical, 12).frame(minHeight: 72).pane()
    }
}

// MARK: Tailnets

final class Pending: ObservableObject {
    enum Kind { case remove, logout }
    @Published var name: String?
    @Published var kind = Kind.remove

    func ask(_ name: String, _ kind: Kind) {
        self.kind = kind
        self.name = name
    }

    var title: String {
        kind == .logout ? "Log out of \(name ?? "")?" : "Remove \(name ?? "")?"
    }
}

struct AddTailnetSheet: View {
    @ObservedObject var manager: Manager

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add a tailnet").font(.system(size: 18, weight: .bold))
            if let url = manager.addedLoginURL {
                Text("Almost there: sign in to this tailnet with the account that owns it.")
                Text(url).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Spacer()
                    Button("Done") { manager.addedLoginURL = nil; manager.showAdd = false }
                    Button("Open login page") { manager.openLogin(url) }.buttonStyle(.borderedProminent)
                }
            } else {
                Form {
                    TextField("Name", text: $manager.newName, prompt: Text("work"))
                    TextField("Control server", text: $manager.newControl, prompt: Text("Tailscale (leave empty) or a Headscale URL"))
                    SecureField("Auth key", text: $manager.newKey, prompt: Text("optional; empty logs in through the browser"))
                }
                .formStyle(.grouped)
                Text("The name is also a DNS suffix: devices become host.name.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if let e = manager.error {
                    Text(e).font(.system(size: 12)).foregroundStyle(.orange)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { manager.showAdd = false }.keyboardShortcut(.cancelAction)
                    Button("Add") { manager.addTailnet() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(manager.newName.trimmingCharacters(in: .whitespaces).isEmpty || manager.busy)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

// MARK: Settings

struct SettingsPage: View {
    @ObservedObject var store: Store
    @ObservedObject var manager: Manager
    @ObservedObject var updater = Updater.shared

    var body: some View {
        VStack(spacing: Dashboard.gap) {
            PageHeader(title: "Settings", subtitle: "Changes to the service apply after a restart.") {
                Button("Save") { manager.saveSettings() }
                    .buttonStyle(CapsuleButton(prominent: true)).disabled(manager.busy)
            }
            if manager.restartPending {
                HStack {
                    Image(systemName: "arrow.clockwise.circle.fill").foregroundStyle(Color.accentColor)
                    Text("Saved. Restart the service to apply your changes.")
                    Spacer()
                    Button("Restart now") { manager.restartService() }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
                .padding(.horizontal, 24)
            }
            Form {
                Section("This device") {
                    TextField("Device name", text: $manager.hostname, prompt: Text("tailmux-\(Host.current().localizedName ?? "mac")"))
                    Text("How this Mac shows up in every tailnet.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Network") {
                    Toggle("TUN mode: reach tailnets from every app", isOn: $manager.tun)
                    Text("Needs the service to run as root. Off leaves only the SOCKS5 and HTTP proxies.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Repair network") { manager.repair() }
                        Text("Re-applies routes and DNS and flushes the DNS cache.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if updater.available {
                    Section("Updates") {
                        Toggle("Install updates automatically", isOn: $updater.automatic)
                        HStack {
                            Text(updateLine).foregroundStyle(.secondary)
                            Spacer()
                            Button("Check now") { updater.check() }
                        }
                    }
                }
                Section("App") {
                    Toggle("Open at login", isOn: Binding(get: { manager.loginItem }, set: { manager.setLoginItem($0) }))
                    HStack {
                        Button("Restart service") { manager.restartService() }
                        Button("Quit menu bar app") { NSApp.terminate(nil) }
                    }
                }
                if let c = manager.config {
                    Section("Files") {
                        LabeledContent("Config") { PathLink(path: c.path) }
                        LabeledContent("State") { PathLink(path: c.stateDir) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .pane()
        }
    }

    private var updateLine: String {
        guard let u = store.status?.update else { return "tailmux \(store.status?.version ?? "")" }
        if u.available { return "tailmux \(u.latest ?? "") is available (you have \(u.current))" }
        return "tailmux \(u.current) is up to date"
    }
}

struct PathLink: View {
    var path: String

    var body: some View {
        HStack(spacing: 6) {
            Text(path).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: { Image(systemName: "arrow.right.circle") }
                .buttonStyle(.borderless).help("Show in Finder")
        }
    }
}

// MARK: Logs

struct LogsPage: View {
    @ObservedObject var manager: Manager
    @StateObject private var filter = Filter()

    final class Filter: ObservableObject {
        @Published var query = ""
    }

    var body: some View {
        let lines = manager.logs.filter { filter.query.isEmpty || $0.localizedCaseInsensitiveContains(filter.query) }
        VStack(spacing: Dashboard.gap) {
            PageHeader(title: "Logs", subtitle: "\(lines.count) entries · Newest at the bottom") {
                FilterField(prompt: "Filter logs", query: $filter.query).frame(width: 180)
                let text = lines.joined(separator: "\n")
                Button { manager.copy(text) } label: {
                    let copied = manager.copied == text
                    Label(copied ? "Copied" : filter.query.isEmpty ? "Copy all" : "Copy filtered", systemImage: copied ? "checkmark" : "doc.on.doc")
                }.buttonStyle(CapsuleButton()).disabled(lines.isEmpty)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            LogLine(line: line).textSelection(.enabled).id(i)
                        }
                        if lines.isEmpty {
                            Text(filter.query.isEmpty ? "Waiting for service activity…" : "No matching entries")
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .padding(16)
                }
                .pane(Dashboard.console)
                .onAppear { if !lines.isEmpty { proxy.scrollTo(lines.count - 1, anchor: .bottom) } }
                .onChange(of: lines) { newLines in
                    if !newLines.isEmpty { proxy.scrollTo(newLines.count - 1, anchor: .bottom) }
                }
            }
        }
    }
}
