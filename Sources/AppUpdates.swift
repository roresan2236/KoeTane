#if KOETANE_RELEASE || KOETANE_UPDATE_TESTS
import Foundation

/// 公開 API は更新の有無だけを調べる。実際の配布元と署名の検証は Sparkle に任せる。
struct GitHubRelease: Decodable {
    struct Asset: Decodable { let name: String }
    let tagName: String
    let assets: [Asset]

    enum Status { case current, available, unavailable }

    static func status(data: Data, httpStatus: Int?, comparedTo version: String) -> Status {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard httpStatus == 200, let release = try? decoder.decode(Self.self, from: data) else {
            return .unavailable
        }
        let tag = release.tagName
        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard latest.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
        else { return .unavailable }
        guard latest.compare(version, options: .numeric) == .orderedDescending else { return .current }
        return release.assets.contains { $0.name == "appcast.xml" } ? .available : .unavailable
    }

    static func latestStatus(comparedTo version: String) async -> Status {
        let url = URL(string: "https://api.github.com/repos/roresan2236/KoeTane/releases/latest")!
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("KoeTane", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            return status(data: data, httpStatus: (response as? HTTPURLResponse)?.statusCode, comparedTo: version)
        } catch {
            return .unavailable
        }
    }
}
#endif

#if KOETANE_RELEASE
import AppKit
import Sparkle

@MainActor
final class AppUpdates: NSObject, NSMenuItemValidation, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = AppUpdates()
    private lazy var controller = SPUStandardUpdaterController(startingUpdater: false,
                                                              updaterDelegate: self, userDriverDelegate: self)
    private var updater: SPUUpdater { controller.updater }
    private var started = false
    private var checking = false
    private var isBusy: () -> Bool = { false }
    private var deferredActions: [() -> Void] = []
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    func start(isBusy: @escaping () -> Bool) {
        self.isBusy = isBusy
        if updater.automaticallyChecksForUpdates { check(manual: false) }
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: L("アップデート", "Updates"))
        let check = menu.addItem(withTitle: L("アップデートを確認…", "Check for Updates…"),
                                 action: #selector(checkNow), keyEquivalent: "")
        menu.addItem(.separator())
        let automatic = menu.addItem(withTitle: L("起動時にアップデートを確認", "Check for Updates at Launch"),
                                      action: #selector(toggleChecks), keyEquivalent: "")
        let install = menu.addItem(withTitle: L("自動でダウンロードして終了時にインストール", "Download Automatically and Install on Quit"),
                                    action: #selector(toggleInstallation), keyEquivalent: "")
        for item in [check, automatic, install] {
            item.target = self
            item.isEnabled = validateMenuItem(item)
        }
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleChecks):
            item.state = updater.automaticallyChecksForUpdates ? .on : .off
            return true
        case #selector(toggleInstallation):
            item.state = updater.automaticallyDownloadsUpdates ? .on : .off
            return updater.allowsAutomaticUpdates
        default:
            return !checking && (!started || updater.canCheckForUpdates)
        }
    }

    @objc private func toggleChecks() { updater.automaticallyChecksForUpdates.toggle() }
    @objc private func toggleInstallation() { updater.automaticallyDownloadsUpdates.toggle() }
    @objc private func checkNow() { check(manual: true) }

    private func check(manual: Bool) {
        guard !checking else { return }
        checking = true
        Task {
            let status = await GitHubRelease.latestStatus(comparedTo: version)
            whenIdle {
                self.checking = false
                if manual || self.updater.automaticallyChecksForUpdates {
                    self.handle(status, manual: manual)
                }
            }
        }
    }

    private func handle(_ status: GitHubRelease.Status, manual: Bool) {
        switch status {
        case .current:
            if manual {
                show(L("KoeTane は最新です", "KoeTane is up to date"),
                     L("お使いのバージョンは \(version) です。", "You’re running version \(version)."))
            }
        case .available:
            do {
                if !started {
                    try updater.start()
                    started = true
                }
                if manual { updater.checkForUpdates() }
                else { updater.checkForUpdatesInBackground() }
            } catch {
                if manual { showUnavailable() }
            }
        case .unavailable:
            if manual { showUnavailable() }
        }
    }

    private func showUnavailable() {
        show(L("アップデートを確認できません", "Couldn’t Check for Updates"),
             L("しばらくしてからもう一度お試しください。", "Please try again later."))
    }

    private func show(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    private func whenIdle(_ action: @escaping () -> Void) {
        if isBusy() { deferredActions.append(action) }
        else { action() }
    }

    func resumeWhenIdle() {
        while !isBusy(), !deferredActions.isEmpty {
            deferredActions.removeFirst()()
        }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        !isBusy()
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        if !handleShowingUpdate { whenIdle { self.updater.checkForUpdates() } }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard isBusy() else { return false }
        deferredActions.append(installHandler)
        return true
    }
}
#endif
