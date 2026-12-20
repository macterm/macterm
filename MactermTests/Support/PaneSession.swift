@testable import Macterm

extension Pane {
    /// The session name of a terminal pane. A test that asks a Markdown pane
    /// for it is wrong, so it stops.
    var session: String {
        guard let sessionName else { preconditionFailure("the pane shows a Markdown file") }
        return sessionName
    }
}
