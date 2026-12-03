import Foundation
@testable import Macterm
import Testing

struct ReleaseNotesTests {
    @Test
    func stable_build_opens_its_anchor() {
        let url = ReleaseNotes.url(marketingVersion: "1.33.2", bundleVersion: "1.33.2.9999")
        #expect(url.absoluteString == "https://macterm.thdxg.dev/changelog#v1-33-2")
    }

    /// A beta, a tip, a Debug build and a bundle with no version have no
    /// anchor on the page, so they open the page.
    @Test(arguments: [
        ("1.34.0-beta.2", "1.34.0.2"),
        ("1.33.2-tip.360", "1.33.2.9999.360"),
        ("1.34.0-tip.1177", "1.34.0.2.1177"),
        ("0.0.0", "0.0.0"),
        ("", ""),
        ("1.33.2", ""),
        ("not a version", "not a version.9999"),
        ("foo", "foo.9999"),
        ("1.33.2+5", "1.33.2+5.9999"),
    ])
    func other_builds_open_the_page(marketing: String, bundle: String) {
        #expect(ReleaseNotes.url(marketingVersion: marketing, bundleVersion: bundle) == ReleaseNotes.changelog)
    }

    /// The stable test reads what `sparkle_comparison_version` wrote into
    /// `CFBundleVersion`. Here the script gives the bundle version, so a change
    /// of its stable form fails this test.
    @Test(arguments: [
        ("1.33.2", true),
        ("1.34.0-beta.2", false),
        ("0.9.0-beta.1", false),
    ])
    func stable_test_follows_the_build_script(version: String, stable: Bool) throws {
        let bundle = try comparisonVersion(version)
        let url = ReleaseNotes.url(marketingVersion: version, bundleVersion: bundle)
        #expect((url != ReleaseNotes.changelog) == stable)
    }

    private func comparisonVersion(_ version: String) throws -> String {
        let lib = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("scripts/_lib.sh").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", "source \"$1\"; sparkle_comparison_version \"$2\"", "_", lib, version]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
