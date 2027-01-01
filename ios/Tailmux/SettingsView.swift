import NetworkExtension
import SwiftUI
import TailmuxCore

struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone
    var pushed = false
    @State private var address = ""
    @State private var invalid = false
    @State private var confirmReset = false

    var body: some View {
        Page(title: "Settings", pushed: pushed) {
            if store.mode == .phone {
                vpnPane
                diagnosticsPane
            } else {
                macPane
            }
            Pane {
                Card {
                    NavigationLink { DataUseView() } label: {
                        HStack {
                            Text("Data use").font(.subheadline).foregroundStyle(Theme.fg)
                            Spacer()
                            Chevron()
                        }
                        .row()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("data-use")
                    Hairline()
                    Button { confirmReset = true } label: {
                        Text("Set up again").font(.subheadline).foregroundStyle(Theme.red).row()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("reset")
                }
            }
            if store.mode == .phone { AppVersion() }
        }
        .onChange(of: phone.vpnConnected) { Task { await store.refresh() } }
        .onAppear { address = store.address }
        .confirmationDialog("Set up tailmux again?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Set up again", role: .destructive) {
                Task {
                    if store.mode == .phone { await phone.reset() }
                    store.forget()
                }
            }
        } message: {
            Text(store.mode == .phone
                 ? "Signs this iPhone out of every tailnet, removes the VPN and starts over."
                 : "Forgets the Mac and starts over.")
        }
    }

    private var vpnPane: some View {
        Pane("VPN") {
            Card {
                if phone.vpnInstalled {
                    VPNToggle()
                    Hairline()
                    NavigationLink { DemandView(rules: phone.rules) } label: {
                        HStack(spacing: 8) {
                            Text("On Demand").font(.subheadline).foregroundStyle(Theme.fg)
                            Spacer()
                            Text(!phone.rules.enabled ? "Off" : phone.onDemand && phone.rules.paused != true ? "On" : "Paused")
                                .font(.footnote).foregroundStyle(Theme.fg2)
                            Chevron()
                        }
                        .row()
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack {
                        SettingLabel("Not installed", "Your tailnets work in tailmux, not in other apps.")
                        Spacer()
                        Button("Install") {
                            Task { if await phone.installVPN() { phone.connectVPN() } }
                        }
                        .buttonStyle(PillButtonStyle(prominent: true))
                        .accessibilityIdentifier("settings-vpn-install")
                    }
                    .row()
                }
                if let e = phone.vpnError {
                    Hairline()
                    Notice(text: e, color: Theme.red)
                }
            }
        }
    }

    private var diagnosticsPane: some View {
        Pane("Diagnostics") {
            Card {
                if !phone.vpnInstalled {
                    ValueRow("Connection", phone.where_)
                    Hairline()
                }
                // With the VPN off there is nothing to measure, and the
                // switch above says that it's off.
                if phone.vpnInstalled ? phone.vpnConnected : phone.inAppRunning {
                    if let error = store.offline {
                        Notice(text: error)
                        Hairline()
                    } else {
                        if let tun = store.status?.tun {
                            ValueRow("Interface", tun.interface)
                            Hairline()
                            ValueRow("Mapped addresses", tun.fakeRange, mono: true)
                            Hairline()
                        }
                        MemoryRow()
                        Hairline()
                    }
                }
                if let error = phone.inAppError {
                    Notice(text: error)
                    Hairline()
                }
                NavigationLink { LogView() } label: {
                    HStack {
                        Text("Log").font(.subheadline).foregroundStyle(Theme.fg)
                        Spacer()
                        Chevron()
                    }
                    .row()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("log")
            }
        }
    }

    private var macPane: some View {
        Pane("Mac") {
            Card {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        TextField("100.64.0.1:1056", text: $address)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .onSubmit(save)
                            .accessibilityIdentifier("address")
                            .field()
                        Button("Connect", action: save)
                            .buttonStyle(PillButtonStyle(prominent: true, size: .field))
                            .disabled(Store.normalize(address) == nil)
                            .accessibilityIdentifier("connect")
                    }
                    if invalid {
                        Text("Enter an IP address and port.").font(.caption).foregroundStyle(Theme.red).padding(.leading, 13)
                    }
                }
                .padding(6)
                Hairline()
                ValueRow("Mode", store.status.map { $0.tun == nil ? "Proxy" : "TUN on \($0.tun!.interface)" } ?? "…")
                Hairline()
                ValueRow("Version", store.offline == nil ? (store.status?.version ?? "…") : "Not reachable")
            }
        }
    }

    private func save() {
        invalid = !store.setAddress(address)
        if !invalid { address = store.address }
    }
}

/// The name and version at the end of Settings. tailmux is part of the app, so
/// this is known also while it isn't running.
private struct AppVersion: View {
    private static let version: String = {
        guard let v = TailmuxVersion() else { return "" }
        defer { free(v) }
        let s = String(cString: v)
        return s.hasPrefix("v") ? String(s.dropFirst()) : s
    }()

    var body: some View {
        VStack(spacing: 2) {
            Wordmark(size: 15)
            Text("Version \(Self.version)").font(.caption).foregroundStyle(Theme.fg2)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .contentShape(Rectangle())
        .contextMenu { CopyButton(Self.version) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("version")
    }
}

/// Turns the phone's VPN on and off.
struct VPNToggle: View {
    @Environment(Phone.self) private var phone

    var body: some View {
        Toggle(isOn: Binding(
            get: { phone.vpnOn },
            set: { $0 ? phone.connectVPN() : phone.disconnectVPN() }
        )) {
            VStack(alignment: .leading, spacing: 1) {
                Text("VPN").font(.subheadline.weight(.medium)).foregroundStyle(Theme.fg)
                SummaryLine()
            }
        }
        .toggleStyle(PillSwitchStyle(tint: Theme.green))
        .accessibilityIdentifier("vpn-toggle")
        .disabled(phone.savingRules)
        .row(minHeight: 48)
    }
}
