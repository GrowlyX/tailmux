import NetworkExtension

struct DemandRules: Codable {
    enum Action: String, Codable, CaseIterable {
        case ignore = "Do Nothing"
        case always = "Always"
        case only = "Only On"
        case except = "Except On"
        case never = "Never"

        var usesNames: Bool { self == .only || self == .except }
        /// Whether a network by itself starts the VPN.
        var connects: Bool { self == .always || usesNames }
    }

    struct Interface: Codable {
        var action = Action.ignore
        // nil follows new tailnets too. An explicit set never expands itself.
        var selected: Set<String>?
    }

    var enabled = false
    var wifi = Interface()
    var cellular = Interface()
    var networks = ""
    var detect = false
    var suffixes: [String: String] = [:]
    /// Leaves out what connects by itself while the user has the VPN off,
    /// since iOS would start it again at once. Optional: rules saved earlier
    /// don't have it.
    var paused: Bool?

    /// Minutes without use after which the tunnel ends itself, where a hostname
    /// can bring it back. Optional for the same reason.
    var idle: Int?

    var connects: Bool { wifi.action.connects || cellular.action.connects }

    var names: [String] {
        networks.components(separatedBy: .newlines).filter { !$0.isEmpty }
    }

    var canDetect: Bool { wifi.action == .ignore || cellular.action == .ignore }

    static func load(_ configuration: NEVPNProtocol?) -> DemandRules {
        guard let proto = configuration as? NETunnelProviderProtocol,
              let data = proto.providerConfiguration?["rules"] as? Data,
              let rules = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return rules
    }

    func domains(_ rule: Interface) -> [String: String] {
        guard detect, rule.action == .ignore else { return [:] }
        var owners: [String: [String]] = [:]
        for (name, suffix) in suffixes where !suffix.isEmpty {
            owners[suffix.lowercased(), default: []].append(name)
        }
        // A shared suffix cannot identify a unique owner.
        return owners.compactMapValues { names in
            guard names.count == 1, rule.selected?.contains(names[0]) != false else { return nil }
            return names[0]
        }
    }

    /// With the kill switch the VPN also starts again wherever these rules
    /// would leave it off, because iOS doesn't always block after a crash.
    func vpnRules(killSwitch: Bool) -> [NEOnDemandRule] {
        func other() -> NEOnDemandRule { killSwitch ? NEOnDemandRuleConnect() : NEOnDemandRuleIgnore() }
        var rules: [NEOnDemandRule] = []
        func append(_ rule: NEOnDemandRule, _ type: NEOnDemandRuleInterfaceType, ssids: [String]? = nil) {
            rule.interfaceTypeMatch = type
            rule.ssidMatch = ssids
            rules.append(rule)
        }
        func add(_ rule: Interface, _ type: NEOnDemandRuleInterfaceType) {
            if paused == true && rule.action.connects { return append(NEOnDemandRuleIgnore(), type) }
            switch rule.action {
            case .always: append(NEOnDemandRuleConnect(), type)
            case .never: append(NEOnDemandRuleDisconnect(), type)
            case .only:
                append(NEOnDemandRuleConnect(), type, ssids: names)
                append(NEOnDemandRuleDisconnect(), type)
            case .except:
                append(NEOnDemandRuleDisconnect(), type, ssids: names)
                append(NEOnDemandRuleConnect(), type)
            case .ignore where killSwitch: append(other(), type)
            case .ignore:
                let suffixes = domains(rule).keys.sorted()
                if suffixes.isEmpty {
                    append(NEOnDemandRuleIgnore(), type)
                } else {
                    let evaluate = NEOnDemandRuleEvaluateConnection()
                    evaluate.connectionRules = [NEEvaluateConnectionRule(matchDomains: suffixes, andAction: .connectIfNeeded)]
                    append(evaluate, type)
                }
            }
        }
        if enabled {
            add(wifi, .wiFi)
            add(cellular, .cellular)
        }
        append(other(), .any)
        return rules
    }
}

extension NETunnelProviderManager {
    /// The kill switch is on: iOS sends everything into the VPN, or nowhere.
    var blocks: Bool { protocolConfiguration?.includeAllNetworks == true }

    /// The user's rules. Turning On Demand off in iOS Settings counts, except
    /// while the kill switch keeps it on for itself.
    var demand: DemandRules {
        var rules = DemandRules.load(protocolConfiguration)
        if !blocks { rules.enabled = isOnDemandEnabled }
        return rules
    }

    /// Puts the rules into the profile, to be saved by the caller.
    func setDemand(_ rules: DemandRules) throws {
        guard let proto = protocolConfiguration as? NETunnelProviderProtocol else { throw CocoaError(.fileReadCorruptFile) }
        var config = proto.providerConfiguration ?? [:]
        config["rules"] = try JSONEncoder().encode(rules)
        proto.providerConfiguration = config
        protocolConfiguration = proto
        let killSwitch = blocks && rules.paused != true
        isOnDemandEnabled = rules.enabled || killSwitch
        onDemandRules = isOnDemandEnabled ? rules.vpnRules(killSwitch: killSwitch) : []
    }
}
