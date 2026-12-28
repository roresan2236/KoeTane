import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, @preconcurrency ThemeObserver {
    let voice = VoiceInput()
    private lazy var window: NSWindow = {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "KoeTane"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 650, height: 490)
        window.backgroundColor = Style.canvas
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let width = min(960, frame.width)
            let height = min(window.frame.height, frame.height)
            window.setFrame(NSRect(x: frame.midX - width / 2, y: frame.midY - height / 2,
                                   width: width, height: height), display: false)
        }
        window.setFrameAutosaveName("KoeTaneWorkspace")
        return window
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 別の場所から起動してもグローバルショートカットとマイクは1プロセスだけで扱う。
        let current = NSRunningApplication.current
        if let id = current.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: {
               $0.processIdentifier != current.processIdentifier && $0.isFinishedLaunching && !$0.isTerminated
           }) {
            other.activate()
            NSApp.terminate(nil)
            return
        }
        let language = Locale.preferredLanguages.first?.hasPrefix("ja") == true ? "ja" : "en"
        UserDefaults.standard.register(defaults: ["uiLanguage": language])
        NSApp.appearance = Style.appearance
        Style.observe(self)
        NSApp.mainMenu = MainMenu.build()
        #if KOETANE_RELEASE
        voice.onIdle = { AppUpdates.shared.resumeWhenIdle() }
        AppUpdates.shared.start { [weak voice] in voice?.isBusy ?? false }
        #endif
        if UserDefaults.standard.bool(forKey: "configured") {
            startVoice()
        } else {
            let firstRun = FirstRun(store: voice.store)
            firstRun.onDone = { [weak self] in self?.startVoice() }
            window.contentView = firstRun
            window.makeKeyAndOrderFront(nil)
        }
    }

    func applyTheme() { window.backgroundColor = Style.canvas }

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

    @objc func openPreferences() { showSettings() }

    private func showSettings() {
        let workspace = voice.makeWorkspace()
        let firstDisplay = window.contentView !== workspace
        if firstDisplay { window.contentView = workspace }
        workspace.select(1)
        if firstDisplay, let screen = window.screen ?? NSScreen.main {
            workspace.fitSettings(in: window, visibleFrame: screen.visibleFrame)
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        voice.prepareForTermination()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if NSApp.windows.allSatisfy({ !$0.isVisible }) { window.makeKeyAndOrderFront(nil) }
    }
}

#if KOETANE_HAAS
HaasWorker.runIfNeeded()
#endif
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
