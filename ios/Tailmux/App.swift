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
            NavigationStack { DevicesView() }
                .tabItem { Label("Devices", systemImage: "laptopcomputer.and.iphone") }
            NavigationStack { ReachView() }
                .tabItem { Label("Reach", systemImage: "point.3.connected.trianglepath.dotted") }
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(Theme.fg)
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
        Pane {
            VStack(spacing: 6) {
                Text(vpnOff ? "VPN off" : "Can't reach tailmux").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.fg)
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
