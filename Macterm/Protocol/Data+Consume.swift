import Foundation

extension Data {
    /// Removes the first `count` bytes of a buffer that lives on and gets
    /// more bytes. Not `removeFirst`: on `Data`, that only moves the start of
    /// the slice. The storage keeps every removed byte, and each append makes
    /// it grow, for as long as the buffer lives.
    mutating func consume(_ count: Int) {
        removeSubrange(startIndex ..< startIndex + count)
    }
}
