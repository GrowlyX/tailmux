/// A transient outage needs a repair, not a new tailnet selection.
struct DemandPath {
    enum Link { case wifi, cellular, other }
    enum Change: Equatable {
        case initial, unchanged, repair, handoff(firstUsable: Bool)
    }

    private var started = false
    private var lastUsable: Link?
    private var offline = false

    mutating func update(_ link: Link?, keepSelection: Bool) -> Change {
        defer {
            started = true
            offline = link == nil
            if let link { lastUsable = link }
        }
        guard started else { return .initial }
        guard let link else { return .unchanged }
        if link == lastUsable { return offline ? .repair : .unchanged }
        if keepSelection && lastUsable != nil { return .repair }
        return .handoff(firstUsable: lastUsable == nil)
    }
}
