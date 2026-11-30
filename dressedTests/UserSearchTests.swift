import XCTest
@testable import dressed

@MainActor
final class UserSearchTests: XCTestCase {
    func testUsernamePrefixNormalizesTypedText() {
        XCTAssertEqual(UserSearchQuery.usernamePrefix(from: "  @Ja "), "ja")
        XCTAssertEqual(UserSearchQuery.usernamePrefix(from: "mia.wears"), "mia.wears")
        XCTAssertEqual(UserSearchQuery.usernamePrefix(from: "jun_fits"), "jun_fits")
    }

    func testUsernamePrefixRejectsTextNoUsernameCanMatch() {
        XCTAssertNil(UserSearchQuery.usernamePrefix(from: ""))
        XCTAssertNil(UserSearchQuery.usernamePrefix(from: "@"))
        XCTAssertNil(UserSearchQuery.usernamePrefix(from: "wide leg"))
        XCTAssertNil(UserSearchQuery.usernamePrefix(from: "café"))
        XCTAssertNil(UserSearchQuery.usernamePrefix(from: String(repeating: "a", count: 31)))
    }

    func testDemoSearchMatchesUsernamePrefixInOrder() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "UserSearchTests.\(UUID().uuidString)"))
        let store = UserProfileStore(service: DemoUserProfileFunctions(defaults: defaults))

        let found = try await store.searchPeople(matching: "@J")

        XCTAssertEqual(found.map(\.username), ["jane", "jordan"])
        // Found profiles are cached so handles resolve elsewhere.
        XCTAssertEqual(store.handle(for: "jane"), "@jane")
    }

    func testSearchWithStyleWordsSkipsTheService() async throws {
        let store = UserProfileStore(service: DemoUserProfileFunctions())
        let found = try await store.searchPeople(matching: "wide leg")
        XCTAssertTrue(found.isEmpty)
    }
}
