import SwiftUI

// The pieces the admin screens are built from.

/// A pushed admin screen. Pull down to load it again.
struct AdminPage<Content: View>: View {
    @Environment(Admin.self) private var admin
    var title: String
    @ViewBuilder var content: Content
    @State private var visible = false

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Page(title: title, pushed: true) { content }
            .refreshable { admin.reload() }
            .adminAlert(visible: visible)
            .onAppear { visible = true }
            .onDisappear { visible = false }
    }
}

private struct AdminAlert: ViewModifier {
    @Environment(Admin.self) private var admin
    /// Covered screens stay alive. Only the one on top may show the alert.
    var visible: Bool

    func body(content: Content) -> some View {
        content
            .alert("Didn't work", isPresented: Binding(
                get: { visible && admin.error != nil }, set: { if !$0 { admin.error = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(admin.error ?? "")
            }
            .sheet(item: Binding(get: { visible ? admin.secret : nil }, set: { if $0 == nil { admin.secret = nil } })) {
                SecretSheet(secret: $0)
            }
    }
}

extension View {
    func adminAlert(visible: Bool) -> some View { modifier(AdminAlert(visible: visible)) }
}

/// Loads something, and again after each change.
struct Load<Value, Content: View>: View {
    @Environment(Admin.self) private var admin
    var load: (Admin) async throws -> Value
    @ViewBuilder var content: (Value) -> Content
    @State private var value: Value?
    @State private var error: String?

    init(_ load: @escaping (Admin) async throws -> Value, @ViewBuilder content: @escaping (Value) -> Content) {
        self.load = load
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gap) {
            if let error { Pane { Card { Notice(text: error) } } }
            if let value {
                content(value)
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity).padding(40)
            }
        }
        .task(id: admin.revision) {
            do {
                value = try await load(admin)
                error = nil
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { return }
                self.error = Admin.explain(error, admin.api)
            }
        }
    }
}

/// Rows from a list, in one card. Made as they scroll in.
struct Rows<Item: Identifiable, Row: View>: View {
    var items: [Item]
    @ViewBuilder var row: (Item) -> Row

    init(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) {
        self.items = items
        self.row = row
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                VStack(alignment: .leading, spacing: 0) {
                    if i > 0 { Hairline() }
                    row(item)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
    }
}

/// Opens another admin screen.
struct AdminLink<Label: View, Destination: View>: View {
    @Environment(Admin.self) private var admin
    @ViewBuilder var destination: () -> Destination
    @ViewBuilder var label: Label

    var body: some View {
        // A pushed screen doesn't get the environment of the one that opens it.
        NavigationLink { destination().environment(admin) } label: {
            HStack(spacing: 8) {
                label
                Spacer(minLength: 6)
                Chevron()
            }
            .row()
        }
        .buttonStyle(.plain)
    }
}

extension AdminLink where Label == TitleAndNote {
    init(_ title: String, note: String? = nil, value: String? = nil, warn: Bool = false, @ViewBuilder destination: @escaping () -> Destination) {
        self.init(destination: destination) { TitleAndNote(title: title, note: note, value: value, warn: warn) }
    }
}

/// A name, a line under it, and a value at the end.
struct TitleAndNote: View {
    var title: String
    var note: String?
    var value: String?
    var warn = false
    var dot: Color?

    var body: some View {
        HStack(spacing: 10) {
            if let dot { Dot(color: dot) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline).foregroundStyle(Theme.fg)
                if let note, !note.isEmpty { Text(note).font(.caption).foregroundStyle(Theme.fg2).lineLimit(2) }
            }
            if let value, !value.isEmpty {
                Spacer(minLength: 6)
                Text(value).font(.footnote).foregroundStyle(warn ? Theme.orange : Theme.fg2).multilineTextAlignment(.trailing)
            }
        }
        .frame(maxWidth: value == nil ? nil : .infinity, alignment: .leading)
    }
}

/// Small text under a card.
struct Footnote: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(Theme.fg2)
            .padding(.horizontal, 9).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A switch that changes something on the server.
struct AdminSwitch: View {
    @Environment(Admin.self) private var admin
    var title: String
    var why: String?
    var on: Bool
    var id: String?
    var set: (AdminAPI, Bool) async throws -> Void
    /// What was asked for, until the server has answered and the screen has
    /// loaded again.
    @State private var asked: Bool?

    init(_ title: String, _ why: String? = nil, on: Bool, id: String? = nil, set: @escaping (AdminAPI, Bool) async throws -> Void) {
        self.title = title
        self.why = why
        self.on = on
        self.id = id
        self.set = set
    }

