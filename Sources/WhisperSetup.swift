import AppKit

/// 明示的に取得を選んだ場合だけ、同梱スクリプトをユーザー権限で動かす。
final class WhisperSetup: NSObject {
    static let shared = WhisperSetup()
    private(set) var running = false
    private(set) var failed = false
    private(set) var step = ""
    var onChange: (() -> Void)?

    var title: String {
        if running { return step }
        if failed { return L("取得失敗・再試行…", "Failed · Retry…") }
        return WhisperTranscriber.isInstalled ? L("準備完了", "Ready") : L("ダウンロード…", "Download…")
    }

    func offer(from button: NSButton) {
        guard !running, !WhisperTranscriber.isInstalled else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let lines = [
            L("Whisper で録音全体を再認識", "Transcribe the entire recording with Whisper"),
            L("モデル約1.6 GB ＋ 実行環境をこのMacに保存します。", "Downloads a 1.6 GB model and runtime to this Mac."),
            L("準備中も Apple で録音できます。", "Apple dictation stays available during setup.")
        ]
        for line in lines {
            menu.addItem(withTitle: line, action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("ダウンロードを開始", "Start download"), action: #selector(start), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("今はしない", "Not now"), action: nil, keyEquivalent: "")
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }

    @objc private func start() {
        guard !running, !WhisperTranscriber.isInstalled else { return }
        running = true
        failed = false
        report("runtime")
        DispatchQueue.global(qos: .utility).async {
            let success = self.install()
            DispatchQueue.main.async {
                self.running = false
                self.failed = !success || !WhisperTranscriber.isInstalled
                self.onChange?()
            }
        }
    }

    private func report(_ phase: String) {
        switch phase {
        case "runtime": step = L("実行環境を準備中…", "Preparing runtime…")
        case "packages": step = L("ライブラリを取得中…", "Installing packages…")
        case "model": step = L("モデルを取得中…", "Downloading model…")
        case "verify": step = L("動作を確認中…", "Checking installation…")
        default: return
        }
        onChange?()
    }

    private func install() -> Bool {
        guard let script = Bundle.main.url(forResource: "setup-whisper", withExtension: "sh") else { return false }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", script.path]
        process.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                               "TMPDIR": NSTemporaryDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        var pending = Data()
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            pending.append(chunk)
            while let end = pending.firstIndex(of: 10) {
                let phase = String(decoding: pending[..<end], as: UTF8.self)
                pending.removeSubrange(...end)
                DispatchQueue.main.async { self.report(phase) }
            }
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
