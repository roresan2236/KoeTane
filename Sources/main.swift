import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let voice = VoiceInput()
    private lazy var window: NSWindow = {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "KoeTane"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 650, height: 490)
        window.backgroundColor = Style.canvas
        window.center()
        window.setFrameAutosaveName("KoeTaneMain")
        return window
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let language = Locale.preferredLanguages.first?.hasPrefix("ja") == true ? "ja" : "en"
        UserDefaults.standard.register(defaults: ["uiLanguage": language])
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.mainMenu = MainMenu.build()
        if UserDefaults.standard.bool(forKey: "configured") {
            startVoice()
        } else {
            let firstRun = FirstRun(store: voice.store)
            firstRun.onDone = { [weak self] in self?.startVoice() }
            window.contentView = firstRun
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func startVoice() {
        NSApp.mainMenu = MainMenu.build()
        voice.onOpenSettings = { [weak self] in self?.showSettings() }
        voice.start()
        showSettings()
    }

    @objc func openGuide() {
        if let url = URL(string: "https://github.com/roresan2236/KoeTane#readme") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showSettings() {
        window.contentView = voice.makeWorkspace()
        voice.makeWorkspace().select(1)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if NSApp.windows.allSatisfy({ !$0.isVisible }) { window.makeKeyAndOrderFront(nil) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
