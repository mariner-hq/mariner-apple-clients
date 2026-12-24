import Foundation
import Observation
import Testing
@testable import MarinerKit

private final class AutoSaveEvent: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var cancelled: Set<UUID> = []

    var isSignaled: Bool { lock.withLock { signaled } }

    func signal() {
        let resuming: [CheckedContinuation<Void, Error>] = lock.withLock {
            signaled = true
            let current = Array(waiters.values)
            waiters.removeAll()
            return current
        }
        for continuation in resuming {
            continuation.resume()
        }
    }

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let outcome: Int = lock.withLock {
                    if signaled { return 0 }
                    if cancelled.remove(id) != nil || Task.isCancelled { return 1 }
                    waiters[id] = continuation
                    return 2
                }
                switch outcome {
                case 0:
                    continuation.resume()
                case 1:
                    continuation.resume(throwing: CancellationError())
                default:
                    break
                }
            }
        } onCancel: {
            let continuation: CheckedContinuation<Void, Error>? = lock.withLock {
                if let existing = waiters.removeValue(forKey: id) {
                    return existing
                }
                if !signaled { cancelled.insert(id) }
                return nil
            }
            continuation?.resume(throwing: CancellationError())
        }
    }
}

/// Waits for an observed store change matching `predicate`. Predicates read
/// only main-actor-observed store state, so no transition can occur between
/// registering the observation and evaluating it; non-store conditions are
/// asserted after the wait. Capturing the tracked evaluation closes the gap
/// between checking the predicate and registering the next observation.
@MainActor
private func waitForStoreChange(
    _ predicate: @escaping @MainActor () -> Bool
) async throws {
    while true {
        try Task.checkCancellation()
        let change = AutoSaveEvent()
        let satisfied = withObservationTracking {
            predicate()
        } onChange: {
            change.signal()
        }
        if satisfied { return }
        try await change.wait()
    }
}

