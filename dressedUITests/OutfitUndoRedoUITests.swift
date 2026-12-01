import XCTest

/// Undo/redo of clothing selections on the Avatar tab full-screen try-on (#240).
/// These launch with `-mockSignedIn` and the debug closet fixture, so they do not exercise real sign-in.
final class OutfitUndoRedoUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-seedClosetFixture"]
        app.launch()
        if app.buttons["sharedImport.close"].waitForExistence(timeout: 2) {
            app.buttons["sharedImport.close"].tap()
        }
        app.buttons["tab.avatar"].tap()
        XCTAssertTrue(app.otherElements["tryon.canvas"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["studio.undo"].waitForExistence(timeout: 10))
    }

    private var undo: XCUIElement { app.buttons["studio.undo"] }
    private var redo: XCUIElement { app.buttons["studio.redo"] }

    private func wear(_ name: String, zone: String) {
        app.buttons["Change \(zone)"].tap()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "\(name) should be in the picker")
        card.tap()
        closePicker()
    }

    private func closePicker() {
        // The scrim above the sheet.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        XCTAssertTrue(app.buttons["tryon.picker.search"].waitForNonExistence(timeout: 5))
    }

    private var wornPiece: XCUIElement {
        app.buttons.matching(identifier: "tryon.picker.piece")
            .matching(NSPredicate(format: "isSelected == true")).firstMatch
    }

    private func zoneHasWornPiece(_ zone: String) -> Bool {
        app.buttons["Change \(zone)"].tap()
        defer { closePicker() }
        return wornPiece.waitForExistence(timeout: 2)
    }

    func testUndoAndRedoStartDisabled() {
        XCTAssertFalse(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)
    }

    func testUndoAndRedoWalkThroughClothingChanges() {
        wear("Blue Tee", zone: "Top")
        XCTAssertTrue(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)

        wear("Black Jeans", zone: "Bottom")
        XCTAssertTrue(undo.isEnabled)

        undo.tap()
        XCTAssertFalse(zoneHasWornPiece("Bottom"))
        XCTAssertTrue(zoneHasWornPiece("Top"))
        XCTAssertTrue(redo.isEnabled)

        undo.tap()
        XCTAssertFalse(zoneHasWornPiece("Top"))
        XCTAssertFalse(undo.isEnabled)
        XCTAssertTrue(redo.isEnabled)

        redo.tap()
        XCTAssertTrue(zoneHasWornPiece("Top"))
        redo.tap()
        XCTAssertTrue(zoneHasWornPiece("Bottom"))
        XCTAssertFalse(redo.isEnabled)
        XCTAssertTrue(undo.isEnabled)
    }

    func testNewChangeAfterUndoClearsRedo() {
        wear("Blue Tee", zone: "Top")
        wear("Black Jeans", zone: "Bottom")
        undo.tap()
        XCTAssertTrue(redo.isEnabled)

        wear("Red Shirt", zone: "Top")
        XCTAssertFalse(redo.isEnabled)

        undo.tap()
        XCTAssertTrue(zoneHasWornPiece("Top"))
        XCTAssertFalse(zoneHasWornPiece("Bottom"))
    }

    func testRemovingAWornPieceCanBeUndone() {
        wear("Blue Tee", zone: "Top")
        XCTAssertTrue(zoneHasWornPiece("Top"))
        app.buttons["Change Top"].tap()
        wornPiece.tap()
        closePicker()
        XCTAssertFalse(zoneHasWornPiece("Top"))

        undo.tap()
        XCTAssertTrue(zoneHasWornPiece("Top"))
    }
}