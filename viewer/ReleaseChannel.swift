import Foundation

enum ReleaseChannel {
    static let releases = "https://github.com/vabikclick-rgb/IVGobo/releases"
    static let feed = releases + "/latest/download/appcast.xml"

    static func accepts(_ url: URL?, version: String, build: String) -> Bool {
        guard version.range(of: #"^[0-9]+[.][0-9]+[.][0-9]+$"#, options:.regularExpression) != nil,
              let number = UInt32(build), number > 0, String(number) == build else { return false }
        return url?.absoluteString == releases + "/download/v\(version)/IVGobo-\(version)-arm64.dmg"
    }
}
