import Foundation
import Testing
@testable import MarinerKit

private final class StorageCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }

    var count: Int { lock.withLock { value } }
}

private func storageCocoaError(_ code: Int) -> NSError {
    NSError(domain: NSCocoaErrorDomain, code: code)
}

private func storagePOSIXError(_ code: Int32) -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(code))
}

@MainActor
private func storageWaitUntil(
    timeout: Duration = .seconds(5),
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

@Suite("Local storage failure classification", .timeLimit(.minutes(1)))
struct LocalStorageFailureClassificationTests {
    @Test("classifier separates full storage from other local failures")
    func classifierCases() {
        #expect(LocalStorageFailure.classify(storageCocoaError(NSFileWriteOutOfSpaceError)) == .storageFull)
        #expect(LocalStorageFailure.classify(storagePOSIXError(ENOSPC)) == .storageFull)
        #expect(LocalStorageFailure.classify(storagePOSIXError(EDQUOT)) == .storageFull)

        #expect(
            LocalStorageFailure.classify(storageCocoaError(NSFileWriteNoPermissionError))
                == .localStorageFailed
        )
        #expect(
            LocalStorageFailure.classify(storageCocoaError(NSFileWriteVolumeReadOnlyError))
                == .localStorageFailed
        )
        #expect(
            LocalStorageFailure.classify(storageCocoaError(NSFileWriteUnknownError))
                == .localStorageFailed
        )
        for code in [EACCES, EPERM, EROFS, EIO, EFBIG, ENOMEM, EMFILE, ENFILE, ESTALE] {
            #expect(LocalStorageFailure.classify(storagePOSIXError(code)) == .localStorageFailed)
        }

        let nestedFull = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteUnknownError,
            userInfo: [NSUnderlyingErrorKey: storagePOSIXError(ENOSPC)]
        )
        #expect(LocalStorageFailure.classify(nestedFull) == .storageFull)
        let nestedQuota = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteUnknownError,
            userInfo: [NSUnderlyingErrorKey: storagePOSIXError(EDQUOT)]
        )
        #expect(LocalStorageFailure.classify(nestedQuota) == .storageFull)
    }

    @Test("classifier never reclassifies server, transport, cancellation or unknown errors")
    func classifierPreservesOtherErrors() {
        #expect(LocalStorageFailure.classify(CancellationError()) == nil)
        #expect(LocalStorageFailure.classify(URLError(.cannotConnectToHost)) == nil)
        #expect(LocalStorageFailure.classify(MarinerError.invalidResponse) == nil)
        #expect(LocalStorageFailure.classify(MarinerError.unauthorized) == nil)
        #expect(LocalStorageFailure.classify(storageCocoaError(NSFileReadNoSuchFileError)) == nil)
        #expect(LocalStorageFailure.classify(storagePOSIXError(ENOENT)) == nil)
        struct UnrelatedError: Error {}
        #expect(LocalStorageFailure.classify(UnrelatedError()) == nil)
    }

    @Test("device error descriptions localize in all six locales without paths")
    func localizedDescriptions() {
        let probePath = "/private/var/folders/private-fixture/movie.mkv"
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(!strings.downloads.storageFull.isEmpty)
            #expect(!strings.downloads.localStorageFailed.isEmpty)
            #expect(strings.downloads.storageFull != strings.downloads.transferFailed)
            #expect(strings.downloads.localStorageFailed != strings.downloads.transferFailed)
        }
        let full = DownloadTransferError.storageFull.localizedDescription
        let local = DownloadTransferError.localStorageFailed.localizedDescription
        #expect(!full.contains(probePath))
        #expect(!local.contains(probePath))
        #expect(full == AppLanguage.strings.downloads.storageFull)
        #expect(local == AppLanguage.strings.downloads.localStorageFailed)
    }
}

@MainActor
@Suite("Device storage failure boundaries", .timeLimit(.minutes(1)))
struct DeviceStorageFailureBoundaryTests {
    private let baseURL = URL(string: "https://mariner.test:7797")!