@MainActor
private func waitForCompletion(_ task: Task<Void, Never>) async throws {
    let done = AutoSaveEvent()
    let waiter = Task {
        await task.value
        done.signal()
    }
    try await done.wait()
    await waiter.value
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

        let loadDone = AutoSaveEvent()
        let load = Task {
            await store.load(client: client)
            loadDone.signal()
        }
        try await loadDone.wait()
        await load.value
        #expect(!store.isLoading)
        #expect(!store.isRefreshing)
        #expect(store.items.first?.title == "Arrival")
        try await waitForStoreChange {
            store.localTransfers["d1"]?.phase == .saving
                && store.localTransfers["d1"]?.receivedBytes == 4
        }
        #expect(recorder.startedIDs == ["d1"])
        #expect(recorder.peakActive == 1)
        #expect(!store.isSaved(try readyItem(first)))

        let refreshDone = AutoSaveEvent()
        let refresh = Task {
            await store.refresh(client: client)
            refreshDone.signal()
        }
        try await refreshDone.wait()
        await refresh.value
        #expect(listingCount(log) == 2)
        #expect(store.items.first?.title == "Arrival Updated")
        #expect(recorder.startedIDs == ["d1"])
        #expect(store.localTransfers["d1"]?.phase == .saving)

        gate.open()
        try await waitForStoreChange {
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

        let loadDone = AutoSaveEvent()
        let load = Task {
            await store.load(client: client)
            loadDone.signal()
        }
        try await loadDone.wait()
        await load.value
        store.startMonitoring(client: client, interval: .milliseconds(15))
        defer { store.stopMonitoring() }
        try await waitForStoreChange {
            store.localTransfers["d1"]?.phase == .saving
                && store.localTransfers["d1"]?.receivedBytes == 4
        }
        try await waitForStoreChange {
            store.items.first { $0.id == "d2" }?.progress?.percent == 60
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
        try await waitForStoreChange {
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
        let initialRequest = AutoSaveEvent()
        let preparing = autoSaveItemJSON(status: "preparing", progressPercent: 10, fileSize: nil)
        let stub = StubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/downloads" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            if log.requests.filter({ $0.url?.path == "/api/v1/downloads" }).count == 1 {
                initialRequest.signal()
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

        let initialDone = AutoSaveEvent()
        let initial = Task {
            await store.load(client: client)
            initialDone.signal()
        }
        try await initialRequest.wait()
        #expect(store.isLoading)
        let refreshDone = AutoSaveEvent()
        let refresh = Task {
            await store.refresh(client: client)
            refreshDone.signal()
        }
        let eventDone = AutoSaveEvent()
        let event = Task {
            await store.refreshIfActive(client: client)
            eventDone.signal()
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(!refreshDone.isSignaled)
        #expect(!eventDone.isSignaled)
        refresh.cancel()
        event.cancel()
        try await refreshDone.wait()
        try await eventDone.wait()
        #expect(listingCount(log) == 1)
        hold.open()
        try await initialDone.wait()
        await initial.value
        await refresh.value
        await event.value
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

        let loadDone = AutoSaveEvent()
        let load = Task {
            await store.load(client: client)
            loadDone.signal()
        }
        try await loadDone.wait()
        await load.value
        #expect(!store.isLoading)
        #expect(!store.isRefreshing)
        try await waitForStoreChange {
            store.localTransfers["d1"]?.phase == .saving
                && store.localTransfers["d1"]?.receivedBytes == 1
        }
        #expect(recorder.startedIDs == ["d1"])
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
        try await waitForStoreChange {
            store.localTransfers["d2"]?.phase == .saving
                && store.localTransfers["d2"]?.receivedBytes == 1
        }
        #expect(recorder.startedIDs == ["d1", "d2"])
        #expect(store.isSaved(first))
        #expect(store.localTransfers["d1"] == nil)
        let second = try #require(store.items.first { $0.id == "d2" })
        #expect(!store.isSaved(second))
        #expect(recorder.peakActive == 1)

        gate2.open()
        try await waitForStoreChange {
            store.localTransfers["d3"]?.phase == .saving
                && store.localTransfers["d3"]?.receivedBytes == 1
        }
        #expect(recorder.startedIDs == ["d1", "d2", "d3"])
        #expect(store.isSaved(second))
        #expect(recorder.peakActive == 1)

        gate3.open()
        try await waitForStoreChange {
            store.localFiles.count == 3
        }
        #expect(recorder.finishedIDs == ["d1", "d2", "d3"])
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
        try await waitForStoreChange {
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

        let loadDone = AutoSaveEvent()
        let load = Task {
            await store.load(client: client)
            loadDone.signal()
        }
        try await loadDone.wait()
        await load.value
        try await waitForStoreChange {
            store.localTransfers["d1"]?.phase == .saving
                && store.localTransfers["d1"]?.receivedBytes == 1
        }
        #expect(recorder.startedIDs == ["d1"])
        let first = try #require(store.items.first { $0.id == "d1" })
        store.cancelSave(first)
        try await waitForStoreChange {
            store.localTransfers["d1"]?.phase == .cancelled
                && store.localTransfers["d2"]?.phase == .saving
                && store.localTransfers["d2"]?.receivedBytes == 1
        }
        #expect(recorder.startedIDs == ["d1", "d2"])
        #expect(store.localTransfers["d1"]?.message == AppLanguage.strings.downloads.saveCancelled)
        #expect(store.localTransfers["d2"]?.phase == .saving)
        #expect(!store.isSaved(first))

        await store.refresh(client: client)
        #expect(recorder.startedIDs == ["d1", "d2"])
        #expect(store.localTransfers["d1"]?.phase == .cancelled)

        gate2.open()
        try await waitForStoreChange {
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
        let transferStarted = AutoSaveEvent()
        let deleteRequested = AutoSaveEvent()
        let log = RequestLog()
        let ready = autoSaveItemJSON(id: "d1", media: "m1", fileSize: 8)
        let stub = StubSession { request in
            log.append(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/downloads"):
                return .init(json: "[\(ready)]")
            case ("DELETE", "/api/v1/downloads/d1"):
                deleteRequested.signal()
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
                transferStarted.signal()
                await hold.wait()
                // Non-cooperative late completion: write bytes and return
                // even though the store cancelled this transfer.
                try Data("late-bytes".utf8).write(to: destination)
            }
        )

        let loadDone = AutoSaveEvent()
        let load = Task {
            await store.load(client: client)
            loadDone.signal()
        }
        try await loadDone.wait()
        await load.value
        try await transferStarted.wait()
        let item = try #require(store.items.first)

        let deleted = AutoSaveEvent()
        let deletion = Task {
            await store.delete(item, client: client)
            deleted.signal()
        }
        try await deleteRequested.wait()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!deleted.isSignaled)
        hold.open()
        try await deleted.wait()
        await deletion.value
        #expect(store.items.isEmpty)
        #expect(store.localFiles.isEmpty)
        #expect(store.localTransfers.isEmpty)
        #expect(store.localURL(for: "m1", downloadID: "d1") == nil)
        #expect(!store.isSaved(item))
        #expect(stagingFiles(in: root).isEmpty)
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
        let firstStarted = AutoSaveEvent()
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
                if item.id == "d1" {
                    firstStarted.signal()
                    await gate.wait()
                }
                try Task.checkCancellation()
                try Data(item.id.utf8).write(to: destination)
            }
        )

        let loadDone = AutoSaveEvent()
        let load = Task {
            await store.load(client: client)
            loadDone.signal()
        }
        try await loadDone.wait()
        await load.value
        try await firstStarted.wait()
        #expect(recorder.startedIDs == ["d1"])
        #expect(store.automaticSaveQueue.map(\.id) == ["d2"])
        #expect(store.localTransfers["d1"]?.phase == .saving)

        let drain = store.automaticSaveTask
        store.invalidate()
        #expect(store.isInvalidated)
        #expect(store.automaticSaveQueue.isEmpty)
        #expect(store.automaticSaveAttempts.isEmpty)
        gate.open()
        if let drain { try await waitForCompletion(drain) }
        #expect(recorder.finishedIDs == ["d1"])
        #expect(stagingFiles(in: root).isEmpty)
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
        let started = AutoSaveEvent()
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
                started.signal()
                await hold.wait()
                try Data("late-data".utf8).write(to: destination)
            }
        )

        let loadDone = AutoSaveEvent()
        let load = Task {
            await store.load(client: client)
            loadDone.signal()
        }
        try await loadDone.wait()
        await load.value
        #expect(
            store.localURL(for: "mkeep", downloadID: "keep")?.resolvingSymlinksInPath()
                == keepCopy.url.resolvingSymlinksInPath()
        )
        try await started.wait()

        let drain = store.automaticSaveTask
        store.invalidate()
        #expect(store.isInvalidated)
        #expect(store.downloadingIds.isEmpty)
        #expect(store.localTransfers.isEmpty)
        #expect(store.localURL(for: "m1", downloadID: "d1") == nil)
        #expect(FileManager.default.fileExists(atPath: keepCopy.url.path))
        hold.open()
        if let drain { try await waitForCompletion(drain) }
        #expect(recorder.finishedIDs == ["d1"])
        #expect(stagingFiles(in: root).isEmpty)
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
        try await waitForStoreChange {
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
        try await waitForStoreChange {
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
