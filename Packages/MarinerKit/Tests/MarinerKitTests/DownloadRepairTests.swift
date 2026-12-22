import AVFoundation
import Foundation
import Testing
@testable import MarinerKit

private final class AckBox: @unchecked Sendable {
    private let lock = NSLock()
    private var marked = false
    private var count = 0

    func mark() {
        lock.withLock {
            marked = true
            count += 1
        }
    }

    var isMarked: Bool { lock.withLock { marked } }
    var markedCount: Int { lock.withLock { count } }
}

private final class ValueBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value { lock.withLock { value } }
    func set(_ value: Value) { lock.withLock { self.value = value } }
}

private final class ProgressRecorder: @unchecked Sendable {
    struct Sample: Sendable, Equatable {
        let received: Int64
        let expected: Int64?
    }

    private let lock = NSLock()
    private var samples: [Sample] = []

    func record(received: Int64, expected: Int64?) {
        lock.withLock { samples.append(Sample(received: received, expected: expected)) }
    }

    var all: [Sample] { lock.withLock { samples } }
}

private final class DownloadTestClock: @unchecked Sendable {
    private struct Waiter {
        let deadline: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, Error>
    }

    private enum StartDecision {
        case resume
        case cancel
        case wait
    }

    private let lock = NSLock()
    private let origin: ContinuousClock.Instant
    private var offset: Duration = .zero
    private var waiters: [UUID: Waiter] = [:]
    private var sleepObservers: [CheckedContinuation<Void, Never>] = []
    private var emptyObservers: [CheckedContinuation<Void, Never>] = []
    private var deadlines: [ContinuousClock.Instant] = []

    init() {
        origin = ContinuousClock.now
    }

    var timing: DownloadTransferTiming {
        let clock = self
        return DownloadTransferTiming(
            now: { clock.now() },
            sleep: { deadline, tolerance in
                try await clock.sleep(until: deadline, tolerance: tolerance)
            }
        )
    }

    func now() -> ContinuousClock.Instant {
        lock.withLock { currentLocked() }
    }

    var sleepDeadlines: [ContinuousClock.Instant] {
        lock.withLock { deadlines }
    }

    private func currentLocked() -> ContinuousClock.Instant {
        origin.advanced(by: offset)
    }

    private func takeSleepObserversLocked() -> [CheckedContinuation<Void, Never>] {
        let observers = sleepObservers
        sleepObservers.removeAll()
        return observers
    }

    private func takeEmptyObserversLocked() -> [CheckedContinuation<Void, Never>] {
        guard waiters.isEmpty else { return [] }
        let observers = emptyObservers
        emptyObservers.removeAll()
        return observers
    }

    func advance(by duration: Duration) {
        let outcome: (due: [CheckedContinuation<Void, Error>], empty: [CheckedContinuation<Void, Never>])
        outcome = lock.withLock {
            offset += duration
            let now = currentLocked()
            let dueIDs = waiters.compactMap { $0.value.deadline <= now ? $0.key : nil }
            let due = dueIDs.compactMap { waiters.removeValue(forKey: $0)?.continuation }
            return (due, takeEmptyObserversLocked())
        }
        for continuation in outcome.due {
            continuation.resume()
        }
        for continuation in outcome.empty {
            continuation.resume()
        }
    }

    func waitForSleep() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                if !waiters.isEmpty { return true }
                sleepObservers.append(continuation)
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
    }

    func waitForNoSleepers() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                if waiters.isEmpty { return true }
                emptyObservers.append(continuation)
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
    }

    func sleep(
        until deadline: ContinuousClock.Instant,
        tolerance: Duration
    ) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let outcome: (decision: StartDecision, observers: [CheckedContinuation<Void, Never>])
                outcome = lock.withLock {
                    if Task.isCancelled {
                        return (.cancel, [])
                    }
                    if deadline <= currentLocked() {
                        return (.resume, [])
                    }
                    waiters[id] = Waiter(deadline: deadline, continuation: continuation)
                    deadlines.append(deadline)
                    return (.wait, takeSleepObserversLocked())
                }
                for observer in outcome.observers {
                    observer.resume()
                }
                switch outcome.decision {
                case .resume:
                    continuation.resume()
                case .cancel:
                    continuation.resume(throwing: CancellationError())
                case .wait:
                    break
                }
            }
        } onCancel: {
            let outcome: (waiter: Waiter?, empty: [CheckedContinuation<Void, Never>])
            outcome = lock.withLock {
                let removed = waiters.removeValue(forKey: id)
                return (removed, takeEmptyObserversLocked())
            }
            for observer in outcome.empty {
                observer.resume()
            }
            outcome.waiter?.continuation.resume(throwing: CancellationError())
        }
    }
}

private struct SyntheticMedia {
    let bytes: Data
    let folder: URL
}