    var body: some View {
        Toggle(isOn: Binding(get: { asked ?? on }, set: { v in
            asked = v
            Task {
                if await !admin.run({ try await set($0, v) }) { asked = nil }
                try? await Task.sleep(for: .seconds(3))
                asked = nil // the server kept its own mind
            }
        })) {
            if let why { SettingLabel(title, why) } else { Text(title).font(.subheadline).foregroundStyle(Theme.fg) }
        }
        .toggleStyle(PillSwitchStyle())
        .disabled(admin.busy)
        .onChange(of: on) { asked = nil }
        .accessibilityIdentifier(id ?? title)
        .row()
    }
}

/// A value picked from a menu.
struct AdminChoice: View {
    @Environment(Admin.self) private var admin
    var title: String
    var value: String
    var options: [String]
    var name: (String) -> String = AdminChoices.words
    var set: (AdminAPI, String) async throws -> Void

    var body: some View {
        MenuRow(title: title, options: options, name: name, selection: Binding(get: { value }, set: { v in
            guard v != value else { return }
            Task { await admin.run { try await set($0, v) } }
        }))
        .disabled(admin.busy)
    }
}

/// The same for a form, which saves later.
struct MenuRow: View {
    var title: String
    var options: [String]
    var name: (String) -> String = AdminChoices.words
    @Binding var selection: String

    var body: some View {
        Menu {
            Picker(title, selection: $selection) { ForEach(options, id: \.self) { Text(name($0)).tag($0) } }
        } label: {
            HStack(spacing: 8) {
                Text(title).font(.subheadline).foregroundStyle(Theme.fg)
                Spacer(minLength: 6)
                Text(name(selection)).font(.footnote).foregroundStyle(Theme.fg2)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Theme.fg2.opacity(0.7))
            }
            .row()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(name(selection))
    }
}

/// A text value. Tap it to change it.
struct AdminText: View {
    @Environment(Admin.self) private var admin
    var title: String
    var value: String
    var message = ""
    var keyboard = UIKeyboardType.default
    /// Shown in the row, when it isn't the value itself.
    var shown: String?
    var set: (AdminAPI, String) async throws -> Void
    @State private var editing = false
    @State private var text = ""

    var body: some View {
        Button {
            text = value
            editing = true
        } label: {
            HStack(spacing: 8) {
                TitleAndNote(title: title, value: shown ?? (value.isEmpty ? "None" : value))
                Image(systemName: "pencil").font(.caption2.weight(.semibold)).foregroundStyle(Theme.fg2.opacity(0.7))
            }
            .row()
        }
        .buttonStyle(.plain)
        .disabled(admin.busy)
        .alert(title, isPresented: $editing) {
            TextField(title, text: $text)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if v != value { Task { await admin.run { try await set($0, v) } } }
            }
        } message: {
            Text(message)
        }
    }
}

/// A button that changes something. With a question it asks first.
struct AdminAction: View {
    @Environment(Admin.self) private var admin
    @Environment(\.dismiss) private var dismiss
    var title: String
    var ask: (title: String, message: String)?
    var destructive = false
    /// Leaves the screen afterwards, when what it shows is gone.
    var leaves = false
    var action: (AdminAPI) async throws -> Void
    @State private var asking = false
    @State private var running = false

    init(_ title: String, ask: (title: String, message: String)? = nil, destructive: Bool = false, leaves: Bool = false,
         action: @escaping (AdminAPI) async throws -> Void) {
        self.title = title
        self.ask = ask
        self.destructive = destructive
        self.leaves = leaves
        self.action = action
    }

    var body: some View {
        Button { if ask == nil { go() } else { asking = true } } label: {
            HStack {
                Text(title).font(.subheadline).foregroundStyle(destructive ? Theme.red : Theme.fg)
                Spacer()
                if running { ProgressView().controlSize(.mini) }
            }
            .row()
        }
        .buttonStyle(.plain)
        .disabled(admin.busy)
        .confirmationDialog(ask?.title ?? "", isPresented: $asking, titleVisibility: .visible) {
            Button(title, role: destructive ? .destructive : nil, action: go)
        } message: {
            Text(ask?.message ?? "")
        }
    }

    private func go() {
        running = true
        Task {
            if await admin.run(action), leaves { dismiss() }
            running = false
        }
    }
}

// MARK: forms

/// A sheet that makes or changes something. Errors stay in it, so nothing
/// typed is lost.
struct AdminForm<Content: View>: View {
    @Environment(Admin.self) private var admin
    @Environment(\.dismiss) private var dismiss
    var title: String
    var button: String
    var valid: () -> Bool
    /// Runs on the server. The form closes when it works.
    var save: (Admin) async throws -> Void
    /// What a red button at the end asks, and does.
    var remove: (ask: String, go: (Admin) async throws -> Void)?
    var content: Content
    @State private var removing = false
    @State private var busy = false
    @State private var error: String?
    @State private var closes = false
    @State private var commits = 0
    /// What saving made, when it has to be copied now.
    @State private var made: Admin.Secret?

