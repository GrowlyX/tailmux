import SwiftUI

struct OnboardingView: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone

    enum Step: Hashable { case welcome, dataUse, mode, firstTailnet, vpn, signIn, mac }
    @State private var step: Step = .welcome
    @State private var back: [Step] = []

    var body: some View {
        ZStack {
            switch step {
            case .welcome: WelcomeStep { go(.dataUse) }
            case .dataUse: DataUseStep { go(.mode) }
            case .mode: ModeStep { m in go(m == .phone ? .firstTailnet : .mac) }
            case .firstTailnet: FirstTailnetStep { go(.vpn) }
            case .vpn: VPNStep { go(.signIn) }
            case .signIn: SignInStep { store.onboarded = true }
            case .mac: MacStep { store.onboarded = true }
            }
        }
        .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)).combined(with: .opacity))
        .background(Theme.bg)
        .overlay(alignment: .topLeading) {
            if let prev = back.last, step != .signIn {
                Button {
                    withAnimation(.snappy) { step = prev; back.removeLast() }
                } label: {
                    Image(systemName: "chevron.left").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.fg)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Back")
                .padding(.leading, 6)
            }
        }
    }

    private func go(_ s: Step) {
        withAnimation(.snappy) {
            back.append(step)
            step = s
        }
    }
}

/// The shared layout of an onboarding page: a title, content, and a
/// primary button pinned to the bottom.
private struct StepPage<Content: View, Footer: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.gap) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.title2.weight(.semibold)).tracking(-0.5).foregroundStyle(Theme.fg)
                            .accessibilityAddTraits(.isHeader)
                        if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(Theme.fg2) }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 52)
                    .padding(.bottom, 8)
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            VStack(spacing: 2) { footer }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }
}

private struct PrimaryButton: View {
    var title: String
    var id: String
    var busy = false
    var disabled = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().controlSize(.small).tint(Theme.bg) }
                Text(title)
            }
        }
        .buttonStyle(PillButtonStyle(prominent: true, size: .wide))
        .disabled(disabled || busy)
        .accessibilityIdentifier(id)
    }
}

// MARK: welcome

private struct WelcomeStep: View {
    var next: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            DotsMark(size: 64)
            Wordmark(size: 36).padding(.top, 14)
            Text("Every tailnet, at once.")
                .font(.subheadline)
                .foregroundStyle(Theme.fg2)
                .padding(.top, 2)
            Spacer()
            PrimaryButton(title: "Get started", id: "get-started", action: next)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }
}

// MARK: data use

private struct DataUseStep: View {
    var next: () -> Void

    var body: some View {
        StepPage(title: "Your data") {
            DataUsePoints()
        } footer: {
            PrimaryButton(title: "Continue", id: "data-use-continue", action: next)
        }
    }
}

// MARK: mode

private struct ModeStep: View {
    @Environment(Store.self) private var store
    var next: (RunMode) -> Void

    var body: some View {
        StepPage(title: "Setup") {
            Pane {
                card(.phone, symbol: "iphone", title: "On this iPhone", text: "A VPN that every app can use.")
                #if targetEnvironment(simulator)
                card(.mac, symbol: "desktopcomputer", title: "On my Mac", text: "Control the Tailmux your Mac runs.")
                #endif
            }
        } footer: {
            EmptyView()
        }
    }

    private func card(_ m: RunMode, symbol: String, title: String, text: String) -> some View {
        Button {
            store.setMode(m)
            next(m)
        } label: {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.body).foregroundStyle(Theme.fg2).frame(width: 24)
                    SettingLabel(title, text)
                    Spacer(minLength: 0)
                    Chevron()
                }
                .row(minHeight: 56)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mode-\(m.rawValue)")
    }
}

// MARK: first tailnet (iPhone)

/// The fields for a tailnet, shared by onboarding and Settings.
struct TailnetFields: View {
    @Binding var draft: TailnetDraft
    @State private var custom = false

