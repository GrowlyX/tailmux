import Foundation

/// The exit node list grouped the way the pickers show it: your own
/// devices per tailnet, then located (Mullvad) nodes by country and city.
struct ExitCatalog {
    struct Group: Identifiable {
        var id: String { tailnet }
        var tailnet: String
        var nodes: [ExitNodeInfo]
    }

    struct City: Identifiable {
        var id: String
        var name: String
        var nodes: [ExitNodeInfo]
    }

    struct Country: Identifiable {
        var id: String
        var name: String
        var flag: String
        var cities: [City]
        var nodes: [ExitNodeInfo] { cities.flatMap(\.nodes) }
        var title: String { flag.isEmpty ? name : flag + " " + name }
    }

    struct Provider: Identifiable {
        var id: String { tailnet }
        var tailnet: String
        var title: String
        var countries: [Country]
    }

    var own: [Group] = []
    var located: [Provider] = []

    var isEmpty: Bool { own.isEmpty && located.isEmpty }

    init(_ nodes: [ExitNodeInfo], query: String = "") {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = q.isEmpty ? nodes : nodes.filter { n in
            [n.name, n.fqdn, n.tailnet, n.location?.country ?? "", n.location?.city ?? ""]
                .contains { $0.lowercased().contains(q) }
        }
        for n in shown where n.location == nil {
            if let i = own.firstIndex(where: { $0.tailnet == n.tailnet }) { own[i].nodes.append(n) } else { own.append(Group(tailnet: n.tailnet, nodes: [n])) }
        }
        var tailnets: [String] = []
        for n in shown where n.location != nil && !tailnets.contains(n.tailnet) { tailnets.append(n.tailnet) }
        for t in tailnets {
            let ns = shown.filter { $0.tailnet == t && $0.location != nil }
            var countries: [Country] = []
            for n in ns {
                let l = n.location!
                let country = l.country ?? l.countryCode ?? "Elsewhere"
                let city = l.city ?? l.cityCode ?? country
                if countries.last?.name != country {
                    countries.append(Country(id: t + "/" + country, name: country, flag: l.flag, cities: []))
                }
                let ci = countries.count - 1
                if countries[ci].cities.last?.name == city {
                    countries[ci].cities[countries[ci].cities.count - 1].nodes.append(n)
                } else {
                    countries[ci].cities.append(City(id: countries[ci].id + "/" + city, name: city, nodes: [n]))
                }
            }
            var title = ns.contains(where: \.isMullvad) ? "Mullvad" : "By location"
            if tailnets.count > 1 { title += " · " + t }
            located.append(Provider(tailnet: t, title: title, countries: countries))
        }
    }

    /// The node "Best available" picks: the highest priority among the
    /// online ones. Mullvad nodes may not report presence, so with none
    /// online it's just the highest priority.
    static func best(_ nodes: [ExitNodeInfo]) -> ExitNodeInfo? {
        let pool = nodes.contains(where: \.online) ? nodes.filter(\.online) : nodes
        return pool.max { $0.priority < $1.priority }
    }
}
