import SwiftUI

/// The diagnostics log, to read here or to send to someone who can help.
struct LogView: View {
    @State private var text = ""
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: Theme.gap) {
            ScrollView {
                Text(shown)
                    .font(.caption2.monospaced())
                    .foregroundStyle(Color(white: 0.96))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .accessibilityIdentifier("log-text")
            }
            .defaultScrollAnchor(.bottom)
            .overlay {
                if text.isEmpty { Text("Nothing logged yet").font(.footnote).foregroundStyle(Color(white: 0.7)) }
            }
            .background(Theme.console, in: RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
            // What sharing it gives away.
            Text("Names your tailnets and the devices and addresses you connected to. Login links and keys are left out.")
                .font(.caption).foregroundStyle(Theme.fg2)
                .padding(.horizontal, 10)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .background(Theme.bg)
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ShareLink(item: LogExport(text: text), preview: SharePreview("Tailmux log"))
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