    var body: some View {
        Pane {
            Card {
                LabeledField("Name", hint: "web.\(draft.cleanName.isEmpty ? "home" : draft.cleanName) reaches its web device.") {
                    TextField("home", text: $draft.name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("tn-name")
                }
                Hairline()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Login server").font(.footnote.weight(.medium)).foregroundStyle(Theme.fg)
                    Picker("Login server", selection: $custom) {
                        Text("Tailscale").tag(false)
                        Text("Headscale").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("tn-server-kind")
                    .onChange(of: custom) { _, c in if !c { draft.controlURL = "" } }
                    if custom {
                        TextField("https://headscale.example.com", text: $draft.controlURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .accessibilityIdentifier("tn-server")
                            .field()
                        Text("Or another server that works with Tailscale's apps.").font(.caption).foregroundStyle(Theme.fg2)
                    }
                }
                .padding(12)
                Hairline()
                LabeledField("Auth key", hint: "Optional. Without one, you log in with a browser.") {
                    SecureField("tskey-auth-…", text: $draft.authKey)
                        .accessibilityIdentifier("tn-key")
                }
            }
            Card {
                Toggle(isOn: $draft.shieldsUp) { SettingLabel("Shields Up", "Block incoming connections.") }
                    .accessibilityIdentifier("tn-shields")
                    .row()
                Hairline()
                Toggle(isOn: $draft.peerOnly) { SettingLabel("Peers only", "Ignore its subnets and DNS settings.") }
                    .accessibilityIdentifier("tn-peers")
                    .row()
            }
            .toggleStyle(PillSwitchStyle())
        }
        .onAppear { custom = !draft.controlURL.isEmpty }
    }
}

/// A name, its field, and a hint under it.
private struct LabeledField<Content: View>: View {
    var label: String
    var hint: String
    @ViewBuilder var content: Content

    init(_ label: String, hint: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.hint = hint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.footnote.weight(.medium)).foregroundStyle(Theme.fg)
            content.field()
            Text(hint).font(.caption).foregroundStyle(Theme.fg2)
        }
        .padding(12)
    }
}

