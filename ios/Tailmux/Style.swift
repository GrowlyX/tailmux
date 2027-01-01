import SwiftUI
import UIKit

/// The desktop app's main window palette (desktop/src/app.css, `.win-main`).
enum Theme {
    static let bg = dynamic(0xFFFFFF, 0x0C0C0E)
    /// Panes sit on the background, rows sit on panes.
    static let pane = dynamic(0xF2F3F2, 0x171719)
    static let surface = dynamic(0xFFFFFF, 0x232326)
    static let fg = dynamic(0x191D1B, 0xF2F2F3)
    static let fg2 = dynamic(0x606762, 0xB0B1B6)
    static let accent = dynamic(0x206BC8, 0x73B3FF)
    static let green = dynamic(0x128451, 0x45D593)
    static let orange = dynamic(0xAD570E, 0xFFAB68)
    static let red = dynamic(0xC52D43, 0xFF7882)
    static let line = Color.primary.opacity(0.08)
    static let wash = Color.primary.opacity(0.055)
    static let console = Color(red: 0.051, green: 0.055, blue: 0.063)

    static let gap: CGFloat = 7
    static let inset: CGFloat = 5
    static let paneRadius: CGFloat = 16
    static let rowRadius: CGFloat = 11

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        func rgb(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }
}

// MARK: pages

/// A screen: a compact header, then panes. Pushed screens use the
/// navigation bar for the title, so the back button and swipe stay.
struct Page<Accessory: View, Content: View>: View {
    var title: String
    var pushed = false
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.gap) {
                if !pushed {
                    HStack(spacing: 10) {
                        Text(title)
                            .font(.title2.weight(.semibold)).tracking(-0.5)
                            .foregroundStyle(Theme.fg)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        accessory
                    }
                    .frame(minHeight: 44)
                    .padding(.horizontal, 10)
                }
                content
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 16)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.bg)
        .overlay(alignment: .top) {
            // Nothing scrolls under the clock where there's no navigation bar.
            if !pushed { Color.clear.frame(height: 0).background(Theme.bg, ignoresSafeAreaEdges: .top) }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(pushed ? .visible : .hidden, for: .navigationBar)
    }
}

extension Page where Accessory == EmptyView {
    init(title: String, pushed: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(title: title, pushed: pushed, accessory: { EmptyView() }, content: content)
    }
}

/// A grey pane holding white rows, with an optional heading.
struct Pane<Trailing: View, Content: View>: View {
    var title: String?
    var dot: Color?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.inset) {
            if let title {
                HStack(spacing: 7) {
                    if let dot { Dot(color: dot, size: 7) }
                    Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Theme.fg)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    trailing
                }
                .frame(minHeight: 24)
                .padding(.horizontal, 9)
                .padding(.top, 3)
            }
            content
        }
        .padding(Theme.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.pane, in: RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous))
    }
}

extension Pane where Trailing == EmptyView {
    init(_ title: String? = nil, dot: Color? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, dot: dot, trailing: { EmptyView() }, content: content)
    }
}

/// Rows that share one white card. Put a `Hairline` between them.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.line).frame(height: 0.5).padding(.horizontal, 12)
    }
}

extension View {
    /// The padding and height of every row in a card.
    func row(minHeight: CGFloat = 44) -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .contentShape(Rectangle())
    }

    /// The system form, in the app's colors, for screens with many pickers.
    func compactForm() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.bg)
            .font(.subheadline)
            .tint(Theme.accent)
            .environment(\.defaultMinListRowHeight, 42)
            .listSectionSpacing(.compact)
    }
}

// MARK: pieces

struct Dot: View {
    var color: Color
    var size: CGFloat = 8

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.fg2.opacity(0.7))
            .accessibilityHidden(true)
    }
}

/// A name and its value on one line. Touch and hold to copy the value.
struct ValueRow: View {
    var name: String
    var value: String
    var mono = false