@MainActor
@Suite("Download repair regressions", .timeLimit(.minutes(1)))
struct DownloadRepairRegressionTests {
    private let baseURL = URL(string: "https://mariner.test:7797")!
    private let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    private nonisolated static func downloadJSON(
        id: String = "d1",
        media: String = "m1",
        userId: String = "u1",
        title: String = "Arrival",
        status: String = "preparing",
        percent: Double? = nil,
        fileSize: Int? = nil,
        error: String? = nil,
        container: String = "mp4",
        videoCodec: String = "h264"
    ) -> String {
        let progress = percent.map {
            #","progress":{"done":\#(Int($0)),"unit":"percent","percent":\#($0),"total":100}"#
        } ?? ""
        let size = fileSize.map { #","file_size":\#($0)"# } ?? ""
        let errorField = error.map {
            #","error":"\#($0)""#
        } ?? ""
        return """
        {"id":"\(id)","user_id":"\(userId)","media_item_id":"\(media)","title":"\(title)",
         "status":"\(status)","tier_name":"720p","container":"\(container)",
         "video_codec":"\(videoCodec)","audio_codec":"aac",
         "estimated_bytes":1048576,"created_at":1700000000\(progress)\(size)\(errorField)}
        """
    }

    private func decodeOriginal(_ json: String) throws -> DownloadOriginal {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(DownloadOriginal.self, from: Data(json.utf8))
    }

    private func decodeItem(
        id: String = "d1",
        media: String = "m1",
        userId: String = "u1",
        title: String = "Arrival",
        status: String = "preparing",
        percent: Double? = nil,
        fileSize: Int? = nil,
        error: String? = nil,
        waitingReason: String? = nil,
        container: String = "mp4",
        videoCodec: String = "h264"
    ) throws -> DownloadItem {
        let json = Self.downloadJSON(
            id: id,
            media: media,
            userId: userId,
            title: title,
            status: status,
            percent: percent,
            fileSize: fileSize,
            error: nil,
            container: container,
            videoCodec: videoCodec
        )
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard error != nil || waitingReason != nil else {
            return try decoder.decode(DownloadItem.self, from: Data(json.utf8))
        }
        var object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] ?? [:]
        if let error { object["error"] = error }
        if let waitingReason { object["waiting_reason"] = waitingReason }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try decoder.decode(DownloadItem.self, from: data)
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        _ message: String = "condition",
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            if ContinuousClock.now >= deadline {
                Issue.record("Timed out waiting for \(message)")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func stagingFiles(in directory: URL) -> [URL] {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory != true, url.lastPathComponent.hasSuffix(".part") {
                files.append(url)
            }
        }
        return files
    }

    private func syntheticWAV() throws -> SyntheticMedia {
        let folder = URL.temporaryDirectory
            .appendingPathComponent("mariner-fixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("fixture.wav")
        try {
            let sampleRate = 16_000.0
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let frames = AVAudioFrameCount(sampleRate * 4)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            let channel = try #require(buffer.floatChannelData)
            channel[0].update(repeating: Float(0), count: Int(frames))
            try file.write(from: buffer)
        }()
        let data = try Data(contentsOf: url)
        return SyntheticMedia(bytes: data, folder: folder)
    }

    private func playableEvents() -> (AsyncStream<PlaybackPlayerEvent>, AsyncStream<PlaybackPlayerEvent>.Continuation) {
        let (stream, continuation) = AsyncStream<PlaybackPlayerEvent>.makeStream()
        let timeout = Task {
            try? await Task.sleep(for: .seconds(5))
            continuation.finish()
        }
        continuation.onTermination = { _ in timeout.cancel() }
        return (stream, continuation)
    }

    private func assertPlays(_ url: URL) async throws {
        let player = AVPlaybackPlayer()
        defer { player.clearItem() }
        let (stream, output) = playableEvents()
        defer { output.finish() }
        player.eventHandler = { output.yield($0) }
        player.install(url: url, headers: [:])
        let ready = await stream.first { @Sendable event in
            if case .itemStatus(let status, _) = event { return status == .readyToPlay }
            return false
        }
        #expect(ready != nil)
        #expect(player.itemDurationSeconds >= 3.5)
    }

    @Test("requesting a ready server copy acknowledges before the local transfer finishes")
    func readyRequestAcknowledgesFirst() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = RequestLog()
        let fileGate = DownloadTestGate()
        let readyJSON = Self.downloadJSON(status: "ready")
        let testSession = DownloadTestSession { request in
            log.append(request)
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/api/v1/items/m1/download"):
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data(readyJSON.utf8)
                )
            case ("GET", "/api/v1/downloads/d1/file"):
                return .init(body: Data("video".utf8), beforeResponse: fileGate)
            default:
                return .init(
                    status: 404,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
                )
            }
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let store = DownloadsStore(directory: root, userID: "u1")
        let acknowledged = AckBox()
        let creation = Task { @MainActor in
            let item = await store.startDownload(
                itemId: "m1",
                title: "Arrival",
                tier: "720p",
                videoCodec: "h264",
                client: client
            )
            if item != nil { acknowledged.mark() }
        }
        for _ in 0..<200 where !log.requests.contains(where: { $0.url?.path == "/api/v1/downloads/d1/file" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(150))
        let acknowledgedEarly = acknowledged.isMarked
        fileGate.open()
        _ = await creation.value
        try await waitUntil("automatic save to finish") {
            store.items.first.map { store.isSaved($0) } ?? false
        }
        #expect(acknowledgedEarly)
        #expect(store.isSaved(try #require(store.items.first)))
    }

    @Test("an explicit foreground refresh waits for and follows an in-flight snapshot")
    func foregroundRefreshCoalesces() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = RequestLog()
        let firstGate = DownloadTestGate()
        let preparing = Self.downloadJSON(status: "preparing", percent: 10)
        let later = Self.downloadJSON(status: "preparing", percent: 80)
        let stub = StubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            let count = log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count
            if count == 1 {
                var response = MockURLProtocol.Stub(json: "[\(preparing)]")
                response.beforeDelivery = { await firstGate.wait() }
                return response
            }
            return .init(json: "[\(later)]")
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadsStore(directory: root)
        let initial = Task { await store.load(client: client) }
        for _ in 0..<200 where log.requests.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        let foreground = Task { await store.refresh(client: client) }
        firstGate.open()
        await initial.value
        await foreground.value
        let requests = log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count
        #expect(requests == 2)
        #expect(store.items.first?.progress?.percent == 80)
    }

