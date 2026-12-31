import AppKit
import Foundation
import ServiceManagement
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case overview, tailnets, devices, exitNode = "exit-node", settings, logs
    var id: String { rawValue }

    var title: String { self == .exitNode ? "Exit node" : rawValue.capitalized }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .tailnets: return "circle.grid.3x3.fill"
        case .devices: return "desktopcomputer"
        case .exitNode: return "globe"
        case .settings: return "gearshape"
        case .logs: return "terminal"
        }
    }
}

/// State for the main window. The live status and throughput come from
/// the shared Store; this adds what only the window needs.
@MainActor
final class Manager: ObservableObject {
    @Published var page: Page = .overview
    @Published var peers: [PeerInfo] = []
    @Published var config: ConfigView?
    @Published var logs: [String] = []
    @Published var query = ""
    /// The tailnet the Devices page is narrowed to.
    @Published var deviceTailnet: String?
    /// Tailnets whose offline devices are unfolded on the Devices page.
    @Published var offlineShown: Set<String> = []
    /// What was just copied, for the green check beside it.
    @Published var copied: String?
    @Published var busy = false
    @Published var message: String?
    @Published var error: String?
    @Published var restartPending = false

    // Exit node page.
    @Published var exitQuery = ""
    /// The choice being applied: a node's key, or "" for none.
    @Published var exitPicking: String?

    // Add-tailnet sheet.
    @Published var showAdd = false
    @Published var newName = ""
    @Published var newControl = ""
    @Published var newKey = ""
    @Published var addedLoginURL: String?

    // Settings form.
    @Published var hostname = ""
    @Published var tun = false
    @Published var loginItem = SMAppService.mainApp.status == .enabled

    let store: Store
    private var timer: Timer?

    init(store: Store) {
        self.store = store
    }

    var api: API { store.api }

    func start() {
        Task { await load(resetForm: true) }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.load(resetForm: false) }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func load(resetForm: Bool) async {
        do {
            async let p = api.get("peers", as: [PeerInfo].self)
            async let c = api.get("config", as: ConfigView.self)
            async let l = api.getLogs(300)
            let (peers, config, logs) = try await (p, c, l)
            self.peers = peers
            if resetForm || self.config == nil { fillForm(from: config) }
            self.config = config
            self.logs = logs
            if page == .exitNode { await store.refreshExitNodes() }
        } catch {
            // The Store reports the daemon being down; nothing to add.
        }
    }

    private func fillForm(from c: ConfigView) {
        hostname = c.config.hostname ?? ""
        tun = c.config.tun?.enabled ?? false
    }

    var filteredPeers: [PeerInfo] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let sorted = peers.sorted { ($0.online ? 0 : 1, $0.alias) < ($1.online ? 0 : 1, $1.alias) }
        guard !q.isEmpty else { return sorted }
        return sorted.filter {
            $0.alias.lowercased().contains(q) || ($0.ips ?? []).contains { $0.contains(q) }
        }
    }

    // MARK: actions

    private func run(_ done: String?, _ body: @escaping () async throws -> Void) {
        busy = true
        error = nil
        Task {
            do {
                try await body()
                if let done { message = done }
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
            await store.refresh()
            await load(resetForm: false)
        }
    }

    func addTailnet() {
        let name = newName.trimmingCharacters(in: .whitespaces).lowercased()
        var body: [String: Any] = ["name": name]
        if !newControl.isEmpty { body["control_url"] = newControl }
        if !newKey.isEmpty { body["auth_key"] = newKey }
        run(nil) {
            let data = try await self.api.send("POST", "tailnets", json: body)
            let st = try self.api.decode(data, as: TailnetStatus.self)
            if let url = st.authUrl, !url.isEmpty {
                self.addedLoginURL = url
            } else {
                self.showAdd = false
                self.message = "Joined \(name)."
            }
            self.newName = ""
            self.newControl = ""
            self.newKey = ""
        }
    }

    func remove(_ name: String) {
        run("Removed \(name). This device is signed out of it.") {
            try await self.api.send("DELETE", "tailnets/\(name)")
        }
    }

    func logout(_ name: String) {
        run("Logged out of \(name). Log in again to rejoin.") {
            try await self.api.send("POST", "tailnets/\(name)/logout")
        }
    }

    func setExitNode(_ node: ExitNodeInfo?) {
        guard exitPicking == nil else { return }
        exitPicking = node?.key ?? ""
        error = nil
        Task {
            do {
                try await api.setExitNode(tailnet: node?.tailnet, node: node?.spec)
            } catch {
                self.error = error.localizedDescription
            }
            await store.refresh()
            await store.refreshExitNodes()
            exitPicking = nil
        }
    }

    func saveSettings() {
        run("Saved. Restart the service to apply.") {
            try await self.api.send("PUT", "settings", json: [
                "tun": self.tun, "hostname": self.hostname,
            ])
            self.restartPending = true
        }
    }

    func restartService() {
        run("Restarting the service…") {
            try await self.api.send("POST", "restart")
            self.restartPending = false
        }
    }

    func repair() {
        run("Routes and DNS re-applied, DNS cache flushed.") {
            try await self.api.send("POST", "repair")
        }
    }

    func setLoginItem(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = "Open at login: \(error.localizedDescription)"
        }
        loginItem = SMAppService.mainApp.status == .enabled
    }

    func openLogin(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copied = s
        Task {
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            if copied == s { copied = nil }
        }
    }
}

/// Opens the one main window, creating it on first use. Done by hand
/// (not a SwiftUI Window scene) so it never pops up at launch or login.
@MainActor
final class MainWindowController {
    static let shared = MainWindowController()
    private static let toolbarID = "main"
    private var window: NSWindow?
    private var manager: Manager?

    /// The height of a row at the top of the window that has the window
    /// buttons at its center. The title bar itself can be taller (macOS 27).
    var buttonRowHeight: CGFloat? {
        guard let window, let button = window.standardWindowButton(.closeButton), button.window == window else { return nil }
        return 2 * (window.frame.height - button.convert(button.bounds, to: nil).midY)
    }

    func show(store: Store, page: Page? = nil) {
        if window == nil {
            let m = Manager(store: store)
            manager = m
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 980, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            w.title = "tailmux"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            // An empty toolbar makes macOS move the window buttons down into
            // a taller title bar. The SwiftUI toolbar row centers on them.
            w.toolbar = NSToolbar(identifier: Self.toolbarID)
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.contentMinSize = NSSize(width: 820, height: 520)
            w.contentViewController = NSHostingController(rootView: MainWindow(store: store, manager: m))
            w.center()
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                Task { @MainActor in
                    self.manager?.stop()
                    // Back to a menu-bar-only app once the window is gone.
                    NSApp.setActivationPolicy(.accessory)
                }
            }
            window = w
        }
        if let page { manager?.page = page }
        manager?.start()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
