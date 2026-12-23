import Foundation
import Synchronization
import Testing
@testable import MarinerKit

private let offlineCompletedTourJSON = #"{"preferences":[{"key":"onboarding.tour_completed","value":true,"source":"profile","kind":"bool","section":"onboarding","options":[],"hidden":true}]}"#
private let offlineFirstRunTourJSON = #"{"preferences":[{"key":"onboarding.tour_completed","value":false,"source":"default","kind":"bool","section":"onboarding","options":[],"hidden":true}]}"#
private let offlineAppliedTourJSON = #"{"key":"onboarding.tour_completed","value":true,"source":"profile","applied":true}"#

@MainActor
private func onboardingWait(
    _ condition: @MainActor () -> Bool
) async {
    for _ in 0..<200 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@Suite("Onboarding offline recovery and isolation", .timeLimit(.minutes(1)))
@MainActor
struct OnboardingOfflineRecoveryTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!
    private let savePath = "/api/v1/me/preferences/onboarding.tour_completed"

    private func client(_ stub: StubSession, token: String = "token") -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: token, session: stub.session)
    }

    @Test("unreachable preference read stays unknown and never opens the tour")
    func unreachableLoadDoesNotShowTour() async {
        let stub = StubSession { _ in
            throw URLError(.notConnectedToInternet)
        }
        defer { stub.invalidate() }
        let store = OnboardingStore()
        await store.load(client: client(stub))
        #expect(store.loadState == .unavailable)
        #expect(!store.shouldShowTour)
        #expect(!store.tourCompleted)
        #expect(!store.isLoaded)
    }

    @Test("reconnect after an unreachable read loads explicit first-run state")
    func reconnectAfterFailure() async {
        let reachable = Mutex(false)
        let stub = StubSession { _ in
            guard reachable.withLock({ $0 }) else {
                throw URLError(.notConnectedToInternet)
            }
            return .init(json: offlineFirstRunTourJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        #expect(store.loadState == .unavailable)
        #expect(!store.shouldShowTour)
        reachable.withLock { $0 = true }
        await store.load(client: mariner)
        #expect(store.loadState == .loaded)
        #expect(store.shouldShowTour)
        #expect(!store.tourCompleted)
    }

    @Test("unreachable read for a completed account stays hidden when the server returns")
    func returningViewerStaysHidden() async {
        let reachable = Mutex(false)
        let stub = StubSession { _ in
            guard reachable.withLock({ $0 }) else {
                throw URLError(.notConnectedToInternet)
            }
            return .init(json: offlineCompletedTourJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        #expect(!store.shouldShowTour && !store.tourCompleted)
        reachable.withLock { $0 = true }
        await store.load(client: mariner)
        #expect(store.loadState == .loaded)
        #expect(store.tourCompleted)
        #expect(!store.shouldShowTour)
    }

    @Test("unauthorized preference read reports expiry without opening the tour")
    func unauthorizedLoad() async {
        let stub = StubSession { _ in
            .init(status: 401, json: viewerUnauthorizedJSON)
        }
        defer { stub.invalidate() }
        let store = OnboardingStore()
        await store.load(client: client(stub))
        #expect(store.loadState == .unavailable)
        #expect(store.authExpired)
        #expect(!store.shouldShowTour)
        #expect(!store.tourCompleted)
    }

    @Test("a later successful load cannot clear a newer auth expiry")
    func staleLoadCannotClearExpiry() async {
        let stub = StubSession { _ in .init(json: offlineFirstRunTourJSON) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        let stale = ResponseBarrier()
        stub.setHandler { _ in stale.hold(.init(json: offlineCompletedTourJSON)) }
        let oldLoad = Task { await store.load(client: mariner) }
        await stale.waitForRequest()

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        await store.load(client: mariner)
        #expect(store.authExpired)
        stale.release()
        await oldLoad.value
        #expect(store.authExpired)
        #expect(store.loadState == .unavailable)
        #expect(!store.shouldShowTour)
    }

    @Test("superseded load cannot overwrite the latest explicit state")
    func supersededLoad() async {
        let stub = StubSession { _ in .init(json: offlineCompletedTourJSON) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        let stale = ResponseBarrier()
        stub.setHandler { _ in stale.hold(.init(json: offlineFirstRunTourJSON)) }
        let oldLoad = Task { await store.load(client: mariner) }
        await stale.waitForRequest()

        stub.setHandler { _ in .init(json: offlineCompletedTourJSON) }
        await store.load(client: mariner)
        #expect(store.tourCompleted)
        stale.release()
        await oldLoad.value
        #expect(store.tourCompleted)
        #expect(!store.shouldShowTour)
    }

    @Test("late load from a retired viewer cannot open or affect the new viewer")
    func accountRebindDuringLoad() async {
        let oldStub = StubSession { _ in .init(json: offlineFirstRunTourJSON) }
        defer { oldStub.invalidate() }
        let newStub = StubSession { _ in .init(json: offlineCompletedTourJSON) }
        defer { newStub.invalidate() }
        let oldClient = client(oldStub, token: "old")
        let newClient = client(newStub, token: "new")
        let store = OnboardingStore()
        let stale = ResponseBarrier()
        oldStub.setHandler { _ in stale.hold(.init(json: offlineFirstRunTourJSON)) }
        let oldLoad = Task { await store.load(client: oldClient) }
        await stale.waitForRequest()

        store.bind(to: newClient)
        await store.load(client: newClient)
        #expect(store.tourCompleted)
        #expect(!store.shouldShowTour)
        stale.release()
        await oldLoad.value
        #expect(store.tourCompleted)
        #expect(!store.shouldShowTour)

        let requestsOnOld = RequestLog()
        oldStub.setHandler { request in
            requestsOnOld.append(request)
            return .init(json: offlineFirstRunTourJSON)
        }
        await store.load(client: oldClient)
        #expect(requestsOnOld.requests.isEmpty)
        #expect(store.tourCompleted)
    }

    @Test("bound store ignores calls from stale unbound clients without rebinding")
    func foreignClientCallsIgnored() async {
        let ownerStub = StubSession { _ in .init(json: offlineFirstRunTourJSON) }
        defer { ownerStub.invalidate() }
        let foreignLog = RequestLog()
        let foreignStub = StubSession { request in
            foreignLog.append(request)
            return .init(json: offlineCompletedTourJSON)
        }
        defer { foreignStub.invalidate() }
        let owner = client(ownerStub, token: "owner")
        let foreign = client(foreignStub, token: "foreign")
        let store = OnboardingStore()
        await store.load(client: owner)
        #expect(store.shouldShowTour)

        await store.loadIfNeeded(client: foreign)
        await store.load(client: foreign)
        await store.complete(client: foreign)
        store.beginCompletion(client: foreign)
        store.skipFirstRun(client: foreign)

        #expect(foreignLog.requests.isEmpty)
        #expect(store.loadState == .loaded)
        #expect(store.shouldShowTour)
        #expect(!store.tourCompleted)
        #expect(!store.didDeferFirstRun)
        #expect(!store.isSaving)
        #expect(!store.saveFailed)
        #expect(!store.authExpired)
    }

    @Test("explicit rebind replaces the viewer and allows an explicit replacement back")
    func explicitReplacementBinding() async {
        let ownerStub = StubSession { _ in .init(json: offlineFirstRunTourJSON) }
        defer { ownerStub.invalidate() }
        let otherStub = StubSession { _ in .init(json: offlineCompletedTourJSON) }
        defer { otherStub.invalidate() }
        let owner = client(ownerStub, token: "owner")
        let other = client(otherStub, token: "other")
        let store = OnboardingStore()
        await store.load(client: owner)
        #expect(store.shouldShowTour)

        store.bind(to: other)
        #expect(store.loadState == .idle)
        #expect(!store.shouldShowTour)
        #expect(!store.tourCompleted)
        await store.load(client: other)
        #expect(store.tourCompleted)
        #expect(!store.shouldShowTour)

        store.bind(to: owner)
        #expect(store.loadState == .idle)
        #expect(!store.tourCompleted)
        await store.load(client: owner)
        #expect(store.shouldShowTour)
        store.deferFirstRun()
        #expect(!store.shouldShowTour)
        store.bind(to: owner)
        #expect(!store.shouldShowTour)
        #expect(!store.tourCompleted)
    }

    @Test("foreground retry while a prior load is still settling starts a new read")
    func foregroundRetryWhileLoading() async {
        let log = RequestLog()
        let stale = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/preferences" {
                if log.requests.count == 1 {
                    return stale.hold(.init(json: offlineCompletedTourJSON))
                }
                return .init(json: offlineFirstRunTourJSON)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        let oldLoad = Task { await store.load(client: mariner) }
        await stale.waitForRequest()
        #expect(store.isLoading)

        await store.loadIfNeeded(client: mariner)
        #expect(store.loadState == .loaded)
        #expect(store.shouldShowTour)
        #expect(log.requests.filter { $0.url?.path == "/api/v1/me/preferences" }.count == 2)

        stale.release()
        await oldLoad.value
        #expect(store.loadState == .loaded)
        #expect(store.shouldShowTour)
        #expect(!store.tourCompleted)
    }

    @Test("foreground retry after a cancelled load is not lost while it settles")
    func foregroundRetryAfterCancelledLoad() async {
        let log = RequestLog()
        let stale = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/preferences" {
                if log.requests.count == 1 {
                    return stale.hold(.init(json: offlineCompletedTourJSON))
                }
                return .init(json: offlineFirstRunTourJSON)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        let oldLoad = Task { await store.load(client: mariner) }
        await stale.waitForRequest()
        oldLoad.cancel()
        await store.loadIfNeeded(client: mariner)
        #expect(store.loadState == .loaded)
        #expect(store.shouldShowTour)
        stale.release()
        await oldLoad.value
        #expect(store.loadState == .loaded)
        #expect(store.shouldShowTour)
        #expect(!store.tourCompleted)
    }

    @Test("local first-run dismissal is session-scoped and never records completion")
    func localDismissalLifetime() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: offlineFirstRunTourJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        #expect(store.shouldShowTour)

        store.deferFirstRun()
        #expect(!store.shouldShowTour)
        #expect(!store.tourCompleted)
        #expect(!store.isSaving)
        #expect(!log.requests.contains { $0.url?.path == savePath })

        let relaunched = OnboardingStore()
        await relaunched.load(client: mariner)
        #expect(relaunched.shouldShowTour)
        #expect(!relaunched.tourCompleted)
    }

    @Test("first-run skip dismisses while a hung completion write is still pending")
    func skipWithHungWrite() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(json: offlineFirstRunTourJSON)
            }
            if request.url?.path == self.savePath {
                return barrier.hold(.init(json: offlineAppliedTourJSON))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        #expect(store.shouldShowTour)

        store.skipFirstRun(client: mariner)
        #expect(!store.shouldShowTour)
        #expect(!store.tourCompleted)
        #expect(store.isSaving)
        await barrier.waitForRequest()
        #expect(!store.tourCompleted)

        barrier.release()
        await onboardingWait { !store.isSaving }
        #expect(store.tourCompleted)
        #expect(!store.saveFailed)
    }

    @Test("skip during a pending completion never issues a duplicate write")
    func skipDuringPendingCompletion() async {
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(json: offlineFirstRunTourJSON)
            }
            if request.url?.path == self.savePath {
                return barrier.hold(.init(json: offlineAppliedTourJSON))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        store.beginCompletion(client: mariner)
        await barrier.waitForRequest()
        #expect(store.isSaving)

        store.skipFirstRun(client: mariner)
        #expect(!store.shouldShowTour)
        #expect(store.isSaving)
        #expect(!store.tourCompleted)
        #expect(log.requests.filter { $0.url?.path == self.savePath }.count == 1)

        barrier.release()
        await onboardingWait { !store.isSaving }
        #expect(store.tourCompleted)
        #expect(log.requests.filter { $0.url?.path == self.savePath }.count == 1)
    }

    @Test("skip after a failed completion never issues another write")
    func skipAfterFailedCompletion() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(json: offlineFirstRunTourJSON)
            }
            return .init(status: 500, json: #"{"code":"internal","message":"offline"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        await store.complete(client: mariner)
        #expect(store.saveFailed)
        #expect(log.requests.filter { $0.url?.path == self.savePath }.count == 1)

        store.skipFirstRun(client: mariner)
        #expect(!store.shouldShowTour)
        #expect(store.saveFailed)
        #expect(!store.tourCompleted)
        #expect(!store.isSaving)
        #expect(log.requests.filter { $0.url?.path == self.savePath }.count == 1)
        store.skipFirstRun(client: mariner)
        #expect(log.requests.filter { $0.url?.path == self.savePath }.count == 1)
    }

    @Test("failed skip write stays dismissed honestly and retries on the next launch")
    func failedSkipWrite() async {
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(json: offlineFirstRunTourJSON)
            }
            return .init(status: 500, json: #"{"code":"internal","message":"offline"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        #expect(store.shouldShowTour)
        store.skipFirstRun(client: mariner)
        #expect(!store.shouldShowTour)
        await onboardingWait { !store.isSaving }
        #expect(store.saveFailed)
        #expect(!store.tourCompleted)

        let nextLaunch = OnboardingStore()
        await nextLaunch.load(client: mariner)
        #expect(nextLaunch.shouldShowTour)
        #expect(!nextLaunch.tourCompleted)
    }

    @Test("failed completion stays retryable without false local success")
    func failedCompletionAndRetry() async {
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(json: offlineFirstRunTourJSON)
            }
            return .init(status: 500, json: #"{"code":"internal","message":"offline"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        await store.complete(client: mariner)
        #expect(!store.tourCompleted)
        #expect(store.saveFailed)
        #expect(store.shouldShowTour)
        #expect(!store.isSaving)

        stub.setHandler { request in
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(json: offlineFirstRunTourJSON)
            }
            return .init(json: offlineAppliedTourJSON)
        }
        await store.complete(client: mariner)
        #expect(store.tourCompleted)
        #expect(!store.saveFailed)
        #expect(!store.shouldShowTour)
    }

    @Test("cancelling a hung completion ignores its late response")
    func cancelHungCompletion() async {
        let stub = StubSession { _ in .init(json: offlineFirstRunTourJSON) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        let barrier = ResponseBarrier()
        stub.setHandler { request in
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(json: offlineFirstRunTourJSON)
            }
            return barrier.hold(.init(json: offlineAppliedTourJSON))
        }
        store.beginCompletion(client: mariner)
        #expect(store.isSaving)
        #expect(store.shouldShowTour)
        await barrier.waitForRequest()
        store.cancelCompletion()
        #expect(!store.isSaving)
        #expect(!store.tourCompleted)
        #expect(store.shouldShowTour)
        barrier.release()
        try? await Task.sleep(for: .milliseconds(80))
        #expect(!store.isSaving)
        #expect(!store.tourCompleted)
        #expect(store.shouldShowTour)
    }

    @Test("explicit deferral and cancellation ignore a late successful save")
    func deferredCancellationIgnoresSuccess() async {
        let stub = StubSession { _ in .init(json: offlineFirstRunTourJSON) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        let barrier = ResponseBarrier()
        stub.setHandler { request in
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(json: offlineFirstRunTourJSON)
            }
            return barrier.hold(.init(json: offlineAppliedTourJSON))
        }
        store.beginCompletion(client: mariner)
        await barrier.waitForRequest()
        #expect(store.isSaving)
        store.deferFirstRun()
        store.cancelCompletion()
        #expect(!store.shouldShowTour)
        #expect(!store.isSaving)
        #expect(!store.tourCompleted)
        barrier.release()
        try? await Task.sleep(for: .milliseconds(80))
        #expect(!store.tourCompleted)
    }

    @Test("late completion from a retired viewer cannot affect the new account",
          arguments: [200, 401, 500])
    func staleCompletionAcrossViewerRebind(status: Int) async {
        let oldStub = StubSession { _ in .init(json: offlineFirstRunTourJSON) }
        defer { oldStub.invalidate() }
        let newStub = StubSession { _ in .init(json: offlineFirstRunTourJSON) }
        defer { newStub.invalidate() }
        let oldClient = client(oldStub, token: "old")
        let newClient = client(newStub, token: "new")
        let store = OnboardingStore()
        await store.load(client: oldClient)
        let barrier = ResponseBarrier()
        oldStub.setHandler { request in
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(json: offlineFirstRunTourJSON)
            }
            return barrier.hold(.init(
                status: status,
                json: status == 200 ? offlineAppliedTourJSON : #"{"code":"error","message":"failed"}"#
            ))
        }
        let oldSave = Task { await store.complete(client: oldClient) }
        await barrier.waitForRequest()
        #expect(store.isSaving)

        store.bind(to: newClient)
        await store.load(client: newClient)
        #expect(store.shouldShowTour)
        #expect(!store.isSaving)
        barrier.release()
        await oldSave.value
        #expect(store.shouldShowTour)
        #expect(!store.tourCompleted)
        #expect(!store.saveFailed)
        #expect(!store.authExpired)
        #expect(store.loadState == .loaded)
    }

    @Test("late load cannot downgrade a completion verified while it was in flight")
    func lateLoadAfterCompletion() async {
        let stub = StubSession { _ in .init(json: offlineFirstRunTourJSON) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        let loadBarrier = ResponseBarrier()
        stub.setHandler { request in
            if request.url?.path == "/api/v1/me/preferences" {
                return loadBarrier.hold(.init(json: offlineFirstRunTourJSON))
            }
            return .init(json: offlineAppliedTourJSON)
        }
        let staleLoad = Task { await store.load(client: mariner) }
        await loadBarrier.waitForRequest()
        await store.complete(client: mariner)
        #expect(store.tourCompleted)
        loadBarrier.release()
        await staleLoad.value
        #expect(store.tourCompleted)
        #expect(!store.shouldShowTour)
    }
}
