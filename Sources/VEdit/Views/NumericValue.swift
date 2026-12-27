import AppKit
import SwiftUI

/// Converts a setting to and from the number shown next to its slider.
struct NumericInput {
    let range: ClosedRange<Double>
    let format: (Double) -> String

    /// Settings shown as a percentage are stored as fractions.
    private var scale: Double { format(range.upperBound).contains("%") ? 100 : 1 }

    /// The readout. A typed value with more decimals than `format` shows is written out in full
    /// ("33.3 %", not "33 %"); the arbitrary values of a slider drag stay rounded.
    func label(_ value: Double) -> String {
        let text = format(value)
        let shown = abs(value * scale)
        guard abs(shown - (shown * 1000).rounded() / 1000) < 1e-6,
              let number = text.firstRange(of: /\d+(\.\d+)?/),
              let rounded = Double(text[number]), abs(rounded - shown) > 1e-6
        else { return text }
        return text.replacingCharacters(in: number, with: Self.plain(shown))
    }

    /// The number to edit: without its unit, up to three decimals.
    func editingText(_ value: Double) -> String { Self.plain(value * scale) }

    /// The setting for a typed number, limited to the range; nil if it isn't a number. The unit
    /// may be left out, and the decimal separator is a point or a comma. The J and L of split
    /// edits give the direction.
    func value(from text: String) -> Double? {
        guard let match = text.trimmingCharacters(in: .whitespaces).replacing("−", with: "-")
            .wholeMatch(of: /([JjLl]?)\s*([+-]?(?:\d+(?:[.,]\d*)?|[.,]\d+))\s*[^\d.,]*/),
              let number = Double(match.2.replacing(",", with: "."))
        else { return nil }
        let signed = match.1.lowercased() == "j" ? -abs(number) : number
        return min(max(signed / scale, range.lowerBound), range.upperBound)
    }

    private static func plain(_ number: Double) -> String {
        var text = String(format: "%.3f", number)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
}

/// The value next to a slider. Click it to type a number: Return, Tab or a click elsewhere
/// applies it, Esc cancels. Double-click resets it.
struct NumericValue: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String
    var reset: Double?
    var width: CGFloat = 66
    var alignment: Alignment = .trailing
    /// Called once per edit or reset; record undo for it.
    let onCommit: (Double) -> Void

    /// An edit in progress. It keeps the `onCommit` it began with, so that a change of the
    /// selection or playhead meanwhile can't send the number to another clip or keyframe.
    private struct Edit {
        let original: String
        let commit: (Double) -> Void
        let reset: Double?
        let began = ProcessInfo.processInfo.systemUptime
    }
    @State private var edit: Edit?
    @State private var text = ""
    @State private var clickMonitor: Any?
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    private var input: NumericInput { NumericInput(range: range, format: format) }

    var body: some View {
        Group {
            if edit != nil {
                TextField(title, text: $text)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(alignment == .center ? .center : .trailing)
                    .focused($isFocused)
                    .onSubmit(finish)
                    .onExitCommand { edit = nil }
                    .onChange(of: isFocused) { _, focused in if !focused { finish() } }
                    .onAppear {
                        isFocused = true
                        watchClicks()
                    }
                    .onDisappear(perform: stopWatchingClicks)
            } else {
                // A button: LabeledContent makes plain text selectable, which swallows clicks.
                Button(action: begin) {
                    Text(input.label(value))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, alignment: alignment)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(reset == nil ? "Click to type a value" : "Click to type a value, double-click to reset")
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .frame(width: width)
        .background(.quaternary.opacity(edit == nil ? 0.5 : 1), in: RoundedRectangle(cornerRadius: 4))
        .overlay {
            if edit != nil { RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: 1) }
        }
    }

    private func begin() {
        guard isEnabled else { return }
        text = input.editingText(value)
        edit = Edit(original: text, commit: onCommit, reset: reset)
    }

    private func finish() {
        guard let current = edit else { return }
        edit = nil
        guard text != current.original else { return }
        if let new = input.value(from: text) {
            current.commit(new)
        } else {
            NSSound.beep()
        }
    }

    /// The timeline and preview don't take the focus, so a click there wouldn't end the edit and
    /// shortcuts such as Space would go on typing into the field.
    ///
    /// The second click of a double-click arrives here as well, since the first one already opened
    /// the field.
    private func watchClicks() {
        stopWatchingClicks()
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if let current = edit, let reset = current.reset, event.clickCount == 2,
               event.timestamp - current.began < NSEvent.doubleClickInterval {
                edit = nil
                current.commit(reset)
                return nil
            }
            if let editor = event.window?.firstResponder as? NSTextView,
               editor.visibleRect.contains(editor.convert(event.locationInWindow, from: nil)) { return event }
            finish()
            return event
        }
    }

    private func stopWatchingClicks() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }
}
