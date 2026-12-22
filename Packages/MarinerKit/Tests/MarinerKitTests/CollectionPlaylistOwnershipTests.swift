import Foundation
import Testing
@testable import MarinerKit

private let missingCollectionJSON = #"{"code":"not_found","message":"missing"}"#
private let unauthorizedJSON = #"{"code":"unauthorized","message":"expired"}"#

private func collectionJSON(id: String, name: String, contains: Bool? = nil) -> String {
    let target = contains.map { #","contains_target":\#($0)"# } ?? ""
    return #"{"id":"\#(id)","name":"\#(name)","item_count":1\#(target)}"#
}

private func collectionList(_ entries: [String]) -> String {
    "[" + entries.joined(separator: ",") + "]"
}

private func playlistJSON(id: String, name: String) -> String {
    #"{"id":"\#(id)","name":"\#(name)","rules":null,"sorts":null,"created_at":1,"updated_at":2}"#
}

private func playlistList(_ entries: [String]) -> String {
    "[" + entries.joined(separator: ",") + "]"
}

@Suite("Collection and playlist store ownership", .timeLimit(.minutes(1)))
@MainActor
struct CollectionPlaylistOwnershipTests {
    private let baseURL = URL(string: "http://mariner.test")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    @Test("an initial collections listing keeps a collection created during the request")
    func collectionsCreateDuringLoad() async {
        let barrier = ResponseBarrier()
        let existing = collectionJSON(id: "c1", name: "Existing")
        let created = collectionJSON(id: "c2", name: "New")
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/collections" && method == "GET" {
                return barrier.hold(.init(json: collectionList([existing])))
            }
            if path == "/api/v1/collections" && method == "POST" {
                return .init(status: 201, json: created)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        let load = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let result = await store.create(name: "New", client: mariner)
        #expect(result?.id == "c2")
        #expect(store.collections.map(\.id) == ["c2"])
        barrier.release()
        await load.value
        #expect(store.collections.map(\.id) == ["c1", "c2"])
        #expect(store.collections.first?.name == "Existing")
        #expect(store.errorMessage == nil && !store.authExpired)
        #expect(!store.isLoading && !store.isMutating)
    }

    @Test("an initial collections listing keeps a create-and-add collection")
    func collectionsCreateAndAddDuringLoad() async {
        let barrier = ResponseBarrier()
        let existing = collectionJSON(id: "c1", name: "Existing")
        let created = collectionJSON(id: "c2", name: "New")
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/collections" && method == "GET" {
                return barrier.hold(.init(json: collectionList([existing])))
            }
            if path == "/api/v1/collections" && method == "POST" {
                return .init(status: 201, json: created)
            }
            if path == "/api/v1/collections/c2/items" && method == "POST" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        let load = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let result = await store.createAndAdd(name: "New", target: .item("m1"), client: mariner)
        #expect(result?.id == "c2")
        #expect(!store.isMutating)
        barrier.release()
        await load.value
        #expect(store.collections.map(\.id) == ["c1", "c2"])
        #expect(store.errorMessage == nil && !store.authExpired)
        #expect(!store.isLoading && !store.isMutating)
    }

    @Test("a collections refresh keeps a rename and unrelated remote collections")
    func collectionsRenameDuringLoad() async throws {
        let initial = collectionList([
            collectionJSON(id: "c1", name: "Old"),
            collectionJSON(id: "c2", name: "Other"),
        ])
        let stale = collectionList([
            collectionJSON(id: "c1", name: "Old"),
            collectionJSON(id: "c2", name: "Other"),
            collectionJSON(id: "c3", name: "Remote"),
        ])
        let renamed = collectionJSON(id: "c1", name: "Renamed")
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        await store.load(client: mariner)
        let existing = try #require(store.collections.first)

        let barrier = ResponseBarrier()
        stub.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/collections" && method == "GET" {
                return barrier.hold(.init(json: stale))
            }
            if path == "/api/v1/collections/c1" && method == "PUT" {
                return .init(json: renamed)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        await store.rename(existing, name: "Renamed", client: mariner)
        #expect(store.collections.first?.name == "Renamed")
        barrier.release()
        await refresh.value
        #expect(store.collections.map(\.id) == ["c1", "c2", "c3"])
        #expect(store.collections.map(\.name) == ["Renamed", "Other", "Remote"])
        #expect(store.errorMessage == nil && !store.authExpired)
        #expect(!store.isLoading && !store.isMutating)
    }

    @Test("a collections refresh keeps a delete and unrelated remote collections")
    func collectionsDeleteDuringLoad() async {
        let initial = collectionList([
            collectionJSON(id: "c1", name: "Comfort"),
            collectionJSON(id: "c2", name: "Other"),
        ])
        let stale = collectionList([
            collectionJSON(id: "c1", name: "Comfort"),
            collectionJSON(id: "c2", name: "Other"),
            collectionJSON(id: "c3", name: "Remote"),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        await store.load(client: mariner)

        let barrier = ResponseBarrier()
        stub.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/collections" && method == "GET" {
                return barrier.hold(.init(json: stale))
            }
            if path == "/api/v1/collections/c1" && method == "DELETE" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let deleted = await store.delete(id: "c1", client: mariner)
        #expect(deleted)
        #expect(store.collections.map(\.id) == ["c2"])
        barrier.release()
        await refresh.value
        #expect(store.collections.map(\.id) == ["c2", "c3"])
        #expect(store.errorMessage == nil && !store.authExpired)
        #expect(!store.isLoading && !store.isMutating)
    }

    @Test("a collections reload supersedes the initial load after a membership toggle")
    func collectionsReloadSupersedesInitialLoad() async {
        let old = collectionJSON(id: "c1", name: "Comfort", contains: false)
        let fresh = collectionJSON(id: "c1", name: "Comfort", contains: true)
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/collections" && method == "GET" {
                return barrier.hold(.init(json: collectionList([old])))
            }
            if path == "/api/v1/collections/c1/items" && method == "POST" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        let load = Task { await store.load(client: mariner, containsItemId: "m1") }
        await barrier.waitForRequest()
        let summary = CollectionSummary(id: "c1", name: "Comfort", itemCount: 0, containsTarget: false)
        let toggled = await store.toggle(target: .item("m1"), collection: summary, client: mariner)
        #expect(toggled && !store.isMutating)
        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/collections" {
                return .init(json: collectionList([fresh]))
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        await store.load(client: mariner, containsItemId: "m1")
        #expect(store.collections.first?.containsTarget == true)
        #expect(!store.isLoading)
        barrier.release()
        await load.value
        #expect(store.collections.first?.containsTarget == true)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("a collections superseded load cannot publish stale errors or expiration",
          arguments: [401, 422])
    func collectionsSupersededLoad(status: Int) async {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in barrier.hold(.init(status: status, json: missingCollectionJSON)) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        let stale = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let fresh = collectionJSON(id: "c2", name: "Fresh")
        stub.setHandler { _ in .init(json: collectionList([fresh])) }
        await store.load(client: mariner)
        barrier.release()
        await stale.value
        #expect(store.collections.map(\.id) == ["c2"])
        #expect(store.errorMessage == nil && !store.authExpired)
        #expect(!store.isLoading && !store.isMutating)
    }

    @Test("cancelled collections loads preserve data and publish no error")
    func collectionsLoadCancellation() async {
        let initial = collectionJSON(id: "c1", name: "Comfort")
        let stub = StubSession { _ in .init(json: collectionList([initial])) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        await store.load(client: mariner)

        let barrier = ResponseBarrier()
        stub.setHandler { _ in barrier.hold(.init(json: collectionList([collectionJSON(id: "c2", name: "New")]))) }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value
        #expect(store.collections.map(\.id) == ["c1"])
        #expect(store.errorMessage == nil && !store.authExpired)
        #expect(!store.isLoading && !store.isMutating)

        let initialBarrier = ResponseBarrier()
        let initialStub = StubSession { _ in
            initialBarrier.hold(.init(json: collectionList([initial])))
        }
        defer { initialStub.invalidate() }
        let freshStore = CollectionsStore()
        let firstLoad = Task { await freshStore.load(client: client(initialStub)) }
        await initialBarrier.waitForRequest()
        firstLoad.cancel()
        initialBarrier.release()
        await firstLoad.value
        #expect(freshStore.collections.isEmpty)
        #expect(freshStore.errorMessage == nil && !freshStore.authExpired && !freshStore.isLoading)
    }

    @Test("cancelled collections mutations publish no errors and release mutation state")
    func collectionsMutationCancellation() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/collections" && method == "POST" {
                return barrier.hold(.init(status: 201, json: collectionJSON(id: "c2", name: "New")))
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        let create = Task { await store.createAndAdd(name: "New", target: .item("m1"), client: mariner) }
        await barrier.waitForRequest()
        #expect(store.isMutating)
        create.cancel()
        barrier.release()
        let created = await create.value
        #expect(created == nil)
        #expect(store.collections.isEmpty)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isMutating)

        let toggleBarrier = ResponseBarrier()
        stub.setHandler { _ in toggleBarrier.hold(.init(status: 204, headers: [:], body: Data())) }
        let summary = CollectionSummary(id: "c1", name: "Comfort", itemCount: 0, containsTarget: false)
        let toggle = Task { await store.toggle(target: .item("m1"), collection: summary, client: mariner) }
        await toggleBarrier.waitForRequest()
        #expect(store.isMutating)
        toggle.cancel()
        toggleBarrier.release()
        let toggled = await toggle.value
        #expect(!toggled)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isMutating)
    }

    @Test("CollectionsStore keeps populated data and error and 401 handling")
    func collectionsFailureAndAuthorization() async {
        let first = collectionJSON(id: "c1", name: "Comfort")
        let stub = StubSession { _ in .init(json: collectionList([first])) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        await store.load(client: mariner)
        #expect(store.collections.map(\.id) == ["c1"])

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"load failed"}"#)
        }
        await store.load(client: mariner)
        #expect(store.collections.map(\.id) == ["c1"])
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected && !store.authExpired)

        stub.setHandler { _ in .init(status: 401, json: unauthorizedJSON) }
        await store.load(client: mariner)
        #expect(store.collections.map(\.id) == ["c1"])
        #expect(store.errorMessage != nil && store.authExpired)

        let second = collectionJSON(id: "c2", name: "Fresh")
        stub.setHandler { _ in .init(json: collectionList([second])) }
        await store.load(client: mariner)
        #expect(store.collections.map(\.id) == ["c2"])
        #expect(store.errorMessage == nil && !store.authExpired)

        stub.setHandler { request in
            if request.httpMethod == "POST" {
                return .init(status: 422, json: #"{"code":"invalid","message":"create rejected"}"#)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        let failed = await store.create(name: "New", client: mariner)
        #expect(failed == nil && store.errorMessage == AppLanguage.strings.errors.requestRejected && !store.authExpired)

        stub.setHandler { request in
            if request.httpMethod == "POST" {
                return .init(status: 401, json: unauthorizedJSON)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        let expired = await store.create(name: "New", client: mariner)
        #expect(expired == nil && store.authExpired)
        #expect(store.collections.map(\.id) == ["c2"])
        #expect(!store.isLoading && !store.isMutating)
    }

    @Test("an initial playlists listing keeps a playlist created during the request")
    func playlistsCreateDuringLoad() async {
        let barrier = ResponseBarrier()
        let existing = playlistJSON(id: "sp1", name: "Existing")
        let created = playlistJSON(id: "sp2", name: "New")
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/smart-playlists" && method == "GET" {
                return barrier.hold(.init(json: playlistList([existing])))
            }
            if path == "/api/v1/smart-playlists" && method == "POST" {
                return .init(status: 201, json: created)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        let load = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let saved = await store.save(
            editing: nil,
            name: "New",
            rules: nil,
            sorts: nil,
            client: mariner
        )
        #expect(saved?.id == "sp2")
        #expect(store.playlists.map(\.id) == ["sp2"])
        barrier.release()
        await load.value
        #expect(store.playlists.map(\.id) == ["sp1", "sp2"])
        #expect(store.errorMessage == nil && store.mutationError == nil)
        #expect(!store.authExpired && !store.isLoading && !store.isMutating)
    }

    @Test("a playlists refresh keeps an update and unrelated remote playlists")
    func playlistsUpdateDuringLoad() async throws {
        let initial = playlistList([
            playlistJSON(id: "sp1", name: "Old"),
            playlistJSON(id: "sp2", name: "Other"),
        ])
        let stale = playlistList([
            playlistJSON(id: "sp1", name: "Old"),
            playlistJSON(id: "sp2", name: "Other"),
            playlistJSON(id: "sp3", name: "Remote"),
        ])
        let renamed = playlistJSON(id: "sp1", name: "Renamed")
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        await store.load(client: mariner)
        let existing = try #require(store.playlists.first)

        let barrier = ResponseBarrier()
        stub.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/smart-playlists" && method == "GET" {
                return barrier.hold(.init(json: stale))
            }
            if path == "/api/v1/smart-playlists/sp1" && method == "PUT" {
                return .init(json: renamed)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let saved = await store.save(
            editing: existing,
            name: "Renamed",
            rules: nil,
            sorts: nil,
            client: mariner
        )
        #expect(saved?.name == "Renamed")
        #expect(store.playlists.first?.name == "Renamed")
        barrier.release()
        await refresh.value
        #expect(store.playlists.map(\.id) == ["sp1", "sp2", "sp3"])
        #expect(store.playlists.map(\.name) == ["Renamed", "Other", "Remote"])
        #expect(store.errorMessage == nil && store.mutationError == nil)
        #expect(!store.authExpired && !store.isLoading && !store.isMutating)
    }

    @Test("a playlists refresh keeps a delete and unrelated remote playlists")
    func playlistsDeleteDuringLoad() async {
        let initial = playlistList([
            playlistJSON(id: "sp1", name: "Comfort"),
            playlistJSON(id: "sp2", name: "Other"),
        ])
        let stale = playlistList([
            playlistJSON(id: "sp1", name: "Comfort"),
            playlistJSON(id: "sp2", name: "Other"),
            playlistJSON(id: "sp3", name: "Remote"),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        await store.load(client: mariner)

        let barrier = ResponseBarrier()
        stub.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/smart-playlists" && method == "GET" {
                return barrier.hold(.init(json: stale))
            }
            if path == "/api/v1/smart-playlists/sp1" && method == "DELETE" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let deleted = await store.delete(id: "sp1", client: mariner)
        #expect(deleted)
        #expect(store.playlists.map(\.id) == ["sp2"])
        barrier.release()
        await refresh.value
        #expect(store.playlists.map(\.id) == ["sp2", "sp3"])
        #expect(store.errorMessage == nil && store.mutationError == nil)
        #expect(!store.authExpired && !store.isLoading && !store.isMutating)
    }

    @Test("a playlists reload supersedes the initial listing")
    func playlistsReloadSupersedesInitialLoad() async {
        let barrier = ResponseBarrier()
        let old = playlistJSON(id: "sp1", name: "Old")
        let stub = StubSession { request in
            if request.httpMethod == "GET" {
                return barrier.hold(.init(json: playlistList([old])))
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        let initial = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let fresh = playlistList([
            playlistJSON(id: "sp1", name: "Fresh"),
            playlistJSON(id: "sp2", name: "Other"),
        ])
        stub.setHandler { _ in .init(json: fresh) }
        await store.load(client: mariner)
        #expect(store.playlists.map(\.name) == ["Fresh", "Other"])
        #expect(!store.isLoading)
        barrier.release()
        await initial.value
        #expect(store.playlists.map(\.name) == ["Fresh", "Other"])
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("a playlists superseded load cannot publish stale errors or expiration",
          arguments: [401, 422])
    func playlistsSupersededLoad(status: Int) async {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in barrier.hold(.init(status: status, json: missingCollectionJSON)) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        let stale = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let fresh = playlistJSON(id: "sp2", name: "Fresh")
        stub.setHandler { _ in .init(json: playlistList([fresh])) }
        await store.load(client: mariner)
        barrier.release()
        await stale.value
        #expect(store.playlists.map(\.id) == ["sp2"])
        #expect(store.errorMessage == nil && store.mutationError == nil)
        #expect(!store.authExpired && !store.isLoading && !store.isMutating)
    }

    @Test("cancelled playlists loads preserve data and publish no error")
    func playlistsLoadCancellation() async {
        let initial = playlistJSON(id: "sp1", name: "Comfort")
        let stub = StubSession { _ in .init(json: playlistList([initial])) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        await store.load(client: mariner)

        let barrier = ResponseBarrier()
        stub.setHandler { _ in barrier.hold(.init(json: playlistList([playlistJSON(id: "sp2", name: "New")]))) }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value
        #expect(store.playlists.map(\.id) == ["sp1"])
        #expect(store.errorMessage == nil && store.mutationError == nil)
        #expect(!store.authExpired && !store.isLoading && !store.isMutating)

        let initialBarrier = ResponseBarrier()
        let initialStub = StubSession { _ in
            initialBarrier.hold(.init(json: playlistList([initial])))
        }
        defer { initialStub.invalidate() }
        let freshStore = SmartPlaylistsStore()
        let firstLoad = Task { await freshStore.load(client: client(initialStub)) }
        await initialBarrier.waitForRequest()
        firstLoad.cancel()
        initialBarrier.release()
        await firstLoad.value
        #expect(freshStore.playlists.isEmpty)
        #expect(freshStore.errorMessage == nil && !freshStore.authExpired && !freshStore.isLoading)
    }

    @Test("cancelled playlist mutations publish no failures and release mutation state")
    func playlistsMutationCancellation() async throws {
        let original = playlistJSON(id: "sp1", name: "Original")
        let stub = StubSession { _ in .init(json: playlistList([original])) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        await store.load(client: mariner)
        let existing = try #require(store.playlists.first)

        let saveBarrier = ResponseBarrier()
        stub.setHandler { _ in
            saveBarrier.hold(.init(json: playlistJSON(id: "sp1", name: "Renamed")))
        }
        let save = Task {
            await store.save(
                editing: existing,
                name: "Renamed",
                rules: nil,
                sorts: nil,
                client: mariner
            )
        }
        await saveBarrier.waitForRequest()
        #expect(store.isMutating)
        save.cancel()
        saveBarrier.release()
        let saved = await save.value
        #expect(saved == nil)
        #expect(store.playlists.map(\.name) == ["Original"])
        #expect(store.mutationError == nil && !store.authExpired && !store.isMutating)

        let deleteBarrier = ResponseBarrier()
        stub.setHandler { _ in deleteBarrier.hold(.init(status: 204, headers: [:], body: Data())) }
        let delete = Task { await store.delete(id: "sp1", client: mariner) }
        await deleteBarrier.waitForRequest()
        #expect(store.isMutating)
        delete.cancel()
        deleteBarrier.release()
        let deleted = await delete.value
        #expect(!deleted)
        #expect(store.playlists.map(\.id) == ["sp1"])
        #expect(store.mutationError == nil && !store.authExpired && !store.isMutating)
    }

    @Test("SmartPlaylistsStore keeps errors and 401 handling across loads and mutations")
    func playlistsFailureAndAuthorization() async throws {
        let first = playlistJSON(id: "sp1", name: "Comfort")
        let stub = StubSession { _ in .init(json: playlistList([first])) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        await store.load(client: mariner)
        let existing = try #require(store.playlists.first)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"load failed"}"#)
        }
        await store.load(client: mariner)
        #expect(store.playlists.map(\.id) == ["sp1"])
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected && !store.authExpired)

        stub.setHandler { _ in .init(status: 401, json: unauthorizedJSON) }
        await store.load(client: mariner)
        #expect(store.playlists.map(\.id) == ["sp1"])
        #expect(store.errorMessage != nil && store.authExpired)

        let refreshed = playlistList([
            playlistJSON(id: "sp1", name: "Comfort"),
            playlistJSON(id: "sp2", name: "Fresh"),
        ])
        stub.setHandler { _ in .init(json: refreshed) }
        await store.load(client: mariner)
        #expect(store.playlists.map(\.id) == ["sp1", "sp2"])
        #expect(store.errorMessage == nil && !store.authExpired)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"save rejected"}"#)
        }
        let failed = await store.save(
            editing: existing,
            name: "Renamed",
            rules: nil,
            sorts: nil,
            client: mariner
        )
        #expect(failed == nil && store.mutationError == AppLanguage.strings.errors.requestRejected)
        #expect(!store.authExpired && store.playlists.map(\.id) == ["sp1", "sp2"])

        stub.setHandler { _ in .init(status: 401, json: unauthorizedJSON) }
        let expired = await store.delete(id: "sp1", client: mariner)
        #expect(!expired && store.authExpired)
        #expect(store.playlists.map(\.id) == ["sp1", "sp2"])
        #expect(!store.isLoading && !store.isMutating)
    }

    @Test("a collections mutation 401 during an older listing survives its success")
    func collectionsMutation401SurvivesListingSuccess() async {
        let barrier = ResponseBarrier()
        let existing = collectionJSON(id: "c1", name: "Comfort")
        let stub = StubSession { request in
            let method = request.httpMethod ?? ""
            if method == "GET" {
                return barrier.hold(.init(json: collectionList([existing])))
            }
            if method == "POST" {
                return .init(status: 401, json: unauthorizedJSON)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        let load = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let created = await store.create(name: "New", client: mariner)
        #expect(created == nil && store.authExpired)
        barrier.release()
        await load.value
        #expect(store.authExpired)
        #expect(store.collections.map(\.id) == ["c1"])
        stub.setHandler { _ in .init(json: collectionList([existing])) }
        await store.load(client: mariner)
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
    }

    @Test("a collections listing 401 during an older mutation survives its success")
    func collectionsListing401SurvivesMutationSuccess() async {
        let barrier = ResponseBarrier()
        let created = collectionJSON(id: "c2", name: "New")
        let stub = StubSession { request in
            let method = request.httpMethod ?? ""
            if method == "POST" {
                return barrier.hold(.init(status: 201, json: created))
            }
            if method == "GET" {
                return .init(status: 401, json: unauthorizedJSON)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        let mutation = Task { await store.create(name: "New", client: mariner) }
        await barrier.waitForRequest()
        await store.load(client: mariner)
        #expect(store.authExpired)
        barrier.release()
        let result = await mutation.value
        #expect(result?.id == "c2")
        #expect(store.authExpired)
        #expect(store.collections.map(\.id) == ["c2"])
        stub.setHandler { _ in .init(json: collectionList([created])) }
        await store.load(client: mariner)
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
    }

    @Test("a late write cannot revive a session expiry cleared by a later successful refresh")
    func lateWriteAfterRecovery() async {
        let barrier = ResponseBarrier()
        let created = collectionJSON(id: "c2", name: "New")
        let stub = StubSession { request in
            if request.httpMethod == "POST" {
                return barrier.hold(.init(status: 201, json: created))
            }
            return .init(status: 401, json: unauthorizedJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        let mutation = Task { await store.create(name: "New", client: mariner) }
        await barrier.waitForRequest()
        await store.load(client: mariner)
        #expect(store.authExpired)
        stub.setHandler { _ in .init(json: collectionList([created])) }
        await store.load(client: mariner)
        #expect(!store.authExpired)
        barrier.release()
        _ = await mutation.value
        #expect(!store.authExpired)
        #expect(store.collections.map(\.id) == ["c2"])
    }

    @Test("a collections load replays two overlapping mutations in order")
    func collectionsLoadReplaysTwoMutations() async throws {
        let barrier = ResponseBarrier()
        let existing = collectionJSON(id: "c1", name: "Existing")
        let created = collectionJSON(id: "c2", name: "New")
        let renamed = collectionJSON(id: "c2", name: "Renamed")
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/collections" && method == "GET" {
                return barrier.hold(.init(json: collectionList([existing])))
            }
            if path == "/api/v1/collections" && method == "POST" {
                return .init(status: 201, json: created)
            }
            if path == "/api/v1/collections/c2" && method == "PUT" {
                return .init(json: renamed)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        let load = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let createdResult = await store.create(name: "New", client: mariner)
        let summary = try #require(createdResult)
        await store.rename(summary, name: "Renamed", client: mariner)
        #expect(store.collections.map(\.name) == ["Renamed"])
        barrier.release()
        await load.value
        #expect(store.collections.map(\.id) == ["c1", "c2"])
        #expect(store.collections.map(\.name) == ["Existing", "Renamed"])
        #expect(store.errorMessage == nil && !store.authExpired)
    }

    @Test("a late collection rename cannot overwrite a newer rename")
    func collectionsLateRenameOrder() async throws {
        let original = collectionJSON(id: "c1", name: "Original")
        let first = collectionJSON(id: "c1", name: "First")
        let second = collectionJSON(id: "c1", name: "Second")
        let stub = StubSession { _ in .init(json: collectionList([original])) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        await store.load(client: mariner)
        let existing = try #require(store.collections.first)

        let barrier = ResponseBarrier()
        stub.setHandler { request in
            if request.httpMethod == "PUT" {
                return barrier.hold(.init(json: first))
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        let late = Task { await store.rename(existing, name: "First", client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { request in
            if request.httpMethod == "PUT" {
                return .init(json: second)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        await store.rename(existing, name: "Second", client: mariner)
        #expect(store.collections.first?.name == "Second")
        barrier.release()
        await late.value
        #expect(store.collections.first?.name == "Second")
        #expect(store.errorMessage == nil && !store.authExpired)
    }

    @Test("a playlists mutation 401 during an older listing survives its success")
    func playlistsMutation401SurvivesListingSuccess() async {
        let barrier = ResponseBarrier()
        let existing = playlistJSON(id: "sp1", name: "Comfort")
        let stub = StubSession { request in
            let method = request.httpMethod ?? ""
            if method == "GET" {
                return barrier.hold(.init(json: playlistList([existing])))
            }
            if method == "POST" {
                return .init(status: 401, json: unauthorizedJSON)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        let load = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let saved = await store.save(
            editing: nil,
            name: "New",
            rules: nil,
            sorts: nil,
            client: mariner
        )
        #expect(saved == nil && store.authExpired)
        barrier.release()
        await load.value
        #expect(store.authExpired)
        #expect(store.playlists.map(\.id) == ["sp1"])
        stub.setHandler { _ in .init(json: playlistList([existing])) }
        await store.load(client: mariner)
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil && store.mutationError == nil)
    }

    @Test("a playlists listing 401 during an older mutation survives its success")
    func playlistsListing401SurvivesMutationSuccess() async {
        let barrier = ResponseBarrier()
        let created = playlistJSON(id: "sp2", name: "New")
        let stub = StubSession { request in
            let method = request.httpMethod ?? ""
            if method == "POST" {
                return barrier.hold(.init(status: 201, json: created))
            }
            if method == "GET" {
                return .init(status: 401, json: unauthorizedJSON)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        let mutation = Task {
            await store.save(
                editing: nil,
                name: "New",
                rules: nil,
                sorts: nil,
                client: mariner
            )
        }
        await barrier.waitForRequest()
        await store.load(client: mariner)
        #expect(store.authExpired)
        barrier.release()
        let saved = await mutation.value
        #expect(saved?.id == "sp2")
        #expect(store.authExpired)
        #expect(store.playlists.map(\.id) == ["sp2"])
        stub.setHandler { _ in .init(json: playlistList([created])) }
        await store.load(client: mariner)
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil && store.mutationError == nil)
    }

    @Test("a playlists load replays two overlapping mutations in order")
    func playlistsLoadReplaysTwoMutations() async throws {
        let barrier = ResponseBarrier()
        let existing = playlistJSON(id: "sp1", name: "Existing")
        let created = playlistJSON(id: "sp2", name: "New")
        let renamed = playlistJSON(id: "sp2", name: "Renamed")
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/smart-playlists" && method == "GET" {
                return barrier.hold(.init(json: playlistList([existing])))
            }
            if path == "/api/v1/smart-playlists" && method == "POST" {
                return .init(status: 201, json: created)
            }
            if path == "/api/v1/smart-playlists/sp2" && method == "PUT" {
                return .init(json: renamed)
            }
            return .init(status: 404, json: missingCollectionJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistsStore()
        let load = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let saved = await store.save(
            editing: nil,
            name: "New",
            rules: nil,
            sorts: nil,
            client: mariner
        )
        let summary = try #require(saved)
        _ = await store.save(
            editing: summary,
            name: "Renamed",
            rules: nil,
            sorts: nil,
            client: mariner
        )
        #expect(store.playlists.map(\.name) == ["Renamed"])
        barrier.release()
        await load.value
        #expect(store.playlists.map(\.id) == ["sp1", "sp2"])
        #expect(store.playlists.map(\.name) == ["Existing", "Renamed"])
        #expect(store.errorMessage == nil && store.mutationError == nil && !store.authExpired)
    }
}
