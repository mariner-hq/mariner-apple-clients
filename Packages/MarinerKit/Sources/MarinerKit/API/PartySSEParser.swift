import Foundation

/// Incremental Server-Sent Events framing for the party room payloads.
///
/// Wraps the shared bounded SSE frame parser and maps each complete frame's
/// data payload to a typed room event. A malformed, incomplete or oversized
/// frame is discarded and the next frame starts clean.
struct PartySSEParser {
    struct Limits: Sendable, Equatable {
        let maxLineBytes: Int
        let maxEventBytes: Int

        static let standard = Limits(
            maxLineBytes: 64 * 1024,
            maxEventBytes: 256 * 1024
        )
    }

    private var parser: SSEFrameParser

    init(limits: Limits = .standard) {
        parser = SSEFrameParser(
            limits: SSEFrameParser.Limits(
                maxLineBytes: limits.maxLineBytes,
                maxEventBytes: limits.maxEventBytes
            )
        )
    }

    /// Feeds one response byte. Returns an event when the byte completes a
    /// valid frame.
    mutating func consume(_ byte: UInt8) -> PartyRoomEvent? {
        guard let frame = parser.consume(byte) else { return nil }
        return PartyRoomEvent.parse(frame.data)
    }

    /// Ends the response. An unterminated line or event is incomplete and is
    /// dropped rather than emitted as a partial event.
    mutating func finish() {
        parser.finish()
    }
}
