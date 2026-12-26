import AppKit

/// Per-part motor assignment, shown as a sheet.
final class RoutingSheet: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private var assignments: [MotorAssignment]
    private let labels: [String], motorCount: Int
    private let table = NSTableView()
    private let enabled: CheckBox

    init(song: MidiSong, assignments: [MotorAssignment], enabled on: Bool, triggers: Bool) {
        self.assignments = assignments
        motorCount = triggers || assignments.contains { $0.motor >= 2 } ? 4 : 2
        labels = assignments.map {
            $0.part.name + ($0.part.channel == 9 ? " / ドラム" : " / 音色 #\(song.initialProgram($0.part) + 1)")
        }
        enabled = CheckBox("パートごとの割り当てを使う", on: on) { _ in }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 440), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "パート別モーター設定"
        window.appearance = NSAppearance(named: .darkAqua)
        super.init(window: window)

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 660, height: 440))
        window.contentView = root
        func add(_ v: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { v.frame = NSRect(x: x, y: y, width: w, height: h); root.addSubview(v) }
        add(enabled, 20, 402, 500, 22)
        let hint = NSTextField(wrappingLabelWithString: triggers
            ? "同じモーターに重なった音は、高い音を優先します。"
            : "このパッドで使えるのは本体の左右のみです。トリガーへの割り当ては変更してください。")
        hint.textColor = .secondaryLabelColor
        add(hint, 20, 374, 620, 20)

        let part = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("part"))
        part.title = "パート / 曲頭の音色"; part.width = 420
        let motor = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("motor"))
        motor.title = "担当モーター"; motor.width = 160
        table.addTableColumn(part); table.addTableColumn(motor)
        table.rowHeight = 30
        table.selectionHighlightStyle = .none
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self; table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        add(scroll, 20, 62, 620, 304)

        let note = NSTextField(labelWithString: "OFFにすると、メイン画面で選んだ1パートとモーターを使います。")
        note.font = .systemFont(ofSize: 11); note.textColor = .secondaryLabelColor
        add(note, 20, 22, 400, 18)
        let cancel = ActionButton("取消") { [weak self] in self?.end(.cancel) }
        cancel.keyEquivalent = "\u{1b}"
        add(cancel, 450, 14, 95, 32)
        let ok = ActionButton("適用") { [weak self] in self?.end(.OK) }
        ok.keyEquivalent = "\r"
        add(ok, 548, 14, 95, 32)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func end(_ code: NSApplication.ModalResponse) {
        guard let window = window else { return }
        window.sheetParent?.endSheet(window, returnCode: code)
    }

    func present(on parent: NSWindow, _ apply: @escaping (Bool, [MotorAssignment]) -> Void) {
        guard let window = window else { return }
        parent.beginSheet(window) { [self] code in if code == .OK { apply(enabled.isOn, assignments) } }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { assignments.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableColumn?.identifier.rawValue == "motor" {
            return Popup(Array(MotorAssignment.names[0...motorCount]), selected: assignments[row].motor + 1) { [weak self] in
                self?.assignments[row].motor = $0 - 1
            }
        }
        let label = NSTextField(labelWithString: labels[row])
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = labels[row]
        let cell = NSTableCellView()
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                                     label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                                     label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }
}
