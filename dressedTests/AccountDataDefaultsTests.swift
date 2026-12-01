import XCTest
@testable import dressed

@MainActor
final class AccountDataDefaultsTests: XCTestCase {
    func testFixturesRequireAnExplicitFlagAndMockedSession() {
        for flag in ["-seedDemoCloset", "-seedFriendsFixture", "-seedClosetFixture"] {
            XCTAssertFalse(DemoDataPolicy.allows(flag, arguments: []))
            XCTAssertFalse(DemoDataPolicy.allows(flag, arguments: [flag]))
            XCTAssertFalse(DemoDataPolicy.allows(flag, arguments: ["-mockSignedIn"]))
            XCTAssertTrue(DemoDataPolicy.allows(flag, arguments: ["-mockSignedIn", flag]))
        }
    }

    func testSkippingAutomaticDemoDoesNotDisableExplicitUIFixture() {
        XCTAssertTrue(DemoDataPolicy.allows("-seedClosetFixture", arguments: ["-mockSignedIn", "-seedClosetFixture", "-skipDemoCloset"]))
        XCTAssertFalse(DemoDataPolicy.allows("-seedDemoCloset", arguments: ["-mockSignedIn", "-seedDemoCloset", "-skipDemoCloset"]))
    }

    func testNewAccountStartsWithEmptyClosetAndOutfits() throws {
        let owner = "test-empty-\(UUID().uuidString)"
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeCloset").appendingPathComponent(owner)
        defer { try? FileManager.default.removeItem(at: root) }
        let closet = PrototypeClosetStore(ownerId: owner)
        let outfits = PrototypeOutfitStore(ownerId: owner)
        #if DEBUG
        DemoClosetSeeder.seedIfNeeded(closet: closet, outfits: outfits)
        #endif
        XCTAssertTrue(closet.items.isEmpty, "A normal new account must not receive demo clothing")
        XCTAssertTrue(outfits.outfits.isEmpty, "A normal new account must not receive demo outfits")
        XCTAssertTrue(PrototypeClosetStore(ownerId: owner).items.isEmpty)
        XCTAssertTrue(PrototypeOutfitStore(ownerId: owner).outfits.isEmpty)
    }
}
