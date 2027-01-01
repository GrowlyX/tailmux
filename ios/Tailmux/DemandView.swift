import SwiftUI

struct DemandView: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    @State var rules: DemandRules

    private var names: [String] { PhoneConfig.tailnetNames }
    private var valid: Bool {
        guard rules.enabled else { return true }
        if rules.wifi.action.usesNames && rules.names.isEmpty { return false }
        for rule in [rules.wifi, rules.cellular] where rule.action != .never {
            if rule.action == .ignore && !rules.detect { continue }
            if let chosen = rule.selected, chosen.isDisjoint(with: names) { return false }
            if rule.action == .ignore && rules.domains(rule).isEmpty { return false }
        }
        return true
    }

    var body: some View {
        Form {
            Group {
            Section {
                Toggle("On Demand", isOn: $rules.enabled).accessibilityIdentifier("vpn-on-demand")
            } footer: {
                Text("Connects tailmux by itself. Always, Only On and Except On pause while you have the VPN off in tailmux. After using another app's VPN, turn tailmux on once to bring all rules back.")
            }
            if rules.enabled {
                Section {
                    interface("Wi-Fi", symbol: "wifi", $rules.wifi, wifi: true)
                    interface("Cellular", symbol: "antenna.radiowaves.left.and.right", $rules.cellular, wifi: false)
                } header: {
                    Text("Connect automatically on")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Changes apply the next time the VPN connects. An exit node also keeps its tailnet connected.")
                        if !valid {
                            Text("Enter Wi-Fi names where required and select a tailnet for each active rule. Detection needs a unique, known suffix.")
                                .foregroundStyle(Theme.red)
                        }
                    }
                }
                if rules.canDetect {
                    Section {
                        Toggle("Detect MagicDNS hostnames", isOn: $rules.detect)
                        if rules.detect {
                            ForEach(names, id: \.self) { name in
                                LabeledContent(name, value: rules.suffixes[name] ?? "Sign in first")
                            }
                            Picker("Disconnect when unused", selection: $rules.idle) {
                                Text("Never").tag(Int?.none)
                                ForEach([5, 15, 30], id: \.self) { Text("\($0) minutes").tag(Int?.some($0)) }
                                Text("1 hour").tag(Int?.some(60))
                            }
                            .accessibilityIdentifier("idle")
                        }
                    } header: {
                        Text("MagicDNS")
                    } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Where Do Nothing is selected, looking up a tailnet's hostname connects that tailnet, even after you turned the VPN off. It stays connected until the VPN stops or the network changes. This doesn't work in every app, and the first try may fail.")
                            if rules.detect && rules.idle != nil {
                                Text("When nothing uses your tailnets for that long, the VPN turns off until the next lookup. Until then your other devices can't reach this one. An open connection or an exit node keeps it on.")
                            }
                        }
                    }
                }
            }
            if let error = phone.vpnError { Text(error).foregroundStyle(Theme.red) }
            }
            .listRowBackground(Theme.pane)
        }
        .compactForm()
        .toggleStyle(PillSwitchStyle())
        .navigationTitle("On Demand")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            rules.suffixes = rules.suffixes.filter { names.contains($0.key) }
            for (name, suffix) in Store.suffixes where names.contains(name) { rules.suffixes[name] = suffix }
        }
        .toolbar {
            Button("Save") {
                Task {
                    await phone.setOnDemand(rules.enabled, rules: rules, paused: rules.paused == true && (rules.enabled && rules.connects || phone.blocking))
                    if phone.vpnError == nil { dismiss() }
                }
            }.disabled(!valid || phone.savingRules)
        }
    }

    @ViewBuilder
    private func interface(_ title: String, symbol: String, _ rule: Binding<DemandRules.Interface>, wifi: Bool) -> some View {
        Picker(selection: rule.action) {
            ForEach(DemandRules.Action.allCases.filter { wifi || !$0.usesNames }, id: \.self) { action in
                Text(action.rawValue).tag(action)
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        if wifi && rule.wrappedValue.action.usesNames {
            TextField("Wi-Fi names, one per line", text: $rules.networks, axis: .vertical)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        if rule.wrappedValue.action != .never && (rule.wrappedValue.action != .ignore || rules.detect) {
            NavigationLink {
                DemandTailnetsView(title: title, names: names, selected: rule.selected)
            } label: {
                LabeledContent {
                    Text(summary(rule.wrappedValue.selected))
                } label: {
                    Label { Text("Tailnets") } icon: { Image(systemName: symbol).hidden() }
                }
                .accessibilityLabel("Tailnets on \(title)")
            }
        }
    }

    private func summary(_ selected: Set<String>?) -> String {
        guard let selected else { return "All" }
        let chosen = names.filter(selected.contains)
        return chosen.isEmpty ? "None" : chosen.count > 2 ? "\(chosen.count) of \(names.count)" : chosen.joined(separator: ", ")
    }
}

/// Which tailnets a rule connects. nil is all of them.
private struct DemandTailnetsView: View {
    var title: String
    var names: [String]
    @Binding var selected: Set<String>?

    var body: some View {
        Form {
            Group {
            Section {
                Toggle("All tailnets", isOn: Binding(
                    get: { selected == nil },
                    set: { selected = $0 ? nil : Set(names) }
                ))
            } footer: {
                Text("Includes tailnets you add later.")
            }
            if selected != nil {
                Section {
                    ForEach(names, id: \.self) { name in
                        Toggle(name, isOn: Binding(
                            get: { selected?.contains(name) == true },
                            set: { on in
                                if on { selected?.insert(name) } else { selected?.remove(name) }
                            }
                        ))
                    }
                }
            }
            }
            .listRowBackground(Theme.pane)
        }
        .compactForm()
        .toggleStyle(PillSwitchStyle())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