private struct FirstTailnetStep: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone
    var next: () -> Void
    @State private var draft = TailnetDraft()
    @State private var deviceName = "iphone"
    @State private var error: String?

    var body: some View {
        StepPage(title: "Add tailnet") {
            TailnetFields(draft: $draft)
            Pane {
                Card {
                    LabeledField("Device name", hint: "How this iPhone shows up in each tailnet.") {
                        TextField("iphone", text: $deviceName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("tn-device")
                    }
                }
            }
            if let error { Notice(text: error, color: Theme.red) }
        } footer: {
            PrimaryButton(title: "Add", id: "tn-add", disabled: draft.cleanName.isEmpty, action: add)
        }
    }

    private func add() {
        let host = deviceName.trimmingCharacters(in: .whitespaces).lowercased()
        do {
            try PhoneConfig.create(tailnet: draft, hostname: host.isEmpty ? "iphone" : host)
            next()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: VPN (iPhone)

private struct VPNStep: View {
    @Environment(Phone.self) private var phone
    var next: () -> Void
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        StepPage(title: "Install VPN", subtitle: "So every app can reach your tailnets.") {
            Pane {
                Card {
                    fact("arrow.triangle.branch", "Only tailnet traffic goes through it.")
                    Hairline()
                    fact("hand.raised", "iOS asks you to allow it.")
                    Hairline()
                    fact("exclamationmark.triangle", "It turns off any other VPN, such as the Tailscale app's.")
                }
            }
            if failed, let err = phone.vpnError {
                Pane("Not installed") {
                    Card {
                        Notice(text: err, color: Theme.red)
                        Hairline()
                        Text("You can go on without it. Your tailnets will work in Tailmux, not in other apps.")
                            .font(.footnote).foregroundStyle(Theme.fg2).row()
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("vpn-error")
            }
        } footer: {
            if failed {
                PrimaryButton(title: "Continue", id: "vpn-skip") { next() }
            } else {
                PrimaryButton(title: "Install VPN", id: "vpn-install", busy: busy) {
                    busy = true
                    Task {
                        if await phone.installVPN() {
                            phone.connectVPN()
                            next()
                        } else {
                            failed = true
                        }
                        busy = false
                    }
                }
                Button("Not now") { next() }
                    .font(.subheadline).foregroundStyle(Theme.fg2).frame(minHeight: 44)
                    .accessibilityIdentifier("vpn-later")
            }
        }
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.footnote).foregroundStyle(Theme.fg2).frame(width: 20)
            Text(text).font(.footnote).foregroundStyle(Theme.fg)
        }
        .row(minHeight: 40)
    }
}

// MARK: sign in (iPhone)

private struct SignInStep: View {
    @Environment(Store.self) private var store
    @Environment(Phone.self) private var phone
    @Environment(\.openURL) private var openURL
    var finish: () -> Void
    @State private var adding = false

    var body: some View {
        StepPage(title: "Log in", subtitle: "Each tailnet has its own login.") {
            Pane {
                if store.tailnets.isEmpty {
                    Card {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(store.offline == nil ? "Starting Tailmux…" : "Waiting for Tailmux…")
                                .font(.footnote).foregroundStyle(Theme.fg2)
                        }
                        .row(minHeight: 48)
                    }
                }
                ForEach(store.tailnets) { t in
                    Card {
                        HStack(spacing: 10) {
                            Dot(color: t.running ? store.color(for: t.name) : Color.primary.opacity(0.2))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.name).font(.subheadline.weight(.medium)).foregroundStyle(Theme.fg)
                                Text(t.detail).font(.caption).foregroundStyle(Theme.fg2)
                            }
                            Spacer()
                            if t.running {
                                Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(Theme.green)
                            } else if let url = t.login {
                                Button("Log in") { openURL(url) }.buttonStyle(PillButtonStyle(prominent: true))
                            } else {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .row(minHeight: 48)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("signin-\(t.name)")
                }
                Button { adding = true } label: {
                    Label("Add tailnet", systemImage: "plus").font(.subheadline).foregroundStyle(Theme.fg).row()
                }
                .buttonStyle(.plain)
                .disabled(store.status == nil)
                .accessibilityIdentifier("add-another")
            }
            if phone.vpnInstalled, let e = phone.vpnError {
                Notice(text: "The VPN didn't start: \(e)", color: Theme.red)
                    .accessibilityIdentifier("vpn-stopped")
            }
            if let e = phone.inAppError { Notice(text: e, color: Theme.red) }
        } footer: {
            PrimaryButton(title: store.runningCount > 0 ? "Done" : "Later", id: "finish", action: finish)
        }
        .sheet(isPresented: $adding) { AddTailnetSheet() }
        .onAppear {
            phone.ensureRunning()
            store.start()
        }
    }

}

// MARK: Mac

private struct MacStep: View {
    @Environment(Store.self) private var store
    var finish: () -> Void
    @State private var address = ""
    @State private var checking = false
    @State private var tried = false

    var body: some View {
        StepPage(title: "Connect", subtitle: "The address of Tailmux's API on your Mac.") {
            Pane {
                Card {
                    TextField("100.101.102.103:1056", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("mac-address")
                        .onSubmit(connect)
                        .field()
                        .padding(6)
                    if tried && !checking {
                        Hairline()
                        if let s = store.status {
                            Notice(text: "Found \(s.tailnets.map(\.name).joined(separator: ", "))", color: Theme.green)
                                .accessibilityIdentifier("mac-found")
                        } else {
                            Notice(text: store.offline ?? "Nothing answered there.", color: Theme.red)
                                .accessibilityIdentifier("mac-error")
                        }
                    }
                }
            }
            Text("Set `http` in its config to an address this phone can reach. Anyone who can reach it can control Tailmux.")
                .font(.caption).foregroundStyle(Theme.fg2).padding(.horizontal, 10)
        } footer: {
            if store.status != nil && tried {
                PrimaryButton(title: "Done", id: "finish", action: finish)
            } else {
                PrimaryButton(title: "Connect", id: "mac-connect", busy: checking, disabled: address.isEmpty, action: connect)
            }
        }
        .onAppear {
            if address.isEmpty, let saved = UserDefaults.standard.string(forKey: Store.addressKey) {
                address = saved.replacingOccurrences(of: "http://", with: "")
            }
        }
    }

    private func connect() {
        guard store.setAddress(address) else { return }
        checking = true
        Task {
            await store.refresh()
            tried = true
            checking = false
        }
    }
}

// MARK: adding a tailnet later

struct AddTailnetSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var draft = TailnetDraft()
    @State private var deferredName: String?
    @State private var awaitingLogin = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.gap) {
                    if let name = deferredName {
                        VStack(alignment: .leading, spacing: 8) { deferredSignIn(name) }
                            .font(.footnote)
                            .buttonStyle(PillButtonStyle(prominent: true))
                            .padding(.horizontal, 8)
                    } else {
                        TailnetFields(draft: $draft)
                            .disabled(busy)
                    }
                    if let error { Notice(text: error, color: Theme.red) }
                }
                .padding(10)
            }
            .background(Theme.bg)
            .navigationTitle("Add tailnet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(deferredName == nil ? "Cancel" : "Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else if deferredName == nil {
                        Button("Add", action: add)
                            .disabled(draft.cleanName.isEmpty)
                            .accessibilityIdentifier("sheet-add")
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder private func deferredSignIn(_ name: String) -> some View {
        let node = store.tailnets.first { $0.name == name }
        Text("\(name) saved").font(.subheadline.weight(.semibold))
        if let offline = store.offline {
            Text(offline).foregroundStyle(Theme.fg2)
        } else if let node, node.enabled {
            if let url = node.authUrl.flatMap(URL.init(string:)) {
                Button("Sign in to \(name)") { openURL(url) }
                    .accessibilityIdentifier("deferred-login")
                    .onChange(of: awaitingLogin, initial: true) { _, pending in
                        guard pending else { return }
                        awaitingLogin = false
                        openURL(url)
                    }
            } else if node.needsSignature {
                Text("Waiting for a Tailnet Lock signature. Open the tailnet for signing details.")
            } else if node.running {
                Text("Connected. Save your VPN On Demand rules again to use this tailnet's MagicDNS suffix.")
            } else if let problem = node.problem {
                Text(problem).foregroundStyle(Theme.red)
            } else {
                Text(node.state ?? "Starting…")
            }
        } else {
            Text("Sign-in is deferred because the current VPN rule leaves this tailnet off. You can enable it now without changing your saved rules, or turn it on later in Tailnets.")
                .accessibilityIdentifier("deferred-sign-in")
            Button("Enable and sign in") {
                Task {
                    busy = true
                    error = nil
                    defer { busy = false }
                    do {
                        try await store.api.setEnabled(name, true)
                        awaitingLogin = true
                    } catch {
                        self.error = error.localizedDescription
                    }
                    await store.refresh()
                }
            }
            .disabled(busy)
            .accessibilityIdentifier("deferred-enable")
        }
    }

    private func add() {
        busy = true
        error = nil
        Task {
            switch await store.addTailnet(draft) {
            case .success(let t):
                if t.enabled {
                    if let u = t.authUrl.flatMap(URL.init(string:)) { openURL(u) }
                    dismiss()
                } else {
                    draft = TailnetDraft()
                    deferredName = t.name
                }
            case .failure(let e):
                error = e.localizedDescription
            }
            busy = false
        }
    }
}
