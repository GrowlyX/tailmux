// Run with swiftc TailmuxTunnel/DemandPath.swift scripts/test-demand-path.swift -o build/test-path && build/test-path
@main
enum DemandPathTests {
    static func main() {
        var path = DemandPath()
        precondition(path.update(.wifi, keepSelection: false) == .initial)
        precondition(path.update(nil, keepSelection: false) == .unchanged)
        precondition(path.update(.wifi, keepSelection: false) == .repair)
        precondition(path.update(.wifi, keepSelection: false) == .unchanged)
        precondition(path.update(.cellular, keepSelection: false) == .handoff(firstUsable: false))
        precondition(path.update(.wifi, keepSelection: true) == .repair)
        precondition(path.update(.cellular, keepSelection: false) == .handoff(firstUsable: false))

        var offline = DemandPath()
        precondition(offline.update(nil, keepSelection: true) == .initial)
        precondition(offline.update(nil, keepSelection: true) == .unchanged)
        precondition(offline.update(.wifi, keepSelection: true) == .handoff(firstUsable: true))
    }
}
