import SwiftUI

@main
struct TailmuxApp: App {
    @State private var store: Store
    @State private var phone = Phone()
    @Environment(\.scenePhase) private var phase

    init() {
        // UI tests start from a fresh install.
        if CommandLine.arguments.contains("-reset") {
            for k in ["mode", "onboarded", Store.addressKey] { UserDefaults.standard.removeObject(forKey: k) }
            PhoneConfig.erase()
            AdminAccount.remove(nil)
        }
        _store = State(initialValue: Store())
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if store.onboarded {
                    RootView()
                } else {
                    OnboardingView()
                }
            }
            .environment(store)
            .environment(phone)
            .animation(.snappy, value: store.onboarded)
            .task {
                await phone.loadVPN()
                if store.mode == .phone { phone.ensureRunning() }
            }
            .onChange(of: phase, initial: true) { _, p in
                if p == .active {
                    store.start()
                    Task { await phone.reloadVPN() } // a widget or Shortcuts may have changed it
                } else {
                    store.stop()
                }
            }
        }
    }
}

struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone

    /// Whether the kill switch should block now. Nil while tailmux doesn't
    /// say if an exit node is on, or while that changes. Without one, it would
    /// cut off the internet.
    private var shouldBlock: Bool? {
        guard store.mode == .phone, store.offline == nil, store.status != nil, store.exitNodeChanges == 0 else { return nil }
        return phone.killSwitch && store.exitNode != nil
    }

    var body: some View {
        TabView {
            NavigationStack { TailnetsView() }
                .tabItem { Label("Tailnets", systemImage: "circle.grid.3x3.fill") }
            NavigationStack { DevicesView() }
                .tabItem { Label("Devices", systemImage: "laptopcomputer.and.iphone") }
                .badge(store.waitingFiles)
            NavigationStack { ReachView() }
                .tabItem { Label("Reach", systemImage: "point.3.connected.trianglepath.dotted") }
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(Theme.fg)
        // Also for an exit node that went away with its tailnet. Each state is
        // tried once, not again and again when iOS refuses.
        .onChange(of: [shouldBlock, phone.blocking], initial: true) {
            if let on = shouldBlock, on != phone.blocking { Task { await phone.setBlocking(on) } }
        }
        .onAppear {
            store.exitNodeChanged = { [phone] on in
                if store.mode == .phone { await phone.setBlocking(phone.killSwitch && on) }
            }
        }
        .alert("Tailmux", isPresented: Binding(
            get: { store.actionError != nil },
            set: { if !$0 { store.actionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.actionError ?? "")
        }
    }
}

extension Store {
    func color(for tailnet: String) -> Color {
        let i = tailnets.firstIndex(where: { $0.name == tailnet }) ?? 0
        return tailnetColors[i % tailnetColors.count]
    }
}

/// Shown in place of a screen's content while the daemon can't be reached.
struct OfflineView: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone

    private var vpnOff: Bool {
        store.mode == .phone && phone.vpnInstalled && (phone.vpnStatus == .disconnected || phone.vpnStatus == .invalid)
    }

    var body: some View {
        Pane {
            VStack(spacing: 6) {
                Text(vpnOff ? "VPN off" : "Can't reach Tailmux").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.fg)
                Text(reason).font(.footnote).foregroundStyle(Theme.fg2).multilineTextAlignment(.center)
                if vpnOff {
                    Button("Turn on") { phone.connectVPN() }.buttonStyle(PillButtonStyle(prominent: true))
                } else {
                    NavigationLink("Settings") { SettingsView(pushed: true) }.buttonStyle(PillButtonStyle(prominent: true))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 20)
            .padding(.bottom, 13)
            .padding(.horizontal, 16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("offline")
    }

    private var reason: String {
        if vpnOff { return phone.vpnError ?? "Turning it on stops any other VPN." }
        return store.mode == .phone ? "It isn't answering on this iPhone." : "Nothing answered at \(store.address)."
    }
}
