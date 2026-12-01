import Combine
import Foundation
import UIKit

// MARK: - Avatar creation service

/// Turns the owner's full-body photo into the stylized base avatar that the Avatar tab dresses.
protocol AvatarCreating {
    func createAvatar(from photo: UIImage, progress: @escaping @Sendable (String) -> Void) async throws -> UIImage
}

/// Uses the try-on pipeline, which saves the result as this owner's current avatar.
struct TryOnAvatarCreator: AvatarCreating {
    let ownerId: String

    init(ownerId: String) {
        let trimmed = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.ownerId = trimmed.isEmpty ? "local" : trimmed
    }

    func createAvatar(from photo: UIImage, progress: @escaping @Sendable (String) -> Void) async throws -> UIImage {
        let key = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TryOnImageError.missingAPIKey }
        let library = TryOnLibrary(ownerId: ownerId)
        let pipeline = TryOnPipeline(library: library, ownerId: ownerId)
        let avatar = try await pipeline.prepareAvatar(from: photo, key: key, progress: progress)
        let url = await library.root.appendingPathComponent(avatar.canonicalImagePath)
        guard let image = UIImage(contentsOfFile: url.path) else { throw TryOnImageError.emptyImage }
        return image
    }
}

/// Returns the neutral figure after a delay without calling OpenAI or saving anything.
/// For previews and offline UI checks (`-mockAvatarCreator`).
struct PreviewAvatarCreator: AvatarCreating {
    var delay: Duration = .seconds(2)
    var failure: (any Error)?

    func createAvatar(from photo: UIImage, progress: @escaping @Sendable (String) -> Void) async throws -> UIImage {
        progress("Generating the stylized avatar")
        try await Task.sleep(for: delay)
        if let failure { throw failure }
        return TryOnBitmap.neutralFigure()
    }
}

// MARK: - Onboarding state

/// Whether this account has finished (or skipped) avatar onboarding on this device.
struct AvatarOnboardingStore {
    let ownerId: String
    var defaults: UserDefaults = .standard

    private var completedKey: String { "avatarOnboarding.completed.\(ownerId)" }

    var isComplete: Bool { defaults.bool(forKey: completedKey) }

    func markComplete() {
        defaults.set(true, forKey: completedKey)
    }

    /// Debug launch arguments: `-showAvatarOnboarding` forces it, `-skipAvatarOnboarding` hides it.
    /// UI tests launch with `-mockSignedIn`, so they skip it unless they ask for it.
    static func needsOnboarding(
        ownerId: String,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        #if DEBUG
        if arguments.contains("-showAvatarOnboarding") { return true }
        if arguments.contains("-skipAvatarOnboarding") || arguments.contains("-mockSignedIn") { return false }
        #endif
        return !AvatarOnboardingStore(ownerId: ownerId).isComplete
    }

    static func creator(ownerId: String) -> any AvatarCreating {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-mockAvatarCreator") { return PreviewAvatarCreator() }
        #endif
        return TryOnAvatarCreator(ownerId: ownerId)
    }
}

// MARK: - Model

/// Drives first-run onboarding and the "change avatar photo" flow: pick or take a full-body photo,
/// confirm it, generate the stylized avatar, then accept it or try another photo.
/// The photo stays in memory; only the generated avatar is saved (by the creator).
@MainActor
final class AvatarOnboardingModel: ObservableObject {
    enum Step: Equatable {
        case welcome
        case photoGuide
        case review
        case generating
        case result
        case failed
    }

    @Published private(set) var step: Step
    @Published private(set) var photo: UIImage?
    @Published private(set) var avatar: UIImage?
    @Published private(set) var progress = "Creating your avatar"
    @Published private(set) var failureMessage: String?
    /// Shown on the photo guide when a picked photo cannot be read.
    @Published private(set) var photoError: String?

    private let creator: any AvatarCreating
    private let store: AvatarOnboardingStore?
    private var task: Task<Void, Never>?

    init(ownerId: String?, creator: any AvatarCreating, startsAtPhoto: Bool = false) {
        self.creator = creator
        store = ownerId.map { AvatarOnboardingStore(ownerId: $0) }
        step = startsAtPhoto ? .photoGuide : .welcome
    }

