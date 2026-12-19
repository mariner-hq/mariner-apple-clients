import Foundation
import Testing
@testable import MarinerKit

let viewerUnauthorizedJSON = #"{"code":"unauthorized","message":"expired"}"#
let viewerInvalidJSON = #"{"code":"invalid","message":"request failed"}"#
let viewerMissingJSON = #"{"code":"not_found","message":"missing"}"#
let viewerIncorrectPinJSON = #"{"code":"unauthorized","message":"incorrect PIN"}"#
let viewerPasswordChangedJSON = #"{"status":"password_changed"}"#
let viewerMeJSON = #"{"id":"u1","username":"nour","is_admin":false,"created_at":1,"updated_at":2,"profile":{"id":"p1","display_name":"Nour","kind":"standard","created_at":1,"updated_at":2}}"#

func viewerInvalidBody(_ message: String) -> String {
    #"{"code":"invalid","message":"\#(message)"}"#
}

func viewerTestClient(_ stub: StubSession) throws -> MarinerClient {
    let baseURL = try #require(URL(string: "http://mariner.test"))
    return MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
}
