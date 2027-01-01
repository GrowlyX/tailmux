import SwiftUI

/// The diagnostics log, to read here or to send to someone who can help.
struct LogView: View {
    @State private var text = ""
    @State private var confirmClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Login links and keys are left out. The log names your tailnets and the devices and addresses you connected to. It stays on this iPhone unless you share it.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text(shown)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("log-text")
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
        .overlay {
            if text.isEmpty { ContentUnavailableView("Nothing logged yet", systemImage: "doc.text") }
        }
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ShareLink(item: LogExport(text: text), preview: SharePreview("tailmux log"))
                    .disabled(text.isEmpty)
                    .accessibilityIdentifier("log-share")
                Button("Clear", systemImage: "trash") { confirmClear = true }
                    .disabled(text.isEmpty)
            }
        }
        .confirmationDialog("Clear the log?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                DiagnosticLog.clear()
                text = DiagnosticLog.read()
            }
        }
        .onAppear { text = DiagnosticLog.read() }
        .refreshable { text = DiagnosticLog.read() }
    }

    /// The end of the log. Laying out all of it as one text is slow.
    private var shown: String {
        text.split(separator: "\n", omittingEmptySubsequences: false).suffix(500).joined(separator: "\n")
    }
}

/// The whole log as a text file.
private struct LogExport: Transferable {
    var text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { Data($0.text.utf8) }
            .suggestedFileName("tailmux-log.txt")
    }
}
