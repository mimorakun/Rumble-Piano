import AppKit

extension NSColor {
    static func rgb(_ r: Int, _ g: Int, _ b: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }
    static let pianoBack = rgb(18, 23, 34), pianoPanel = rgb(29, 37, 52), pianoKey = rgb(37, 51, 69)
    static let pianoBorder = rgb(67, 85, 110), pianoActive = rgb(26, 132, 116), pianoDim = rgb(160, 174, 194)
}

/// Top-left origin, to lay out like the Windows version.
final class CanvasView: NSView {
    override var isFlipped: Bool { true }
    /// Clicking the background leaves a text field so the letter keys play again.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(nil) }
    override func draw(_ dirtyRect: NSRect) { NSColor.pianoBack.setFill(); dirtyRect.fill() }
}

final class ActionButton: NSButton {
    private var handler: () -> Void = {}
    convenience init(_ title: String, _ handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.handler = handler
        bezelStyle = .rounded
        target = self
        action = #selector(fire)
    }
    @objc private func fire() { handler() }
}

final class CheckBox: NSButton {
    private var handler: (Bool) -> Void = { _ in }
    convenience init(_ title: String, on: Bool, _ handler: @escaping (Bool) -> Void) {
        self.init(frame: .zero)
        setButtonType(.switch)
        self.title = title
        isOn = on
        self.handler = handler
        target = self
        action = #selector(fire)
    }
    var isOn: Bool { get { state == .on } set { state = newValue ? .on : .off } }
    @objc private func fire() { handler(isOn) }
}

final class Popup: NSPopUpButton {
    private var handler: (Int) -> Void = { _ in }
    convenience init(_ items: [String], selected: Int = 0, _ handler: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        self.handler = handler
        setItems(items, selected: selected)
        target = self
        action = #selector(fire)
    }
    /// Adds items one by one because addItems(withTitles:) drops duplicate names.
    func setItems(_ items: [String], selected: Int) {
        removeAllItems()
        for t in items { menu?.addItem(NSMenuItem(title: t, action: nil, keyEquivalent: "")) }
        selectItem(at: items.indices.contains(selected) ? selected : -1)
    }
    @objc private func fire() { handler(indexOfSelectedItem) }
}

final class NumberField: NSView, NSTextFieldDelegate {
    private let field = NSTextField(), stepper = NSStepper()
    private let range: ClosedRange<Int>
    var onChange: (Int) -> Void = { _ in }
    private(set) var value: Int

    init(_ value: Int, _ range: ClosedRange<Int>, step: Int = 1) {
        self.value = value; self.range = range
        super.init(frame: .zero)
        field.alignment = .right
        field.delegate = self
        field.stringValue = String(value)
        stepper.minValue = Double(range.lowerBound); stepper.maxValue = Double(range.upperBound)
        stepper.increment = Double(step); stepper.valueWraps = false
        stepper.integerValue = value
        stepper.target = self; stepper.action = #selector(stepped)
        addSubview(field); addSubview(stepper)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: 0, y: (bounds.height - 22) / 2, width: bounds.width - 20, height: 22)
        stepper.frame = NSRect(x: bounds.width - 19, y: (bounds.height - 26) / 2, width: 19, height: 26)
    }
    var isEnabled: Bool { get { field.isEnabled } set { field.isEnabled = newValue; stepper.isEnabled = newValue } }

    /// Sets the value without calling onChange.
    func show(_ v: Int) {
        value = min(range.upperBound, max(range.lowerBound, v))
        field.stringValue = String(value); stepper.integerValue = value
    }
    private func change(_ v: Int) { let old = value; show(v); if value != old { onChange(value) } }
    @objc private func stepped() { change(stepper.integerValue) }
    func controlTextDidEndEditing(_ obj: Notification) {
        // Accept full-width digits from a Japanese input method; restore the old value for other text.
        let text = field.stringValue.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? field.stringValue
        change(Int(text.filter { !$0.isWhitespace && $0 != "," }) ?? value)
    }
}

/// A piano key that reports press and release.
final class PianoKey: NSView {
    private let title: String, detail: String
    var onPress: () -> Void = {}, onRelease: () -> Void = {}
    var lit = false { didSet { if lit != oldValue { needsDisplay = true } } }

    init(_ title: String, _ detail: String) {
        self.title = title; self.detail = detail
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(title) \(detail)")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) { onPress() }
    override func mouseUp(with event: NSEvent) { onRelease() }
    override func accessibilityPerformPress() -> Bool { onPress(); return true }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        (lit ? NSColor.pianoActive : .pianoKey).setFill(); path.fill()
        NSColor.pianoBorder.setStroke(); path.stroke()
        draw(title, 17, .white, bounds.height / 2 - 24)
        draw(detail, 11, lit ? .white : .pianoDim, bounds.height / 2 + 4)
    }
    private func draw(_ text: String, _ size: CGFloat, _ color: NSColor, _ y: CGFloat) {
        let s = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color])
        s.draw(at: NSPoint(x: (bounds.width - s.size().width) / 2, y: y))
    }
}
