import Foundation

private let logURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/KoeTane.log")

/// ~/Library/Logs/KoeTane.log に1行書く。機能名を先頭に付けて、どの機能のログか分かるようにする。
func log(_ feature: String, _ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) [\(feature)] \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    } else {
        try? data.write(to: logURL)
    }
}
