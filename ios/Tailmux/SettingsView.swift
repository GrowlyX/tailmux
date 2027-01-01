import NetworkExtension
import SwiftUI

struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone
    @State private var address = ""
    @State private var invalid = false
    @State private var adding = false
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Tailnets live", value: store.mode == .phone ? "On this iPhone" : "On a Mac")
                    .accessibilityIdentifier("mode")
                LabeledContent("tailmux", value: store.offline == nil ? (store.status?.version ?? "…") : "Not reachable")
                    .accessibilityIdentifier("daemon-state")
            }

            if store.mode == .phone {
                vpnSection
                tailnetsSection
                Section("Diagnostics") {
                    LabeledContent("Connection", value: phone.where_)
                    LabeledContent("Connected tailnets", value: "\(store.runningCount) of \(store.tailnets.count)")
                    if let tun = store.status?.tun {
                        LabeledContent("Interface", value: tun.interface)
                        LabeledContent("Mapped addresses", value: tun.fakeRange)
                    }
                    if let error = phone.inAppError ?? store.offline {
                        Text(error).foregroundStyle(.secondary)
                    }
                    Button("Refresh status") { Task { await store.refresh() } }
                    NavigationLink("Log") { LogView() }
                        .accessibilityIdentifier("log")
                }
            } else {
                macSection
            }

            Section {
                Button("Set up again", role: .destructive) { confirmReset = true }
                    .accessibilityIdentifier("reset")
            } footer: {
                Text(store.mode == .phone
                     ? "Signs this iPhone out of every tailnet, removes the VPN and starts over."
                     : "Forgets the Mac and starts over.")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { address = store.address }
        .sheet(isPresented: $adding) { AddTailnetSheet() }
        .confirmationDialog("Set up tailmux again?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Set up again", role: .destructive) {
                Task {
                    if store.mode == .phone { await phone.reset() }
                    store.forget()
                }
            }
        }
    }

    @ViewBuilder private var vpnSection: some View {
        Section {
            if phone.vpnInstalled {
                Toggle(isOn: Binding(
                    get: { phone.vpnStatus == .connected || phone.vpnStatus == .connecting || phone.vpnStatus == .reasserting },
                    set: { $0 ? phone.connectVPN() : phone.disconnectVPN() }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("VPN")
                        Text(phone.where_).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("vpn-toggle")
                .disabled(phone.savingRules)
                NavigationLink {
                    DemandView(rules: phone.rules)
                } label: {
                    LabeledContent("VPN On Demand", value: !phone.rules.enabled ? "Off" : phone.onDemand && phone.rules.paused != true ? "On" : "Paused")
                }
            } else {
                Button("Install VPN") {
                    Task { if await phone.installVPN() { phone.connectVPN() } }
                }
                .accessibilityIdentifier("settings-vpn-install")
                LabeledContent("Running", value: phone.where_)
            }
            if let e = phone.vpnError {
                Text(e).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("VPN")
        } footer: {
            if !phone.vpnInstalled {
                Text("Without the VPN, tailmux runs inside this app: your tailnets work in tailmux, not in other apps.")
            }
        }
    }

    @ViewBuilder private var tailnetsSection: some View {
        Section {
            ForEach(store.tailnets) { t in
                NavigationLink { TailnetDetailView(name: t.name) } label: {
                    HStack {
                        Circle().fill(store.color(for: t.name)).frame(width: 8, height: 8)
                        VStack(alignment: .leading) {
                            Text(t.name)
                            let policy = PhoneConfig.record(t.name)
                            if !policy.isEmpty {
                                Text([policy["shields_up"] as? Bool == true ? "Shields Up" : "Shields off",
                                      policy["peer_only"] as? Bool == true ? "Peers only" : "Subnet routes allowed"]
                                    .joined(separator: " • "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if t.needsSignature { Text("Waiting for Tailnet Lock signature").font(.caption) }
                        }
                    }
                }
            }
            .onDelete { idx in
                let names = idx.map { store.tailnets[$0].name }
                Task { for n in names { await store.removeTailnet(n) } }
            }
            Button {
                adding = true
            } label: {
                Label("Add a tailnet", systemImage: "plus")
            }
            .disabled(store.status == nil)
            .accessibilityIdentifier("settings-add-tailnet")
        } header: {
            Text("Tailnets")
        } footer: {
            Text("Open a tailnet to change its policies. Swipe to remove it and sign out.")
        }
    }

    @ViewBuilder private var macSection: some View {
        Section {
            TextField("100.64.0.1:1056", text: $address)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .onSubmit(save)
                .accessibilityIdentifier("address")
            Button("Connect", action: save).accessibilityIdentifier("connect")
            if invalid { Text("That isn't an address.").foregroundStyle(.red) }
            if let tun = store.status?.tun {
                LabeledContent("TUN", value: tun.interface)
            } else if store.status != nil {
                LabeledContent("Mode", value: "Proxy")
            }
        } header: {
            Text("Mac")
        } footer: {
            Text("The daemon's `http` address. Use an IP address: the API turns away host names.")
        }
    }

    private func save() {
        invalid = !store.setAddress(address)
        if !invalid { address = store.address }
    }
}
