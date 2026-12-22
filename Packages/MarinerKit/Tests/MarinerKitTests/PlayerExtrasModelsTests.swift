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

    @Test("chapters decode from the marker contract, keep unknown ends and highlight by start")
    func chapterContractAndActiveSelection() throws {
        let json = """
        {
          "markers": [
            {"id": "c3", "kind": "chapter", "start_seconds": 300, "end_seconds": null, "title": null, "source": "embedded", "confidence": null},
            {"id": "i1", "kind": "intro", "start_seconds": 120, "end_seconds": 150, "source": "embedded"},
            {"id": "c1", "kind": "chapter", "start_seconds": 0, "end_seconds": 90, "title": "Opening", "source": "embedded"},
            {"id": "c2", "kind": "chapter", "start_seconds": 90, "title": "Second half", "source": "embedded"},
            {"id": "bad", "kind": "chapter", "start_seconds": -5, "title": "Invalid", "source": "embedded"},
            {"id": "dup", "kind": "chapter", "start_seconds": 90, "end_seconds": 30, "title": null, "source": "embedded"}
          ],
          "analysis_status": "completed"
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(MarkersResponse.self, from: Data(json.utf8))
        let chapters = response.chapters
        #expect(chapters.map(\.id) == ["c1", "c2", "dup", "c3"])
        #expect(chapters[0].endSeconds == 90)
        #expect(chapters[1].endSeconds == nil)
        #expect(chapters[2].endSeconds == 30)
        #expect(chapters[3].endSeconds == nil)
        #expect(chapters[0].title == "Opening")
        #expect(chapters[1].title == "Second half")
        #expect(chapters[2].title == nil)

        #expect(response.activeChapterIndex(at: -1) == -1)
        #expect(response.activeChapterIndex(at: 0) == 0)
        #expect(response.activeChapterIndex(at: 89.9) == 0)
        #expect(response.activeChapterIndex(at: 90) == 2)
        #expect(response.activeChapterIndex(at: 299.9) == 2)
        #expect(response.activeChapterIndex(at: 300) == 3)
        #expect(response.activeChapterIndex(at: 99_999) == 3)
        #expect(response.activeChapterIndex(at: .nan) == -1)
        #expect(MarkersResponse(markers: []).activeChapterIndex(at: 0) == -1)

        let nonFinite = MarkersResponse(
            markers: [
                MediaMarker(id: "nan", kind: "chapter", startSeconds: .nan),
                MediaMarker(id: "overflow", kind: "chapter", startSeconds: .greatestFiniteMagnitude)
            ],
            analysisStatus: "completed"
        )
        #expect(nonFinite.chapters.isEmpty)
        #expect(nonFinite.activeChapterIndex(at: 10) == -1)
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

    @Test("off-main parsing and preview formatting match synchronous output across overlaps, markup, RTL and timing")
    func offMainWebVTTMatchesSynchronousOutput() async throws {
        let vtt = "WEBVTT\r\n\r\nNOTE comment\r\n\r\n"
            + "00:00:01.000 --> 00:00:04.000 align:center\r\n"
            + "<b>Hello</b> &amp; welcome\r\n\r\n"
            + "00:00:02,500 --> 00:00:03,500\rSecond line<br>next &lt;tag&gt;\r\r"
            + "01:02:03.500 --> 01:02:05.000\r\n"
            + "مرحباً بالعالم\r\nשלום&nbsp;עולם\r\n\r\n"
            + "00:00:03.000 --> 00:00:04.500\r\n<i>Overlap</i>\r\n\r\n"
            + "malformed --> line\r\n\r\n"
        let expected = [
            VttCue(start: 1, end: 4, text: "Hello & welcome"),
            VttCue(start: 2.5, end: 3.5, text: "Second linenext <tag>"),
            VttCue(start: 3723.5, end: 3725, text: "مرحباً بالعالم\nשלום עולם"),
            VttCue(start: 3, end: 4.5, text: "Overlap"),
        ]
        let synchronous = WebVTT.parse(vtt)
        #expect(synchronous == expected)
        let asynchronous = try await WebVTT.parseOffMain(vtt)
        #expect(asynchronous == synchronous)

        #expect(WebVTT.activeText(in: asynchronous, at: 1.5) == "Hello & welcome")
        #expect(
            WebVTT.activeText(in: asynchronous, at: 2.75)
                == "Hello & welcome\nSecond linenext <tag>"
        )
        #expect(
            WebVTT.activeText(in: asynchronous, at: 3.25)
                == "Hello & welcome\nSecond linenext <tag>\nOverlap"
        )
        #expect(WebVTT.activeText(in: asynchronous, at: 4.25) == "Overlap")
        #expect(WebVTT.activeText(in: asynchronous, at: 4.5) == nil)
        #expect(
            WebVTT.activeText(in: asynchronous, at: 3724)
                == "مرحباً بالعالم\nשלום עולם"
        )

        let expectedPreview = """
        00:01 --> 00:04
        Hello & welcome

        00:02 --> 00:03
        Second linenext <tag>

        01:02:03 --> 01:02:05
        مرحباً بالعالم
        שלום עולם

        00:03 --> 00:04
        Overlap
        """
        #expect(SubtitlePreviewText.readable(vtt) == expectedPreview)
        let asynchronousPreview = try await SubtitlePreviewText.readableOffMain(vtt)
        #expect(asynchronousPreview == expectedPreview)
        let plain = "  plain RTL مرحبا  "
        #expect(SubtitlePreviewText.readable(plain) == "plain RTL مرحبا")
        let asynchronousPlain = try await SubtitlePreviewText.readableOffMain(plain)
        #expect(asynchronousPlain == "plain RTL مرحبا")
    }

    @Test("off-main parsing and preview construction honor pre-cancelled tasks")
    @MainActor
    func offMainWebVTTCancellation() async {
        let vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello"
        let parseTask = Task { try await WebVTT.parseOffMain(vtt) }
        parseTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await parseTask.value
        }
        let previewTask = Task { try await SubtitlePreviewText.readableOffMain(vtt) }
        previewTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await previewTask.value
        }
    }
}
