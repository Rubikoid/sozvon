import Foundation

public enum AppVersion {
    public static let repo = "Able1991/sozvon"
    /// All releases with their notes (from CHANGELOG.md).
    public static let releasesURL = URL(string: "https://github.com/\(repo)/releases")!

    public static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}