    init(title: String, button: String = "Save", valid: @autoclosure @escaping () -> Bool = true, save: @escaping (Admin) async throws -> Void,
         remove: (ask: String, go: (Admin) async throws -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.button = button
        self.valid = valid
        self.save = save
        self.remove = remove
        self.content = content()
    }

    var body: some View {
        if let made { SecretSheet(secret: made) } else { form }
    }

    private var form: some View {
        NavigationStack {
            Page(title: title, pushed: true) {
                if let error { Pane { Card { Notice(text: error, color: Theme.red) } } }
                content
                if remove != nil {
                    Pane {
                        Card {
                            Button { removing = true } label: { Text("Delete").font(.subheadline).foregroundStyle(Theme.red).row() }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("form-delete")
                        }
                    }
                }
            }
            .disabled(busy)
            .environment(\.formCloses, closes)
            .environment(\.formCommits, commits)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Closing it while it works could lose a new key, which is shown only once.
                    Button("Cancel") { Task { await close() } }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else {
                        Button(button) { go(save, checks: true) }.disabled(!valid()).accessibilityIdentifier("admin-save")
                    }
                }
            }
        }
        .tint(Theme.fg)
        .interactiveDismissDisabled(busy)
        .confirmationDialog(remove?.ask ?? "", isPresented: $removing, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let remove { go(remove.go) } }
        }
    }

    private func go(_ change: @escaping (Admin) async throws -> Void, checks: Bool = false) {
        busy = true
        error = nil
        commits += 1
        Task {
            do {
                try? await Task.sleep(for: .milliseconds(50)) // see FormList
                if checks, !valid() { throw AdminError(status: 0, message: "Something you typed isn't complete yet.") }
                try await change(admin)
                admin.reload()
                let new = admin.made
                admin.made = nil
                if let new { made = new } else { await close() }
            } catch {
                self.error = Admin.explain(error, admin.api)
                if (error as? AdminError)?.status == 412 { admin.reload() } // for the next try
            }
            busy = false
        }
    }

    private func close() async {
        closes = true
        try? await Task.sleep(for: .milliseconds(50)) // see SecretField
        dismiss()
    }
}

/// A named text field in a form.
struct FormText: View {
    var label: String
    var prompt = ""
    var hint: String?
    var secure = false
    var keyboard = UIKeyboardType.default
    @Binding var text: String

    init(_ label: String, prompt: String = "", hint: String? = nil, secure: Bool = false, keyboard: UIKeyboardType = .default, text: Binding<String>) {
        self.label = label
        self.prompt = prompt
        self.hint = hint
        self.secure = secure
        self.keyboard = keyboard
        _text = text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.footnote.weight(.medium)).foregroundStyle(Theme.fg)
            Group {
                if secure { SecretField(prompt, text: $text) } else { TextField(prompt, text: $text) }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(keyboard)
            .accessibilityIdentifier("field-\(label)")
            .field()
            if let hint { Text(hint).font(.caption).foregroundStyle(Theme.fg2) }
        }
        .padding(12)
    }
}

/// A field for a key. When one goes away with text in it, iOS takes it for a
/// password and offers to save it in Passwords, which syncs. So it's emptied
/// first.
struct SecretField: View {
    @Environment(\.formCloses) private var closes
    var prompt: String
    @Binding var text: String

    init(_ prompt: String, text: Binding<String>) {
        self.prompt = prompt
        _text = text
    }

    var body: some View { SecureField(prompt, text: closes ? .constant("") : $text).textContentType(.oneTimeCode) }
}

private struct FormCloses: EnvironmentKey { static let defaultValue = false }
private struct FormCommits: EnvironmentKey { static let defaultValue = 0 }

extension EnvironmentValues {
    /// Goes up when the form is about to save.
    var formCommits: Int {
        get { self[FormCommits.self] }
        set { self[FormCommits.self] = newValue }
    }

    var formCloses: Bool {
        get { self[FormCloses.self] }
        set { self[FormCloses.self] = newValue }
    }
}

struct FormSwitch: View {
    var title: String
    var why: String?
    @Binding var on: Bool

    init(_ title: String, _ why: String? = nil, on: Binding<Bool>) {
        self.title = title
        self.why = why
        _on = on
    }

    var body: some View {
        Toggle(isOn: $on) {
            if let why { SettingLabel(title, why) } else { Text(title).font(.subheadline).foregroundStyle(Theme.fg) }
        }
        .toggleStyle(PillSwitchStyle())
        .accessibilityIdentifier("switch-\(title)")
        .row()
    }
}

/// A list of short texts in a form: tags, addresses, links.
struct FormList: View {
    var title: String
    var prompt: String
    var prefix = ""
    var hint: String?
    /// To add with one tap.
    var known: [String] = []
    @Binding var items: [String]
    @Environment(\.formCommits) private var commits
    @State private var new = ""

