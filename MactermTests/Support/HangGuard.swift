import Foundation

/// Ends the test host when a test does not end in time. A `timeLimit` cannot
/// stop a main thread that waits in libghostty: the run would hold its test
/// place without end. Keep it in a property of the suite, which Swift Testing
/// makes again for each test.
final class HangGuard: Sendable {
    private let hasEnded = LockedBox(false)

    init(seconds: Double = 120, suite: String = #fileID) {
        let hasEnded = hasEnded
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            guard !hasEnded.value else { return }
            FileHandle.standardError.write(Data("error: a test in \(suite) did not end in \(seconds) s\n".utf8))
            _exit(70)
        }
    }

    deinit {
        hasEnded.mutate { $0 = true }
    }
}
