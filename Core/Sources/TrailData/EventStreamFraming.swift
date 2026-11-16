import Foundation

struct EventStreamFraming {
    private static let limit = 8 * 1024 * 1024
    private static let dataPrefix = Data("data:".utf8)
    private var line = Data()
    private var payload = Data()
    private var hasDataField = false
    private var previousWasCR = false

    mutating func receive(_ byte: UInt8) throws -> Data? {
        if byte == 10 && previousWasCR {
            previousWasCR = false
            return nil
        }
        previousWasCR = byte == 13
        if byte == 10 || byte == 13 {
            return try finishLine()
        }
        guard line.count + payload.count < Self.limit else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        line.append(byte)
        return nil
    }

    private mutating func finishLine() throws -> Data? {
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            guard hasDataField else { return nil }
            let event = payload
            payload = Data()
            hasDataField = false
            return event.isEmpty ? nil : event
        }
        // Ignore heartbeat comments and fields other than data.
        guard line.starts(with: Self.dataPrefix) else { return nil }
        var value = line.dropFirst(Self.dataPrefix.count)
        if value.first == 32 { value = value.dropFirst() }
        if hasDataField { payload.append(10) }
        payload.append(contentsOf: value)
        hasDataField = true
        return nil
    }
}
