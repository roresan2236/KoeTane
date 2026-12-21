import Foundation

@main
enum UpdateTests {
    static func main() {
        func status(_ tag: String, file: String = "appcast.xml", http: Int = 200) -> GitHubRelease.Status {
            let data = Data(#"{"tag_name":"\#(tag)","assets":[{"name":"\#(file)"}]}"#.utf8)
            return GitHubRelease.status(data: data, httpStatus: http, comparedTo: "0.5.0")
        }

        precondition(status("v0.4.0", file: "KoeTane.dmg") == .current)
        precondition(status("v0.5.0") == .current)
        precondition(status("v0.5.1") == .available)
        precondition(status("0.10.0") == .available)
        precondition(status("v0.6.0", file: "KoeTane.dmg") == .unavailable)
        precondition(status("v0.6.0-rc1") == .unavailable)
        precondition(status("v0.6.0", http: 403) == .unavailable)
        precondition(GitHubRelease.status(data: Data(), httpStatus: 200, comparedTo: "0.5.0") == .unavailable)
        print("Release version, appcast availability and API failures OK")
    }
}
