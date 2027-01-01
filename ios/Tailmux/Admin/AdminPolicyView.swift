import SwiftUI
import UIKit

/// The policy file as text: an editor, what changed, and which rules apply
/// to someone.
struct AdminPolicyView: View {
    @Environment(Admin.self) private var admin
    @Environment(\.dismiss) private var dismiss
    @State private var saved: AdminPolicy?
    @State private var text = ""
    @State private var problem: String?
    @State private var note: String?
    @State private var loadError: String?
    @State private var busy = false
    @State private var conflict = false
    @State private var discarding = false
    @State private var confirming = false
    @State private var tab = Tab.file

    private enum Tab: String { case file = "Edit file", changes = "Changes", rules = "Rules" }

    private var changed: Bool { saved.map { $0.text != text } ?? false }

    var body: some View {
        VStack(spacing: Theme.gap) {
            if let loadError {
                Pane { Card { Notice(text: loadError) } }.padding(.horizontal, 10)
                Spacer()
            } else if saved == nil {
                Spacer(); ProgressView(); Spacer()
            } else {
                if let problem { banner(problem, Theme.red) } else if let note { banner(note, Theme.green) }
                Picker("Show", selection: $tab) {
                    Text(Tab.file.rawValue).tag(Tab.file)
                    Text(Tab.changes.rawValue).tag(Tab.changes)
                    if admin.api.isTailscale { Text(Tab.rules.rawValue).tag(Tab.rules) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 10)
                switch tab {
                case .file:
                    CodeEditor(text: $text, editable: !busy)
                        .background(Theme.pane, in: RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
                        .padding(.horizontal, 10)
                    Button("Check") { run { await check() } }
                        .buttonStyle(PillButtonStyle(size: .wide))
                        .disabled(busy)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                case .changes: PolicyChanges(old: saved?.text ?? "", new: text)
                case .rules: PolicyRules(text: text)
                }
            }
        }
        .background(Theme.bg)
        .navigationTitle("JSON editor")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(changed)
        .toolbar {
            if changed {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { discarding = true }.disabled(busy) }
            }
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() } else {
                    Button("Save") { confirming = true }.disabled(!changed).accessibilityIdentifier("policy-save")
                }
            }
        }
        .task { if saved == nil { await load() } }
        .onChange(of: text) { note = nil }
        .confirmationDialog("Save the policy file?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Save") { run { await save() } }
        } message: {
            Text("It applies to every device right away.")
        }
        .confirmationDialog("Discard your changes?", isPresented: $discarding, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .confirmationDialog("Someone else changed the file", isPresented: $conflict, titleVisibility: .visible) {
            Button("Load theirs", role: .destructive) { run { await load() } }
            Button("Save mine over it", role: .destructive) {
                run { await save(overwrite: true) }
            }
        } message: {
            Text("It's not the file you started from anymore.")
        }
    }

    private func banner(_ s: String, _ color: Color) -> some View {
        ScrollView { Text(s).font(.footnote).foregroundStyle(color).textSelection(.enabled).row(minHeight: 36) }
            .frame(maxHeight: 130)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.pane, in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
            .padding(.horizontal, 10)
            .accessibilityIdentifier("policy-result")
    }

    private func run(_ f: @escaping () async -> Void) {
        busy = true
        Task { await f(); busy = false }
    }

    private func load() async {
        do {
            let p = try await admin.api.policy()
            saved = p
            text = p.text
            problem = nil
            loadError = nil
        } catch { loadError = Admin.explain(error, admin.api) }
    }

    private func check() async {
        do {
            problem = try await admin.api.checkPolicy(text)
            note = problem == nil ? "No problems found." : nil
        } catch { problem = Admin.explain(error, admin.api) }
    }

    private func save(overwrite: Bool = false) async {
        guard let saved else { return }
        do {
            if overwrite { try await admin.api.setPolicy(AdminPolicy(text: text, etag: nil)) } else { try await admin.api.replace(saved, with: text) }
            await load() // for the new ETag
            note = "Saved."
            admin.reload()
        } catch let e as AdminError where e.status == 412 {
            conflict = true
        } catch { problem = Admin.explain(error, admin.api) }
    }
}

/// What saving would change, line by line.
private struct PolicyChanges: View {
    var old: String
    var new: String

    var body: some View {
        let lines = LineDiff.lines(from: old, to: new)
        ScrollView {
            if lines.isEmpty { EmptyNote("No changes") } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { l in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(l.kind == .gap ? "" : "\(l.number)").foregroundStyle(Theme.fg2).frame(width: 34, alignment: .trailing)
                            Text(l.kind == .added ? "+" : l.kind == .removed ? "-" : " ")
                            Text(l.text.isEmpty ? " " : l.text).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .foregroundStyle(l.kind == .gap ? Theme.fg2 : Theme.fg)
                        .padding(.trailing, 8).padding(.vertical, 2)
                        .background(l.kind == .added ? Theme.green.opacity(0.16) : l.kind == .removed ? Theme.red.opacity(0.16) : .clear)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel((l.kind == .added ? "Added: " : l.kind == .removed ? "Removed: " : "") + l.text)
                    }
                }
                .font(.caption.monospaced())
                .padding(.vertical, 8)
            }
        }
        .background(Theme.pane, in: RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
        .padding(.horizontal, 10).padding(.bottom, 8)
    }
}

/// Which rules apply to someone, in the file as it is in the editor.
private struct PolicyRules: View {
    @Environment(Admin.self) private var admin
    var text: String
    @State private var what = ""
    @State private var matches: [AdminPolicyMatch]?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.gap) {
                Pane {
                    Card {
                        FormText("User or destination", prompt: "ann@example.com or 10.0.0.1:443", hint: "Shows the rules that apply, with your unsaved changes.", keyboard: .emailAddress, text: $what)
                        Hairline()
                        Button(action: go) { HStack { Text("Show rules").font(.subheadline).foregroundStyle(Theme.fg); Spacer(); if busy { ProgressView().controlSize(.mini) } }.row() }
                            .buttonStyle(.plain)
                            .disabled(busy || what.isEmpty)
                    }
                }
                if let error { Pane { Card { Notice(text: error, color: Theme.red) } } }
                if let matches {
                    if matches.isEmpty { Pane { EmptyNote("No rule applies") } }
                    ForEach(Array(matches.enumerated()), id: \.offset) { _, m in
                        Pane(m.lineNumber.map { "Line \($0)" }) {
                            Card {
                                ValueRow("From", (m.users ?? []).joined(separator: "\n"))
                                Hairline()
                                ValueRow("To", (m.ports ?? []).joined(separator: "\n"))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func go() {
        busy = true
        error = nil
        Task {
            do { matches = try await admin.api.previewPolicy(text, for: what.trimmingCharacters(in: .whitespaces)) } catch {
                matches = nil
                self.error = Admin.explain(error, admin.api)
            }
            busy = false
        }
    }
}
