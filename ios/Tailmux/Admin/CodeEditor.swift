import SwiftUI
import UIKit

/// A text view for code: line numbers, colors, no smart quotes, which would
/// break the file, and keys for what iOS hides two taps deep.
struct CodeEditor: UIViewRepresentable {
    @Binding var text: String
    var editable = true
    var numbers = true

    func makeUIView(context: Context) -> CodeTextView {
        let v = CodeTextView(numbers: numbers)
        v.delegate = context.coordinator
        v.isEditable = editable
        v.accessibilityIdentifier = "code"
        if editable { v.inputAccessoryView = context.coordinator.keys(for: v) }
        return v
    }

    func updateUIView(_ v: CodeTextView, context: Context) {
        context.coordinator.text = $text
        if v.text != text {
            v.text = text
            v.restyle()
        }
        if v.isEditable != editable { v.isEditable = editable }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ v: UITextView) {
            text.wrappedValue = v.text
            (v as? CodeTextView)?.restyle()
        }

        /// A new line starts where the one before it does.
        func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText s: String) -> Bool {
            guard s == "\n", let r = Range(range, in: v.text) else { return true }
            let line = v.text[..<r.lowerBound].split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            guard !indent.isEmpty, let at = v.selectedTextRange else { return true }
            v.replace(at, withText: "\n" + indent)
            return false
        }

        func keys(for v: CodeTextView) -> UIView {
            func key(_ title: String, _ symbol: String? = nil, _ tap: @escaping () -> Void) -> UIButton {
                var look = UIButton.Configuration.plain()
                look.contentInsets = .zero
                look.baseForegroundColor = UIColor(Theme.fg)
                if let symbol { look.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote)) } else {
                    look.attributedTitle = AttributedString(title, attributes: .init([.font: UIFont.monospacedSystemFont(ofSize: 16, weight: .medium)]))
                }
                let b = UIButton(configuration: look, primaryAction: UIAction { _ in tap() })
                b.accessibilityLabel = title
                return b
            }
            let keys = ["\"", ":", ",", "[", "]", "{", "}", "//"].map { k in key(k) { [weak v] in v?.insertText(k) } } + [
                key("Undo", "arrow.uturn.backward") { [weak v] in v?.undoManager?.undo() },
                key("Find", "magnifyingglass") { [weak v] in v?.findInteraction?.presentFindNavigator(showingReplace: false) },
                key("Hide keyboard", "keyboard.chevron.compact.down") { [weak v] in v?.resignFirstResponder() },
            ]
            let row = UIStackView(arrangedSubviews: keys)
            row.distribution = .fillEqually
            row.frame = CGRect(x: 0, y: 0, width: 320, height: 44)
            row.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            let bar = UIInputView(frame: row.frame, inputViewStyle: .keyboard)
            bar.addSubview(row)
            return bar
        }
    }
}

final class CodeTextView: UITextView {
    private let gutter: Gutter?

    init(numbers: Bool) {
        gutter = numbers ? Gutter() : nil
        // The line numbers need TextKit 1's layout manager.
        let storage = NSTextStorage(), layout = NSLayoutManager(), container = NSTextContainer()
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.allowsNonContiguousLayout = true
        super.init(frame: .zero, textContainer: container)
        font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 12.5, weight: .regular))
        adjustsFontForContentSizeCategory = true
        backgroundColor = .clear
        textColor = UIColor(Theme.fg)
        textContainerInset = UIEdgeInsets(top: 12, left: numbers ? 38 : 8, bottom: 12, right: 8)
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        keyboardDismissMode = .interactive
        isFindInteractionEnabled = true
        alwaysBounceVertical = true
        if let gutter {
            gutter.view = self
            addSubview(gutter)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let gutter else { return }
        gutter.frame = CGRect(x: 0, y: bounds.minY, width: 36, height: bounds.height)
        gutter.setNeedsDisplay()
    }

    /// Comments, keys, texts, and other values.
    private static let tokens = try! NSRegularExpression(pattern: #"(//[^\n]*|/\*[\s\S]*?\*/)|("(?:\\.|[^"\\\n])*")(?=(\s*:)?)|\b(?:true|false|null|\d+(?:\.\d+)?)\b"#)

    func restyle() {
        let all = NSRange(location: 0, length: textStorage.length)
        textStorage.beginEditing()
        textStorage.addAttribute(.foregroundColor, value: UIColor(Theme.fg), range: all)
        Self.tokens.enumerateMatches(in: textStorage.string, range: all) { m, _, _ in
            guard let m else { return }
            func has(_ i: Int) -> Bool { m.range(at: i).location != NSNotFound }
            let color = has(1) ? Theme.fg2 : has(3) ? Theme.accent : has(2) ? Theme.green : Theme.orange
            textStorage.addAttribute(.foregroundColor, value: UIColor(color), range: m.range)
        }
        textStorage.endEditing()
        setNeedsLayout()
    }

    private final class Gutter: UIView {
        weak var view: CodeTextView?

        init() {
            super.init(frame: .zero)
            backgroundColor = .clear
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            contentMode = .redraw
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

        override func draw(_ rect: CGRect) {
            guard let view, let font = view.font else { return }
            let layout = view.layoutManager, text = view.textStorage.string as NSString
            let style = NSMutableParagraphStyle()
            style.alignment = .right
            let look: [NSAttributedString.Key: Any] = [.font: font.withSize(font.pointSize * 0.85), .foregroundColor: UIColor(Theme.fg2), .paragraphStyle: style]
            func number(_ n: Int, at y: CGFloat) {
                ("\(n)" as NSString).draw(in: CGRect(x: 0, y: y + view.textContainerInset.top - frame.minY + font.pointSize * 0.1, width: 32, height: font.lineHeight), withAttributes: look)
            }
            let shown = CGRect(x: 0, y: frame.minY - view.textContainerInset.top, width: view.bounds.width, height: frame.height)
            let glyphs = layout.glyphRange(forBoundingRect: shown, in: view.textContainer)
            let first = layout.characterIndexForGlyph(at: glyphs.location)
            var line = 1
            text.enumerateSubstrings(in: NSRange(location: 0, length: min(first, text.length)), options: [.byLines, .substringNotRequired]) { _, _, _, _ in line += 1 }
            // In the middle of a wrapped line, this is the next one's number.
            layout.enumerateLineFragments(forGlyphRange: glyphs) { r, _, _, g, _ in
                let c = layout.characterIndexForGlyph(at: g.location)
                guard c == 0 || text.character(at: c - 1) == 10 else { return }
                number(line, at: r.minY)
                line += 1
            }
            let extra = layout.extraLineFragmentRect // the empty last line
            if extra.height > 0, NSMaxRange(glyphs) >= layout.numberOfGlyphs { number(line, at: extra.minY) }
        }
    }
}
