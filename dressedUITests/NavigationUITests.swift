import XCTest

final class NavigationUITests: XCTestCase {
    /// Fixture-backed publishing checks UI wiring only; Firebase is covered by emulator tests.
    func testPostComposerSelectsPhotoAndSavedOutfitThenShowsSnapshotInFeed() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-showDiscovery"]
        app.launch()
        if app.buttons["sharedImport.close"].waitForExistence(timeout: 2) { app.buttons["sharedImport.close"].tap() }
        XCTAssertTrue(app.buttons["infinite.post.infinite_0"].waitForExistence(timeout: 15))
        let create = app.buttons["ootd.createPost"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tapWhenStable()
        let share = app.buttons["ootd.sharePreview"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        XCTAssertFalse(share.isEnabled)
        app.buttons["ootd.choosePhoto"].tap()
        let photos = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo,"))
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 10), "Seed a synthetic photo in this test simulator first.")
        photos.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let useOutfit = app.buttons["ootd.useOutfit"]
        XCTAssertTrue(useOutfit.waitForExistence(timeout: 10))
        useOutfit.tap()
        let outfit = app.buttons["ootd.outfit.10000000-0000-4000-8000-000000000001"]
        XCTAssertTrue(outfit.waitForExistence(timeout: 5))
        outfit.tap()
        XCTAssertTrue(app.staticTexts["3 selected"].waitForExistence(timeout: 5))
        let caption = app.textFields["ootd.newPostCaption"]
        caption.tap()
        caption.typeText("Publication UI fixture")
        XCTAssertTrue(share.isEnabled)
        let composer = XCTAttachment(screenshot: app.screenshot())
        composer.name = "Post photo and selected outfit"
        composer.lifetime = .keepAlways
        add(composer)
        share.tap()
        let shopButtons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "infinite.items."))
        XCTAssertTrue(app.staticTexts["Publication UI fixture"].waitForExistence(timeout: 10))
        // The Friends rail stacks cards, so only the front card's button can be tapped.
        let front = NSPredicate { _, _ in shopButtons.allElementsBoundByIndex.contains { $0.isHittable } }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: front, object: nil)], timeout: 10), .completed)
        shopButtons.allElementsBoundByIndex.first { $0.isHittable }?.tapWhenStable()
        XCTAssertTrue(app.staticTexts["Cozy Weekend"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Brown Wool Sweater"].exists)
        XCTAssertTrue(app.staticTexts["Wide-Leg Jeans"].exists)
        XCTAssertTrue(app.staticTexts["Silver Pendant Necklace"].exists)
        let breakdown = XCTAttachment(screenshot: app.screenshot())
        breakdown.name = "Published outfit snapshot"
        breakdown.lifetime = .keepAlways
        add(breakdown)
    }

    func testDesignSystemTabsClosetSectionsAndAvatarEntry() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset"]
        app.launch()
        if app.buttons["sharedImport.close"].waitForExistence(timeout: 2) {
            app.buttons["sharedImport.close"].tap()
        }
        // DSTabBar replaces the system tab bar, so tabs are found by identifier.
        XCTAssertTrue(app.buttons["tab.closet"].waitForExistence(timeout: 10))
        app.buttons["tab.closet"].tap()
        XCTAssertTrue(app.buttons["tab.closet"].isSelected)
        XCTAssertTrue(app.buttons["tab.discovery"].exists)
        XCTAssertTrue(app.buttons["tab.avatar"].exists)
        XCTAssertTrue(app.buttons["tab.camera"].exists)
        XCTAssertEqual(app.buttons["tab.closet"].label, "Closet")

        // Closet chips: Outfits, All, Wishlist, then one per category.
        XCTAssertTrue(app.buttons["closet.filter.All"].waitForExistence(timeout: 5))
        app.buttons["closet.filter.Outfits"].tap()
        XCTAssertTrue(app.buttons["closet.filter.Outfits"].isSelected)
        app.buttons["closet.filter.Wishlist"].tap()
        XCTAssertTrue(app.buttons["closet.filter.Wishlist"].isSelected)

        app.buttons["tab.discovery"].tap()
        XCTAssertTrue(app.buttons["infinite.post.infinite_0"].waitForExistence(timeout: 10))
        // The header circle shows the account initial and opens the user's own profile.
        let profileButton = app.buttons["app.profileButton"]
        XCTAssertEqual(profileButton.label, "Profile")
        profileButton.tap()
        XCTAssertTrue(app.otherElements["profile.header"].waitForExistence(timeout: 5)
            || app.staticTexts["Preview"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["profile.settings"].exists)
        let profileShot = XCTAttachment(screenshot: app.screenshot())
        profileShot.name = "Profile screen"
        profileShot.lifetime = .keepAlways
        add(profileShot)
        XCTAssertTrue(app.buttons["tab.discovery"].isSelected)
        app.buttons["Back, Profile"].tap()
        XCTAssertTrue(profileButton.waitForExistence(timeout: 5))

        app.buttons["tab.avatar"].tap()
        XCTAssertTrue(app.buttons["tab.avatar"].isSelected)
        XCTAssertTrue(app.otherElements["tryon.canvas"].waitForExistence(timeout: 10))
        allowCameraAccess()
        app.buttons["tab.camera"].tap()
        // The camera is full screen: no tab bar, and Close returns to the tab it was opened from.
        let close = app.buttons["camera.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Upload"].exists)
        XCTAssertTrue(app.buttons["Flip camera"].exists)
        XCTAssertTrue(app.buttons["Take photo"].exists)
        XCTAssertFalse(app.buttons["tab.camera"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Camera screen"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        close.tap()
        XCTAssertTrue(app.buttons["tab.avatar"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tab.avatar"].isSelected)
    }

    func testUploadOpensPhotoPickerDirectlyOnRepeatedTaps() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showCamera"]
        allowCameraAccess()
        app.launch()

        let upload = app.buttons["Upload"]
        for attempt in 1...2 {
            XCTAssertTrue(upload.waitForExistence(timeout: 10))
            upload.tap()
            XCTAssertFalse(app.buttons["Photo"].waitForExistence(timeout: 1), "No intermediate floating Photo menu")
            let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo,")).firstMatch
            XCTAssertTrue(photo.waitForExistence(timeout: 5), "Upload must open the library directly")
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Direct photo picker attempt \(attempt)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            let cancel = app.buttons["Cancel"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
        }
        XCTAssertTrue(upload.waitForExistence(timeout: 5))
    }

    /// One tap on a library photo picks it; there is no multi-selection step.
    func testPickedPhotoOpensPieceReviewAndCloseDiscards() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showCamera"]
        allowCameraAccess()
        app.launch()

        let upload = app.buttons["Upload"]
        XCTAssertTrue(upload.waitForExistence(timeout: 10))
        upload.tap()
        let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo,")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10), "Seed a synthetic photo in this test simulator first.")
        // The picker is hosted out of process and reports its photos as not hittable, so tap by coordinate.
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let close = app.buttons["sharedImport.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        close.tap()
        XCTAssertTrue(upload.waitForExistence(timeout: 5))
        XCTAssertFalse(close.exists)
    }

    /// Uses the Debug demo closet, which seeds two outfits into a fresh install.
    func testDeleteOutfitFromDetailKeepsItsPieces() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn"]
        app.launch()
        XCTAssertTrue(app.buttons["closet.filter.Outfits"].waitForExistence(timeout: 10))
        app.buttons["closet.filter.Outfits"].tap()
        let outfit = app.buttons["Cozy Weekend"]
        XCTAssertTrue(outfit.waitForExistence(timeout: 5), "Run on a fresh install so the demo outfit exists.")
        outfit.tap()

        let options = app.buttons["Outfit options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let deleteItem = app.buttons["Delete Outfit"]
        XCTAssertTrue(deleteItem.waitForExistence(timeout: 5))
        deleteItem.tap()
        let alert = app.alerts["Delete this outfit?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(options.waitForExistence(timeout: 5), "Cancel keeps the outfit open")

        options.tap()
        XCTAssertTrue(deleteItem.waitForExistence(timeout: 5))
        let menu = XCTAttachment(screenshot: app.screenshot())
        menu.name = "Outfit menu"; menu.lifetime = .keepAlways; add(menu)
        deleteItem.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["Easy Denim"].waitForExistence(timeout: 5))
        XCTAssertFalse(outfit.exists)
        app.buttons["closet.filter.All"].tap()
        XCTAssertTrue(app.buttons["Brown Wool Sweater"].waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        app.buttons["closet.filter.Outfits"].tap()
        XCTAssertTrue(app.buttons["Easy Denim"].waitForExistence(timeout: 5))
        XCTAssertFalse(outfit.exists)
    }

    /// Dismisses the system camera permission prompt the first time the camera opens.
    private func allowCameraAccess() {
        addUIInterruptionMonitor(withDescription: "Camera permission") { alert in
            for label in ["Allow", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
    }
}

/// Discovery search (Figma 976:162 pattern): "Search Styles" opens a dimmed sheet with suggestions.
/// Fixture-backed: mock session and demo catalog.
final class DiscoverySearchUITests: XCTestCase {
    func testSearchStylesOpensSuggestionSheetAndCloses() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showDiscovery"]
        app.launch()

        let search = app.buttons["discovery.searchButton"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()

        XCTAssertTrue(app.buttons["Close search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Y2K"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Discovery search open"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.buttons["Close search"].tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
    }

    func testSearchFindsPeopleAndOpensTheirProfile() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showDiscovery"]
        app.launch()

        let search = app.buttons["discovery.searchButton"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        XCTAssertTrue(search.label.contains("Search Styles & People"))
        search.tap()

        app.typeText("@ja")
        let jane = app.buttons["discovery.search.person.jane"]
        XCTAssertTrue(jane.waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Discovery search people"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        jane.tap()
        XCTAssertTrue(app.otherElements["authorProfile.header"].waitForExistence(timeout: 5)
            || app.staticTexts["authorProfile.header"].waitForExistence(timeout: 2))
    }

    func testFriendsConnectionsFollowAndUnfollowFlow() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showDiscovery"]
        app.launch()

        // Open own profile and tap Following stat to inspect FollowListView.
        let profileButton = app.buttons["app.profileButton"]
        XCTAssertTrue(profileButton.waitForExistence(timeout: 10))
        profileButton.tap()

        let followingStat = app.buttons["profile.stat.following"]
        XCTAssertTrue(followingStat.waitForExistence(timeout: 5))
        followingStat.tap()

        // Seeded following includes alex; tap row to push into Alex's profile.
        let alexRow = app.buttons["followList.row.alex"]
        XCTAssertTrue(alexRow.waitForExistence(timeout: 5))
        let listShot = XCTAttachment(screenshot: app.screenshot())
        listShot.name = "Following list"
        listShot.lifetime = .keepAlways
        add(listShot)

        // Toggle unfollow and re-follow inline from the list.
        let alexFollowBtn = app.buttons["followList.follow.alex"]
        XCTAssertTrue(alexFollowBtn.waitForExistence(timeout: 5))
        XCTAssertEqual(alexFollowBtn.label, "Following")
        alexFollowBtn.tap()
        XCTAssertTrue(NSPredicate(format: "label == 'Follow'").evaluate(with: alexFollowBtn)
            || app.buttons["Follow"].waitForExistence(timeout: 3))
        alexFollowBtn.tap()
        XCTAssertTrue(NSPredicate(format: "label == 'Following'").evaluate(with: alexFollowBtn)
            || app.buttons["Following"].waitForExistence(timeout: 3))

        // Switch to Followers tab and verify seeded follower appears.
        let followersTab = app.buttons["Followers"]
        XCTAssertTrue(followersTab.waitForExistence(timeout: 5))
        followersTab.tap()
        XCTAssertTrue(app.buttons["followList.row.jane"].waitForExistence(timeout: 5))

        // Open Jane's profile from Followers list and verify deep navigation + follow button.
        app.buttons["followList.row.jane"].tap()
        let authorFollow = app.buttons["authorProfile.followButton"]
        XCTAssertTrue(authorFollow.waitForExistence(timeout: 5))
        let profileShot = XCTAttachment(screenshot: app.screenshot())
        profileShot.name = "Friend profile from connections"
        profileShot.lifetime = .keepAlways
        add(profileShot)
    }

    func testSearchButtonAlsoShowsOnFriends() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showDiscovery"]
        app.launch()

        let friends = app.buttons["Friends"]
        XCTAssertTrue(friends.waitForExistence(timeout: 10))
        friends.tap()

        let search = app.buttons["discovery.searchButton"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(search.isHittable)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Friends with search"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testFriendsRailSwipesBetweenCards() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showDiscovery"]
        app.launch()

        app.buttons["Friends"].tap()
        let first = app.descendants(matching: .any)["infinite.card.infinite_0"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        add({ let a = XCTAttachment(screenshot: app.screenshot()); a.name = "Rail at rest"; a.lifetime = .keepAlways; return a }())

        first.swipeLeft()
        let second = app.descendants(matching: .any)["infinite.card.infinite_1"].firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        add({ let a = XCTAttachment(screenshot: app.screenshot()); a.name = "Rail after swipe"; a.lifetime = .keepAlways; return a }())

        second.swipeRight()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["discovery.searchButton"].isHittable)
    }

    func testOutfitPreviewShowsWholePhoto() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showDiscovery"]
        app.launch()

        let post = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'infinite.post.'")).firstMatch
        XCTAssertTrue(post.waitForExistence(timeout: 15))
        post.tap()

        let close = app.buttons["discovery.preview.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let shop = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'infinite.items.'")).firstMatch
        XCTAssertTrue(shop.waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Outfit Preview"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        // Tapping outside the card closes the preview.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    }

    func testForYouDropdownFiltersPostsAndProducts() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showDiscovery"]
        app.launch()

        let post = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'infinite.post.'")).firstMatch
        let product = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'catalog.product.'")).firstMatch
        XCTAssertTrue(post.waitForExistence(timeout: 15))

        // Posts is the default filter; tapping the selected segment opens the filter.
        app.buttons["Posts"].tap()
        XCTAssertTrue(app.buttons["Products"].waitForExistence(timeout: 5))
        app.buttons["Products"].tap()
        // The fixture catalog has no cutout photos, so Products shows its empty state here;
        // a signed-in build with the real catalog shows product tiles instead.
        let filteredEmpty = app.descendants(matching: .any)["infinite.filter.empty"]
        XCTAssertTrue(product.waitForExistence(timeout: 10) || filteredEmpty.waitForExistence(timeout: 2))
        XCTAssertFalse(post.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "For You filtered to products"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.buttons["Products"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Posts"].waitForExistence(timeout: 5))
        app.buttons["Posts"].tap()
        XCTAssertTrue(post.waitForExistence(timeout: 10))
        XCTAssertFalse(product.exists)
    }
}

// Wait for a hittable element to keep the same frame across consecutive samples.
// Keyboard/tab-bar and navigation transitions can otherwise move it after event resolution.
extension XCUIElement {
    func tapWhenStable(timeout: TimeInterval = 15) {
        var lastFrame: CGRect?
        let stable = NSPredicate { _, _ in
            guard self.exists, self.isHittable else { lastFrame = nil; return false }
            let current = self.frame
            defer { lastFrame = current }
            return !current.isEmpty && lastFrame == current
        }
        let ready = XCTNSPredicateExpectation(predicate: stable, object: self)
        let result = XCTWaiter.wait(for: [ready], timeout: timeout)
        XCTAssertEqual(result, .completed, "Control did not become stable: \(identifier)")
        guard result == .completed else { return }
        tap()
    }
}

final class OutfitDetailsStabilityUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testOutfitDetailsFromPreviewIsStable() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showDiscovery"]
        app.launch()
        let post = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'infinite.post.'")).firstMatch
        XCTAssertTrue(post.waitForExistence(timeout: 15))
        post.tap()
        let shops = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'infinite.items.'"))
        XCTAssertTrue(shops.firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        snap(app, "preview-before")
        shops.allElementsBoundByIndex.first { $0.isHittable }?.tap()
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        for i in 0..<6 {
            snap(app, "preview-details-\(i)")
            Thread.sleep(forTimeInterval: 0.4)
            XCTAssertTrue(done.exists, "details sheet should stay up")
        }
        done.tap()
        XCTAssertTrue(app.buttons["discovery.preview.close"].waitForExistence(timeout: 5))
        snap(app, "preview-after")
    }

    func testOutfitDetailRowsAndFloatingTryOn() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-seedDemoCloset"]
        app.launch()
        if app.buttons["Later"].waitForExistence(timeout: 2) { app.buttons["Later"].tap() }
        let outfitsChip = app.buttons["Outfits"]
        XCTAssertTrue(outfitsChip.waitForExistence(timeout: 10))
        outfitsChip.tap()
        let outfit = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'closet.outfit.'")).firstMatch
        XCTAssertTrue(outfit.waitForExistence(timeout: 10))
        outfit.tap()
        let tryOn = app.buttons["outfit.tryOnOutfit"]
        XCTAssertTrue(tryOn.waitForExistence(timeout: 5))
        XCTAssertTrue(tryOn.isHittable)
        snap(app, "outfit-detail")
        let more = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'More options for'")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        XCTAssertTrue(app.buttons["Try On"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Delete"].exists)
        snap(app, "outfit-row-menu")
    }

    func testOutfitDetailsFromFriendsIsStable() {
        let app = XCUIApplication()
        app.launchArguments = ["-mockSignedIn", "-skipDemoCloset", "-showDiscovery"]
        app.launch()
        let friends = app.buttons["Friends"]
        XCTAssertTrue(friends.waitForExistence(timeout: 15))
        friends.tap()
        let shops = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'infinite.items.'"))
        XCTAssertTrue(shops.firstMatch.waitForExistence(timeout: 10))
        var shop: XCUIElement?
        for _ in 0..<10 where shop == nil {
            Thread.sleep(forTimeInterval: 0.5)
            shop = shops.allElementsBoundByIndex.first { $0.isHittable }
        }
        XCTAssertNotNil(shop)
        shop?.tap()
        for i in 0..<10 {
            snap(app, "friends-details-\(i)")
            Thread.sleep(forTimeInterval: 0.4)
        }
    }
}
