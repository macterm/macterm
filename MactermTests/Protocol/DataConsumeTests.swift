import Foundation
@testable import Macterm
import Testing

struct DataConsumeTests {
    /// A `startIndex` over 0 means that the storage still has the bytes
    /// before it.
    @Test
    func consumed_bytes_leave_the_storage() {
        var buffer = Data()
        for i in 0 ..< 100 {
            buffer.append(Data(repeating: UInt8(i), count: 1000))
            // Some rounds empty the buffer, and some leave a rest.
            buffer.consume(i.isMultiple(of: 2) ? buffer.count - 10 : buffer.count)
            #expect(buffer.startIndex == 0)
            #expect(buffer == Data(repeating: UInt8(i), count: i.isMultiple(of: 2) ? 10 : 0))
        }
    }
}
