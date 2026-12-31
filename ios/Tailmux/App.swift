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
                if p == .active { store.start() } else { store.stop() }
            }
        }
    }
}

struct RootView: View {
    @Environment(Store.self) private var store

    var body: some View {
        TabView {
            NavigationStack { TailnetsView() }
                .tabItem { Label("Tailnets", systemImage: "circle.grid.3x3.fill") }
            NavigationStack { DevicesView().brandToolbar() }
                .tabItem { Label("Devices", systemImage: "laptopcomputer.and.iphone") }
            NavigationStack { ReachView().brandToolbar() }
                .tabItem { Label("Reach", systemImage: "point.3.connected.trianglepath.dotted") }
            NavigationStack { SettingsView().brandToolbar() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .alert("tailmux", isPresented: Binding(
            get: { store.actionError != nil },
            set: { if !$0 { store.actionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.actionError ?? "")
        }
    }
}

let tailnetColors: [Color] = [
    Color(red: 0.25, green: 0.52, blue: 0.96),
    Color(red: 0.95, green: 0.55, blue: 0.20),
    Color(red: 0.30, green: 0.73, blue: 0.47),
    Color(red: 0.80, green: 0.35, blue: 0.75),
    Color(red: 0.93, green: 0.36, blue: 0.40),
    Color(red: 0.20, green: 0.70, blue: 0.78),
    Color(red: 0.62, green: 0.50, blue: 0.30),
    Color(red: 0.55, green: 0.55, blue: 0.95),
]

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
        ContentUnavailableView {
            Label(vpnOff ? "The VPN is off" : "Can't reach tailmux", systemImage: "bolt.horizontal.circle")
        } description: {
            if vpnOff {
                Text(phone.vpnError ?? "Turn it on to reach your tailnets. iOS runs one VPN at a time, so this stops any other.")
            } else {
                Text(store.mode == .phone ? "tailmux isn't answering on this iPhone." : "Nothing answered at \(store.address).\n\(store.offline ?? "")")
            }
        } actions: {
            if vpnOff {
                Button("Turn on VPN") { phone.connectVPN() }.buttonStyle(.borderedProminent)
            } else {
                NavigationLink("Settings") { SettingsView() }
            }
        }
        .accessibilityIdentifier("offline")
    }
}
