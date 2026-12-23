import Foundation
import Synchronization
import Testing
@testable import MarinerKit

private let tourPreferencesJSON = #"{"preferences":[{"key":"onboarding.tour_completed","value":false,"source":"default","kind":"bool","section":"onboarding","options":[],"hidden":true}]}"#
private let shellMixedRoomsJSON = #"[{"id":"p-live","item_id":"m1","item_title":"Arrival","poster_url":"/poster.jpg","state":"live","seat_count":2,"created_by_name":"Nour","created_by_avatar_key":null},{"id":"p-lobby","item_id":"m2","item_title":"Other","poster_url":"/other.jpg","state":"lobby","seat_count":1,"created_by_name":"Ada","created_by_avatar_key":null},{"id":"p-ended","item_id":"m3","item_title":"Ended","poster_url":"/ended.jpg","state":"ended","seat_count":1,"created_by_name":"Ada","created_by_avatar_key":null}]"#

@Suite("Onboarding store parity", .timeLimit(.minutes(1)))
@MainActor
struct OnboardingStoreParityTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession, token: String = "token") -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: token, session: stub.session)
    }

    @Test("completion only records locally after a verified save and retries after failure")
    func completionRequiresVerifiedSave() async throws {
        let allowSave = Mutex(false)
        let attempts = Mutex(0)
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/preferences" {
                return .init(json: tourPreferencesJSON)
            }
            if path == "/api/v1/me/preferences/onboarding.tour_completed" {
                attempts.withLock { $0 += 1 }
                guard allowSave.withLock({ $0 }) else {
                    return .init(status: 500, json: #"{"code":"internal","message":"offline"}"#)
                }
                return .init(json: #"{"key":"onboarding.tour_completed","value":true,"source":"profile","applied":true}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        #expect(store.shouldShowTour)
        #expect(!store.tourCompleted && !store.saveFailed && !store.isSaving)

        await store.complete(client: mariner)
        #expect(!store.tourCompleted)
        #expect(store.shouldShowTour)
        #expect(store.saveFailed)
        #expect(!store.isSaving)
        #expect(!store.authExpired)
        #expect(attempts.withLock { $0 } == 1)

        allowSave.withLock { $0 = true }
        await store.complete(client: mariner)
        #expect(store.tourCompleted)
        #expect(!store.shouldShowTour)
        #expect(!store.saveFailed)
        #expect(attempts.withLock { $0 } == 2)

        let writes = log.requests.filter {
            $0.url?.path == "/api/v1/me/preferences/onboarding.tour_completed"
        }
        #expect(writes.count == 2)
        for request in writes {
            #expect(request.httpMethod == "PUT")
            let body = try #require(
                JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any]
            )
            #expect(body["value"] as? Bool == true)
        }
    }

    @Test("unauthorized save expiry leaves local completion untouched")
    func unauthorizedSave() async {
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(json: tourPreferencesJSON)
            }
            if request.url?.path == "/api/v1/me/preferences/onboarding.tour_completed" {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = OnboardingStore()
        await store.load(client: mariner)
        await store.complete(client: mariner)
        #expect(!store.tourCompleted)
        #expect(store.shouldShowTour)
        #expect(store.authExpired)
        #expect(!store.saveFailed)
    }
}

@Suite("Welcome tour progress")
struct WelcomeTourProgressTests {
    @Test("five steps advance, clamp at both ends and finish on the last step")
    func navigation() {
        var progress = WelcomeTourProgress()
        #expect(progress.stepCount == 5)
        #expect(progress.stepNumber == 1)
        #expect(!progress.isLastStep)

        progress.back()
        #expect(progress.stepIndex == 0)

        let advancedOnce = progress.next()
        #expect(!advancedOnce)
        #expect(progress.stepNumber == 2)
        let advancedTwice = progress.next()
        let advancedThrice = progress.next()
        let advancedFourTimes = progress.next()
        #expect(!advancedTwice && !advancedThrice && !advancedFourTimes)
        #expect(progress.stepNumber == 5)
        #expect(progress.isLastStep)
        let finished = progress.next()
        #expect(finished)
        #expect(progress.stepIndex == 4)

        progress.reset()
        #expect(progress.stepNumber == 1)
        #expect(WelcomeTourProgress(stepCount: 0).stepCount == 1)
    }

    @Test("keyboard arrows follow reading direction and escape finishes")
    func keyboardDirection() {
        var progress = WelcomeTourProgress()
        #expect(progress.command(for: .rightArrow, isRightToLeft: false) == .next)
        #expect(progress.command(for: .leftArrow, isRightToLeft: false) == .back)
        #expect(progress.command(for: .rightArrow, isRightToLeft: true) == .back)
        #expect(progress.command(for: .leftArrow, isRightToLeft: true) == .next)
        #expect(progress.command(for: .escape, isRightToLeft: false) == .finish)
        #expect(progress.command(for: .escape, isRightToLeft: true) == .finish)

        progress.next()
        progress.next()
        progress.next()
        progress.next()
        #expect(progress.isLastStep)
        #expect(progress.command(for: .rightArrow, isRightToLeft: false) == .finish)
        #expect(progress.command(for: .leftArrow, isRightToLeft: true) == .finish)
        #expect(progress.command(for: .leftArrow, isRightToLeft: false) == .back)
        #expect(progress.command(for: .rightArrow, isRightToLeft: true) == .back)
    }