    private var clean: String {
        let s = new.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty || s.hasPrefix(prefix) ? s : prefix + s
    }

    var body: some View {
        Pane(title) {
            Card {
                ForEach(items, id: \.self) { item in
                    HStack {
                        Text(item).font(.footnote.monospaced()).foregroundStyle(Theme.fg)
                        Spacer()
                        Button { items.removeAll { $0 == item } } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(Theme.fg2).frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(item)")
                    }
                    .row(minHeight: 40)
                    Hairline()
                }
                HStack(spacing: 6) {
                    TextField(prompt, text: $new)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                        .accessibilityIdentifier("list-\(title)")
                        .field()
                    Button("Add", action: add)
                        .buttonStyle(PillButtonStyle(size: .field))
                        .disabled(clean.isEmpty || items.contains(clean))
                        .accessibilityIdentifier("add-\(title)")
                }
                .padding(6)
            }
            let more = known.filter { !items.contains($0) }
            if !more.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(more, id: \.self) { t in Button(t) { items.append(t) }.buttonStyle(PillButtonStyle()) }
                    }
                    .padding(.horizontal, 6)
                }
            }
            if let hint { Footnote(hint) }
        }
        // What was typed but not added yet counts too.
        .onChange(of: commits) { add() }
    }

    private func add() {
        let s = clean
        if !s.isEmpty && !items.contains(s) { items.append(s) }
        new = ""
    }
}

/// A list on the server, edited in a sheet.
struct AdminList: View {
    @Environment(Admin.self) private var admin
    var title: String
    var items: [String]
    var prompt: String
    var prefix = ""
    var hint: String?
    var known: [String] = []
    var set: (AdminAPI, [String]) async throws -> Void
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            HStack(spacing: 8) {
                TitleAndNote(title: title, value: items.isEmpty ? "None" : items.joined(separator: "\n"))
                Image(systemName: "pencil").font(.caption2.weight(.semibold)).foregroundStyle(Theme.fg2.opacity(0.7))
            }
            .row()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("edit-\(title)")
        .sheet(isPresented: $editing) {
            ListForm(title: title, prompt: prompt, prefix: prefix, hint: hint, known: known, items: items, set: set).environment(admin)
        }
    }

    private struct ListForm: View {
        var title: String
        var prompt: String
        var prefix: String
        var hint: String?
        var known: [String]
        @State var items: [String]
        var set: (AdminAPI, [String]) async throws -> Void

        var body: some View {
            AdminForm(title: title, save: { try await set($0.api, items) }) {
                FormList(title: title, prompt: prompt, prefix: prefix, hint: hint, known: known, items: $items)
            }
        }
    }
}

/// Lines with a checkmark.
struct CheckRows: View {
    var items: [String]
    var name: (String) -> String = AdminChoices.words
    @Binding var chosen: Set<String>

    var body: some View {
        Card {
            ForEach(Array(items.enumerated()), id: \.element) { i, item in
                if i > 0 { Hairline() }
                Button { chosen.formSymmetricDifference([item]) } label: {
                    HStack {
                        Text(name(item)).font(.subheadline).foregroundStyle(Theme.fg)
                        Spacer()
                        if chosen.contains(item) { Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent) }
                    }
                    .row(minHeight: 40)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen.contains(item) ? .isSelected : [])
            }
        }
    }
}

/// A new key. The server won't show it again.
struct SecretSheet: View {
    @Environment(\.dismiss) private var dismiss
    var secret: Admin.Secret
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Page(title: secret.title, pushed: true) {
                Pane {
                    Card {
                        Text(secret.value).font(.footnote.monospaced()).foregroundStyle(Theme.fg).textSelection(.enabled)
                            .privacySensitive().padding(12)
                            .accessibilityIdentifier("new-secret")
                    }
                    Footnote(secret.note)
                }
                Button(copied ? "Copied" : "Copy") {
                    UIPasteboard.general.copySecret(secret.value)
                    copied = true
                }
                .buttonStyle(PillButtonStyle(prominent: true, size: .wide))
                ShareLink(item: secret.value) { Text("Share") }.buttonStyle(PillButtonStyle(size: .wide))
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Theme.fg)
        .interactiveDismissDisabled(!copied)
    }
}

extension UIPasteboard {
    /// Stays on this iPhone, for ten minutes.
    func copySecret(_ s: String) {
        setItems([["public.utf8-plain-text": s]], options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(600)])
    }
}

// MARK: dates

extension Date {
    /// "3 days ago", "in 2 months".
    var ago: String { formatted(.relative(presentation: .named)) }
    var short: String { formatted(date: .abbreviated, time: .shortened) }
}
