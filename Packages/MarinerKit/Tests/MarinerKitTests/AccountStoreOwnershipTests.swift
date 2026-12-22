import Foundation
import Testing
@testable import MarinerKit

private func statsJSON(plays: Int) -> String {
    #"{"total_watched_seconds":60,"total_completed_items":1,"total_plays":\#(plays),"monthly":[]}"#
}

private func profileJSON(displayName: String) -> String {
    #"{"id":"p1","display_name":"\#(displayName)","kind":"standard"}"#
}

@Suite("AccountStore ownership", .timeLimit(.minutes(1)))
@MainActor
struct AccountStoreOwnershipTests {
    @Test("a superseded stats load cannot publish stale errors or expiry",
          arguments: [401, 422])
    func accountStatsSupersededLoad(status: Int) async throws {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in
            barrier.hold(.init(
                status: status,
                json: status == 401 ? viewerUnauthorizedJSON : viewerInvalidJSON
            ))
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        let stale = Task { await store.loadStats(client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { _ in .init(json: statsJSON(plays: 2)) }
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 2)
        barrier.release()
        await stale.value
        #expect(store.stats?.totalPlays == 2)
        #expect(!store.authExpired)
    }

    @Test("an older stats response cannot overwrite a newer stats load")
    func accountStatsStaleSuccess() async throws {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in barrier.hold(.init(json: statsJSON(plays: 1))) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        let old = Task { await store.loadStats(client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { _ in .init(json: statsJSON(plays: 3)) }
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 3)
        barrier.release()
        await old.value
        #expect(store.stats?.totalPlays == 3)
        #expect(!store.authExpired)
    }

    @Test("cancelled stats loads preserve current stats and publish no expiry")
    func accountStatsCancellation() async throws {
        let stub = StubSession { _ in .init(json: statsJSON(plays: 1)) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 1)

        let barrier = ResponseBarrier()
        stub.setHandler { _ in barrier.hold(.init(json: statsJSON(plays: 2))) }
        let refresh = Task { await store.loadStats(client: mariner) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value
        #expect(store.stats?.totalPlays == 1)
        #expect(!store.authExpired)

        let initialBarrier = ResponseBarrier()
        let initialStub = StubSession { _ in
            initialBarrier.hold(.init(json: statsJSON(plays: 1)))
        }
        defer { initialStub.invalidate() }
        let freshStore = AccountStore()
        let initialMariner = try viewerTestClient(initialStub)
        let first = Task { await freshStore.loadStats(client: initialMariner) }
        await initialBarrier.waitForRequest()
        first.cancel()
        initialBarrier.release()
        await first.value
        #expect(freshStore.stats == nil && !freshStore.authExpired)
    }

    @Test("stats failures preserve populated stats and recovery clears expiry")
    func accountStatsFailureAndRecovery() async throws {
        let stub = StubSession { _ in .init(json: statsJSON(plays: 1)) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        await store.loadStats(client: mariner)

        stub.setHandler { _ in
            .init(status: 422, json: viewerInvalidBody("stats failed"))
        }
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 1 && !store.authExpired)

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 1 && store.authExpired)

        stub.setHandler { _ in .init(json: statsJSON(plays: 4)) }
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 4 && !store.authExpired)
    }

    @Test("account flows remain independently concurrent")
    func accountIndependentOperations() async throws {
        let profileBarrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/profile" && method == "PUT" {
                return profileBarrier.hold(.init(json: profileJSON(displayName: "Nour Updated")))
            }
            if path == "/api/v1/me/password" && method == "PUT" {
                return .init(json: viewerPasswordChangedJSON)
            }
            if path == "/api/v1/auth/pin-override" && method == "POST" {
                return .init(status: 200, headers: [:], body: Data())
            }
            if path == "/api/v1/me/stats" {
                return .init(json: statsJSON(plays: 3))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        let profile = Task {
            await store.saveProfile(displayName: "Nour Updated", avatarKey: "38", client: mariner)
        }
        await profileBarrier.waitForRequest()
        #expect(store.isSavingProfile)

        #expect(await store.changePassword(
            currentPassword: "old",
            newPassword: "new-password",
            client: mariner
        ))
        #expect(store.passwordNotice == AppStrings.english.account.passwordChanged)
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner))
        #expect(store.pinNotice == AppStrings.english.account.pinUnlocked)
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 3)
        #expect(store.isSavingProfile)

        profileBarrier.release()
        let updated = await profile.value
        #expect(updated?.displayName == "Nour Updated")
        #expect(!store.isSavingProfile && store.profileError == nil && !store.authExpired)
        #expect(store.passwordNotice == AppStrings.english.account.passwordChanged)
        #expect(store.pinNotice == AppStrings.english.account.pinUnlocked)
    }

    @Test("cancelled account mutations publish no errors or notices")
    func accountMutationCancellation() async throws {
        let profileBarrier = ResponseBarrier()
        let stub = StubSession { _ in
            profileBarrier.hold(.init(json: profileJSON(displayName: "Updated")))
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()

        let profile = Task {
            await store.saveProfile(displayName: "Updated", avatarKey: nil, client: mariner)
        }
        await profileBarrier.waitForRequest()
        #expect(store.isSavingProfile)
        profile.cancel()
        profileBarrier.release()
        #expect(await profile.value == nil)
        #expect(!store.isSavingProfile && store.profileError == nil && !store.authExpired)

        let passwordBarrier = ResponseBarrier()
        stub.setHandler { _ in
            passwordBarrier.hold(.init(json: viewerPasswordChangedJSON))
        }
        let change = Task {
            await store.changePassword(
                currentPassword: "old",
                newPassword: "new-password",
                client: mariner
            )
        }
        await passwordBarrier.waitForRequest()
        #expect(store.isChangingPassword)
        change.cancel()
        passwordBarrier.release()
        #expect(await change.value == false)
        #expect(!store.isChangingPassword && store.passwordError == nil)
        #expect(store.passwordNotice == nil && !store.authExpired)

        let pinBarrier = ResponseBarrier()
        stub.setHandler { _ in
            pinBarrier.hold(.init(status: 200, headers: [:], body: Data()))
        }
        let pin = Task {
            await store.unlockRestrictedContent(pin: "1234", client: mariner)
        }
        await pinBarrier.waitForRequest()
        #expect(store.isUnlockingPin)
        pin.cancel()
        pinBarrier.release()
        #expect(await pin.value == false)
        #expect(!store.isUnlockingPin && store.pinError == nil)
        #expect(store.pinNotice == nil && !store.authExpired)
    }

    @Test("a validated wrong PIN maps to the localized PIN error without expiring the session")
    func accountPinValidatedWrongPin() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/pin-override":
                return .init(status: 401, json: viewerIncorrectPinJSON)
            case "/api/v1/auth/me":
                return .init(json: viewerMeJSON)
            default:
                return .init(status: 404, json: viewerMissingJSON)
            }
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner) == false)
        #expect(store.pinError == AppStrings.english.account.pinError)
        #expect(!store.authExpired)
        #expect(log.requests.compactMap { $0.url?.path } == [
            "/api/v1/auth/pin-override",
            "/api/v1/auth/me",
        ])
        #expect(log.requests.filter { $0.url?.path == "/api/v1/auth/pin-override" }.count == 1)
    }

    @Test("an expired session during PIN validation signs out without a PIN error")
    func accountPinExpiredSession() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/pin-override", "/api/v1/auth/me":
                return .init(status: 401, json: viewerUnauthorizedJSON)
            default:
                return .init(status: 404, json: viewerMissingJSON)
            }
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner) == false)
        #expect(store.authExpired && store.pinError == nil)
        #expect(log.requests.compactMap { $0.url?.path } == [
            "/api/v1/auth/pin-override",
            "/api/v1/auth/me",
        ])
    }

    @Test("a validation error from auth/me is not mapped to the localized PIN error")
    func accountPinValidationErrors() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/pin-override":
                return .init(status: 401, json: viewerIncorrectPinJSON)
            case "/api/v1/auth/me":
                return .init(
                    status: 422,
                    json: #"{"code":"unprocessable_entity","message":"profile validation failed"}"#
                )
            default:
                return .init(status: 404, json: viewerMissingJSON)
            }
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner) == false)
        #expect(store.pinError == AppLanguage.strings.errors.requestRejected)
        #expect(store.pinError != AppStrings.english.account.pinError)
        #expect(!store.authExpired)

        stub.setHandler { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/pin-override":
                return .init(status: 401, json: viewerIncorrectPinJSON)
            case "/api/v1/auth/me":
                return .init(
                    status: 403,
                    json: #"{"code":"forbidden","message":"auth/me forbidden"}"#
                )
            default:
                return .init(status: 404, json: viewerMissingJSON)
            }
        }
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner) == false)
        #expect(store.pinError == AppLanguage.strings.errors.forbidden)
        #expect(!store.authExpired)
        #expect(log.requests.compactMap { $0.url?.path } == [
            "/api/v1/auth/pin-override",
            "/api/v1/auth/me",
            "/api/v1/auth/pin-override",
            "/api/v1/auth/me",
        ])
    }

    @Test("PIN 422 and 429 failures do not validate the session or become PIN rejections")
    func accountPinUnvalidatedServerErrors() async throws {
        let log = RequestLog()
        let restrictionMessage = "this account has no content restriction to lift"
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/pin-override":
                return .init(
                    status: 422,
                    json: #"{"code":"unprocessable_entity","message":"\#(restrictionMessage)"}"#
                )
            default:
                return .init(status: 404, json: viewerMissingJSON)
            }
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner) == false)
        #expect(store.pinError == AppLanguage.strings.errors.requestRejected)
        #expect(store.pinError != AppStrings.english.account.pinError)
        #expect(!store.authExpired)

        stub.setHandler { request in
            log.append(request)
            if request.url?.path == "/api/v1/auth/pin-override" {
                return .init(
                    status: 429,
                    headers: ["Retry-After": "5"],
                    json: #"{"code":"rate_limited","message":"slow down"}"#
                )
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner) == false)
        #expect(store.pinError == MarinerError.rateLimited(retryAfterSeconds: 5).localizedDescription)
        #expect(!store.authExpired)
        #expect(log.requests.compactMap { $0.url?.path } == [
            "/api/v1/auth/pin-override",
            "/api/v1/auth/pin-override",
        ])
    }

    @Test("a late profile success cannot clear a newer session expiry")
    func accountProfileExpiryOwnership() async throws {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/profile" {
                return barrier.hold(.init(json: profileJSON(displayName: "Updated")))
            }
            if path == "/api/v1/me/stats" {
                return .init(status: 401, json: viewerUnauthorizedJSON)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        let save = Task {
            await store.saveProfile(displayName: "Updated", avatarKey: nil, client: mariner)
        }
        await barrier.waitForRequest()
        await store.loadStats(client: mariner)
        #expect(store.authExpired)
        barrier.release()
        let updated = await save.value
        #expect(updated?.displayName == "Updated")
        #expect(store.authExpired && store.profileError == nil)

        stub.setHandler { _ in .init(json: statsJSON(plays: 4)) }
        await store.loadStats(client: mariner)
        #expect(!store.authExpired && store.stats?.totalPlays == 4)
    }

    @Test("a late password success cannot clear a newer session expiry")
    func accountPasswordExpiryOwnership() async throws {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/password" {
                return barrier.hold(.init(json: viewerPasswordChangedJSON))
            }
            if path == "/api/v1/me/stats" {
                return .init(status: 401, json: viewerUnauthorizedJSON)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        let change = Task {
            await store.changePassword(
                currentPassword: "old",
                newPassword: "new-password",
                client: mariner
            )
        }
        await barrier.waitForRequest()
        await store.loadStats(client: mariner)
        #expect(store.authExpired)
        barrier.release()
        #expect(await change.value)
        #expect(store.passwordNotice == AppStrings.english.account.passwordChanged)
        #expect(store.authExpired)

        stub.setHandler { _ in .init(json: statsJSON(plays: 2)) }
        await store.loadStats(client: mariner)
        #expect(!store.authExpired)
    }

    @Test("a late PIN success cannot clear a newer session expiry")
    func accountPinExpiryOwnership() async throws {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/auth/pin-override" {
                return barrier.hold(.init(status: 200, headers: [:], body: Data()))
            }
            if path == "/api/v1/me/stats" {
                return .init(status: 401, json: viewerUnauthorizedJSON)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        let pin = Task {
            await store.unlockRestrictedContent(pin: "1234", client: mariner)
        }
        await barrier.waitForRequest()
        await store.loadStats(client: mariner)
        #expect(store.authExpired)
        barrier.release()
        #expect(await pin.value)
        #expect(store.pinNotice == AppStrings.english.account.pinUnlocked)
        #expect(store.authExpired)

        stub.setHandler { _ in .init(json: statsJSON(plays: 2)) }
        await store.loadStats(client: mariner)
        #expect(!store.authExpired)
    }
}
