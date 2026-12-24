import AVFoundation
import CoreVideo
import Foundation
import Testing
#if os(macOS)
@testable import MarinerMac
#else
@testable import Mariner
#endif

@MainActor
@Suite("Shared video startup")
struct StartupVideoTests {
    @Test("Detaching clears output and releases the display callback even with a live layer")
    func detachReleasesObservation() {
        let startup = PlayerStartup()
        let layer = AVPlayerLayer(player: AVPlayer())
        weak var retained: NSObject?
        do {
            let owner = NSObject()
            retained = owner
            startup.observe(layer) { _ = owner }
        }
        #expect(retained != nil)
        startup.update(playing: true, buffering: false, outputReady: true)
        #expect(startup.hasOutput)
        startup.detach()
        #expect(retained == nil)
        #expect(!startup.hasOutput)
    }
}

@MainActor
enum StartupVideoFixture {
    enum FixtureError: Error {
        case writerStart
        case pixelBuffer
        case append
    }

    static func writePair() async throws -> [URL] {
        [
            try await writeVideo(red: 210, green: 54, blue: 48, seconds: 14),
            try await writeVideo(red: 38, green: 92, blue: 202, seconds: 14),
        ]
    }

    static func writeVideo(
        red: UInt8,
        green: UInt8,
        blue: UInt8,
        seconds: Double
    ) async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        let width = 160
        let height = 90
        let framesPerSecond: Int32 = 6
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 220_000,
                    AVVideoMaxKeyFrameIntervalKey: 6,
                ],
            ]
        )
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        guard writer.canAdd(input) else { throw FixtureError.writerStart }
        writer.add(input)
        guard writer.startWriting() else { throw FixtureError.writerStart }
        writer.startSession(atSourceTime: .zero)
        let frameCount = max(1, Int(seconds * Double(framesPerSecond)))
        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(1))
            }
            var buffer: CVPixelBuffer?
            let attributes = [
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            ] as CFDictionary
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                attributes,
                &buffer
            )
            guard status == kCVReturnSuccess, let buffer else {
                throw FixtureError.pixelBuffer
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                for row in 0..<height {
                    let line = bytes + row * bytesPerRow
                    for column in 0..<width {
                        let pixel = line + column * 4
                        pixel[0] = blue
                        pixel[1] = green
                        pixel[2] = red
                        pixel[3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let time = CMTime(value: CMTimeValue(frame), timescale: framesPerSecond)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw FixtureError.append
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw FixtureError.append }
        return url
    }
}
