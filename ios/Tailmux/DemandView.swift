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
            Section {
                Toggle("VPN On Demand", isOn: $rules.enabled).accessibilityIdentifier("vpn-on-demand")
            } footer: {
                Text("Always, Only On and Except On pause while you have the VPN off in tailmux. After using another app's VPN, turn tailmux on once to bring all rules back. Saved rules apply on the next VPN connection.")
            }
            if rules.enabled {
                interface("Wi-Fi", $rules.wifi, wifi: true)
                interface("Cellular", $rules.cellular, wifi: false)
                if rules.canDetect {
                    Section("MagicDNS") {
                        Toggle("Detect MagicDNS hostnames", isOn: $rules.detect)
                        Text("On Do Nothing interfaces, a lookup can wake the matching tailnet. Sign in first to learn its suffix. Some apps cache DNS or skip the system resolver.")
                        ForEach(names, id: \.self) { name in
                            LabeledContent(name, value: rules.suffixes[name] ?? "Suffix unknown")
                        }
                    }
                }
                if !valid {
                    Text("Enter Wi-Fi names where required and select a tailnet for each active rule. Detection needs a unique, known suffix.")
                        .foregroundStyle(.red)
                }
                Text("An exit node also keeps its tailnet active. Tailnets woken by DNS stay connected for this session or until the interface changes.")
            }
            if let error = phone.vpnError { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle("VPN On Demand")
        .onAppear {
            rules.suffixes = rules.suffixes.filter { names.contains($0.key) }
            for (name, suffix) in Store.suffixes where names.contains(name) { rules.suffixes[name] = suffix }
        }
        .toolbar {
            Button("Save") {
                Task {
                    await phone.setOnDemand(rules.enabled, rules: rules, paused: rules.enabled && rules.connects && rules.paused == true)
                    if phone.vpnError == nil { dismiss() }
                }
            }.disabled(!valid || phone.savingRules)
        }
    }

    private func interface(_ title: String, _ rule: Binding<DemandRules.Interface>, wifi: Bool) -> some View {
        Section(title) {
            Picker("Connect", selection: rule.action) {
                ForEach(DemandRules.Action.allCases.filter { wifi || !$0.usesNames }, id: \.self) { action in
                    Text(action.rawValue).tag(action)
                }
            }
            if wifi && rule.wrappedValue.action.usesNames {
                TextField("Wi-Fi names, one per line", text: $rules.networks, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            if rule.wrappedValue.action != .never && (rule.wrappedValue.action != .ignore || rules.detect) {
                Toggle("All tailnets", isOn: Binding(
                    get: { rule.wrappedValue.selected == nil },
                    set: { rule.wrappedValue.selected = $0 ? nil : Set(names) }
                ))
                if rule.wrappedValue.selected != nil {
                    ForEach(names, id: \.self) { name in
                        Toggle(name, isOn: Binding(
                            get: { rule.wrappedValue.selected?.contains(name) == true },
                            set: { on in
                                if on { rule.wrappedValue.selected?.insert(name) }
                                else { rule.wrappedValue.selected?.remove(name) }
                            }
                        ))
                    }
                }
            }
        }
    }
}
