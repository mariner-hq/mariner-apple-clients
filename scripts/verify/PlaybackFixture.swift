import AVFoundation
import CoreVideo
import Foundation
import UniformTypeIdentifiers

// AVAssetWriter delivers the initialization fragment followed by media
// fragments. Keep the data in memory until finishWriting has drained them.
final class SegmentCollector: NSObject, AVAssetWriterDelegate {
    private let lock = NSLock()
    private var fragments: [Data] = []

    func assetWriter(
        _ writer: AVAssetWriter,
        didOutputSegmentData data: Data,
        segmentType: AVAssetSegmentType
    ) {
        lock.withLock { fragments.append(data) }
    }

    func publish(in directory: URL) throws {
        let parts = lock.withLock { fragments }
        guard parts.count == 16 else { throw CocoaError(.fileWriteUnknown) }
        try parts[0].write(to: directory.appendingPathComponent("init.mp4"))
        for (index, data) in parts.dropFirst().enumerated() {
            try data.write(to: directory.appendingPathComponent("segment_\(index).m4s"))
        }
    }
}

// Generate a silent, moving test pattern locally so playback verification
// needs neither a bundled movie nor an external encoder.
@available(macOS 26, *)
func writeMovie(to url: URL, segmented: Bool) async throws {
    let width = 320
    let height = 180
    let writer: AVAssetWriter
    let collector = SegmentCollector()
    if segmented {
        writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(seconds: 4, preferredTimescale: 4)
        writer.initialSegmentStartTime = .zero
        writer.delegate = collector
    } else {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
    }
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [
            AVVideoMaxKeyFrameIntervalKey: 4,
            AVVideoAllowFrameReorderingKey: false
        ]
    ])
    let attributes = CVPixelBufferCreationAttributes(
        pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
        size: .init(width: width, height: height)
    )
    let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
    try writer.start()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<240 {
        var image = try CVMutablePixelBuffer(attributes)
        image.accessUnsafeMutableRawPlaneBytes { planes in
            let plane = planes[0]
            let pixels = plane.bytes.bindMemory(to: UInt32.self)
            for row in 0..<height {
                let offset = row * plane.properties.bytesPerRow / 4
                let color: UInt32 = row < 100 ? 0xff143145 : 0xff176867
                for column in 0..<width {
                    pixels[offset + column] = abs(column - frame * 4 % width) < 6 ? 0xff70ead3 : color
                }
            }
        }
        try await receiver.append(CVReadOnlyPixelBuffer(image), with: CMTime(value: Int64(frame), timescale: 4))
    }
    receiver.finish()
    await writer.finishWriting()
    if let error = writer.error { throw error }
    guard writer.status == .completed else { throw CocoaError(.fileWriteUnknown) }
    if segmented { try collector.publish(in: url) }
}

if #available(macOS 26, *) {
    try await writeMovie(
        to: URL(fileURLWithPath: CommandLine.arguments[1]),
        segmented: CommandLine.arguments.contains("--hls")
    )
} else {
    throw CocoaError(.featureUnsupported)
}
