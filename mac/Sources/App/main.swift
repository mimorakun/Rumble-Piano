import AppKit
import GameController

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var piano: PianoController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        let piano = PianoController()
        self.piano = piano
        piano.show()
        NSApp.activate(ignoringOtherApps: true)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--smoke") { smoke(piano, Array(args[(i + 1)...])) }
    }

    /// --smoke output.png [file.mid]: builds the window, loads a file, draws it and quits.
    private func smoke(_ piano: PianoController, _ args: [String]) {
        do {
            if args.count > 1 { try piano.openMidi(URL(fileURLWithPath: args[1])) }
            try piano.snapshot(to: URL(fileURLWithPath: args.first ?? "ui.png"))
            print("PASS  画面の構築と描画")
            exit(0)
        } catch { print("FAIL  画面: \(error.localizedDescription)"); exit(1) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { piano?.shutdown() }

    @objc private func openMidi() { piano?.chooseMidi() }
    @objc private func openAudio() { piano?.chooseAudio() }

    private func buildMenu() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem(), m = NSMenu(title: title)
            bar.addItem(item); item.submenu = m
            return m
        }
        let app = menu("Rumble Piano")
        app.addItem(withTitle: "Rumble Pianoについて", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Rumble Pianoを隠す", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Rumble Pianoを終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = menu("ファイル")
        file.addItem(withTitle: "MIDIを開く…", action: #selector(openMidi), keyEquivalent: "o").target = self
        file.addItem(withTitle: "音声を開く…", action: #selector(openAudio), keyEquivalent: "O").target = self
        file.addItem(withTitle: "ウインドウを閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = menu("編集")
        edit.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "やり直す", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = bar
    }
}

if CommandLine.arguments.contains("--test") {
    MacTests.timing()
    print("INFO  USBの一覧:\n" + UsbPadPort.report())
    let core = SelfTests.run(), mac = MacTests.run()
    exit(core && mac ? 0 : 1)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    // NSApplication does not retain its delegate.
    withExtendedLifetime(delegate) { app.run() }
}
