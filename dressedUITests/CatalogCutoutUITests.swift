import XCTest

/// Real signed-in session checks for the cutout-only catalog (docs/cutout-catalog-plan.md).
/// Launches without mock flags, so it needs a simulator already signed in with the test account;
/// it skips when the sign-in screen appears. Screenshots are kept as attachments for review.
final class CatalogCutoutUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    private func launchSignedIn() throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        // An interrupted photo review resumes a few seconds after launch; discard it before testing.
        // Never tap through it: a tab tap under the review can land on its Import buttons.
        let close = app.buttons["sharedImport.close"]
        var quietChecks = 0
        while quietChecks < 3 {
            if close.waitForExistence(timeout: 3) {
                close.tap()
                quietChecks = 0
                sleep(1)
            } else {
                quietChecks += 1
            }
        }
        guard app.buttons["tab.discovery"].waitForExistence(timeout: 15) else {
            throw XCTSkip("Sign in with the test account on this simulator first.")
        }
        return app
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private var unavailablePosts: NSPredicate { NSPredicate(format: "label == %@", "Post image unavailable") }

    func testDiscoveryShowsCutoutsAndNoUnavailablePosts() throws {
        let app = try launchSignedIn()
        app.buttons["tab.discovery"].tap()
        XCTAssertTrue(app.buttons["discovery.sectionPicker"].waitForExistence(timeout: 10)
            || app.buttons["Posts"].waitForExistence(timeout: 5))
        // Posts is the default filter; show everything so retail cutouts appear.
        app.buttons["Posts"].tap()
        XCTAssertTrue(app.buttons["All"].waitForExistence(timeout: 5))
        app.buttons["All"].tap()
        let feed = app.scrollViews["infinite.scroll"]
        XCTAssertTrue(feed.waitForExistence(timeout: 20))
        let product = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.product.")).firstMatch
        XCTAssertTrue(product.waitForExistence(timeout: 20), "Retail cutout tiles should appear in For You")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "infinite.post.demo_"))
            .firstMatch.waitForExistence(timeout: 20), "Demo posts should load")
        sleep(4)
        snap(app, "For You top")
        XCTAssertEqual(app.descendants(matching: .any).matching(unavailablePosts).count, 0)
        for page in 1...3 {
            feed.swipeUp()
            sleep(2)
            snap(app, "For You scrolled \(page)")
            XCTAssertEqual(app.descendants(matching: .any).matching(unavailablePosts).count, 0)
        }
    }

    func testRetailTileOpensProductPage() throws {
        let app = try launchSignedIn()
        app.buttons["tab.discovery"].tap()
        let product = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.product.")).firstMatch
        XCTAssertTrue(product.waitForExistence(timeout: 20))
        sleep(2)
        snap(app, "Before product tap")
        product.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1)
        snap(app, "After product tap")
        XCTAssertTrue(app.buttons["catalog.retailerLink"].waitForExistence(timeout: 5)
            || app.staticTexts["Product link unavailable"].exists, "The product page should open")
    }

    func testFriendsRailHasNoUnavailablePosts() throws {
        let app = try launchSignedIn()
        app.buttons["tab.discovery"].tap()
        XCTAssertTrue(app.scrollViews["infinite.scroll"].waitForExistence(timeout: 20))
        let friends = app.buttons["Friends"].exists ? app.buttons["Friends"] : app.staticTexts["Friends"]
        XCTAssertTrue(friends.waitForExistence(timeout: 10))
        friends.tap()
        sleep(5)
        snap(app, "Friends")
        XCTAssertEqual(app.descendants(matching: .any).matching(unavailablePosts).count, 0)
    }

    func testPhotoImportOffersOnlyCatalogCutouts() throws {
        let app = try launchSignedIn()
        app.buttons["tab.camera"].tap()
        addUIInterruptionMonitor(withDescription: "Camera") { alert in
            alert.buttons["Allow"].exists ? (alert.buttons["Allow"].tap(), true).1 : false
        }
        let upload = app.buttons["Upload"]
        XCTAssertTrue(upload.waitForExistence(timeout: 10))
        upload.tap()
        app.buttons["Photo"].tap()
        let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo,")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let close = app.buttons["sharedImport.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 20))
        let match = app.buttons["sharedImport.match"].firstMatch
        let noMatch = app.staticTexts["No close matches in the catalog."]
        _ = match.waitForExistence(timeout: 40)
        snap(app, "Piece review")
        XCTAssertFalse(app.buttons["sharedImport.option"].exists, "The person's own photo must not be offered")
        XCTAssertTrue(match.exists || noMatch.exists)
        if match.exists {
            match.tap()
            snap(app, "Match chosen")
            app.buttons["sharedImport.approve"].tap()
        }
        // Skip any remaining pieces to reach the summary.
        while app.buttons["sharedImport.skip"].waitForExistence(timeout: 3) || app.buttons["sharedImport.approve"].exists {
            if app.buttons["sharedImport.match"].firstMatch.exists, !app.buttons["sharedImport.approve"].exists {
                app.buttons["sharedImport.match"].firstMatch.tap()
            }
            if app.buttons["sharedImport.approve"].exists { app.buttons["sharedImport.approve"].tap() }
            else { app.buttons["sharedImport.skip"].tap() }
        }
        XCTAssertTrue(app.buttons["sharedImport.findMore"].waitForExistence(timeout: 10))
        snap(app, "Import summary")
        app.buttons["sharedImport.findMore"].tap()
        let search = app.textFields["sharedImport.search"]
        if search.waitForExistence(timeout: 5) {
            search.typeText("loafer")
            sleep(2)
            snap(app, "Find more search")
            app.buttons["sharedImport.searchClose"].tap()
        }
        // Discard the review so it does not resume in the next launch.
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(app.buttons["Upload"].waitForExistence(timeout: 5) || !close.exists)
    }
}