    @Test("iOS policy requires an explicit save tap and publishes a verified copy for relaunch")
    func explicitSaveAndRelaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = RequestLog()
        let body = Data("video-bytes".utf8)
        let ready = Self.downloadJSON(status: "ready", fileSize: body.count)
        let testSession = DownloadTestSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/downloads" {
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(ready)]".utf8)
                )
            }
            if request.url?.path == "/api/v1/downloads/d1/file" {
                return .init(body: body)
            }
            return .init(
                status: 404,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false
        )
        await store.load(client: client)
        let item = try #require(store.items.first)
        #expect(!store.isSaved(item))
        let initialFileRequests = log.requests.filter { $0.url?.path == "/api/v1/downloads/d1/file" }.count
        #expect(initialFileRequests == 0)
        await store.save(item, client: client)
        #expect(store.isSaved(item))
        #expect(store.localTransfers[item.id] == nil)
        let url = try #require(store.localURL(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: url) == body)
        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        #expect(stagingFiles(in: root).isEmpty)
        let fileRequests = log.requests.filter { $0.url?.path == "/api/v1/downloads/d1/file" }.count
        #expect(fileRequests == 1)

        let relaunched = DownloadsStore(directory: root, userID: "u1")
        await relaunched.restoreLocalCopies()
        #expect(relaunched.items.map(\.id) == ["d1"])
        #expect(relaunched.isSaved(try #require(relaunched.items.first)))
        let copy = try #require(relaunched.localPlaybackCopy(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: copy.url) == body)
        #expect(fileRequests == 1)
    }

    @Test("unknown length transfers show byte progress without inventing a total")
    func unknownLengthProgress() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = Data(repeating: 0x5A, count: 32)
        let progress = ProgressRecorder()
        let firstProgress = DownloadTestGate()
        defer { firstProgress.open() }
        let testSession = DownloadTestSession { request in
            guard request.url?.path == "/api/v1/downloads/d1/file" else {
                return .init(status: 404, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
            }
            return .init(
                headers: ["Content-Type": "video/mp4"],
                body: body,
                chunkSize: 4,
                gateBeforeChunk: 1,
                gate: firstProgress
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let destination = folder.appendingPathComponent("unknown.bin")
        try await client.downloadFile(
            downloadId: "d1",
            to: destination,
            expectedBytes: nil,
            policy: DownloadTransferPolicy(
                stallTimeout: .seconds(2),
                progressInterval: .zero
            )
        ) { received, expected in
            #expect(expected == nil)
            progress.record(received: received, expected: expected)
            firstProgress.open()
        }
        #expect(try Data(contentsOf: destination) == body)
        let samples = progress.all
        #expect(samples.last?.received == Int64(body.count))
        #expect(samples.allSatisfy { $0.expected == nil })
        #expect(samples.count >= 2)
        #expect(samples.count <= 8)
        #expect(samples.filter { $0.received == Int64(body.count) }.count == 1)
    }

    @Test("fast chunk delivery coalesces progress to bounded updates")
    func boundedProgressUpdates() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = Data(repeating: 0x42, count: 64)
        let progress = ProgressRecorder()
        let firstProgress = DownloadTestGate()
        defer { firstProgress.open() }
        let testSession = DownloadTestSession { request in
            guard request.url?.path == "/api/v1/downloads/d1/file" else {
                return .init(status: 404, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
            }
            return .init(
                headers: ["Content-Type": "video/mp4", "Content-Length": String(body.count)],
                body: body,
                chunkSize: 1,
                gateBeforeChunk: 1,
                gate: firstProgress
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let destination = folder.appendingPathComponent("bounded.bin")
        try await client.downloadFile(
            downloadId: "d1",
            to: destination,
            expectedBytes: body.count,
            policy: DownloadTransferPolicy(
                stallTimeout: .seconds(2),
                progressInterval: .seconds(60)
            )
        ) { received, expected in
            progress.record(received: received, expected: expected)
            firstProgress.open()
        }
        #expect(try Data(contentsOf: destination) == body)
        let samples = progress.all
        #expect(samples.last?.received == Int64(body.count))
        #expect(samples.map(\.received) == [1, Int64(body.count)])
        #expect(samples.allSatisfy { $0.expected == Int64(body.count) })
    }

    @Test("stalled transfer cancels underlying work, cleans partials and recovers on retry")
    func stallAndRetry() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let body = Data(repeating: 0xAB, count: 20)
        let phase = ValueBox(0)
        let stopped = AckBox()
        let log = RequestLog()
        let testSession = DownloadTestSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/downloads" {
                let ready = Self.downloadJSON(status: "ready", fileSize: body.count)
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(ready)]".utf8)
                )
            }
            if request.url?.path == "/api/v1/downloads/d1/file" {
                if phase.get() == 0 {
                    return .init(
                        headers: ["Content-Type": "video/mp4", "Content-Length": String(body.count)],
                        body: body,
                        chunkSize: 4,
                        stallAfterChunks: 1,
                        onStop: { stopped.mark() }
                    )
                }
                return .init(body: body)
            }
            return .init(
                status: 404,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let clock = DownloadTestClock()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transferPolicy: DownloadTransferPolicy(
                stallTimeout: .milliseconds(150),
                progressInterval: .zero
            ),
            transferTiming: clock.timing
        )
        await store.load(client: client)
        let item = try #require(store.items.first)
        let stalledSave = Task { @MainActor in
            await store.save(item, client: client)
        }
        try await waitUntil(timeout: .seconds(10), "first chunk delivery") {
            store.localTransfers["d1"]?.receivedBytes == 4
        }
        await clock.waitForSleep()
        clock.advance(by: .milliseconds(151))
        await stalledSave.value
        let stalled = try #require(store.localTransfers["d1"])
        #expect(stalled.phase == .failed)
        #expect(stalled.message == DownloadTransferError.stalled.localizedDescription)
        #expect(stalled.receivedBytes == 4)
        #expect(stalled.expectedBytes == Int64(body.count))
        #expect(store.errorMessage == DownloadTransferError.stalled.localizedDescription)
        #expect(!store.isSaved(item))
        #expect(store.items.map(\.id) == ["d1"])
        #expect(store.items.first?.status == "ready")
        // URLProtocol.stopLoading can arrive after URLSession reports completion.
        try await waitUntil("stalled transfer to stop") { stopped.isMarked }
        #expect(stagingFiles(in: root).isEmpty)
        let cancelRequests = log.requests.filter { $0.url?.path == "/api/v1/downloads/d1/cancel" }.count
        let deleteRequests = log.requests.filter {
            $0.url?.path == "/api/v1/downloads/d1" && $0.httpMethod == "DELETE"
        }.count
        #expect(cancelRequests == 0)
        #expect(deleteRequests == 0)

        phase.set(1)
        await store.save(item, client: client)
        #expect(store.isSaved(item))
        #expect(store.localTransfers["d1"] == nil)
        #expect(store.errorMessage == nil)
        await clock.waitForNoSleepers()
        let url = try #require(store.localURL(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: url) == body)
    }

    @Test("a stalled response with zero body bytes times out and recovers cleanly")
    func noByteStall() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let body = Data(repeating: 0x91, count: 16)
        let phase = ValueBox(0)
        let stopped = AckBox()
        let responseDelivered = AckBox()
        let testSession = DownloadTestSession { request in
            if request.url?.path == "/api/v1/downloads" {
                let ready = Self.downloadJSON(status: "ready", fileSize: body.count)
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(ready)]".utf8)
                )
            }
            if request.url?.path == "/api/v1/downloads/d1/file" {
                if phase.get() == 0 {
                    return .init(
                        headers: ["Content-Type": "video/mp4", "Content-Length": String(body.count)],
                        body: body,
                        stallAfterChunks: 0,
                        onStop: { stopped.mark() },
                        onResponseDelivered: { responseDelivered.mark() }
                    )
                }
                return .init(body: body)
            }
            return .init(status: 404, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let clock = DownloadTestClock()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transferPolicy: DownloadTransferPolicy(
                stallTimeout: .milliseconds(120),
                progressInterval: .zero
            ),
            transferTiming: clock.timing
        )
        await store.load(client: client)
        let item = try #require(store.items.first)
        let stalledSave = Task { @MainActor in
            await store.save(item, client: client)
        }
        try await waitUntil(timeout: .seconds(10), "stalled response delivery") {
            responseDelivered.isMarked
        }
        await clock.waitForSleep()
        clock.advance(by: .milliseconds(121))
        await stalledSave.value
        let stalled = try #require(store.localTransfers["d1"])
        #expect(stalled.phase == .failed)
        #expect(stalled.receivedBytes == 0)
        #expect(stalled.expectedBytes == Int64(body.count))
        #expect(stalled.message == DownloadTransferError.stalled.localizedDescription)
        try await waitUntil("stalled transfer to stop") { stopped.isMarked }
        #expect(!store.isSaved(item))
        #expect(store.items.first?.status == "ready")
        #expect(stagingFiles(in: root).isEmpty)
        phase.set(1)
        await store.save(item, client: client)
        #expect(store.isSaved(item))
        await clock.waitForNoSleepers()
        let url = try #require(store.localURL(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: url) == body)
    }

    @Test("failed new transfers and relaunch preserve existing installed copies")
    func existingCopiesPreserved() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let existing = Data("existing-copy".utf8)
        let retryBody = Data(repeating: 0x52, count: 16)
        let phase = ValueBox(0)
        let stalledResponseDelivered = AckBox()
        let d1 = Self.downloadJSON(
            id: "d1",
            media: "m1",
            title: "Existing",
            status: "ready",
            fileSize: existing.count
        )
        let d2 = Self.downloadJSON(
            id: "d2",
            media: "m2",
            title: "Second",
            status: "ready",
            fileSize: retryBody.count
        )
        let testSession = DownloadTestSession { request in
            switch request.url?.path {
            case "/api/v1/downloads":
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(d1),\(d2)]".utf8)
                )
            case "/api/v1/downloads/d1/file":
                return .init(body: existing)
            case "/api/v1/downloads/d2/file":
                if phase.get() == 0 {
                    return .init(
                        headers: ["Content-Type": "video/mp4", "Content-Length": String(retryBody.count)],
                        body: retryBody,
                        stallAfterChunks: 0,
                        onResponseDelivered: { stalledResponseDelivered.mark() }
                    )
                }
                return .init(body: retryBody)
            default:
                return .init(status: 404, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
            }
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let clock = DownloadTestClock()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transferPolicy: DownloadTransferPolicy(
                stallTimeout: .milliseconds(120),
                progressInterval: .milliseconds(10)
            ),
            transferTiming: clock.timing
        )
        await store.load(client: client)
        let firstItem = try #require(store.items.first { $0.id == "d1" })
        let secondItem = try #require(store.items.first { $0.id == "d2" })
        await store.save(firstItem, client: client)
        #expect(store.isSaved(firstItem))
        let originalURL = try #require(store.localURL(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: originalURL) == existing)

        await clock.waitForNoSleepers()
        let stalledReplacement = Task { @MainActor in
            await store.save(secondItem, client: client)
        }
        try await waitUntil(timeout: .seconds(10), "stalled replacement response") {
            stalledResponseDelivered.isMarked
        }
        await clock.waitForSleep()
        clock.advance(by: .milliseconds(121))
        await stalledReplacement.value
        #expect(!store.isSaved(secondItem))
        let failedTransfer = try #require(store.localTransfers["d2"])
        #expect(failedTransfer.phase == .failed)
        #expect(failedTransfer.message == DownloadTransferError.stalled.localizedDescription)
        #expect(store.isSaved(firstItem))
        #expect(store.localURL(for: "m1", downloadID: "d1") == originalURL)
        #expect(try Data(contentsOf: originalURL) == existing)
        #expect(store.localPlaybackCopy(for: "m1", downloadID: "d1") != nil)
        #expect(stagingFiles(in: root).isEmpty)

        let relaunched = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transferPolicy: DownloadTransferPolicy(
                stallTimeout: .milliseconds(120),
                progressInterval: .milliseconds(10)
            ),
            transferTiming: clock.timing
        )
        await relaunched.restoreLocalCopies()
        #expect(relaunched.items.map(\.id) == ["d1"])
        #expect(relaunched.isSaved(firstItem))
        #expect(relaunched.localPlaybackCopy(for: "m1", downloadID: "d1") != nil)
        #expect(try Data(contentsOf: try #require(relaunched.localURL(for: "m1"))) == existing)

        phase.set(1)
        await relaunched.save(secondItem, client: client)
        #expect(relaunched.isSaved(secondItem))
        #expect(relaunched.isSaved(firstItem))
        #expect(try Data(contentsOf: originalURL) == existing)
        await clock.waitForNoSleepers()
        let secondURL = try #require(
            relaunched.localURL(for: "m2", downloadID: "d2")
        )
        #expect(try Data(contentsOf: secondURL) == retryBody)
    }

    @Test("foreground refresh advances a suspended active download without auto transfer")
    func foregroundRefreshWhileSuspended() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = RequestLog()
        let phase = ValueBox(0)
        let body = Data("video-bytes".utf8)
        let preparing = Self.downloadJSON(status: "preparing", percent: 25)
        let ready = Self.downloadJSON(status: "ready", fileSize: body.count)
        let testSession = DownloadTestSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/downloads" {
                let payload = phase.get() == 0 ? preparing : ready
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(payload)]".utf8)
                )
            }
            if request.url?.path == "/api/v1/downloads/d1/file" {
                return .init(body: body)
            }
            return .init(status: 404, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false
        )
        await store.load(client: client)
        #expect(store.items.first?.status == "preparing")
        store.startMonitoring(client: client, interval: .seconds(30))
        store.stopMonitoring()
        phase.set(1)
        await store.refreshIfActive(client: client)
        #expect(store.items.first?.status == "ready")
        let fileRequests = log.requests.filter { $0.url?.path == "/api/v1/downloads/d1/file" }.count
        #expect(fileRequests == 0)
        let item = try #require(store.items.first)
        await store.save(item, client: client)
        #expect(store.isSaved(item))
    }

    @Test("slow progressing transfer is not treated as stalled")
    func slowProgressIsNotStalled() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let body = Data(repeating: 0x7E, count: 40)
        let gates = (0..<4).map { _ in DownloadTestGate() }
        defer { for gate in gates { gate.open() } }
        let chunkGates = Dictionary(
            uniqueKeysWithValues: gates.enumerated().map { ($0.offset + 1, $0.element) }
        )
        let testSession = DownloadTestSession { request in
            if request.url?.path == "/api/v1/downloads" {
                let ready = Self.downloadJSON(status: "ready", fileSize: body.count)
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(ready)]".utf8)
                )
            }
            if request.url?.path == "/api/v1/downloads/d1/file" {
                return .init(
                    headers: ["Content-Type": "video/mp4", "Content-Length": String(body.count)],
                    body: body,
                    chunkSize: 8,
                    chunkGates: chunkGates
                )
            }
            return .init(status: 404, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let clock = DownloadTestClock()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transferPolicy: DownloadTransferPolicy(
                stallTimeout: .milliseconds(300),
                progressInterval: .zero
            ),
            transferTiming: clock.timing
        )
        await store.load(client: client)
        let item = try #require(store.items.first)
        let saveTask = Task { @MainActor in
            await store.save(item, client: client)
        }
        try await waitUntil(timeout: .seconds(10), "chunk 0 delivery") {
            store.localTransfers["d1"]?.receivedBytes == 8
        }
        await clock.waitForSleep()
        clock.advance(by: .milliseconds(120))
        gates[0].open()
        try await waitUntil(timeout: .seconds(10), "chunk 1 delivery") {
            store.localTransfers["d1"]?.receivedBytes == 16
        }
        clock.advance(by: .milliseconds(120))
        gates[1].open()
        try await waitUntil(timeout: .seconds(10), "chunk 2 delivery") {
            store.localTransfers["d1"]?.receivedBytes == 24
        }
        clock.advance(by: .milliseconds(120))
        await clock.waitForSleep()
        let firstDeadline = try #require(clock.sleepDeadlines.first)
        let lastDeadline = try #require(clock.sleepDeadlines.last)
        #expect(clock.sleepDeadlines.count >= 2)
        #expect(lastDeadline > firstDeadline)
        gates[2].open()
        try await waitUntil(timeout: .seconds(10), "chunk 3 delivery") {
            store.localTransfers["d1"]?.receivedBytes == 32
        }
        gates[3].open()
        await saveTask.value
        #expect(store.isSaved(item))
        #expect(store.localTransfers["d1"] == nil)
        await clock.waitForNoSleepers()
        let url = try #require(store.localURL(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: url) == body)
    }

    @Test("transfer clock handles cancellation and advance-registration races without leaking waiters")
    func transferClockRaces() async throws {
        let clock = DownloadTestClock()
        let origin = clock.now()
        clock.advance(by: .milliseconds(20))
        try await clock.sleep(until: origin.advanced(by: .milliseconds(10)), tolerance: .zero)
        let deadline = clock.now().advanced(by: .milliseconds(50))
        let sleeper = Task {
            try await clock.sleep(until: deadline, tolerance: .zero)
        }
        await clock.waitForSleep()
        clock.advance(by: .milliseconds(50))
        try await sleeper.value
        await clock.waitForNoSleepers()

        let cancelledDeadline = clock.now().advanced(by: .seconds(10))
        let cancelled = Task {
            try await clock.sleep(until: cancelledDeadline, tolerance: .zero)
        }
        await clock.waitForSleep()
        cancelled.cancel()
        await #expect(throws: CancellationError.self) {
            try await cancelled.value
        }
        await clock.waitForNoSleepers()

        for _ in 0..<50 {
            let nextDeadline = clock.now().advanced(by: .milliseconds(5))
            let race = Task {
                try? await clock.sleep(until: nextDeadline, tolerance: .zero)
            }
            let advancer = Task {
                clock.advance(by: .milliseconds(5))
            }
            await race.value
            await advancer.value
            await clock.waitForNoSleepers()
        }
    }

    @Test("cancelling a local save keeps the server row and partial cleanup safe")
    func cancelLocalSaveAndRetry() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let body = Data(repeating: 0x33, count: 40)
        let phase = ValueBox(0)
        let hold = DownloadTestGate()
        defer { hold.open() }
        let stopped = AckBox()
        let log = RequestLog()
        let testSession = DownloadTestSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/downloads" {
                let ready = Self.downloadJSON(status: "ready", fileSize: body.count)
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(ready)]".utf8)
                )
            }
            if request.url?.path == "/api/v1/downloads/d1/file" {
                if phase.get() == 0 {
                    return .init(
                        headers: ["Content-Type": "video/mp4", "Content-Length": String(body.count)],
                        body: body,
                        chunkSize: 10,
                        gateBeforeChunk: 1,
                        gate: hold,
                        onStop: { stopped.mark() }
                    )
                }
                return .init(body: body)
            }
            return .init(
                status: 404,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transferPolicy: DownloadTransferPolicy(
                stallTimeout: .seconds(2),
                progressInterval: .milliseconds(10)
            )
        )
        await store.load(client: client)
        let item = try #require(store.items.first)
        let saving = Task { await store.save(item, client: client) }
        try await waitUntil("first chunk") {
            (store.localTransfers["d1"]?.receivedBytes ?? 0) >= 10
        }
        store.cancelSave(item)
        await saving.value
        let cancelled = try #require(store.localTransfers["d1"])
        #expect(cancelled.phase == .cancelled)
        #expect(cancelled.message == AppLanguage.strings.downloads.saveCancelled)
        try await waitUntil("cancelled save to stop") { stopped.isMarked }
        #expect(store.errorMessage == nil)
        #expect(!store.isSaved(item))
        #expect(store.items.map(\.id) == ["d1"])
        #expect(store.items.first?.status == "ready")
        #expect(stagingFiles(in: root).isEmpty)
        let deleteRequests = log.requests.filter { $0.httpMethod == "DELETE" }.count
        let cancelRequests = log.requests.filter { $0.url?.path.contains("/cancel") == true }.count
        #expect(deleteRequests == 0)
        #expect(cancelRequests == 0)

        phase.set(1)
        await store.save(item, client: client)
        #expect(store.isSaved(item))
        #expect(store.localTransfers["d1"] == nil)
        let url = try #require(store.localURL(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: url) == body)
    }

    @Test("deleting while saving cancels transfer and removes the server job")
    func deleteWhileSaving() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let body = Data(repeating: 0x44, count: 40)
        let hold = DownloadTestGate()
        defer { hold.open() }
        let stopped = AckBox()
        let log = RequestLog()
        let testSession = DownloadTestSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/downloads" {
                let ready = Self.downloadJSON(status: "ready", fileSize: body.count)
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(ready)]".utf8)
                )
            }
            if request.url?.path == "/api/v1/downloads/d1/file" {
                return .init(
                    headers: ["Content-Type": "video/mp4", "Content-Length": String(body.count)],
                    body: body,
                    chunkSize: 10,
                    gateBeforeChunk: 1,
                    gate: hold,
                    onStop: { stopped.mark() }
                )
            }
            if request.url?.path == "/api/v1/downloads/d1", request.httpMethod == "DELETE" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 404,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transferPolicy: DownloadTransferPolicy(
                stallTimeout: .seconds(2),
                progressInterval: .milliseconds(10)
            )
        )
        await store.load(client: client)
        let item = try #require(store.items.first)
        let saving = Task { await store.save(item, client: client) }
        try await waitUntil("first chunk") {
            (store.localTransfers["d1"]?.receivedBytes ?? 0) >= 10
        }
        await store.delete(item, client: client)
        await saving.value
        try await waitUntil("deleted transfer to stop") { stopped.isMarked }
        #expect(store.items.isEmpty)
        #expect(store.localFiles.isEmpty)
        #expect(store.localTransfers.isEmpty)
        #expect(stagingFiles(in: root).isEmpty)
        #expect(log.requests.contains { $0.url?.path == "/api/v1/downloads/d1" && $0.httpMethod == "DELETE" })
        let leftover = try? FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(leftover?.filter { $0 != ".staging" } == [])
    }

    @Test("length mismatches, empty bodies, HTML and overflow reject and clean staging")
    func validationFailures() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let body = Data("1234567890".utf8)
        let mode = ValueBox(0)
        let testSession = DownloadTestSession { request in
            if request.url?.path == "/api/v1/downloads" {
                let ready = Self.downloadJSON(status: "ready", fileSize: 10)
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(ready)]".utf8)
                )
            }
            guard request.url?.path == "/api/v1/downloads/d1/file" else {
                return .init(status: 404, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
            }
            switch mode.get() {
            case 0:
                return .init(
                    headers: ["Content-Type": "video/mp4", "Content-Length": "8"],
                    body: body
                )
            case 1:
                return .init(
                    headers: ["Content-Type": "video/mp4", "Content-Length": "10"],
                    body: body.prefix(8)
                )
            case 2:
                return .init(
                    headers: ["Content-Type": "video/mp4", "Content-Length": "10"],
                    body: Data()
                )
            case 3:
                return .init(headers: ["Content-Type": "text/html"], body: Data("<html></html>".utf8))
            default:
                return .init(
                    headers: ["Content-Type": "video/mp4", "Content-Length": "10"],
                    body: body
                )
            }
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false
        )
        await store.load(client: client)
        let item = try #require(store.items.first)
        for modeValue in 0...3 {
            mode.set(modeValue)
            await store.save(item, client: client)
            #expect(!store.isSaved(item))
            let state = try #require(store.localTransfers["d1"])
            #expect(state.phase == .failed)
            #expect(state.message != nil)
            #expect(stagingFiles(in: root).isEmpty)
            #expect(store.items.map(\.id) == ["d1"])
        }
        mode.set(4)
        await store.save(item, client: client)
        #expect(store.isSaved(item))
        let url = try #require(store.localURL(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: url) == body)
    }

    @Test("original and prepared copies play offline after relaunch with synthetic media")
    func offlinePlaybackAfterRelaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let media = try syntheticWAV()
        defer { try? FileManager.default.removeItem(at: media.folder) }
        let ready = Self.downloadJSON(
            status: "ready",
            fileSize: media.bytes.count,
            container: "wav",
            videoCodec: ""
        )
        let testSession = DownloadTestSession { request in
            switch request.url?.path {
            case "/api/v1/downloads":
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(ready)]".utf8)
                )
            case "/api/v1/downloads/d1/file", "/api/v1/items/m1/download/original":
                return .init(
                    headers: [
                        "Content-Type": "audio/wav",
                        "Content-Length": String(media.bytes.count)
                    ],
                    body: media.bytes
                )
            default:
                return .init(
                    status: 404,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
                )
            }
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false
        )
        await store.restoreLocalCopies()
        let original = try decodeOriginal("""
        {"filename":"fixture.wav","size_bytes":\(media.bytes.count),"content_type":"audio/wav",
         "container":"wav","audio_codec":"pcm_s16le"}
        """)
        let originalItem = try #require(
            store.startOriginalDownload(
                itemId: "m1",
                title: "Fixture",
                original: original,
                client: client
            )
        )
        #expect(originalItem.isOriginalLocalCopy)
        #expect(store.localTransfers[originalItem.id]?.phase == .saving)
        try await waitUntil("original save") { store.isSaved(originalItem) }
        let originalURL = try #require(
            store.localURL(for: "m1", downloadID: originalItem.id)
        )
        #expect(try Data(contentsOf: originalURL) == media.bytes)

        await store.load(client: client)
        let prepared = try #require(store.items.first { $0.id == "d1" })
        #expect(!store.isSaved(prepared))
        await store.save(prepared, client: client)
        #expect(store.isSaved(prepared))
        let preparedURL = try #require(store.localURL(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: preparedURL) == media.bytes)
        #expect(stagingFiles(in: root).isEmpty)

        let relaunched = DownloadsStore(directory: root, userID: "u1")
        await relaunched.restoreLocalCopies()
        #expect(Set(relaunched.items.map(\.id)) == [originalItem.id, "d1"])
        #expect(
            relaunched.items.first(where: { $0.id == originalItem.id })?.isOriginalLocalCopy == true
        )
        let originalCopy = try #require(
            relaunched.localPlaybackCopy(for: "m1", downloadID: originalItem.id)
        )
        let preparedCopy = try #require(
            relaunched.localPlaybackCopy(for: "m1", downloadID: "d1")
        )
        #expect(try Data(contentsOf: originalCopy.url) == media.bytes)
        #expect(try Data(contentsOf: preparedCopy.url) == media.bytes)
        try await assertPlays(originalCopy.url)
        try await assertPlays(preparedCopy.url)
    }

    @Test("original copies stay isolated per account and can be re-saved after local deletion")
    func originalAccountIsolation() async throws {
        let base = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let media = Data("original-bytes".utf8)
        let server = try #require(URL(string: "https://media.example.test"))
        let testSession = DownloadTestSession { request in
            if request.url?.path == "/api/v1/items/m1/download/original" {
                return .init(body: media)
            }
            return .init(
                status: 404,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let original = try decodeOriginal(
            #"{"filename":"a.mp4","size_bytes":14,"content_type":"video/mp4"}"#
        )
        let u1 = DownloadsStore(
            serverURL: server,
            userID: "u1",
            base: base,
            automaticallySavesReadyCopies: false
        )
        let u2 = DownloadsStore(
            serverURL: server,
            userID: "u2",
            base: base,
            automaticallySavesReadyCopies: false
        )
        await u1.restoreLocalCopies()
        await u2.restoreLocalCopies()
        let item = try #require(
            u1.startOriginalDownload(
                itemId: "m1",
                title: "Fixture",
                original: original,
                client: client
            )
        )
        try await waitUntil("u1 original") { u1.isSaved(item) }
        await u2.restoreLocalCopies()
        #expect(u2.items.isEmpty)
        #expect(u2.localURL(for: "m1", downloadID: item.id) == nil)
        await u1.delete(item, client: client)
        #expect(u1.items.isEmpty)
        #expect(u1.localURL(for: "m1", downloadID: item.id) == nil)
        let resaved = try #require(
            u1.startOriginalDownload(
                itemId: "m1",
                title: "Fixture",
                original: original,
                client: client
            )
        )
        try await waitUntil("resaved original") { u1.isSaved(resaved) }
        #expect(try Data(contentsOf: try #require(u1.localURL(for: "m1"))).count == media.count)
    }

    @Test("duplicate start taps send one mutation and stale list snapshots do not undo cancel")
    func duplicateMutationsAndStaleSnapshots() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let postGate = DownloadTestGate()
        let listGate = DownloadTestGate()
        let phase = ValueBox(0)
        let log = RequestLog()
        let preparing = Self.downloadJSON(status: "preparing", percent: 10)
        let queued = Self.downloadJSON(status: "queued")
        let cancelled = Self.downloadJSON(status: "cancelled")
        let testSession = DownloadTestSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/downloads", method == "GET" {
                if phase.get() == 0 {
                    return .init(
                        headers: ["Content-Type": "application/json"],
                        body: Data("[\(preparing)]".utf8)
                    )
                }
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data("[\(preparing)]".utf8),
                    beforeResponse: listGate
                )
            }
            if path == "/api/v1/items/m2/download", method == "POST" {
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data(queued.utf8),
                    beforeResponse: postGate
                )
            }
            if path == "/api/v1/downloads/d1/cancel", method == "POST" {
                return .init(
                    headers: ["Content-Type": "application/json"],
                    body: Data(cancelled.utf8)
                )
            }
            return .init(
                status: 404,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let store = DownloadsStore(
            directory: root,
            userID: nil,
            automaticallySavesReadyCopies: false
        )
        await store.load(client: client)
        let first = Task {
            await store.startDownload(
                itemId: "m2",
                title: "Dune",
                tier: "720p",
                videoCodec: "h264",
                client: client
            )
        }
        try await waitUntil("POST request") {
            log.requests.contains { $0.url?.path == "/api/v1/items/m2/download" }
        }
        let duplicate = await store.startDownload(
            itemId: "m2",
            title: "Dune",
            tier: "720p",
            videoCodec: "h264",
            client: client
        )
        #expect(duplicate == nil)
        postGate.open()
        let created = await first.value
        #expect(created?.id == "d1")
        let postRequests = log.requests.filter { $0.url?.path == "/api/v1/items/m2/download" }.count
        #expect(postRequests == 1)

        phase.set(1)
        let refreshing = Task { await store.refresh(client: client) }
        try await waitUntil("stale list request") {
            log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count >= 2
        }
        let active = try #require(store.items.first)
        await store.cancel(active, client: client)
        #expect(store.items.first?.status == "cancelled")
        listGate.open()
        await refreshing.value
        #expect(store.items.first?.status == "cancelled")
    }

    @Test("copy acknowledgement gives the next available action in each locale")
    func copyAcknowledgement() throws {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let labels = strings.downloads
            for (status, title, guidance) in [
                ("queued", labels.serverQueued, labels.saveWhenReady),
                ("waiting", labels.waitingForPlayback, labels.saveWhenReady),
                ("preparing", labels.serverPreparing, labels.saveWhenReady),
                ("ready", labels.serverReady, labels.saveReadyCopy),
                ("failed", labels.serverFailed, labels.retryPreparation),
                ("cancelled", labels.serverCancelled, labels.retryPreparation),
            ] {
                let phase = try #require(DownloadServerPhase(status: status))
                #expect(phase.statusText(strings: strings) == title)
                #expect(phase.manualSaveGuidance(strings: strings) == guidance)
                #expect(guidance.contains(labels.title))
                #expect(!guidance.contains(labels.savedOnDevice))
            }
            #expect(labels.saveWhenReady.contains(labels.saveToDevice))
            #expect(labels.saveReadyCopy.contains(labels.saveToDevice))
            #expect(labels.retryPreparation.contains(labels.retry))
            #expect(!labels.retryPreparation.contains(labels.saveToDevice))
        }
        #expect(DownloadServerPhase(status: "unrecognized") == nil)
    }

    @Test("row state and options selection separate server and device stages")
    func rowStateAndSelection() throws {
        let preparing = try decodeItem(status: "preparing", percent: 50)
        let preparingState = DownloadRowState(
            download: preparing,
            isSaved: false,
            hasLocalFile: false
        )
        #expect(preparingState.server == .preparing)
        #expect(preparingState.serverProgress == 0.5)
        #expect(preparingState.device == .notOnDevice)
        #expect(preparingState.canCancelServerPreparation)
        #expect(!preparingState.canRetryServerPreparation)
        #expect(!preparingState.canSaveToDevice)
        #expect(!preparingState.canPlayOffline)

        let unknownPrepare = try decodeItem(status: "preparing")
        #expect(
            DownloadRowState(
                download: unknownPrepare,
                isSaved: false,
                hasLocalFile: false
            ).serverProgress == nil
        )
        let waiting = try decodeItem(status: "waiting", waitingReason: "playback_active")
        #expect(
            DownloadRowState(
                download: waiting,
                isSaved: false,
                hasLocalFile: false
            ).server == .waitingForPlayback
        )
        let ready = try decodeItem(status: "ready", fileSize: 12)
        let readyState = DownloadRowState(
            download: ready,
            isSaved: false,
            hasLocalFile: false
        )
        #expect(readyState.server == .ready)
        #expect(readyState.canSaveToDevice)
        #expect(!readyState.canPlayOffline)
        #expect(!readyState.canCancelServerPreparation)

        let saving = DownloadLocalTransfer(
            phase: .saving,
            receivedBytes: 25,
            expectedBytes: 100
        )
        let savingState = DownloadRowState(
            download: ready,
            isSaved: false,
            hasLocalFile: false,
            localTransfer: saving
        )
        #expect(savingState.device == .saving(saving))
        #expect(savingState.canCancelLocalTransfer)
        #expect(savingState.canPlayOffline == false)
        #expect(saving.fraction == 0.25)
        #expect(saving.hasKnownLength)

        let unknownSaving = DownloadLocalTransfer(phase: .saving, receivedBytes: 25)
        #expect(unknownSaving.fraction == nil)
        #expect(!unknownSaving.hasKnownLength)

        let failedState = DownloadRowState(
            download: ready,
            isSaved: false,
            hasLocalFile: false,
            localTransfer: DownloadLocalTransfer(
                phase: .failed,
                receivedBytes: 25,
                expectedBytes: 100,
                message: "stalled"
            )
        )
        #expect(failedState.canRetryLocalTransfer)
        #expect(!failedState.canCancelLocalTransfer)
        #expect(!failedState.canPlayOffline)

        let savedState = DownloadRowState(
            download: ready,
            isSaved: true,
            hasLocalFile: true
        )
        #expect(savedState.device == .saved)
        #expect(!savedState.canPlayOffline)
        #expect(savedState.playbackValidation == .notChecked)
        #expect(!savedState.canSaveToDevice)
        let playableState = DownloadRowState(
            download: ready,
            isSaved: true,
            hasLocalFile: true,
            playbackValidation: .playable
        )
        #expect(playableState.device == .saved)
        #expect(playableState.canPlayOffline)
        let unsupportedState = DownloadRowState(
            download: ready,
            isSaved: true,
            hasLocalFile: true,
            playbackValidation: .unsupported
        )
        #expect(!unsupportedState.canPlayOffline)
        #expect(unsupportedState.showsPlaybackGuidance)
        #expect(!unsupportedState.canExportOriginal)
        let failedPlaybackState = DownloadRowState(
            download: ready,
            isSaved: true,
            hasLocalFile: true,
            playbackValidation: .failed
        )
        #expect(!failedPlaybackState.canPlayOffline)
        #expect(failedPlaybackState.canRetryPlaybackValidation)
        let checkingPlaybackState = DownloadRowState(
            download: ready,
            isSaved: true,
            hasLocalFile: true,
            playbackValidation: .checking
        )
        #expect(!checkingPlaybackState.canPlayOffline)
        #expect(checkingPlaybackState.isCheckingOfflinePlayback)
        let missingFileState = DownloadRowState(
            download: ready,
            isSaved: true,
            hasLocalFile: false
        )
        #expect(missingFileState.device == .notOnDevice)
        #expect(!missingFileState.canPlayOffline)

        let failed = try decodeItem(status: "failed", error: "Transcode failed")
        #expect(failed.error == "Transcode failed")
        let failedServerState = DownloadRowState(
            download: failed,
            isSaved: false,
            hasLocalFile: false
        )
        #expect(failedServerState.server == .failed)
        #expect(failedServerState.server.failureDetail(strings: AppLanguage.strings)
            == AppLanguage.strings.downloads.serverFailedFallback)
        #expect(failedServerState.canRetryServerPreparation)
        #expect(
            DownloadRowState(
                download: failed,
                isSaved: false,
                hasLocalFile: false,
                isBusy: true
            ).canRetryServerPreparation == false
        )

        let original = try #require(
            DownloadItem.localOriginal(
                itemId: "m1",
                title: "Fixture",
                original: try decodeOriginal(
                    #"{"filename":"a.wav","size_bytes":20,"content_type":"audio/wav"}"#
                ),
                userID: "u1"
            )
        )
        #expect(original.id == DownloadItem.originalID(for: "m1"))
        #expect(original.isOriginalLocalCopy)
        #expect(original.container == "wav")
        let originalState = DownloadRowState(
            download: original,
            isSaved: false,
            hasLocalFile: true
        )
        #expect(originalState.server == .original)
        #expect(originalState.device == .notOnDevice)
        #expect(originalState.canSaveToDevice)
        #expect(!originalState.canCancelServerPreparation)
        #expect(!originalState.canRetryServerPreparation)

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let options = try decoder.decode(
            DownloadOptions.self,
            from: Data("""
            {"tiers":[{"name":"480p","width":854,"height":480,"video_bitrate_kbps":1200},
                      {"name":"720p","width":1280,"height":720,"video_bitrate_kbps":2500}],
             "codecs":[{"video_codec":"hevc","container":"mp4","label":"HEVC","hardware":false},
                       {"video_codec":"h264","container":"mp4","label":"H.264","hardware":true}],
             "original":{"filename":"a.mkv","size_bytes":12,"content_type":"video/x-matroska"}}
            """.utf8)
        )
        let directTechnical = try decoder.decode(
            TechnicalInfo.self,
            from: Data("""
            {"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac"}}
            """.utf8)
        )
        let copyTechnical = try decoder.decode(
            TechnicalInfo.self,
            from: Data("""
            {"probe_state":"ok","summary":{"container":"matroska","video_codec":"hevc","audio_codec":"aac"}}
            """.utf8)
        )
        var selection = DownloadOptionsSelection()
        selection.normalize(
            options: options,
            tracks: [],
            technicalInfo: directTechnical
        )
        #expect(selection.mode == .original)
        #expect(selection.tier == "720p")
        #expect(selection.videoCodec == "h264")
        #expect(selection.requestTier(in: options) == "720p")
        #expect(selection.requestCodec(in: options) == "h264")
        selection.normalize(
            options: options,
            tracks: [],
            technicalInfo: copyTechnical,
            selectsRecommendation: false
        )
        #expect(selection.mode == .original)
        selection.selectMode(.copy, options: options)
        #expect(selection.mode == .copy)
        selection.selectMode(.original, options: options)
        #expect(selection.mode == .original)
        let copyOnlyOptions = try decoder.decode(
            DownloadOptions.self,
            from: Data("""
            {"tiers":[{"name":"720p","width":1280,"height":720,"video_bitrate_kbps":2500}],
             "codecs":[{"video_codec":"h264","container":"mp4","label":"H.264","hardware":true}]}
            """.utf8)
        )
        var noOriginal = DownloadOptionsSelection()
        noOriginal.normalize(
            options: copyOnlyOptions,
            tracks: [],
            technicalInfo: directTechnical
        )
        #expect(noOriginal.mode == .copy)
        noOriginal.selectMode(.original, options: copyOnlyOptions)
        #expect(noOriginal.mode == .copy)
    }

    @Test("raw server failure diagnostics never enter download row presentation")
    func rawFailureDiagnosticsNeverPublished() throws {
        let diagnostics = [
            String(repeating: "x", count: 4096),
            "https://internal.example.test/api?token=secret",
            "/srv/mariner/private/source.mkv",
            "<script>alert('x')</script>",
            "\u{202E}spoofed\u{202C} /private/path",
            "ffmpeg exited with code 1 at /var/private/work"
        ]
        for raw in diagnostics {
            let item = try decodeItem(status: "failed", error: raw)
            #expect(item.error == raw)
            let state = DownloadRowState(
                download: item,
                isSaved: false,
                hasLocalFile: false
            )
            #expect(state.server == .failed)
            #expect(state.canRetryServerPreparation)
            #expect(!state.canSaveToDevice)
            #expect(!state.canPlayOffline)
            #expect(String(describing: state.server) == "failed")
            for locale in AppLocale.allCases {
                let strings = AppStrings.forLocale(locale)
                let status = state.server.statusText(strings: strings)
                let detail = state.server.failureDetail(strings: strings)
                #expect(status == strings.downloads.serverFailed)
                #expect(detail == strings.downloads.serverFailedFallback)
                #expect(!status.contains(raw))
                #expect(!(detail ?? "").contains(raw))
                #expect(!status.contains("token=secret"))
                #expect(!(detail ?? "").contains("/srv/"))
                #expect(!(detail ?? "").contains("<script>"))
            }
        }
        let ready = try decodeItem(status: "ready", fileSize: 1)
        #expect(
            DownloadRowState(
                download: ready,
                isSaved: false,
                hasLocalFile: false
            ).server.failureDetail(strings: AppLanguage.strings) == nil
        )
    }

    @Test("transfer progress fraction handles server units and invalid values")
    func serverProgressFractions() {
        #expect(DownloadProgress(done: 50, unit: "percent", percent: 50).fraction == 0.5)
        #expect(DownloadProgress(done: 1, unit: "us", total: 4).fraction == 0.25)
        #expect(DownloadProgress(done: 5, unit: "us", percent: 150).fraction == 1)
        #expect(DownloadProgress(done: 0, unit: "us", percent: -10).fraction == 0)
        #expect(DownloadProgress(done: 1, unit: "us", percent: .nan, total: 0).fraction == nil)
        #expect(DownloadProgress(done: 2, unit: "us").fraction == nil)
    }

    @Test("cancelling before headers resumes once as cancellation and cleans staging")
    func cancelBeforeResponse() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let requestGate = DownloadTestGate()
        defer { requestGate.open() }
        let stopped = AckBox()
        let log = RequestLog()
        let testSession = DownloadTestSession { request in
            log.append(request)
            return .init(
                headers: ["Content-Type": "video/mp4", "Content-Length": "4"],
                body: Data("video".utf8),
                beforeResponse: requestGate,
                onStop: { stopped.mark() }
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let destination = folder.appendingPathComponent("cancelled.bin")
        let download = Task {
            try await client.downloadFile(downloadId: "d1", to: destination)
        }
        try await waitUntil("request start") { !log.requests.isEmpty }
        download.cancel()
        await #expect(throws: CancellationError.self) {
            try await download.value
        }
        try await waitUntil("cancelled request to stop") { stopped.isMarked }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("staging files are protected and stale partials are removed on restore")
    func stagingCleanup() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let staging = try await repository.makeStagingFile()
        try Data("partial".utf8).write(to: staging)
        let values = try staging.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        let item = try decodeItem(status: "ready", fileSize: 5)
        let validStaged = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("video".utf8).write(to: validStaged)
        defer { try? FileManager.default.removeItem(at: validStaged) }
        let copy = try await repository.commit(validStaged, item: item)
        let outside = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("outside".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        await repository.discardStagingFile(outside)
        #expect(FileManager.default.fileExists(atPath: outside.path))
        await repository.discardStagingFile(staging)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        let secondStaging = try await repository.makeStagingFile()
        try Data("partial-2".utf8).write(to: secondStaging)
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let copies = try await reopened.restore()
        #expect(copies.map(\.item) == [item])
        #expect(try Data(contentsOf: copy.url) == Data("video".utf8))
        #expect(!FileManager.default.fileExists(atPath: secondStaging.path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".staging").path))
    }

    @Test("cancelling and retrying an original save keeps the local pending record")
    func originalCancelAndRetry() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let body = Data(repeating: 0x66, count: 32)
        let phase = ValueBox(0)
        let hold = DownloadTestGate()
        defer { hold.open() }
        let stopped = AckBox()
        let testSession = DownloadTestSession { request in
            guard request.url?.path == "/api/v1/items/m1/download/original" else {
                return .init(status: 404, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
            }
            if phase.get() == 0 {
                return .init(
                    headers: ["Content-Type": "video/mp4", "Content-Length": String(body.count)],
                    body: body,
                    chunkSize: 8,
                    gateBeforeChunk: 1,
                    gate: hold,
                    onStop: { stopped.mark() }
                )
            }
            return .init(body: body)
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transferPolicy: DownloadTransferPolicy(
                stallTimeout: .seconds(2),
                progressInterval: .milliseconds(10)
            )
        )
        await store.restoreLocalCopies()
        let original = try decodeOriginal(
            #"{"filename":"a.mp4","size_bytes":32,"content_type":"video/mp4"}"#
        )
        let first = try #require(
            store.startOriginalDownload(
                itemId: "m1",
                title: "Fixture",
                original: original,
                client: client
            )
        )
        try await waitUntil("first chunk") {
            (store.localTransfers[first.id]?.receivedBytes ?? 0) >= 8
        }
        store.cancelSave(first)
        try await waitUntil("cancelled state") {
            store.localTransfers[first.id]?.phase == .cancelled
        }
        try await waitUntil("cancelled original to stop") { stopped.isMarked }
        #expect(!store.isSaved(first))
        #expect(store.items.map(\.id) == [first.id])
        #expect(stagingFiles(in: root).isEmpty)
        phase.set(1)
        let retried = try #require(
            store.startOriginalDownload(
                itemId: "m1",
                title: "Fixture",
                original: original,
                client: client
            )
        )
        #expect(retried.id == first.id)
        try await waitUntil("retried save") { store.isSaved(retried) }
        let url = try #require(store.localURL(for: "m1", downloadID: retried.id))
        #expect(try Data(contentsOf: url) == body)
        #expect(store.localTransfers[retried.id] == nil)
    }

    @Test("download localization helpers interpolate in all six locales")
    func localizedHelpers() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(!strings.downloadSummary(saved: 2, total: 3).isEmpty)
            #expect(strings.downloadSummary(saved: 2, total: 3).contains("2"))
            #expect(strings.downloadSummary(saved: 2, total: 3).contains("3"))
            #expect(!strings.downloadBytesProgress(received: "10 KB", expected: "20 KB").isEmpty)
            #expect(strings.downloadBytesProgress(received: "10 KB", expected: "20 KB").contains("10 KB"))
            #expect(strings.downloadBytesProgress(received: "10 KB", expected: "20 KB").contains("20 KB"))
            #expect(strings.downloadBytesReceived("10 KB").contains("10 KB"))
            #expect(!strings.downloads.transferStalled.isEmpty)
            #expect(!strings.downloads.serverStageLabel.isEmpty)
            #expect(!strings.downloads.deviceStageLabel.isEmpty)
            #expect(!strings.downloads.findInDownloads.isEmpty)
        }
    }
}
