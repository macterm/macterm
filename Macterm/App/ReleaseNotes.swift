import Foundation

/// Where the release notes of a build are: the changelog page of the website.
/// Settings → Updates links to it. The app shows no release notes itself and
/// fetches nothing.
enum ReleaseNotes {
    static let changelog = URL(string: "https://macterm.thdxg.dev/changelog")!

    /// The release notes of the running build.
    static var current: URL {
        url(
            marketingVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            bundleVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        )
    }

    /// The changelog at the version's anchor (`#v1-33-2`) for a stable build,
    /// else the page with no anchor.
    ///
    /// The page has anchors for stable versions only. A beta (`1.34.0-beta.2`)
    /// and a tip (`1.33.2-tip.360`) get the page. When the website adds
    /// anchors for them, give those builds their anchor here.
    ///
    /// A build is stable when its `CFBundleVersion` is the stable comparison
    /// version that `sparkle_comparison_version` (`scripts/_lib.sh`) wrote for
    /// it: the marketing version and `.9999`. The app keeps no second parse of
    /// the version name that can drift from the script. A name that is not
    /// three numbers gets the page, so no anchor is a guess.
    static func url(marketingVersion: String, bundleVersion: String) -> URL {
        let parts = marketingVersion.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              bundleVersion == "\(marketingVersion).9999"
        else { return changelog }
        let anchor = "v" + marketingVersion.replacingOccurrences(of: ".", with: "-")
        var components = URLComponents(url: changelog, resolvingAgainstBaseURL: false)
        components?.fragment = anchor
        return components?.url ?? changelog
    }
}
