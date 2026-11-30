import PhotosUI
import SwiftUI

/// First-run onboarding: a welcome, then a full-body photo that becomes the user's stylized avatar.
/// The Avatar tab reuses it to change the photo (`startsAtPhoto` plus `onClose`).
/// No Figma frame yet; built from design system tokens.
struct AvatarOnboardingView: View {
    @StateObject private var model: AvatarOnboardingModel
    let ownerId: String
    /// Called after the user accepts the avatar or skips.
    let onFinish: () -> Void
    /// When set, a close button replaces "Skip for now".
    let onClose: (() -> Void)?

    @State private var showsCamera = false
    @State private var showsPhotoPicker = false
    @State private var pickAfterCamera = false
    @State private var pickedPhoto: PhotosPickerItem?

    init(
        ownerId: String,
        creator: any AvatarCreating,
        startsAtPhoto: Bool = false,
        onFinish: @escaping () -> Void,
        onClose: (() -> Void)? = nil
    ) {
        _model = StateObject(wrappedValue: AvatarOnboardingModel(
            ownerId: ownerId,
            creator: creator,
            startsAtPhoto: startsAtPhoto
        ))
        self.ownerId = ownerId
        self.onFinish = onFinish
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            DSColor.background.ignoresSafeArea()

            Ellipse()
                .fill(DSColor.brand.opacity(0.22))
                .frame(height: 260)
                .blur(radius: 60)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                if let onClose {
                    HStack {
                        DSCloseButton {
                            model.complete()
                            onClose()
                        }
                        .accessibilityIdentifier("onboarding.close")
                        Spacer()
                    }
                    .padding(.horizontal, DSSpacing.lg)
                    .padding(.top, DSSpacing.sm)
                }

                stepContent
                    .id(model.step)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .opacity
                    ))
            }
        }
        .animation(.snappy, value: model.step)
        .fullScreenCover(isPresented: $showsCamera, onDismiss: {
            if pickAfterCamera {
                pickAfterCamera = false
                showsPhotoPicker = true
            }
        }) {
            CameraCaptureView(
                onClose: { showsCamera = false },
                onUpload: {
                    pickAfterCamera = true
                    showsCamera = false
                },
                onPhoto: { data in
                    showsCamera = false
                    model.usePhoto(data)
                }
            )
        }
        .photosPicker(isPresented: $showsPhotoPicker, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                defer { pickedPhoto = nil }
                if let data = try? await item.loadTransferable(type: Data.self) {
                    model.usePhoto(data)
                } else {
                    model.photoLoadFailed()
                }
            }
        }
    }

    // MARK: - Steps

    @ViewBuilder private var stepContent: some View {
        switch model.step {
        case .welcome: welcome
        case .photoGuide: photoGuide
        case .review: review
        case .generating: generating
        case .result: result
        case .failed: failed
        }
    }

    private var welcome: some View {
        layout(
            title: "Welcome to Dressed",
            message: "Your closet, outfit ideas and try-ons in one place. Start by creating your avatar."
        ) {
            VStack(spacing: DSSpacing.lg) {
                iconPlate("TablerSparkles", color: DSColor.brand)
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    featureRow("TablerHanger2", "Organize every piece in your closet")
                    featureRow("TablerCompass", "Discover outfits from friends and stores")
                    featureRow("TablerUser", "Try on looks with an avatar made from your photo")
                }
            }
        } actions: {
            Button { model.start() } label: {
                Text("Create My Avatar").frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.primary))
            .accessibilityIdentifier("onboarding.start")

            skipButton
        }
    }

    private var photoGuide: some View {
        layout(
            title: "Take a full-body photo",
            message: "We'll turn it into your avatar in the Dressed style."
        ) {
            VStack(spacing: DSSpacing.lg) {
                DSIcon("TablerMan", size: 120)
                    .foregroundStyle(DSColor.iconMuted)
                    .frame(maxWidth: .infinity, minHeight: 96, maxHeight: 220)
                    .background(
                        RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous).fill(DSColor.tile)
                    )

                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    tip("Stand facing the camera, head to toe in frame")
                    tip("Use a plain background and good light")
                    tip("Wear fitted clothes, arms slightly away from your body")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Label(
                    "Your photo is sent to OpenAI to create your avatar. It isn't posted anywhere.",
                    tabler: "TablerShieldFilled",
                    size: 12
                )
                .font(DSFont.badge)
                .foregroundStyle(DSColor.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)

                if let error = model.photoError {
                    Text(error)
                        .font(DSFont.body)
                        .foregroundStyle(DSColor.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } actions: {
            Button { showsCamera = true } label: {
                Label("Take Photo", tabler: "TablerCamera").frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.primary))
            .accessibilityIdentifier("onboarding.takePhoto")

            Button { showsPhotoPicker = true } label: {
                Label("Choose from Library", tabler: "TablerLibraryPhoto").frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.secondary))
            .accessibilityIdentifier("onboarding.choosePhoto")

            skipButton
        }
    }

    private var review: some View {
        layout(
            title: "Use this photo?",
            message: "Make sure your whole body is visible, head to toe."
        ) {
            if let photo = model.photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous))
                    .accessibilityLabel("Your full-body photo")
            }
        } actions: {
            Button { model.createAvatar() } label: {
                Label("Create Avatar", tabler: "TablerSparkles").frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.primary))
            .accessibilityIdentifier("onboarding.createAvatar")

            Button { model.retake() } label: {
                Text("Choose Another Photo").frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.secondary))
            .accessibilityIdentifier("onboarding.retake")
        }
    }

    private var generating: some View {
        layout(title: model.progress, message: "This can take up to a minute.") {
            AvatarCreatingAnimation(photo: model.photo)
        } actions: {
            Button("Cancel") { model.cancelCreation() }
                .buttonStyle(.ds(.text))
                .accessibilityIdentifier("onboarding.cancel")
        }
    }

    private var result: some View {
        layout(
            title: "Meet your avatar",
            message: "You'll use it to try on outfits from your closet."
        ) {
            if let avatar = model.avatar {
                AvatarRevealImage(image: avatar)
            }
        } actions: {
            Button(action: finish) {
                Text("Looks Good").frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.primary))
            .accessibilityIdentifier("onboarding.accept")

            Button { model.retake() } label: {
                Text("Try Another Photo").frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.secondary))
            .accessibilityIdentifier("onboarding.retake")
        }
    }

    private var failed: some View {
        layout(title: "Avatar not created", message: model.failureMessage) {
            iconPlate("TablerAlertTriangle", color: DSColor.iconMuted)
        } actions: {
            Button { model.createAvatar() } label: {
                Text("Try Again").frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.primary))
            .accessibilityIdentifier("onboarding.tryAgain")

            Button { model.retake() } label: {
                Text("Choose Another Photo").frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.secondary))

            skipButton
        }
    }

    // MARK: - Pieces

    @ViewBuilder private var skipButton: some View {
        if onClose == nil {
            Button("Skip for now", action: finish)
                .buttonStyle(.ds(.text))
                .accessibilityIdentifier("onboarding.skip")
        }
    }

    private func finish() {
        model.complete()
        Task {
            await TryOnCloudSync.syncCurrentLocalAvatar(ownerId: ownerId)
        }
        onFinish()
    }

    /// Title and message at the top, a flexible hero in the middle and stacked actions at the bottom.
    private func layout<Hero: View, Actions: View>(
        title: String,
        message: String?,
        @ViewBuilder hero: () -> Hero,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: DSSpacing.lg) {
            VStack(spacing: DSSpacing.sm) {
                Text(title)
                    .font(DSFont.navTitle.weight(.semibold))
                    .foregroundStyle(DSColor.textPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if let message {
                    Text(message)
                        .font(DSFont.body)
                        .foregroundStyle(DSColor.textMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, DSSpacing.lg)

            hero()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: DSSpacing.sm) {
                actions()
            }
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.bottom, DSSpacing.sm)
    }

    private func iconPlate(_ icon: String, color: Color) -> some View {
        DSIcon(icon, size: 40)
            .foregroundStyle(color)
            .frame(width: 96, height: 96)
            .background(Circle().fill(DSColor.tile))
    }

    private func featureRow(_ icon: String, _ text: String) -> some View {
        HStack(spacing: DSSpacing.md) {
            DSIcon(icon, size: 20)
                .foregroundStyle(DSColor.brand)
                .frame(width: 43, height: 43)
                .background(RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous).fill(DSColor.tile))
            Text(text)
                .font(DSFont.body)
                .foregroundStyle(DSColor.textStrong)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func tip(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
            DSIcon("TablerCheck", size: 16)
                .foregroundStyle(DSColor.brand)
            Text(text)
                .font(DSFont.body)
                .foregroundStyle(DSColor.textStrong)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Creating animation

/// The photo, softly blurred and pulsing, with a scan line passing over it while the avatar generates.
private struct AvatarCreatingAnimation: View {
    let photo: UIImage?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(paused: reduceMotion)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let sweep = (time / 2.4).truncatingRemainder(dividingBy: 1)
                ZStack {
                    if let photo {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFit()
                            .blur(radius: 10)
                            .opacity(reduceMotion ? 0.6 : 0.55 + 0.15 * sin(time * 1.6))
                            .clipShape(RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous))
                    }

                    if !reduceMotion {
                        LinearGradient(
                            colors: [DSColor.brand.opacity(0), DSColor.brand.opacity(0.25), DSColor.brand.opacity(0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 80)
                        .overlay { Rectangle().fill(DSColor.brand.opacity(0.6)).frame(height: 1) }
                        .position(x: geometry.size.width / 2, y: geometry.size.height * sweep)
                        .allowsHitTesting(false)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Creating your avatar")
        .accessibilityIdentifier("onboarding.generating")
    }
}

// MARK: - Reveal

/// Loads the new avatar in like the reference video: a coarse pixel mosaic that refines step by step,
/// then a blur that sharpens, over a soft brand glow.
struct AvatarRevealImage: View {
    let image: UIImage

    /// Mosaic widths in pixels, coarse to fine.
    private static let mosaicSteps: [CGFloat] = [8, 14, 24, 40, 64]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mosaic: UIImage?
    @State private var blur: CGFloat = 18

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .blur(radius: blur)
            .overlay {
                if let mosaic {
                    Image(uiImage: mosaic)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .transition(.opacity)
                }
            }
            .background {
                Ellipse()
                    .fill(DSColor.brand.opacity(0.25))
                    .blur(radius: 40)
                    .padding(.top, DSSpacing.lg)
            }
            .accessibilityElement()
            .accessibilityLabel("Your avatar")
            .accessibilityIdentifier("onboarding.avatar")
            .task(id: ObjectIdentifier(image)) { await reveal() }
    }

    private func reveal() async {
        guard !reduceMotion else {
            blur = 0
            return
        }
        for width in Self.mosaicSteps {
            mosaic = Self.downsampled(image, width: width)
            try? await Task.sleep(for: .milliseconds(180))
            if Task.isCancelled { return }
        }
        withAnimation(.easeOut(duration: 0.35)) { mosaic = nil }
        withAnimation(.easeOut(duration: 1.0)) { blur = 0 }
    }

    /// A tiny copy of the image; drawn without interpolation it shows as square pixel blocks.
    private static func downsampled(_ image: UIImage, width: CGFloat) -> UIImage {
        let height = max(1, (width * image.size.height / max(image.size.width, 1)).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }
}

// MARK: - Previews

#Preview("Welcome") {
    AvatarOnboardingView(ownerId: "preview", creator: PreviewAvatarCreator(), onFinish: {})
}

#Preview("Change photo") {
    AvatarOnboardingView(
        ownerId: "preview",
        creator: PreviewAvatarCreator(failure: TryOnImageError.missingAPIKey),
        startsAtPhoto: true,
        onFinish: {},
        onClose: {}
    )
}
