import Foundation

extension OfflineRepository {
    func purge() async -> Bool {
        let result = await OfflineDirectoryLedger.shared.enqueue(
            in: directory,
            kind: .mutation
        ) { [self] in
            await self.purgeLocked()
        }
        return (try? result.get()) ?? false
    }

    func restore() async throws -> [OfflineCopy] {
        let result = await OfflineDirectoryLedger.shared.enqueue(
            in: directory,
            kind: .serialized
        ) { [self] in
            try await self.restoreLocked()
        }
        return try result.get()
    }

    @discardableResult
    func saveResume(
        _ record: OfflineResumeRecord,
        copy: OfflineCopy
    ) async throws -> OfflineResumeRecord {
        let result = await OfflineDirectoryLedger.shared.enqueue(
            in: directory,
            kind: .resumeWrite
        ) { [self] in
            try await self.saveResumeLocked(record, copy: copy)
        }
        return try result.get()
    }

    @discardableResult
    func saveRetiringResume(
        _ record: OfflineResumeRecord,
        copy: OfflineCopy,
        authorizedEpoch: UInt64,
        authorizedToken: UUID
    ) async throws -> OfflineResumeRecord {
        let result = await OfflineDirectoryLedger.shared.enqueue(
            in: directory,
            kind: .serialized
        ) { [self] in
            try await self.saveRetiringResumeLocked(
                record,
                copy: copy,
                authorizedEpoch: authorizedEpoch,
                authorizedToken: authorizedToken
            )
        }
        return try result.get()
    }

    func commit(_ staged: URL, item: DownloadItem) async throws -> OfflineCopy {
        defer { MarinerClient.removeTemporaryDownloadFile(at: staged) }
        try Task.checkCancellation()
        let result = await OfflineDirectoryLedger.shared.enqueue(
            in: directory,
            kind: .mutation
        ) { [self] in
            try await self.commitLocked(staged, item: item)
        }
        return try result.get()
    }

    func delete(_ copy: OfflineCopy) async throws {
        let result = await OfflineDirectoryLedger.shared.enqueue(
            in: directory,
            kind: .mutation
        ) { [self] in
            try await self.deleteLocked(copy)
        }
        try result.get()
    }
}
