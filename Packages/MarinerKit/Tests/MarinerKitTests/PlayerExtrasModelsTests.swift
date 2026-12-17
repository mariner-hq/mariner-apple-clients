import Foundation
import Testing
@testable import MarinerKit

@Suite("Player extras models")
struct PlayerExtrasModelsTests {
    @Test("parses WebVTT cues with timestamps, tags and entities")
    func parsesWebVTT() {
        let vtt = """
        WEBVTT

        NOTE comment block

        1
        00:00:01.000 --> 00:00:04.500 align:center
        <b>Hello</b> &amp; welcome

        01:02.000 --> 01:05.000
        Second line<br>next

        malformed --> line

        """
        let cues = WebVTT.parse(vtt)
        #expect(cues.count == 2)
        #expect(cues[0].start == 1.0)
        #expect(cues[0].end == 4.5)
        #expect(cues[0].text == "Hello & welcome")
        #expect(cues[1].start == 62.0)
        #expect(cues[1].end == 65.0)
        #expect(cues[1].text.contains("Second line"))

        #expect(WebVTT.activeText(in: cues, at: 0.5) == nil)
        #expect(WebVTT.activeText(in: cues, at: 2.0) == "Hello & welcome")
        #expect(WebVTT.activeText(in: cues, at: 62.5)?.contains("Second line") == true)
        #expect(WebVTT.activeText(in: cues, at: 65.0) == nil)
    }

    @Test("markers select the active intro/credits skip window and sort chapters")
    func markers() {
        let markers = MarkersResponse(
            markers: [
                MediaMarker(id: "c2", kind: "chapter", startSeconds: 300, endSeconds: 400, title: "Two"),
                MediaMarker(id: "i1", kind: "intro", startSeconds: 10, endSeconds: 70),
                MediaMarker(id: "c1", kind: "chapter", startSeconds: 60, endSeconds: nil, title: "One"),
                MediaMarker(id: "cr1", kind: "credits", startSeconds: 2900, endSeconds: 3100),
                MediaMarker(id: "bad", kind: "intro", startSeconds: 100, endSeconds: 100),
            ],
            analysisStatus: "completed"
        )
        #expect(markers.chapters.map(\.id) == ["c1", "c2"])
        #expect(markers.activeSkipMarker(at: 5) == nil)
        #expect(markers.activeSkipMarker(at: 10)?.id == "i1")
        #expect(markers.activeSkipMarker(at: 69.9)?.id == "i1")
        #expect(markers.activeSkipMarker(at: 70) == nil)
        #expect(markers.activeSkipMarker(at: 2950)?.id == "cr1")
        #expect(!markers.isAnalysisPending)
        #expect(MarkersResponse(markers: [], analysisStatus: "pending").isAnalysisPending)
    }

    @Test("trickplay manifest picks the nearest covering frame")
    func trickplayFrames() {
        let frames = (0..<5).map { TrickplayFrame(t: Double($0) * 10, x: ($0 % 10) * 320, y: ($0 / 10) * 180) }
        let manifest = TrickplayManifest(
            spriteUrl: "/api/v1/items/m1/trickplay/sprite.jpg",
            thumbWidth: 320,
            thumbHeight: 180,
            tileColumns: 10,
            tileRows: 1,
            intervalSeconds: 10,
            frameCount: 5,
            frames: frames
        )
        #expect(manifest.frame(at: 0)?.t == 0)
        #expect(manifest.frame(at: 24)?.t == 20)
        #expect(manifest.frame(at: 99)?.t == 40)
        #expect(manifest.frame(at: -5)?.t == 0)
        let empty = TrickplayManifest(
            spriteUrl: "",
            thumbWidth: 320,
            thumbHeight: 180,
            tileColumns: 10,
            tileRows: 1,
            intervalSeconds: 10,
            frameCount: 0,
            frames: []
        )
        #expect(empty.frame(at: 10) == nil)
    }

    @Test("subtitle track labels prefer title, then language, then format")
    func subtitleLabel() {
        let titled = SubtitleTrack(
            id: "s1",
            mediaItemId: "m1",
            format: "srt",
            source: "external",
            servable: true,
            language: "en",
            title: "English SDH"
        )
        #expect(titled.label == "English SDH")
        let language = SubtitleTrack(
            id: "s2",
            mediaItemId: "m1",
            format: "srt",
            source: "embedded",
            servable: true,
            language: "fr"
        )
        #expect(language.label == "FR")
        let fallback = SubtitleTrack(
            id: "s3",
            mediaItemId: "m1",
            format: "vtt",
            source: "embedded",
            servable: true
        )
        #expect(fallback.label == "VTT")
    }
}
