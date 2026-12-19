import Foundation

/// One complete Server-Sent Events frame. The `event` field is optional, so a
/// frame without an explicit event name lets the payload decide its type.
struct SSEFrame: Sendable, Equatable {
    let event: String?
    let data: Data
}

/// Incremental Server-Sent Events framing shared by the party room stream and
/// the viewer-scoped event stream.
///
/// Bytes are framed per the SSE line rules (LF, CRLF and lone CR) and events
/// dispatch only on a blank line, so multiline `data:` fields, `event:`
/// fields, comments and arbitrary network chunk boundaries behave
/// deterministically. A malformed, incomplete or oversized frame is discarded
/// and the next frame starts clean; pending line, event-name and data buffers
/// never exceed the configured bounds.
struct SSEFrameParser {
    struct Limits: Sendable, Equatable {
        let maxLineBytes: Int
        let maxEventBytes: Int

        static let standard = Limits(
            maxLineBytes: 64 * 1024,
            maxEventBytes: 256 * 1024
        )
    }

    private let limits: Limits
    private var line: [UInt8] = []
    private var lineOverflowed = false
    private var skipLineFeed = false
    private var frameDiscarded = false
    private var eventName: String?
    private var eventNameBytes = 0
    private var payload = Data()
    private var hasData = false

    init(limits: Limits = .standard) {
        self.limits = limits
    }

    /// Feeds one response byte. Returns a frame when the byte completes a
    /// valid event.
    mutating func consume(_ byte: UInt8) -> SSEFrame? {
        if skipLineFeed {
            skipLineFeed = false
            if byte == 0x0A { return nil }
        }
        switch byte {
        case 0x0A:
            return endLine()
        case 0x0D:
            skipLineFeed = true
            return endLine()
        default:
            appendLineByte(byte)
            return nil
        }
    }

    /// Ends the response. An unterminated line or event is incomplete and is
    /// dropped rather than emitted as a partial event.
    mutating func finish() {
        line.removeAll(keepingCapacity: false)
        lineOverflowed = false
        skipLineFeed = false
        clearFrame()
    }

    private mutating func appendLineByte(_ byte: UInt8) {
        guard !lineOverflowed else { return }
        guard line.count < limits.maxLineBytes else {
            line.removeAll(keepingCapacity: false)
            lineOverflowed = true
            discardFrame()
            return
        }
        line.append(byte)
    }

    private mutating func endLine() -> SSEFrame? {
        defer {
            line.removeAll(keepingCapacity: true)
            lineOverflowed = false
        }
        if lineOverflowed { return nil }
        guard line.isEmpty else {
            processLine()
            return nil
        }
        let frame = dispatch()
        clearFrame()
        return frame
    }

    private mutating func processLine() {
        guard !frameDiscarded else { return }
        guard line.first != 0x3A else { return }
        let colon = line.firstIndex(of: 0x3A)
        let fieldEnd = colon ?? line.endIndex
        let field = line[..<fieldEnd]
        var valueStart = colon.map { line.index(after: $0) } ?? line.endIndex
        if valueStart < line.endIndex, line[valueStart] == 0x20 {
            valueStart = line.index(after: valueStart)
        }
        let value = line[valueStart...]

        if field.elementsEqual("data".utf8) {
            guard String(bytes: value, encoding: .utf8) != nil else {
                discardFrame()
                return
            }
            let needed = value.count + (hasData ? 1 : 0)
            let used = payload.count + eventNameBytes
            guard used <= limits.maxEventBytes,
                  needed <= limits.maxEventBytes - used else {
                discardFrame()
                return
            }
            if hasData { payload.append(0x0A) }
            payload.append(contentsOf: value)
            hasData = true
        } else if field.elementsEqual("event".utf8) {
            guard let text = String(bytes: value, encoding: .utf8) else {
                discardFrame()
                return
            }
            let nextName = text.isEmpty ? nil : text
            let nextBytes = nextName?.utf8.count ?? 0
            let dataBytes = payload.count
            guard dataBytes <= limits.maxEventBytes,
                  nextBytes <= limits.maxEventBytes - dataBytes else {
                discardFrame()
                return
            }
            eventName = nextName
            eventNameBytes = nextBytes
        }
    }

    private mutating func dispatch() -> SSEFrame? {
        guard !frameDiscarded, hasData, !payload.isEmpty else { return nil }
        return SSEFrame(event: eventName, data: payload)
    }

    private mutating func discardFrame() {
        frameDiscarded = true
        eventName = nil
        eventNameBytes = 0
        payload.removeAll(keepingCapacity: true)
        hasData = false
    }

    private mutating func clearFrame() {
        frameDiscarded = false
        eventName = nil
        eventNameBytes = 0
        payload.removeAll(keepingCapacity: true)
        hasData = false
    }
}
