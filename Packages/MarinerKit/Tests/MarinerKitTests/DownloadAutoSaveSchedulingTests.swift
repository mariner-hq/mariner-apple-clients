import Foundation
import Testing
@testable import MarinerKit

private final class AutoSaveFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var marked = false

    func mark() {
        lock.withLock { marked = true }
    }

    var isMarked: Bool { lock.withLock { marked } }
}

private final class AutoSaveBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value { lock.withLock { value } }
    func set(_ value: Value) { lock.withLock { self.value = value } }
}

private final class AutoSaveTransferRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var started: [String] = []
    private var finished: [String] = []
    private var active = 0
    private var peak = 0

    func begin(_ id: String) {
        lock.withLock {
            started.append(id)
            active += 1
            peak = max(peak, active)
        }
    }

    func end(_ id: String) {
        lock.withLock {
            active -= 1
            finished.append(id)
        }
    }

    var startedIDs: [String] { lock.withLock { started } }
    var finishedIDs: [String] { lock.withLock { finished } }
    var activeCount: Int { lock.withLock { active } }
    var peakActive: Int { lock.withLock { peak } }
}

/// Broadcast gate whose wait cooperates with task cancellation so cancelled
/// transfers can finish and clean their staging files promptly.
private final class AutoSaveTransferGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    func open() {
        let resuming: [CheckedContinuation<Void, Never>] = lock.withLock {
            opened = true
            let current = Array(waiters.values)
            waiters.removeAll()
            return current
        }
        for continuation in resuming {
            continuation.resume()
        }
    }

    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow: Bool = lock.withLock {
                    if opened || Task.isCancelled { return true }
                    waiters[id] = continuation
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
                waiters.removeValue(forKey: id)
            }
            continuation?.resume()
        }
    }
}

