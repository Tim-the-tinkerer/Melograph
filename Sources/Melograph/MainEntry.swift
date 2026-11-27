import AppKit
import SwiftUI

@main
struct MainEntry {
    static func main() {
        if CommandLine.arguments.contains("--xor-self-test") {
            let xor = XORSelfTest.run()
            let scale = ScaleSelfTest.run()
            exit(xor != 0 ? xor : scale)
        }
        if CommandLine.arguments.contains("--transcribe-self-test") {
            TranscriptionSelfTest.run()
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate.shared
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let shared = AppDelegate()

    private var window: NSWindow?
    private var pendingURLs: [URL] = []
    private let controller = MelographController()

    private let minSize = NSSize(width: 960, height: 620)
    private let defaultSize = NSSize(width: 1080, height: 740)

    private override init() {
        super.init()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { false }
    func applicationShouldRestoreApplicationState(_ app: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        buildMainMenu()
        showMainWindow()
        if !pendingURLs.isEmpty {
            let urls = pendingURLs
            pendingURLs.removeAll()
            DispatchQueue.main.async {
                for url in urls {
                    NotificationCenter.default.post(name: .melographOpenURL, object: url)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        } else {
            window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        open(URL(fileURLWithPath: filename))
        return true
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        urls.forEach { open($0) }
    }

    private func open(_ url: URL) {
        if window == nil {
            pendingURLs.append(url)
            return
        }
        NotificationCenter.default.post(name: .melographOpenURL, object: url)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showMainWindow() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = ContentView(
            controller: controller,
            player: controller.midiPlayer,
            engine: controller.engine,
            recorder: controller.recorder
        )
        .frame(minWidth: minSize.width, minHeight: minSize.height)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: defaultSize)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Melograph"
        window.contentView = hosting
        window.setContentSize(defaultSize)
        window.contentMinSize = minSize
        window.isRestorable = false
        window.setFrameAutosaveName("MelographMain")
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    @objc private func showAbout(_ sender: Any?) {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        let versionLine: String
        switch (short, build) {
        case let (s?, b?): versionLine = "Version \(s) (\(b))"
        case let (s?, nil): versionLine = "Version \(s)"
        default: versionLine = "Version 1.7.0"
        }
        let options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: "Melograph",
            .version: build ?? "1",
            .applicationVersion: versionLine,
            .credits: NSAttributedString(
                string: """
                Convert any audio file — or a microphone recording — into a Standard MIDI file. \
                Or XOR two MIDI files into a glitchy third voice.

                Drop in a vocal, guitar, piano, or other single-instrument recording — \
                or a video, and Melograph will transcribe the soundtrack. \
                Notes are detected with Spotify’s Basic Pitch model; you can preview, play, \
                and export the MIDI. A scale can snap those pitches onto major, minor, \
                pentatonic, blues, or whole tone. Chromatic leaves them as detected.

                XOR lines two MIDI files up from the start, samples their note velocities, \
                and keeps the bitwise difference as an interference sequence.

                Transcription model: Basic Pitch (Apache 2.0) by Spotify’s Audio Intelligence Lab.
                Playback uses the macOS General MIDI DLS synth.
                """,
                attributes: [
                    .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            ),
        ]
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    @objc private func openDocument(_ sender: Any?) {
        NotificationCenter.default.post(name: .melographOpenPanel, object: nil)
    }

    @objc private func openXOR(_ sender: Any?) {
        NotificationCenter.default.post(name: .melographOpenXOR, object: nil)
    }

    @objc private func saveDocument(_ sender: Any?) {
        NotificationCenter.default.post(name: .melographSave, object: nil)
    }

    @objc private func togglePlay(_ sender: Any?) {
        NotificationCenter.default.post(name: .melographTogglePlay, object: nil)
    }

    @objc private func stopPlayback(_ sender: Any?) {
        NotificationCenter.default.post(name: .melographStop, object: nil)
    }

    @objc private func toggleRecord(_ sender: Any?) {
        NotificationCenter.default.post(name: .melographRecord, object: nil)
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu
        appMenu.addItem(withTitle: "About Melograph", action: #selector(showAbout(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Hide Melograph", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(
            withTitle: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit Melograph", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "File")
        fileMenuItem.submenu = fileMenu
        fileMenu.addItem(withTitle: "Open…", action: #selector(openDocument(_:)), keyEquivalent: "o")
        let xorItem = fileMenu.addItem(
            withTitle: "XOR Two MIDI Files…",
            action: #selector(openXOR(_:)),
            keyEquivalent: "o"
        )
        xorItem.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(withTitle: "Export MIDI…", action: #selector(saveDocument(_:)), keyEquivalent: "s")
        fileMenu.addItem(NSMenuItem.separator())
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenuItem.submenu = editMenu
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let controlsMenuItem = NSMenuItem()
        mainMenu.addItem(controlsMenuItem)
        let controlsMenu = NSMenu(title: "Controls")
        controlsMenuItem.submenu = controlsMenu
        let playItem = controlsMenu.addItem(
            withTitle: "Play/Pause MIDI",
            action: #selector(togglePlay(_:)),
            keyEquivalent: " "
        )
        playItem.keyEquivalentModifierMask = []
        controlsMenu.addItem(withTitle: "Stop", action: #selector(stopPlayback(_:)), keyEquivalent: ".")
        controlsMenu.addItem(NSMenuItem.separator())
        controlsMenu.addItem(withTitle: "Record", action: #selector(toggleRecord(_:)), keyEquivalent: "r")

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenuItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(NSMenuItem.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }
}
