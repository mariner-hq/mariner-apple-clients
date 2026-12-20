import Foundation
import Testing
@testable import MarinerKit

@Suite("Playback planning")
struct PlaybackPlannerTests {
    private func info(
        container: String? = "mp4",
        video: String? = "h264",
        audio: String? = "aac",
        pixFmt: String? = "yuv420p"
    ) -> TechnicalInfo {
        TechnicalInfo(
            probeState: "ok",
            summary: TechnicalSummary(
                container: container,
                videoCodec: video,
                audioCodec: audio,
                videoPixFmt: pixFmt,
                durationSeconds: 3600
            )
        )
    }

    @Test("technical info defaults missing 0.4.0 HDR fields and decodes present ones")
    func technicalInfoHDRCompatibility() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let legacy = try decoder.decode(
            TechnicalInfo.self,
            from: Data(#"{"probe_state":"pending"}"#.utf8)
        )
        #expect(!legacy.sourceHdr)
        #expect(!legacy.highBitDepth)
        #expect(!legacy.hdrOutputAvailable)
        #expect(legacy.hdrOutputCodec == nil)

        let current = try decoder.decode(
            TechnicalInfo.self,
            from: Data("""
            {"probe_state":"ok","source_hdr":true,"high_bit_depth":true,
             "hdr_output_available":true,"hdr_output_codec":"hevc"}
            """.utf8)
        )
        #expect(current.sourceHdr)
        #expect(current.highBitDepth)
        #expect(current.hdrOutputAvailable)
        #expect(current.hdrOutputCodec == "hevc")
    }

    @Test("mp4 h264/aac plays directly")
    func directMP4() {
        let plan = PlaybackPlanner.plan(for: info())
        #expect(plan.mode == .direct)
        #expect(plan.reason == .directSupported)
    }

    @Test("mp4 hevc/ac3 plays directly and 10-bit h264 goes to HLS")
    func codecVariants() {
        #expect(PlaybackPlanner.plan(for: info(video: "hevc", audio: "ac3", pixFmt: "yuv420p10le")).mode == .direct)
        let highBit = PlaybackPlanner.plan(for: info(pixFmt: "yuv420p10le"))
        #expect(highBit.mode == .hls)
        #expect(highBit.reason == .highBitDepth)
        let av1 = PlaybackPlanner.plan(for: info(video: "av1"))
        #expect(av1.mode == .hls)
        #expect(av1.reason == .codecUnsupported)
    }

    @Test("mkv webm avi containers use HLS")
    func unsupportedContainers() {
        for container in ["matroska", "webm", "avi"] {
            let plan = PlaybackPlanner.plan(for: info(container: container))
            #expect(plan.mode == .hls)
            #expect(plan.reason == .containerUnsupported)
        }
        let commaJoined = PlaybackPlanner.plan(for: info(container: "mov,mp4,m4a"))
        #expect(commaJoined.mode == .direct)
    }

    @Test("details predict the player plan only for inspected sources")
    func expectedPlayback() {
        let mp4 = info(container: "mov,mp4,m4a,3gp,3g2,mj2")
        #expect(PlaybackPlanner.expectedMode(for: mp4) == .direct)
        let arabic = AppStrings.forLocale(.ar)
        #expect(arabic.expectedPlayback(mp4) == "وضع التشغيل المتوقع: تشغيل مباشر")
        #expect(arabic.expectedPlayback(info(container: "matroska")) == "وضع التشغيل المتوقع: بث متكيف")
        #expect(arabic.expectedPlayback(TechnicalInfo()) == arabic.player.modeAtStart)
        #expect(PlaybackPlanner.expectedMode(for: info(container: "matroska")) == .hls)
        #expect(PlaybackPlanner.expectedMode(for: info(container: nil)) == nil)
        #expect(PlaybackPlanner.expectedMode(for: info(video: nil, audio: nil)) == nil)
        for state in ["pending", "failed"] {
            let incomplete = TechnicalInfo(probeState: state, summary: mp4.summary)
            #expect(PlaybackPlanner.expectedMode(for: incomplete) == nil)
        }
    }

    @Test("missing probe or summary falls back to HLS")
    func missingProbe() {
        #expect(PlaybackPlanner.plan(for: nil).reason == .probeUnavailable)
        let pending = TechnicalInfo(probeState: "pending", summary: nil)
        #expect(PlaybackPlanner.expectedMode(for: pending) == nil)
        let plan = PlaybackPlanner.plan(for: pending)
        #expect(plan.mode == .hls)
        #expect(plan.reason == .probeUnavailable)
    }

    @Test("audio-only native formats direct-play; unknown audio containers use HLS")
    func audioOnly() {
        #expect(PlaybackPlanner.plan(for: info(container: "mp3", video: nil, audio: "mp3")).mode == .direct)
        #expect(PlaybackPlanner.plan(for: info(container: "flac", video: nil, audio: "flac")).mode == .direct)
        let ogg = PlaybackPlanner.plan(for: info(container: "ogg", video: nil, audio: "vorbis"))
        #expect(ogg.mode == .hls)
        #expect(ogg.reason == .containerUnsupported)
    }

    @Test("resume position ignores completed and non-positive states")
    func resumePosition() {
        let inProgress = PlaybackState(
            mediaItemId: "m1",
            positionSeconds: 120,
            durationSeconds: 600,
            completed: false,
            updatedAt: 1
        )
        #expect(PlaybackPlanner.resumePosition(from: inProgress) == 120)
        #expect(PlaybackPlanner.resumePosition(from: inProgress, knownDuration: 100) == 100)

        let completed = PlaybackState(
            mediaItemId: "m1",
            positionSeconds: 590,
            durationSeconds: 600,
            completed: true,
            updatedAt: 1
        )
        #expect(PlaybackPlanner.resumePosition(from: completed) == 0)
        #expect(PlaybackPlanner.resumePosition(from: nil) == 0)
    }
}
