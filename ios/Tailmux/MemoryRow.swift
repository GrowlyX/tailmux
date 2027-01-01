import SwiftUI

/// Memory of the process that runs tailmux. iOS ends a VPN extension that
/// uses too much, so this shows how close it is.
struct MemoryRow: View {
    @Environment(Store.self) private var store
    @State private var memory: MemoryUse?

    var body: some View {
        LabeledContent("Memory", value: memory?.text ?? "…")
            .accessibilityIdentifier("memory")
            .task {
                while !Task.isCancelled {
                    memory = try? await store.api.get("memory", as: MemoryUse.self)
                    try? await Task.sleep(for: .seconds(5))
                }
            }
    }
}

/// phone.Memory in Go.
struct MemoryUse: Decodable {
    var used: UInt64
    var peak: UInt64
    var left: UInt64

    var text: String {
        func mb(_ bytes: UInt64) -> String { "\(Int((Double(bytes) / 1_048_576).rounded())) MB" }
        let use = "\(mb(used)), peak \(mb(peak))"
        return left > 0 ? "\(use), \(mb(left)) left" : use
    }
}
