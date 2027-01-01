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
        .overlay(alignment: .topLeading) {
            if let prev = back.last, step != .signIn {
                Button {
                    withAnimation(.snappy) { step = prev; back.removeLast() }
                } label: {
                    Image(systemName: "chevron.left").font(.title3.weight(.semibold)).padding(12)
                }
                .accessibilityLabel("Back")
                .padding(.leading, 8)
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

/// The shared layout of an onboarding page: a header, content, and a
/// primary button pinned to the bottom.
private struct StepPage<Content: View, Footer: View>: View {
    var symbol: String?
    var title: String
    var subtitle: String
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 40, weight: .medium))
                            .foregroundStyle(.tint)
                            .padding(.top, 56)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(title).font(.largeTitle.bold())
                        Text(subtitle).font(.body).foregroundStyle(.secondary)
                    }
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            VStack(spacing: 10) { footer }
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
        }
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
            HStack {
                if busy { ProgressView().tint(.white) }
                Text(title).font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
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
            DotsMark(size: 132)
                .shadow(color: .black.opacity(0.25), radius: 20, y: 10)
            Wordmark(size: 48).padding(.top, 22)
            Text("Every tailnet, at once.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 18) {
                Feature(symbol: "circle.grid.3x3.fill", title: "Join all your tailnets",
                        text: "Work, home, a client's Headscale: on together, each with its own login.")
                Feature(symbol: "character.cursor.ibeam", title: "Names just work",
                        text: "db.home, grafana.work and every MagicDNS name, side by side.")
                Feature(symbol: "arrow.triangle.branch", title: "Overlaps stay apart",
                        text: "Two tailnets can use the same IPs. tailmux sends each connection to the right one.")
            }
            .padding(.top, 36)
            .padding(.horizontal, 32)
            Spacer()
            PrimaryButton(title: "Get started", id: "get-started", action: next)
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
        }
    }

    struct Feature: View {
        var symbol: String
        var title: String
        var text: String

        var body: some View {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(text).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: data use

private struct DataUseStep: View {
    var next: () -> Void

    var body: some View {
        StepPage(symbol: "hand.raised.fill", title: "Your data",
                 subtitle: "What tailmux does with it, before you set anything up.") {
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
        StepPage(symbol: nil, title: "Where are your tailnets?", subtitle: "You can change this later in Settings.") {
            VStack(spacing: 14) {
                card(.phone, symbol: "iphone", title: "On this iPhone",
                     text: "tailmux joins each tailnet from this phone and runs as a VPN, so every app can reach them.")
                #if targetEnvironment(simulator)
                card(.mac, symbol: "desktopcomputer", title: "On my Mac",
                     text: "Your Mac already runs tailmux. See its tailnets and switch them from here.")
                #endif
            }
            .padding(.top, 8)
        } footer: {
            EmptyView()
        }
        .padding(.top, 40)
    }

    private func card(_ m: RunMode, symbol: String, title: String, text: String) -> some View {
        Button {
            store.setMode(m)
            next(m)
        } label: {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: symbol)
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(18)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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
        VStack(alignment: .leading, spacing: 14) {
            field("Name", hint: "Used in names like web.\(draft.cleanName.isEmpty ? "home" : draft.cleanName)") {
                TextField("home", text: $draft.name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("tn-name")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Login server").font(.subheadline.weight(.medium))
                Picker("Login server", selection: $custom) {
                    Text("Tailscale").tag(false)
                    Text("Custom").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("tn-server-kind")
                .onChange(of: custom) { _, c in if !c { draft.controlURL = "" } }
                if custom {
                    TextField("https://headscale.example.com", text: $draft.controlURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .padding(12)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("tn-server")
                }
            }
            Toggle("Shields Up", isOn: $draft.shieldsUp)
                .accessibilityIdentifier("tn-shields")
            Text("Block incoming connections from this tailnet. You can still connect to peers.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Peers only", isOn: $draft.peerOnly)
                .accessibilityIdentifier("tn-peers")
            Text("Ignore advertised subnets and DNS settings. Peer names still work.")
                .font(.caption).foregroundStyle(.secondary)
            field("Auth key (optional)", hint: "Without one, you sign in with a browser.") {
                SecureField("tskey-auth-…", text: $draft.authKey)
                    .accessibilityIdentifier("tn-key")
            }
        }
        .onAppear { custom = !draft.controlURL.isEmpty }
    }

    private func field(_ label: String, hint: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline.weight(.medium))
            content()
                .padding(12)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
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
        StepPage(symbol: "plus.circle.fill", title: "Add a tailnet",
                 subtitle: "Start with one. You can add the rest once it's running.") {
            TailnetFields(draft: $draft)
            VStack(alignment: .leading, spacing: 6) {
                Text("This iPhone's name").font(.subheadline.weight(.medium))
                TextField("iphone", text: $deviceName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(12)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("tn-device")
                Text("How it shows up in each tailnet's device list.").font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        } footer: {
            PrimaryButton(title: "Add tailnet", id: "tn-add", disabled: draft.cleanName.isEmpty, action: add)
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
        StepPage(symbol: "lock.shield.fill", title: "Install the VPN",
                 subtitle: "tailmux runs as a VPN, so Safari, ssh apps and everything else can reach your tailnets.") {
            VStack(alignment: .leading, spacing: 14) {
                Bullet(symbol: "checkmark.shield", text: "Only tailnet traffic goes through it. The rest of the internet stays direct, unless you pick an exit node.")
                Bullet(symbol: "hand.raised", text: "iOS will ask you to allow adding a VPN configuration.")
                Bullet(symbol: "exclamationmark.triangle", text: "iOS runs one VPN at a time. Turning tailmux on turns the Tailscale app's VPN off, and the other way round.")
            }
            if failed, let err = phone.vpnError {
                VStack(alignment: .leading, spacing: 8) {
                    Label("The VPN couldn't be installed", systemImage: "xmark.octagon.fill")
                        .font(.headline).foregroundStyle(.red)
                    Text(err).font(.callout)
                    Text("You can still go on. tailmux will run inside this app: the tailnets work in tailmux itself, but not in other apps.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding(14)
                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("vpn-error")
            }
        } footer: {
            if failed {
                PrimaryButton(title: "Continue without VPN", id: "vpn-skip") { next() }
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
                Button("Not now") { next() }.accessibilityIdentifier("vpn-later")
            }
        }
    }

    struct Bullet: View {
        var symbol: String
        var text: String
        var body: some View {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).foregroundStyle(.tint).frame(width: 24)
                Text(text).font(.subheadline)
            }
        }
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
        StepPage(symbol: "person.badge.key.fill", title: "Sign in",
                 subtitle: "Each tailnet has its own login. tailmux notices when you've signed in.") {
            VStack(spacing: 10) {
                if store.tailnets.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(store.offline == nil ? "Starting tailmux…" : "Waiting for tailmux…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
                }
                ForEach(store.tailnets) { t in
                    HStack(spacing: 12) {
                        Circle().fill(t.running ? store.color(for: t.name) : Color.secondary.opacity(0.3)).frame(width: 12, height: 12)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.name).font(.headline)
                            Text(state(t)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if t.running {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
                        } else if let url = t.authUrl.flatMap(URL.init(string:)) {
                            Button("Sign in") { openURL(url) }.buttonStyle(.bordered)
                        } else {
                            ProgressView()
                        }
                    }
                    .padding(16)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("signin-\(t.name)")
                }
                Button {
                    adding = true
                } label: {
                    Label("Add another tailnet", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
                }
                .disabled(store.status == nil)
                .accessibilityIdentifier("add-another")
            }
            if phone.vpnInstalled, let e = phone.vpnError {
                Text("The VPN didn't start: \(e)").font(.callout).foregroundStyle(.red)
                    .accessibilityIdentifier("vpn-stopped")
            }
            if let e = phone.inAppError { Text(e).font(.callout).foregroundStyle(.red) }
        } footer: {
            PrimaryButton(title: store.runningCount > 0 ? "Done" : "Finish later", id: "finish", action: finish)
        }
        .sheet(isPresented: $adding) { AddTailnetSheet() }
        .onAppear {
            phone.ensureRunning()
            store.start()
        }
    }

    private func state(_ t: TailnetStatus) -> String {
        if t.running { return "\(t.online) of \(t.peers) devices online" }
        if t.needsSignature { return "Needs a Tailnet Lock signature" }
        if t.authUrl != nil { return "Needs you to sign in" }
        if let e = t.error, !e.isEmpty { return e }
        return t.state ?? "Starting"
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
        StepPage(symbol: "desktopcomputer", title: "Connect to your Mac",
                 subtitle: "Enter the address of tailmux's API on your Mac: an IP address and port, like 100.101.102.103:1056.") {
            TextField("100.101.102.103:1056", text: $address)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .padding(12)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("mac-address")
                .onSubmit(connect)
            Text("By default tailmux only listens on the Mac itself. Set `http` in its config to an address this phone can reach, such as the Mac's tailnet IP. Anyone who can reach that address can control tailmux.")
                .font(.caption).foregroundStyle(.secondary)
            if tried && !checking {
                if let s = store.status {
                    Label("Found \(s.tailnets.count) tailnets: \(s.tailnets.map(\.name).joined(separator: ", "))", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("mac-found")
                } else {
                    Label(store.offline ?? "Nothing answered there.", systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("mac-error")
                }
            }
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
                VStack(alignment: .leading, spacing: 16) {
                    if let name = deferredName {
                        deferredSignIn(name)
                    } else {
                        TailnetFields(draft: $draft)
                            .disabled(busy)
                    }
                    if let error { Text(error).font(.callout).foregroundStyle(.red) }
                }
                .padding(20)
            }
            .navigationTitle("Add a tailnet")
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
        Text("\(name) saved").font(.headline)
        if let offline = store.offline {
            Text(offline).foregroundStyle(.secondary)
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
                Text(problem).foregroundStyle(.red)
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