private func autoSaveItemJSON(
    id: String = "d1",
    media: String = "m1",
    userID: String = "u1",
    title: String = "Arrival",
    status: String = "ready",
    progressPercent: Double? = nil,
    fileSize: Int? = 8,
    createdAt: Int = 1_700_000_000
) -> String {
    let progress = progressPercent.map {
        #","progress":{"done":\#(Int($0)),"unit":"percent","percent":\#($0),"total":100}"#
    } ?? ""
    let size = fileSize.map { #","file_size":\#($0)"# } ?? ""
    return """
    {"id":"\(id)","user_id":"\(userID)","media_item_id":"\(media)","title":"\(title)",
     "status":"\(status)","tier_name":"720p","container":"mp4","video_codec":"h264",
     "audio_codec":"aac","estimated_bytes":1048576,"created_at":\(createdAt)\(progress)\(size)}
    """
}

@Suite("macOS automatic download saves", .timeLimit(.minutes(1)))
@MainActor
struct DownloadAutoSaveSchedulingTests {
    private let baseURL = URL(string: "https://mariner.test:7797")!
    private let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ message: String,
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

    private func listingCount(_ log: RequestLog) -> Int {
        log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count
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

    private func readyItem(_ json: String) throws -> DownloadItem {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(DownloadItem.self, from: Data(json.utf8))
    }

    @Test("a blocked automatic save does not hold listing load or refresh completion")
    func blockedSaveDoesNotBlockListingUpdate() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = AutoSaveTransferGate()
        defer { gate.open() }
        let log = RequestLog()
        let recorder = AutoSaveTransferRecorder()
        let first = autoSaveItemJSON(title: "Arrival", fileSize: 8)
        let updated = autoSaveItemJSON(title: "Arrival Updated", fileSize: 8)
        let stub = StubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            let count = log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count
            return .init(json: count == 1 ? "[\(first)]" : "[\(updated)]")
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let body = Data("video-08".utf8)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true,
            transfer: { [recorder] _, item, destination, progress in
                recorder.begin(item.id)
                defer { recorder.end(item.id) }
                progress(4, 8)
                await gate.wait()
                try Task.checkCancellation()
                try body.write(to: destination)
                progress(8, 8)
            }
        )

        let loadDone = AutoSaveFlag()
        let load = Task {
            await store.load(client: client)
            loadDone.mark()
        }
        try await waitUntil(timeout: .seconds(2), "load returns while transfer is gated") {
            loadDone.isMarked
        }
        guard loadDone.isMarked else {
            gate.open()
            await load.value
            try await waitUntil("cleanup save") {
                store.items.first.map(store.isSaved) ?? false
            }
            return
        }
        await load.value
        #expect(!store.isLoading)
        #expect(!store.isRefreshing)
        #expect(store.items.first?.title == "Arrival")
        try await waitUntil("blocked transfer starts with progress") {
            store.localTransfers["d1"]?.phase == .saving
                && store.localTransfers["d1"]?.receivedBytes == 4
                && recorder.startedIDs == ["d1"]
        }
        #expect(recorder.startedIDs == ["d1"])
        #expect(recorder.peakActive == 1)
        #expect(!store.isSaved(try readyItem(first)))

        let refreshDone = AutoSaveFlag()
        let refresh = Task {
            await store.refresh(client: client)
            refreshDone.mark()
        }
        try await waitUntil(timeout: .seconds(2), "refresh returns while transfer is gated") {
            refreshDone.isMarked
        }
        guard refreshDone.isMarked else {
            gate.open()
            await refresh.value
            return
        }
        await refresh.value
        #expect(listingCount(log) == 2)
        #expect(store.items.first?.title == "Arrival Updated")
        #expect(recorder.startedIDs == ["d1"])
        #expect(store.localTransfers["d1"]?.phase == .saving)

        gate.open()
        try await waitUntil("automatic save publishes") {
            store.items.first.map(store.isSaved) ?? false
        }
        let saved = try #require(store.items.first)
        #expect(store.isSaved(saved))
        #expect(store.localTransfers["d1"] == nil)
        #expect(recorder.startedIDs == ["d1"])
        #expect(recorder.finishedIDs == ["d1"])
        let url = try #require(store.localURL(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: url) == body)
    }

    @Test("a blocked automatic save does not stop active-download polling")
    func blockedSaveDoesNotStopPolling() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = AutoSaveTransferGate()
        defer { gate.open() }
        let log = RequestLog()
        let recorder = AutoSaveTransferRecorder()
        let ready = autoSaveItemJSON(id: "d1", media: "m1", fileSize: 8)
        let preparing = autoSaveItemJSON(
            id: "d2", media: "m2", title: "Second", status: "preparing",
            progressPercent: 10, fileSize: nil
        )
        let updated = autoSaveItemJSON(
            id: "d2", media: "m2", title: "Second", status: "preparing",
            progressPercent: 60, fileSize: nil
        )
        let stub = StubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            let count = log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count
            return .init(json: count == 1 ? "[\(ready),\(preparing)]" : "[\(ready),\(updated)]")
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let body = Data("video-08".utf8)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true,
            transfer: { [recorder] _, item, destination, progress in
                recorder.begin(item.id)
                defer { recorder.end(item.id) }
                progress(4, 8)
                await gate.wait()
                try Task.checkCancellation()
                try body.write(to: destination)
                progress(8, 8)
            }
        )

        let loadDone = AutoSaveFlag()
        let load = Task {
            await store.load(client: client)
            loadDone.mark()
        }
        try await waitUntil(timeout: .seconds(2), "load returns while transfer is gated") {
            loadDone.isMarked
        }
        guard loadDone.isMarked else {
            gate.open()
            await load.value
            try await waitUntil("cleanup save") {
                store.items.first { $0.id == "d1" }.map(store.isSaved) ?? false
            }
            return
        }
        await load.value
        store.startMonitoring(client: client, interval: .milliseconds(15))
        defer { store.stopMonitoring() }
        try await waitUntil("blocked transfer starts") {
            recorder.startedIDs == ["d1"]
        }
        try await waitUntil(timeout: .seconds(2), "active poll publishes the updated listing") {
            listingCount(log) >= 2
                && store.items.first { $0.id == "d2" }?.progress?.percent == 60
                && !store.isLoading
                && !store.isRefreshing
        }
        #expect(listingCount(log) >= 2)
        #expect(store.items.first { $0.id == "d2" }?.progress?.percent == 60)
        #expect(recorder.startedIDs == ["d1"])
        #expect(recorder.peakActive == 1)
        #expect(!store.isLoading)
        #expect(!store.isRefreshing)

        gate.open()
        try await waitUntil("automatic save publishes") {
            store.items.first { $0.id == "d1" }.map(store.isSaved) ?? false
        }
        #expect(recorder.startedIDs == ["d1"])
    }

    @Test("cancelled refresh waiters return promptly without waiting for listing sync")
    func cancelledSyncWaitersReturnPromptly() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let hold = DownloadTestGate()
        defer { hold.open() }
        let log = RequestLog()
        let preparing = autoSaveItemJSON(status: "preparing", progressPercent: 10, fileSize: nil)
        let stub = StubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            var response = MockURLProtocol.Stub(json: "[\(preparing)]")
            response.beforeDelivery = { await hold.wait() }
            return response
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true
        )

        let initialDone = AutoSaveFlag()
        let initial = Task {
            await store.load(client: client)
            initialDone.mark()
        }
        try await waitUntil("initial listing request") {
            listingCount(log) == 1
        }
        #expect(store.isLoading)
        let refreshDone = AutoSaveFlag()
        let refresh = Task {
            await store.refresh(client: client)
            refreshDone.mark()
        }
        let eventDone = AutoSaveFlag()
        let event = Task {
            await store.refreshIfActive(client: client)
            eventDone.mark()
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(!refreshDone.isMarked)
        #expect(!eventDone.isMarked)
        refresh.cancel()
        event.cancel()
        try await waitUntil(timeout: .seconds(1), "cancelled refresh waiter returns") {
            refreshDone.isMarked
        }
        try await waitUntil(timeout: .seconds(1), "cancelled event waiter returns") {
            eventDone.isMarked
        }
        guard refreshDone.isMarked, eventDone.isMarked else {
            hold.open()
            await initial.value
            await refresh.value
            await event.value
            return
        }
        #expect(listingCount(log) == 1)
        hold.open()
        await initial.value
        await refresh.value
        await event.value
        try await waitUntil("initial sync completes") {
            !store.isLoading && !store.isRefreshing
        }
        #expect(listingCount(log) == 1)
        #expect(!store.isLoading)
        #expect(!store.isRefreshing)
    }

    @Test("automatic ready-copy saves stay bounded to one at a time and never duplicate")
    func automaticSavesStaySequentialAndDeduplicated() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let gate1 = AutoSaveTransferGate()
        let gate2 = AutoSaveTransferGate()
        let gate3 = AutoSaveTransferGate()
        defer {
            gate1.open()
            gate2.open()
            gate3.open()
        }
        let gates = ["d1": gate1, "d2": gate2, "d3": gate3]
        let recorder = AutoSaveTransferRecorder()
        let listing = [
            autoSaveItemJSON(id: "d1", media: "m1", title: "One", fileSize: 2),
            autoSaveItemJSON(id: "d2", media: "m2", title: "Two", fileSize: 2),
            autoSaveItemJSON(id: "d3", media: "m3", title: "Three", fileSize: 2)
        ].joined(separator: ",")
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            return .init(json: "[\(listing)]")
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true,
            transfer: { [recorder, gates] _, item, destination, progress in
                recorder.begin(item.id)
                defer { recorder.end(item.id) }
                progress(1, 2)
                await gates[item.id]?.wait()
                try Task.checkCancellation()
                try Data(item.id.utf8).write(to: destination)
                progress(2, 2)
            }
        )

        let loadDone = AutoSaveFlag()
        let load = Task {
            await store.load(client: client)
            loadDone.mark()
        }
        try await waitUntil(timeout: .seconds(2), "load returns while first save is gated") {
            loadDone.isMarked
        }
        guard loadDone.isMarked else {
            gate1.open()
            gate2.open()
            gate3.open()
            await load.value
            try await waitUntil("cleanup saves") {
                recorder.finishedIDs.count == 3
            }
            return
        }
        await load.value
        #expect(!store.isLoading)
        #expect(!store.isRefreshing)
        try await waitUntil("first automatic save starts") {
            recorder.startedIDs == ["d1"]
                && store.localTransfers["d1"]?.receivedBytes == 1
        }
        #expect(store.localTransfers["d1"]?.phase == .saving)
        #expect(store.localTransfers["d1"]?.fraction == 0.5)
        #expect(recorder.peakActive == 1)
        let items = store.items
        let first = try #require(items.first { $0.id == "d1" })
        #expect(!store.isSaved(first))

        await store.refresh(client: client)
        await store.refresh(client: client)
        #expect(listingCount(log) == 3)
        #expect(recorder.startedIDs == ["d1"])
        #expect(recorder.peakActive == 1)

        await store.save(first, client: client)
        #expect(recorder.startedIDs == ["d1"])
        #expect(store.localTransfers["d1"]?.phase == .saving)

        gate1.open()
        try await waitUntil("second automatic save starts after first completes") {
            recorder.startedIDs == ["d1", "d2"]
        }
        #expect(store.isSaved(first))
        #expect(store.localTransfers["d1"] == nil)
        let second = try #require(store.items.first { $0.id == "d2" })
        #expect(!store.isSaved(second))
        #expect(recorder.peakActive == 1)

        gate2.open()
        try await waitUntil("third automatic save starts after second completes") {
            recorder.startedIDs == ["d1", "d2", "d3"]
        }
        #expect(store.isSaved(second))
        #expect(recorder.peakActive == 1)

        gate3.open()
        try await waitUntil("all automatic saves publish") {
            recorder.finishedIDs == ["d1", "d2", "d3"] && store.localFiles.count == 3
        }
        #expect(recorder.startedIDs == ["d1", "d2", "d3"])
        #expect(recorder.peakActive == 1)
        #expect(store.localTransfers.isEmpty)
        #expect(recorder.activeCount == 0)
        for id in ["d1", "d2", "d3"] {
            let item = try #require(store.items.first { $0.id == id })
            #expect(store.isSaved(item))
            let url = try #require(store.localURL(for: item.mediaItemId, downloadID: id))
            #expect(try Data(contentsOf: url) == Data(id.utf8))
        }
    }

    @Test("failed automatic saves stay visible and refreshes do not retry storm")
    func failedAutomaticSaveDoesNotRetryOnRefresh() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let phase = AutoSaveBox(0)
        let recorder = AutoSaveTransferRecorder()
        let log = RequestLog()
        let ready = autoSaveItemJSON(id: "d1", media: "m1", fileSize: 8)
        let stub = StubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            return .init(json: "[\(ready)]")
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true,
            transfer: { [recorder, phase] _, item, destination, progress in
                recorder.begin(item.id)
                defer { recorder.end(item.id) }
                if phase.get() == 0 {
                    throw DownloadTransferError.stalled
                }
                let body = Data("video-08".utf8)
                try body.write(to: destination)
                progress(8, 8)
            }
        )

        await store.load(client: client)
        try await waitUntil("automatic save failure publishes") {
            store.localTransfers["d1"]?.phase == .failed
        }
        let failureMessage = try #require(store.localTransfers["d1"]?.message)
        #expect(failureMessage == DownloadTransferError.stalled.localizedDescription)
        #expect(store.errorMessage == failureMessage)
        #expect(recorder.startedIDs == ["d1"])
        #expect(!store.isLoading)
        #expect(!store.isRefreshing)
        let item = try #require(store.items.first)
        #expect(!store.isSaved(item))

        await store.refresh(client: client)
        await store.refresh(client: client)
        #expect(recorder.startedIDs == ["d1"])
        #expect(store.localTransfers["d1"]?.phase == .failed)
        #expect(store.localTransfers["d1"]?.message == failureMessage)
        #expect(!store.isSaved(item))
        #expect(!store.isLoading)
        #expect(!store.isRefreshing)

        phase.set(1)
        await store.save(item, client: client)
        #expect(store.isSaved(item))
        #expect(store.localTransfers["d1"] == nil)
        #expect(recorder.startedIDs == ["d1", "d1"])
        await store.refresh(client: client)
        #expect(recorder.startedIDs == ["d1", "d1"])
        #expect(store.isSaved(item))
    }

    @Test("cancelled automatic saves stay cancelled, do not retry, and the queue continues")
    func cancelledAutomaticSaveDoesNotRetryAndQueueContinues() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let gate1 = AutoSaveTransferGate()
        let gate2 = AutoSaveTransferGate()
        defer {
            gate1.open()
            gate2.open()
        }
        let gates = ["d1": gate1, "d2": gate2]
        let recorder = AutoSaveTransferRecorder()
        let listing = [
            autoSaveItemJSON(id: "d1", media: "m1", title: "One", fileSize: 2),
            autoSaveItemJSON(id: "d2", media: "m2", title: "Two", fileSize: 2)
        ].joined(separator: ",")
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            return .init(json: "[\(listing)]")
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true,
            transfer: { [recorder, gates] _, item, destination, progress in
                recorder.begin(item.id)
                defer { recorder.end(item.id) }
                progress(1, 2)
                await gates[item.id]?.wait()
                try Task.checkCancellation()
                try Data(item.id.utf8).write(to: destination)
                progress(2, 2)
            }
        )

        let loadDone = AutoSaveFlag()
        let load = Task {
            await store.load(client: client)
            loadDone.mark()
        }
        try await waitUntil(timeout: .seconds(2), "load returns while first save is gated") {
            loadDone.isMarked
        }
        guard loadDone.isMarked else {
            gate1.open()
            gate2.open()
            await load.value
            try await waitUntil("cleanup saves") {
                recorder.finishedIDs.count == 2
            }
            return
        }
        await load.value
        try await waitUntil("first save starts") {
            recorder.startedIDs == ["d1"]
                && store.localTransfers["d1"]?.phase == .saving
        }
        let first = try #require(store.items.first { $0.id == "d1" })
        store.cancelSave(first)
        try await waitUntil("cancelled save recorded and queue advances") {
            store.localTransfers["d1"]?.phase == .cancelled
                && recorder.startedIDs == ["d1", "d2"]
        }
        #expect(store.localTransfers["d1"]?.message == AppLanguage.strings.downloads.saveCancelled)
        #expect(store.localTransfers["d2"]?.phase == .saving)
        #expect(!store.isSaved(first))

        await store.refresh(client: client)
        #expect(recorder.startedIDs == ["d1", "d2"])
        #expect(store.localTransfers["d1"]?.phase == .cancelled)

        gate2.open()
        try await waitUntil("second automatic save publishes") {
            store.items.first { $0.id == "d2" }.map(store.isSaved) ?? false
        }
        #expect(!store.isSaved(first))
        #expect(store.localTransfers["d1"]?.phase == .cancelled)

        gate1.open()
        await store.save(first, client: client)
        #expect(store.isSaved(first))
        #expect(store.localTransfers["d1"] == nil)
        #expect(recorder.startedIDs == ["d1", "d2", "d1"])
    }

    @Test("late automatic completion cannot resurrect a deleted copy")
    func lateAutomaticCompletionCannotResurrectDeletedCopy() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let hold = DownloadTestGate()
        defer { hold.open() }
        let recorder = AutoSaveTransferRecorder()
        let log = RequestLog()
        let ready = autoSaveItemJSON(id: "d1", media: "m1", fileSize: 8)
        let stub = StubSession { request in
            log.append(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/downloads"):
                return .init(json: "[\(ready)]")
            case ("DELETE", "/api/v1/downloads/d1"):
                return .init(status: 204, headers: [:], body: Data())
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true,
            transfer: { [recorder] _, item, destination, _ in
                recorder.begin(item.id)
                defer { recorder.end(item.id) }
                await hold.wait()
                // Non-cooperative late completion: write bytes and return
                // even though the store cancelled this transfer.
                try Data("late-bytes".utf8).write(to: destination)
            }
        )

        let loadDone = AutoSaveFlag()
        let load = Task {
            await store.load(client: client)
            loadDone.mark()
        }
        try await waitUntil(timeout: .seconds(2), "load returns while save is gated") {
            loadDone.isMarked
        }
        guard loadDone.isMarked else {
            hold.open()
            await load.value
            try await waitUntil("cleanup save") {
                recorder.finishedIDs == ["d1"]
            }
            return
        }
        await load.value
        try await waitUntil("automatic save starts") {
            recorder.startedIDs == ["d1"]
                && store.localTransfers["d1"]?.phase == .saving
        }
        let item = try #require(store.items.first)

        let deleted = AutoSaveFlag()
        let deletion = Task {
            await store.delete(item, client: client)
            deleted.mark()
        }
        try await waitUntil("delete request sent") {
            log.requests.contains { $0.httpMethod == "DELETE" && $0.url?.path == "/api/v1/downloads/d1" }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!deleted.isMarked)
        hold.open()
        try await waitUntil(timeout: .seconds(2), "deletion completes") {
            deleted.isMarked
        }
        await deletion.value
        #expect(store.items.isEmpty)
        #expect(store.localFiles.isEmpty)
        #expect(store.localTransfers.isEmpty)
        #expect(store.localURL(for: "m1", downloadID: "d1") == nil)
        #expect(!store.isSaved(item))
        try await waitUntil("late completion cleans staging") {
            stagingFiles(in: root).isEmpty
        }
        let leftover = try? FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(leftover?.filter { $0 != ".staging" } == [])
        let reopened = DownloadsStore(directory: root, userID: "u1")
        await reopened.restoreLocalCopies()
        #expect(reopened.localURL(for: "m1", downloadID: "d1") == nil)
    }

    @Test("invalidation drops queued automatic saves and never starts them")
    func invalidationDropsQueuedAutomaticSaves() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = AutoSaveTransferGate()
        defer { gate.open() }
        let recorder = AutoSaveTransferRecorder()
        let listing = [
            autoSaveItemJSON(id: "d1", media: "m1", title: "One", fileSize: 2),
            autoSaveItemJSON(id: "d2", media: "m2", title: "Two", fileSize: 2)
        ].joined(separator: ",")
        let stub = StubSession { request in
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            return .init(json: "[\(listing)]")
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true,
            transfer: { [recorder] _, item, destination, _ in
                recorder.begin(item.id)
                defer { recorder.end(item.id) }
                if item.id == "d1" { await gate.wait() }
                try Task.checkCancellation()
                try Data(item.id.utf8).write(to: destination)
            }
        )

        let loadDone = AutoSaveFlag()
        let load = Task {
            await store.load(client: client)
            loadDone.mark()
        }
        try await waitUntil(timeout: .seconds(2), "load returns while first save is gated") {
            loadDone.isMarked
        }
        guard loadDone.isMarked else {
            gate.open()
            await load.value
            return
        }
        await load.value
        try await waitUntil("first save starts with second queued") {
            recorder.startedIDs == ["d1"]
                && store.automaticSaveQueue.map(\.id) == ["d2"]
        }
        #expect(store.localTransfers["d1"]?.phase == .saving)

        store.invalidate()
        #expect(store.isInvalidated)
        #expect(store.automaticSaveQueue.isEmpty)
        #expect(store.automaticSaveAttempts.isEmpty)
        gate.open()
        try await waitUntil(timeout: .seconds(2), "cancelled transfer finishes") {
            recorder.finishedIDs == ["d1"]
        }
        try await waitUntil("cancelled staging is removed") {
            stagingFiles(in: root).isEmpty
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(recorder.startedIDs == ["d1"])
        #expect(store.items.isEmpty)
        #expect(store.localFiles.isEmpty)
        #expect(store.localTransfers.isEmpty)
    }

    @Test("store invalidation preserves completed copies and drops late automatic completion")
    func invalidationPreservesCopiesAndDropsLateAutomaticCompletion() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let keepJSON = autoSaveItemJSON(
            id: "keep", media: "mkeep", title: "Keep", fileSize: 4, createdAt: 1_700_000_100
        )
        let keep = try readyItem(keepJSON)
        let repository = OfflineRepository(directory: root, userID: "u1")
        let staged = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("keep".utf8).write(to: staged)
        let keepCopy = try await repository.commit(staged, item: keep)
        let hold = DownloadTestGate()
        defer { hold.open() }
        let recorder = AutoSaveTransferRecorder()
        let ready = autoSaveItemJSON(id: "d1", media: "m1", fileSize: 8)
        let stub = StubSession { request in
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            return .init(json: "[\(ready)]")
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true,
            transfer: { [recorder] _, item, destination, _ in
                recorder.begin(item.id)
                defer { recorder.end(item.id) }
                await hold.wait()
                try Data("late-data".utf8).write(to: destination)
            }
        )

        let loadDone = AutoSaveFlag()
        let load = Task {
            await store.load(client: client)
            loadDone.mark()
        }
        try await waitUntil(timeout: .seconds(2), "load returns while save is gated") {
            loadDone.isMarked
        }
        guard loadDone.isMarked else {
            hold.open()
            await load.value
            return
        }
        await load.value
        #expect(
            store.localURL(for: "mkeep", downloadID: "keep")?.resolvingSymlinksInPath()
                == keepCopy.url.resolvingSymlinksInPath()
        )
        try await waitUntil("automatic save starts") {
            recorder.startedIDs == ["d1"]
                && store.localTransfers["d1"]?.phase == .saving
        }

        store.invalidate()
        #expect(store.isInvalidated)
        #expect(store.downloadingIds.isEmpty)
        #expect(store.localTransfers.isEmpty)
        #expect(store.localURL(for: "m1", downloadID: "d1") == nil)
        #expect(FileManager.default.fileExists(atPath: keepCopy.url.path))
        hold.open()
        try await waitUntil(timeout: .seconds(2), "late transfer finishes") {
            recorder.finishedIDs == ["d1"]
        }
        try await waitUntil("late completion discards staging") {
            stagingFiles(in: root).isEmpty
        }
        #expect(store.localURL(for: "m1", downloadID: "d1") == nil)
        #expect(FileManager.default.fileExists(atPath: keepCopy.url.path))
        let reopened = DownloadsStore(directory: root, userID: "u1")
        await reopened.restoreLocalCopies()
        #expect(
            reopened.localURL(for: "mkeep", downloadID: "keep")?.resolvingSymlinksInPath()
                == keepCopy.url.resolvingSymlinksInPath()
        )
        #expect(reopened.localURL(for: "m1", downloadID: "d1") == nil)
    }

    @Test("delete and resave of an automatically saved copy uses exact generation fences")
    func automaticSaveGenerationFencesResave() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let ready = autoSaveItemJSON(id: "d1", media: "m1", title: "Old", fileSize: 10)
        let firstLog = RequestLog()
        let firstStub = StubSession { request in
            firstLog.append(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/downloads"):
                return .init(json: "[\(ready)]")
            case ("DELETE", "/api/v1/downloads/d1"):
                return .init(status: 204, headers: [:], body: Data())
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { firstStub.invalidate() }
        let firstClient = MarinerClient(baseURL: baseURL, token: "t", session: firstStub.session)
        let firstStore = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true,
            transfer: { _, _, destination, _ in
                try Data("first-data".utf8).write(to: destination)
            }
        )
        await firstStore.load(client: firstClient)
        try await waitUntil("first automatic save publishes") {
            firstStore.items.first.map(firstStore.isSaved) ?? false
        }
        let firstItem = try #require(firstStore.items.first)
        let oldCopy = try #require(firstStore.localPlaybackCopy(for: "m1", downloadID: "d1"))
        #expect(await firstStore.saveLocalResume(for: oldCopy, position: 40, duration: 100))
        await firstStore.delete(firstItem, client: firstClient)
        #expect(firstStore.items.isEmpty)
        #expect(firstStore.localURL(for: "m1", downloadID: "d1") == nil)

        let resaved = autoSaveItemJSON(id: "d1", media: "m1", title: "New", fileSize: 11)
        let secondStub = StubSession { request in
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            return .init(json: "[\(resaved)]")
        }
        defer { secondStub.invalidate() }
        let secondClient = MarinerClient(baseURL: baseURL, token: "t", session: secondStub.session)
        let secondStore = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: true,
            transfer: { _, _, destination, _ in
                try Data("second-data".utf8).write(to: destination)
            }
        )
        await secondStore.load(client: secondClient)
        try await waitUntil("second automatic save publishes") {
            secondStore.items.first.map(secondStore.isSaved) ?? false
        }
        let newCopy = try #require(secondStore.localPlaybackCopy(for: "m1", downloadID: "d1"))
        #expect(newCopy.generation != oldCopy.generation)
        #expect(newCopy.resume == nil)
        #expect(!(await secondStore.saveLocalResume(for: oldCopy, position: 70, duration: 100)))
        #expect(secondStore.localResume(for: newCopy) == nil)
        #expect(await secondStore.saveLocalResume(for: newCopy, position: 20, duration: 100))
        #expect(secondStore.localResume(for: newCopy)?.positionSeconds == 20)
        let url = try #require(secondStore.localURL(for: "m1", downloadID: "d1"))
        #expect(try Data(contentsOf: url) == Data("second-data".utf8))
    }

    @Test("iOS policy keeps ready copies for explicit manual saves only")
    func manualPolicyDoesNotStartAutomaticSaves() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = AutoSaveTransferRecorder()
        let log = RequestLog()
        let ready = autoSaveItemJSON(id: "d1", media: "m1", fileSize: 8)
        let stub = StubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            return .init(json: "[\(ready)]")
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transfer: { [recorder] _, item, destination, _ in
                recorder.begin(item.id)
                defer { recorder.end(item.id) }
                try Data("video-08".utf8).write(to: destination)
            }
        )
        await store.load(client: client)
        let item = try #require(store.items.first)
        #expect(!store.isSaved(item))
        #expect(store.localTransfers.isEmpty)
        #expect(recorder.startedIDs.isEmpty)
        await store.refresh(client: client)
        #expect(!store.isSaved(item))
        #expect(recorder.startedIDs.isEmpty)

        await store.save(item, client: client)
        #expect(store.isSaved(item))
        #expect(recorder.startedIDs == ["d1"])
        #expect(store.localTransfers["d1"] == nil)
    }
}
