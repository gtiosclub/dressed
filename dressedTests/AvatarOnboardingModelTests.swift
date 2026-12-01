import UIKit
import XCTest
@testable import dressed

@MainActor
final class AvatarOnboardingModelTests: XCTestCase {
    private var ownerId = ""

    override func setUp() {
        super.setUp()
        ownerId = "test-\(UUID().uuidString)"
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "avatarOnboarding.completed.\(ownerId)")
        super.tearDown()
    }

    private var photoData: Data {
        UIGraphicsImageRenderer(size: CGSize(width: 20, height: 40)).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 40))
        }.pngData()!
    }

    private func waitForStep(_ model: AvatarOnboardingModel, _ step: AvatarOnboardingModel.Step) async {
        for _ in 0..<200 where model.step != step {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testPhotoThenCreationShowsAvatar() async {
        let model = AvatarOnboardingModel(ownerId: ownerId, creator: PreviewAvatarCreator(delay: .milliseconds(10)))
        XCTAssertEqual(model.step, .welcome)

        model.start()
        model.usePhoto(photoData)
        XCTAssertEqual(model.step, .review)
        XCTAssertNotNil(model.photo)

        model.createAvatar()
        XCTAssertEqual(model.step, .generating)
        await waitForStep(model, .result)
        XCTAssertEqual(model.step, .result)
        XCTAssertNotNil(model.avatar)
    }

    func testUnreadablePhotoStaysOnGuide() {
        let model = AvatarOnboardingModel(ownerId: ownerId, creator: PreviewAvatarCreator(), startsAtPhoto: true)
        model.usePhoto(Data("not an image".utf8))
        XCTAssertEqual(model.step, .photoGuide)
        XCTAssertNotNil(model.photoError)
    }

    func testMissingKeyFailureExplainsAndAllowsRetry() async {
        let model = AvatarOnboardingModel(
            ownerId: ownerId,
            creator: PreviewAvatarCreator(delay: .milliseconds(10), failure: TryOnImageError.missingAPIKey),
            startsAtPhoto: true
        )
        model.usePhoto(photoData)
        model.createAvatar()
        await waitForStep(model, .failed)
        XCTAssertEqual(model.step, .failed)
        XCTAssertEqual(model.failureMessage, AvatarOnboardingModel.message(for: TryOnImageError.missingAPIKey))

        model.retake()
        XCTAssertEqual(model.step, .photoGuide)
        XCTAssertNil(model.photo)
    }

    func testCancelReturnsToReviewWithoutFailing() async {
        let model = AvatarOnboardingModel(ownerId: ownerId, creator: PreviewAvatarCreator(delay: .seconds(5)), startsAtPhoto: true)
        model.usePhoto(photoData)
        model.createAvatar()
        model.cancelCreation()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.step, .review)
        XCTAssertNil(model.failureMessage)
    }

    func testQuotaErrorMentionsCredits() {
        let message = AvatarOnboardingModel.message(for: TryOnImageError.provider("You exceeded your current quota."))
        XCTAssertTrue(message.contains("credits"))
    }

    func testRejectedKeyExplainsOpenAIKey() {
        let message = AvatarOnboardingModel.message(for: TryOnImageError.rejectedKey)
        XCTAssertTrue(message.localizedCaseInsensitiveContains("OpenAI"))
        XCTAssertTrue(message.localizedCaseInsensitiveContains("rejected"))
        XCTAssertFalse(message.localizedCaseInsensitiveContains("unavailable right now"))
    }

    func testCompletingHidesOnboardingForThatOwnerOnly() {
        XCTAssertTrue(AvatarOnboardingStore.needsOnboarding(ownerId: ownerId, arguments: []))
        AvatarOnboardingModel(ownerId: ownerId, creator: PreviewAvatarCreator()).complete()
        XCTAssertFalse(AvatarOnboardingStore.needsOnboarding(ownerId: ownerId, arguments: []))
        let other = "test-\(UUID().uuidString)"
        XCTAssertTrue(AvatarOnboardingStore.needsOnboarding(ownerId: other, arguments: []))
    }

    func testDebugArgumentsOverrideStoredState() {
        XCTAssertFalse(AvatarOnboardingStore.needsOnboarding(ownerId: ownerId, arguments: ["-mockSignedIn"]))
        XCTAssertTrue(AvatarOnboardingStore.needsOnboarding(
            ownerId: ownerId,
            arguments: ["-mockSignedIn", "-showAvatarOnboarding"]
        ))
    }
}