    init(_ name: String, _ value: String, mono: Bool = false) {
        self.name = name
        self.value = value
        self.mono = mono
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).font(.footnote).foregroundStyle(Theme.fg2)
            Spacer(minLength: 0)
            Text(value)
                .font(mono ? .footnote.monospaced() : .footnote)
                .foregroundStyle(Theme.fg)
                .multilineTextAlignment(.trailing)
        }
        .row(minHeight: 36)
        .contextMenu { CopyButton(value) }
        .accessibilityElement(children: .combine)
    }
}

struct CopyButton: View {
    var value: String
    init(_ value: String) { self.value = value }

    var body: some View {
        Button("Copy \(value)", systemImage: "doc.on.doc") { UIPasteboard.general.string = value }
    }
}

/// A problem, in its own row.
struct Notice: View {
    var text: String
    var color = Theme.orange

    var body: some View {
        Text(text).font(.footnote).foregroundStyle(color).row(minHeight: 36)
    }
}

struct SearchField: View {
    var prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.footnote).foregroundStyle(Theme.fg2)
            TextField(prompt, text: $text)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.footnote).foregroundStyle(Theme.fg2)
                        .frame(width: 32, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, text.isEmpty ? 13 : 4)
        .frame(minHeight: 40)
        .background(Theme.pane, in: Capsule())
    }
}

/// A text field as it looks on a card.
struct FieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.subheadline)
            .padding(.horizontal, 13)
            .frame(minHeight: 40)
            .background(Theme.pane, in: Capsule())
    }
}

extension View {
    func field() -> some View { modifier(FieldStyle()) }
}

/// The desktop's pill buttons. The prominent one is the text color.
struct PillButtonStyle: ButtonStyle {
    enum Size { case small, field, wide }
    var prominent = false
    var size = Size.small
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(size == .wide ? .subheadline.weight(.semibold) : .footnote.weight(.semibold))
            .foregroundStyle(prominent ? Theme.bg : Theme.fg)
            .padding(.horizontal, 13)
            .frame(maxWidth: size == .wide ? .infinity : nil, minHeight: size == .wide ? 46 : size == .field ? 40 : 30)
            .background(prominent ? AnyShapeStyle(Theme.fg) : AnyShapeStyle(Theme.wash), in: Capsule())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1)
            .padding(.vertical, size == .small ? 7 : 0) // a 44-point target
            .contentShape(Rectangle())
    }
}

/// The desktop's small switch, in a tailnet's color. Its whole label can be
/// tapped. VoiceOver and UI tests see a system switch.
struct PillSwitchStyle: ToggleStyle {
    var tint: Color = Theme.accent
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                PillSwitch(on: configuration.isOn, tint: tint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .sensoryFeedback(.selection, trigger: configuration.isOn)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// A switch with no label of its own, for the end of a row.
struct BarePillSwitchStyle: ToggleStyle {
    var tint: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            PillSwitch(on: configuration.isOn, tint: tint)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .sensoryFeedback(.selection, trigger: configuration.isOn)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

private struct PillSwitch: View {
    var on: Bool
    var tint: Color
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Capsule()
            .fill(on ? tint : Color.primary.opacity(0.15))
            .frame(width: 38, height: 23)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).padding(2.5)
            }
            .animation(still ? nil : .easeOut(duration: 0.15), value: on)
    }
}

/// Traffic as a bare line.
struct Sparkline: View {
    var values: [Double]
    var color: Color
    var filled = false
    /// The least the top of the line stands for, so idle traffic stays flat.
    var floor = 20_000.0

    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            let top = max(values.max() ?? 0, floor)
            let pts = values.enumerated().map { i, v in
                CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1),
                        y: 1 + (size.height - 2) * (1 - CGFloat(v / top)))
            }
            var line = Path()
            line.addLines(pts)
            if filled {
                var area = line
                area.addLine(to: CGPoint(x: size.width, y: size.height))
                area.addLine(to: CGPoint(x: 0, y: size.height))
                ctx.fill(area, with: .color(color.opacity(0.12)))
            }
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// Centered text where a page has nothing to show.
struct EmptyNote: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.footnote).foregroundStyle(Theme.fg2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .padding(.horizontal, 12)
    }
}
