import XCTest

/// Fixture-backed contribution UI checks; do not claim Firebase authentication or live publication.
final class ProductContributionUITests: XCTestCase {
    private func openContribution(failure: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-contributionFixture", "-contributionFixtureReset"]
        if failure { app.launchArguments.append("-contributionFixtureFailure") }
        app.launch()
        let addClothes = app.buttons["closet.addClothes"]
        XCTAssertTrue(addClothes.waitForExistence(timeout: 15))
        addClothes.tap()
        app.buttons["closet.addClothes.contribute"].tap()
        XCTAssertTrue(app.textFields["contribution.title"].waitForExistence(timeout: 5))
        return app
    }
    private func tapVisible(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable)
        element.tap()
    }
    func testSameProductComparisonRequiresPublicationConsentAndAwardsNoImmediatePoints() {
        let app = openContribution()
        tapVisible(app.buttons["contribution.find"], in: app)
        let match = app.buttons["contribution.match.fixture-jacket"]
        XCTAssertTrue(match.waitForExistence(timeout: 8))
        match.tap()
        let comparison = XCTAttachment(screenshot: app.screenshot())
        comparison.name = "Compare submitted photos with existing product"
        comparison.lifetime = .keepAlways
        add(comparison)
        tapVisible(app.buttons["contribution.same"], in: app)
        let submit = app.buttons["contribution.submit"]
        XCTAssertFalse(submit.isEnabled)
        tapVisible(app.switches["contribution.confirm"], in: app)
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(app.staticTexts["Submitted for Review"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["0 points awarded"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Contribution submitted with pending points"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
    func testVariantAndNoneMatchRemainExplicitChoices() {
        let app = openContribution()
        tapVisible(app.buttons["contribution.find"], in: app)
        XCTAssertTrue(app.buttons["contribution.match.fixture-jacket"].waitForExistence(timeout: 8))
        app.buttons["contribution.match.fixture-jacket"].tap()
        tapVisible(app.buttons["contribution.variant"], in: app)
        tapVisible(app.buttons["Back to Matches"], in: app)
        tapVisible(app.buttons["contribution.new"], in: app)
        tapVisible(app.switches["contribution.confirm"], in: app)
        app.buttons["contribution.submit"].tap()
        XCTAssertTrue(app.staticTexts["Submitted for Review"].waitForExistence(timeout: 5))
    }
    func testMultiplePhotosCanChangeCoverAndRemoveBeforeUpload() {
        let app = openContribution()
        tapVisible(app.buttons["Make Cover"].firstMatch, in: app)
        tapVisible(app.buttons["Remove"].firstMatch, in: app)
        let picker = app.buttons["contribution.photos"]
        for _ in 0..<5 where !picker.isHittable { app.swipeUp() }
        XCTAssertTrue(picker.label.contains("1/8"))
        tapVisible(app.buttons["contribution.find"], in: app)
        XCTAssertTrue(app.buttons["contribution.match.fixture-jacket"].waitForExistence(timeout: 8))
    }
    func testOwnProfileShowsPointsWithoutContributionNavigation() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showDiscovery"]
        app.launch()
        let profile = app.buttons["app.profileButton"]
        XCTAssertTrue(profile.waitForExistence(timeout: 15))
        profile.tap()
        XCTAssertTrue(app.otherElements["profile.points"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["profile.contributions"].exists)
        XCTAssertFalse(app.navigationBars["My Contributions"].exists)
    }
    func testFailedMatchingPreservesDraftForRetry() {
        let app = openContribution(failure: true)
        tapVisible(app.buttons["contribution.find"], in: app)
        XCTAssertTrue(app.staticTexts["contribution.error"].waitForExistence(timeout: 8))
        for _ in 0..<8 where !app.textFields["contribution.title"].isHittable {
            app.scrollViews.firstMatch.swipeDown()
        }
        XCTAssertEqual(app.textFields["contribution.title"].value as? String, "Blue denim jacket")
        XCTAssertFalse(app.buttons["contribution.submit"].exists)
    }
}