    // Avoid the isolated-deinit back-deployment runtime path on older simulators.
    nonisolated deinit {}

    func start() {
        step = .photoGuide
    }

    func usePhoto(_ data: Data) {
        guard let image = UIImage(data: data) else {
            photoError = "That photo could not be read. Try another one."
            return
        }
        photoError = nil
        photo = Self.downscaled(image, maxSide: 2048)
        step = .review
    }

    func photoLoadFailed() {
        photoError = "That photo could not be loaded. Try another one."
    }

    func retake() {
        task?.cancel()
        photo = nil
        avatar = nil
        failureMessage = nil
        step = .photoGuide
    }

    func createAvatar() {
        guard let photo else { return }
        task?.cancel()
        failureMessage = nil
        progress = "Creating your avatar"
        step = .generating
        task = Task { [creator] in
            do {
                let image = try await creator.createAvatar(from: photo) { [weak self] text in
                    Task { @MainActor in self?.showProgress(text) }
                }
                guard !Task.isCancelled else { return }
                self.avatar = image
                self.step = .result
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                #if DEBUG
                NSLog("[AvatarOnboarding] creation failed: %@", error.localizedDescription)
                #endif
                self.failureMessage = Self.message(for: error)
                self.step = .failed
            }
        }
    }

    func cancelCreation() {
        task?.cancel()
        task = nil
        step = .review
    }

    /// Finishing or skipping both count as done, so onboarding does not return on the next launch.
    func complete() {
        task?.cancel()
        store?.markComplete()
    }

    private func showProgress(_ text: String) {
        guard step == .generating else { return }
        progress = Self.friendlyProgress(text)
    }

    private static func friendlyProgress(_ text: String) -> String {
        switch text {
        case "Preparing the avatar": return "Preparing your photo"
        case "Generating the stylized avatar": return "Drawing your avatar"
        case "Reading the fitting map": return "Getting it ready for try-on"
        default: return text
        }
    }

    static func message(for error: any Error) -> String {
        if let error = error as? TryOnImageError {
            switch error {
            case .missingAPIKey:
                if PrefetchDefaultOutfitsFunctions.isEnabled {
                    return """
                    Avatar photos are generated on this device and still need OPENAI_API_KEY in your \
                    Xcode Run scheme. Outfit cache can use Blaze without it. Launch from Xcode with the key set, \
                    or skip and try again from the Avatar tab.
                    """
                }
                return "Avatar creation isn't turned on in this build yet. Skip for now and create it later from the Avatar tab."
            case .rejectedKey:
                if PrefetchDefaultOutfitsFunctions.isEnabled {
                    return """
                    OpenAI rejected the key on this device. Outfit renders can use Blaze without it; avatar photos \
                    always call OpenAI from the app. Launch from Xcode with a valid OPENAI_API_KEY in the Run scheme, \
                    or update the scheme if the key was rotated.
                    """
                }
                return """
                OpenAI rejected the API key in this build. Launch from Xcode with OPENAI_API_KEY in the Run scheme, \
                or update the scheme if the key was rotated.
                """
            case .provider(let detail):
                if detail == TryOnRequestBudget.limitMessage { return detail }
                let lowered = detail.lowercased()
                if lowered.contains("quota") || lowered.contains("billing") || lowered.contains("credit") {
                    return "Avatar creation is paused until more credits are added. Skip for now and try again later."
                }
                if lowered.contains("safety") || lowered.contains("moderation") {
                    return "That photo couldn't be used. Try a different full-body photo."
                }
            case .emptyImage:
                break
            }
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "You're offline. Connect to the internet and try again."
            case .timedOut:
                return "Creating your avatar took too long. Please try again."
            default:
                break
            }
        }
        return "We couldn't create an avatar from that photo. Make sure your whole body is in frame, then try again."
    }

    /// Also bakes in the photo's orientation, so later drawing does not rotate it.
    private static func downscaled(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        let scale = longest > maxSide ? maxSide / longest : 1
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