    private func temporaryFolder() throws -> URL {
        let folder = URL.temporaryDirectory
            .appendingPathComponent("mariner-storage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func downloadItem(
        id: String = "d1",
        mediaItemId: String = "m1",
        bytes: Int = 16
    ) throws -> DownloadItem {
        let json = """
        {"id":"\(id)","user_id":"u1","media_item_id":"\(mediaItemId)","title":"Arrival",
         "status":"ready","tier_name":"720p","container":"mp4","video_codec":"h264",
         "audio_codec":"aac","estimated_bytes":\(bytes),"created_at":1700000000,
         "file_size":\(bytes)}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(DownloadItem.self, from: Data(json.utf8))
    }

    @Test("transfer destination setup failure is a local device error, not a server error")
    func transferSetupFailure() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let blocker = folder.appendingPathComponent("not-a-directory")
        try Data("blocker".utf8).write(to: blocker)
        let destination = blocker.appendingPathComponent("copy.bin")
        let testSession = DownloadTestSession { _ in
            .init(
                headers: ["Content-Type": "video/mp4", "Content-Length": "4"],
                body: Data("data".utf8)
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: testSession.session
        )
        await #expect(throws: DownloadTransferError.localStorageFailed) {
            try await client.streamDownloadItem(downloadId: "d1", to: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("export copy permission failure reports a local device error and preserves the source")
    func exportCopyPermissionFailure() async throws {
        let folder = try temporaryFolder()
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: folder.appendingPathComponent("locked.mkv").path
            )
            try? FileManager.default.removeItem(at: folder)
        }
        let source = folder.appendingPathComponent("locked.mkv")
        let bytes = Data("original-source".utf8)
        try bytes.write(to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: source.path)

        do {
            _ = try MarinerClient.stageOriginalExport(from: source, filename: "locked.mkv")
            Issue.record("expected local storage failure")
        } catch {
            #expect(error as? DownloadTransferError == .localStorageFailed)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.path)
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test("export permission failure reaches the dialog as the device-storage message")
    func exportFailureDialogMessage() async throws {
        let folder = try temporaryFolder()
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: folder.appendingPathComponent("source.mkv").path
            )
            try? FileManager.default.removeItem(at: folder)
        }
        let source = folder.appendingPathComponent("source.mkv")
        let bytes = Data("stored-export-bytes".utf8)
        try bytes.write(to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: source.path)
        let store = DownloadOptionsStore()
        defer { store.discardOriginal() }

        store.prepareExport(from: source, filename: "source.mkv", expectedBytes: bytes.count)
        try await storageWaitUntil("export failure") { store.originalErrorMessage != nil }
        #expect(store.originalErrorMessage == AppLanguage.strings.downloads.localStorageFailed)
        #expect(!store.authExpired)
        #expect(store.originalFileURL == nil)
        #expect(!store.isDownloadingOriginal)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.path)
        #expect(try Data(contentsOf: source) == bytes)
    }

    private func originalStaging(
        root: URL,
        prepare: OriginalStaging.URLOperation? = nil,
        protect: OriginalStaging.URLOperation? = nil,
        copy: OriginalStaging.CopyOperation? = nil,
        remove: OriginalStaging.URLOperation? = nil,
        inspect: OriginalStaging.InspectOperation? = nil
    ) -> OriginalStaging {
        let system = OriginalStaging.system
        return OriginalStaging(
            root: root,
            prepare: prepare ?? system.prepare,
            protect: protect ?? system.protect,
            copy: copy ?? system.copy,
            remove: remove ?? system.remove,
            inspect: inspect ?? system.inspect
        )
    }

    private func stagingFolders(in root: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        )) ?? []
    }

    @Test("transfer write failures map to path-free full or local device errors")
    func transferWriteFailures() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = Data(repeating: 0x5A, count: 12)
        let cases: [(NSError, DownloadTransferError)] = [
            (storageCocoaError(NSFileWriteOutOfSpaceError), .storageFull),
            (storagePOSIXError(ENOSPC), .storageFull),
            (storagePOSIXError(EDQUOT), .storageFull),
            (storagePOSIXError(EACCES), .localStorageFailed),
            (storageCocoaError(NSFileWriteVolumeReadOnlyError), .localStorageFailed),
        ]
        for (index, entry) in cases.enumerated() {
            let testSession = DownloadTestSession { _ in
                .init(
                    headers: ["Content-Type": "video/mp4", "Content-Length": String(body.count)],
                    body: body,
                    chunkSize: 4
                )
            }
            defer { testSession.invalidate() }
            let destination = folder.appendingPathComponent("write-\(index).bin")
            let injected = entry.0
            let writes = StorageCounter()
            let request = URLRequest(url: URL(string: "https://mariner.test:7797/file/\(index)")!)
            do {
                _ = try await MarinerDownloadTransfer.perform(
                    request: request,
                    destination: destination,
                    configuration: testSession.transferConfiguration(),
                    scope: nil,
                    expectedBytes: Int64(body.count),
                    policy: DownloadTransferPolicy(stallTimeout: .seconds(2), progressInterval: .zero),
                    progress: nil,
                    writeChunk: { _, _ in
                        _ = writes.increment()
                        throw injected
                    }
                )
                Issue.record("expected write failure")
            } catch {
                #expect(error as? DownloadTransferError == entry.1)
                #expect(writes.count == 1)
            }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    @Test("export copy and validation local failures preserve the source and clean staging")
    func exportInjectedLocalFailures() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mkv")
        let bytes = Data("original-export-source".utf8)
        try bytes.write(to: source)
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let cases: [(OriginalStaging.CopyOperation, DownloadTransferError)] = [
            ({ _, _ in throw storageCocoaError(NSFileWriteOutOfSpaceError) }, .storageFull),
            ({ _, _ in throw storagePOSIXError(EDQUOT) }, .storageFull),
            ({ _, _ in throw storagePOSIXError(EIO) }, .localStorageFailed),
        ]
        for (index, entry) in cases.enumerated() {
            let staging = originalStaging(root: root, copy: entry.0)
            do {
                _ = try MarinerClient.stageOriginalExport(
                    from: source,
                    filename: "export-\(index).mkv",
                    expectedBytes: bytes.count,
                    staging: staging
                )
                Issue.record("expected local storage failure")
            } catch {
                #expect(error as? DownloadTransferError == entry.1)
                #expect(error is MarinerError == false)
            }
            #expect(try Data(contentsOf: source) == bytes)
            #expect(stagingFolders(in: root).isEmpty)
        }

        let inspectFailure = originalStaging(root: root, inspect: { url in
            if url.lastPathComponent == "inspect.mkv" {
                throw storagePOSIXError(EIO)
            }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            return .init(isRegularFile: values.isRegularFile, fileSize: values.fileSize)
        })
        do {
            _ = try MarinerClient.stageOriginalExport(
                from: source,
                filename: "inspect.mkv",
                expectedBytes: bytes.count,
                staging: inspectFailure
            )
            Issue.record("expected local storage failure")
        } catch {
            #expect(error as? DownloadTransferError == .localStorageFailed)
        }
        #expect(try Data(contentsOf: source) == bytes)
        #expect(stagingFolders(in: root).isEmpty)
    }

    @Test("export validation I/O failure is a local device error and cleans staging")
    func exportValidationFailure() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mkv")
        let bytes = Data("source-validation".utf8)
        try bytes.write(to: source)
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let staging = originalStaging(root: root, protect: { _ in
            throw storagePOSIXError(EIO)
        })
        do {
            _ = try MarinerClient.stageOriginalExport(
                from: source,
                filename: "protect.mkv",
                expectedBytes: bytes.count,
                staging: staging
            )
            Issue.record("expected local storage failure")
        } catch {
            #expect(error as? DownloadTransferError == .localStorageFailed)
        }
        #expect(try Data(contentsOf: source) == bytes)
        #expect(stagingFolders(in: root).isEmpty)
    }

    @Test("export dialog shows the full-storage message for out-of-space and quota failures")
    func exportStorageFullDialogMessage() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mkv")
        let bytes = Data("stored-export-bytes".utf8)
        try bytes.write(to: source)
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let staging = originalStaging(root: root)
        let cleanup = StagedOriginalCleanup(root: root)
        let failures = [
            storagePOSIXError(ENOSPC),
            storageCocoaError(NSFileWriteOutOfSpaceError),
            storagePOSIXError(EDQUOT),
        ]
        for (index, injected) in failures.enumerated() {
            let store = DownloadOptionsStore(
                staging: staging,
                cleanup: cleanup,
                stageExport: { _, _, _ in throw injected }
            )
            store.prepareExport(
                from: source,
                filename: "source-\(index).mkv",
                expectedBytes: bytes.count
            )
            try await storageWaitUntil("full storage export error") {
                store.originalErrorMessage != nil
            }
            #expect(store.originalErrorMessage == AppLanguage.strings.downloads.storageFull)
            #expect(!store.authExpired)
            #expect(store.originalFileURL == nil)
            #expect(!store.isDownloadingOriginal)
            store.discardOriginal()
            #expect(try Data(contentsOf: source) == bytes)
        }
    }

    @Test("download staging validation I/O failure is a local device error without leftovers")
    func downloadStagingValidationFailure() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let body = Data("original-network-body".utf8)
        let testSession = DownloadTestSession { _ in
            .init(
                headers: [
                    "Content-Type": "video/x-matroska",
                    "Content-Length": String(body.count)
                ],
                body: body
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: testSession.session
        )
        let staging = originalStaging(
            root: root,
            prepare: { url in
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            },
            protect: { _ in throw storagePOSIXError(EACCES) }
        )
        do {
            _ = try await client.stageOriginalDownload(
                itemId: "m1",
                filename: "validated.mkv",
                expectedBytes: body.count,
                staging: staging
            )
            Issue.record("expected local storage failure")
        } catch {
            #expect(error as? DownloadTransferError == .localStorageFailed)
            #expect(error is MarinerError == false)
        }
        #expect(stagingFolders(in: root).isEmpty)
    }

    @Test("downloadFile directory setup failure maps to a local device error")
    func downloadFileSetupFailure() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let blocker = folder.appendingPathComponent("blocker")
        try Data("file".utf8).write(to: blocker)
        let testSession = DownloadTestSession { _ in
            .init(headers: ["Content-Type": "video/mp4", "Content-Length": "4"], body: Data("data".utf8))
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: testSession.session)
        do {
            try await client.downloadFile(
                downloadId: "d1",
                to: blocker.appendingPathComponent("copy.bin")
            )
            Issue.record("expected local storage failure")
        } catch {
            #expect(error as? DownloadTransferError == .localStorageFailed)
            #expect(error is MarinerError == false)
        }
    }

    @Test("repository staging setup maps local filesystem failure to a device error")
    func repositoryStagingFailure() async throws {
        let folder = try temporaryFolder()
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: folder.appendingPathComponent("account/.staging").path
            )
            try? FileManager.default.removeItem(at: folder)
        }
        let account = folder.appendingPathComponent("account", isDirectory: true)
        let staging = account.appendingPathComponent(".staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: staging.path)
        let repository = OfflineRepository(directory: account, userID: "u1")
        do {
            _ = try await repository.makeStagingFile()
            Issue.record("expected local storage failure")
        } catch {
            #expect(error as? DownloadTransferError == .localStorageFailed)
            #expect(!(error is MarinerError))
        }
    }

    @Test("resume write failures use a typed device error and recover when writable")
    func resumeStorageFailure() async throws {
        let folder = try temporaryFolder()
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: folder.appendingPathComponent("account/m1").path
            )
            try? FileManager.default.removeItem(at: folder)
        }
        let account = folder.appendingPathComponent("account", isDirectory: true)
        let repository = OfflineRepository(directory: account, userID: "u1")
        let json = """
        {"id":"d1","user_id":"u1","media_item_id":"m1","title":"Arrival",
         "status":"ready","tier_name":"720p","container":"mp4","video_codec":"h264",
         "audio_codec":"aac","estimated_bytes":5,"created_at":1700000000,"file_size":5}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let item = try decoder.decode(DownloadItem.self, from: Data(json.utf8))
        let staged = folder.appendingPathComponent("staged.mp4")
        try Data("video".utf8).write(to: staged)
        let copy = try await repository.commit(staged, item: item)
        let itemFolder = copy.url.deletingLastPathComponent()
        let record = OfflineResumeRecord(
            downloadId: item.id,
            mediaItemId: item.mediaItemId,
            positionSeconds: 40,
            durationSeconds: 100,
            completed: false,
            updatedAt: 1
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555],
            ofItemAtPath: itemFolder.path
        )
        do {
            _ = try await repository.saveResume(record, copy: copy)
            Issue.record("expected local storage failure")
        } catch {
            #expect(error as? DownloadTransferError == .localStorageFailed)
        }
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: itemFolder.path
        )
        let saved = try await repository.saveResume(record, copy: copy)
        #expect(saved == record)
    }

    @Test("download row distinguishes full storage from other local failures")
    func downloadRowStorageMessages() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cases: [(NSError, DownloadTransferError)] = [
            (storagePOSIXError(ENOSPC), .storageFull),
            (storagePOSIXError(EDQUOT), .storageFull),
            (storageCocoaError(NSFileWriteOutOfSpaceError), .storageFull),
            (storagePOSIXError(EACCES), .localStorageFailed),
            (storageCocoaError(NSFileWriteVolumeReadOnlyError), .localStorageFailed),
        ]
        let item = try downloadItem()
        let client = MarinerClient(baseURL: baseURL, token: "t")
        for (index, entry) in cases.enumerated() {
            let directory = folder.appendingPathComponent("case-\(index)", isDirectory: true)
            let expected = entry.1
            let injected = entry.0
            let store = DownloadsStore(
                directory: directory,
                userID: "u1",
                automaticallySavesReadyCopies: false,
                transfer: { _, _, _, _ in throw injected }
            )
            await store.restoreLocalCopies()
            await store.save(item, client: client)
            let transfer = try #require(store.localTransfers[item.id])
            #expect(transfer.phase == .failed)
            #expect(transfer.message == expected.localizedDescription)
            #expect(store.errorMessage == expected.localizedDescription)
            let row = DownloadRowState(
                download: item,
                isSaved: store.isSaved(item),
                hasLocalFile: false,
                localTransfer: transfer
            )
            if case let .failed(failed) = row.device {
                #expect(failed.message == expected.localizedDescription)
            } else {
                Issue.record("expected failed row state")
            }
        }
    }
}