    @Test("escape maps to the local skip action in both directions and on the last step")
    func keyboardSkipAction() {
        var progress = WelcomeTourProgress()
        #expect(progress.action(for: .escape, isRightToLeft: false) == .skipLocally)
        #expect(progress.action(for: .escape, isRightToLeft: true) == .skipLocally)
        #expect(progress.action(for: .rightArrow, isRightToLeft: false) == .next)
        #expect(progress.action(for: .leftArrow, isRightToLeft: false) == .back)
        #expect(progress.action(for: .rightArrow, isRightToLeft: true) == .back)
        #expect(progress.action(for: .leftArrow, isRightToLeft: true) == .next)
        for _ in 0..<4 { progress.next() }
        #expect(progress.isLastStep)
        #expect(progress.action(for: .rightArrow, isRightToLeft: false) == .finish)
        #expect(progress.action(for: .leftArrow, isRightToLeft: true) == .finish)
        #expect(progress.action(for: .escape, isRightToLeft: false) == .skipLocally)
        #expect(progress.action(for: .escape, isRightToLeft: true) == .skipLocally)
    }

    @Test("pending completion accepts only Escape, then restores mirrored navigation", arguments: [false, true])
    func pendingKeyboardActions(rtl: Bool) {
        var progress = WelcomeTourProgress()
        for _ in 1..<progress.stepCount { progress.next() }
        let forward: WelcomeTourProgress.Key = rtl ? .leftArrow : .rightArrow
        let back: WelcomeTourProgress.Key = rtl ? .rightArrow : .leftArrow
        #expect(progress.action(for: forward, isRightToLeft: rtl, isSaving: true) == nil)
        #expect(progress.action(for: back, isRightToLeft: rtl, isSaving: true) == nil)
        #expect(progress.action(for: .escape, isRightToLeft: rtl, isSaving: true) == .skipLocally)
        #expect(progress.action(for: forward, isRightToLeft: rtl, isSaving: false) == .finish)
        #expect(progress.action(for: back, isRightToLeft: rtl, isSaving: false) == .back)
    }

    @Test("tour steps, count and shell labels are localized in all six locales")
    func localizedTourCopy() {
        let english = AppStrings.english
        #expect(english.tour.title == "Quick tour")
        #expect(english.tour.next == "Next")
        #expect(english.tour.back == "Back")
        #expect(english.tour.done == "Got it")
        #expect(english.tour.saving == "Saving your progress...")
        #expect(english.tour.saveError == "Couldn't save your progress. Try again.")
        #expect(english.tour.step1Title == "Welcome to Mariner")
        #expect(english.tour.step2Title == "Browse Movies and TV")
        #expect(english.tour.step3Title == "Find a title across libraries")
        #expect(english.tour.step4Title == "Share a movie night")
        #expect(english.tour.step5Title == "Make it yours")

        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let stepTitles = [
                strings.tour.step1Title,
                strings.tour.step2Title,
                strings.tour.step3Title,
                strings.tour.step4Title,
                strings.tour.step5Title,
            ]
            let stepBodies = [
                strings.tour.step1Body,
                strings.tour.step2Body,
                strings.tour.step3Body,
                strings.tour.step4Body,
                strings.tour.step5Body,
            ]
            for text in stepTitles + stepBodies + [strings.tour.saving] {
                #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale.rawValue)")
            }
            let count = strings.tourStepOf(2, 5)
            #expect(count.contains("2") && count.contains("5"), "\(locale.rawValue)")
            #expect(count != strings.tour.stepOfFormat, "\(locale.rawValue)")
            #expect(!strings.party.partyActiveLabel.isEmpty, "\(locale.rawValue)")
            #expect(strings.partyActiveLiveCount(3).contains("3"), "\(locale.rawValue)")
            #expect(!strings.account.help.isEmpty, "\(locale.rawValue)")
            #expect(!strings.more.shellMenu.isEmpty, "\(locale.rawValue)")
        }
    }
}

@Suite("Shell party indicator store", .timeLimit(.minutes(1)))
@MainActor
struct ShellPartyIndicatorStoreTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession, token: String = "token") -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: token, session: stub.session)
    }

    @Test("indicator data stays hidden until rooms load and reports the live count")
    func activeRoomsAndLiveCount() async {
        let stub = StubSession { _ in .init(json: shellMixedRoomsJSON) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(client: mariner)
        #expect(store.activeRooms.isEmpty)
        #expect(store.activeLiveCount == 0)

        await store.refresh(client: mariner)
        #expect(store.activeRooms.map(\.id) == ["p-live", "p-lobby"])
        let allUsable = store.activeRooms.allSatisfy { $0.supportsTogetherActions }
        #expect(allUsable)
        #expect(store.activeLiveCount == 1)
        #expect(store.activeRoom?.id == "p-live")

        let nextClient = client(stub, token: "other-token")
        store.bind(to: nextClient)
        #expect(store.activeRooms.isEmpty)
        #expect(store.activeLiveCount == 0)
    }

    @Test("failed discovery hides the indicator instead of showing stale rooms")
    func failedRefreshHidesIndicator() async {
        let failing = Mutex(false)
        let stub = StubSession { _ in
            if failing.withLock({ $0 }) {
                return .init(status: 500, json: #"{"code":"internal","message":"offline"}"#)
            }
            return .init(json: shellMixedRoomsJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(client: mariner)
        await store.refresh(client: mariner)
        #expect(store.activeRooms.count == 2)

        failing.withLock { $0 = true }
        await store.refresh(client: mariner)
        #expect(store.errorMessage != nil)
        #expect(store.activeRooms.isEmpty)
        #expect(store.activeLiveCount == 0)
    }
}
