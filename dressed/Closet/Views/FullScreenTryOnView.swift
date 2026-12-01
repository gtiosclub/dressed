import SwiftUI

/// Full-screen try-on: faces forward, shown head to toe, with nothing cropped.
/// Tap the shirt, pants or shoes on the avatar and the picker sheet slides up on that category.
/// While an outfit renders, `TryOnGeneratingOverlay` covers the figure.
///
/// Why it stays uncropped (AvatarView's framing, see AvatarScene):
/// - Height: at zoom 1 the figure fills 95% of the view height, feet to head. Zooming keeps the top
///   edge fixed and crops the feet, so this view always passes zoom 1 and has no zoom slider.
/// - Width: the camera is sized by height, so a narrow view crops the arms or skirt hems. The avatar
///   area is therefore never allowed to be narrower than `minAspect` (width / height).
/// - Facing: `allowsInteraction: false` turns off the drag-to-spin and double-tap gestures, so the
///   turntable stays at yaw 0 (facing front).
struct FullScreenTryOnView: View {
    @ObservedObject var model: OutfitStudioModel
    @Bindable var tryOn: TryOnEditorModel
    let items: [ClothingItem]
    let image: (ClothingItem) -> Image
    var uiImage: ((ClothingItem) -> UIImage?)?
    /// Saved outfits for the picker's Outfits tab; nil hides the tab.
    var outfits: PrototypeOutfitStore?
    /// Kept so existing call sites can still request the flat figure. This screen draws the fitted avatar.
    var use3D: Bool = true
    /// When true, the screen is the Avatar tab root and the close control is hidden.
    var isTabRoot: Bool = false

    @Environment(\.dismiss) private var dismiss
    @State private var picker: TryOnPickerTab?
    /// The outfit being generated. The picker shows it as selected until it is ready to wear.
    @State private var pendingWorn: [ClothingCategory: ClothingItem]?
    @State private var generationTask: Task<Void, Never>?
    /// Renders in progress for outfits that are already worn but not generated yet.
    @State private var wornGenerations = 0
    /// `isGenerating`, delayed so cached outfits do not flash the overlay.
    @State private var showsGenerating = false
    @State private var generatingSince = Date.distantPast
    /// The avatar as it looked when generation started, and the finished render to reveal.
    @State private var generatingFigure: UIImage?
    @State private var revealImage: UIImage?
    /// Closet "Try on outfit" playback: its own overlay, task, starting figure and finished render.
    @State private var closetPlayback: ClosetTryOnRequest?
    @State private var closetTask: Task<Void, Never>?
    @State private var closetFigure: UIImage?
    @State private var closetResult: UIImage?
    @State private var shareSnapshot: UIImage?
    @State private var showsAvatarPhotoFlow = false

  @State private var viewportScale: CGFloat = 1
  @State private var viewportScaleBase: CGFloat = 1
  @State private var viewportOffset: CGSize = .zero
  @State private var viewportOffsetBase: CGSize = .zero
  @State private var canvasHeight: CGFloat = 1
  @State private var canvasWidth: CGFloat = 1
  @State private var viewportSize: CGSize = .zero
  /// Last scale within an active pinch — used with focal-point offset math while scaling.
  @State private var pinchScaleLast: CGFloat = 1
  /// Pinch centroid in viewport coordinates (origin at viewport center), fixed for the active pinch.
  @State private var pinchAnchorInViewport: CGPoint = .zero
  @State private var pinchBeganForViewport = false
  /// Pinch / pan in progress — outfit tap zones must not steal touches.
  @State private var isViewportGestureActive = false

    /// Widest the figure gets is about 0.38 units (hands out to the sides, wide skirt hems); the view
    /// is 1/0.95 units tall. 0.40 leaves a little margin on top of that.
    private static let minAspect: CGFloat = 0.40
    private static let maxViewportScale: CGFloat = 3.5

    // MARK: - Tap zones

    /// A region of the avatar you can tap, and the closet category it changes.
    private enum Zone: CaseIterable, Identifiable {
        case hat, shirt, pants, shoes

        var id: Self { self }

        /// Closet categories this part of the body can wear.
        var categories: [ClothingCategory] {
            switch self {
            case .hat: return [.accessories]
            case .shirt: return [.tops, .outerwear]
            case .pants: return [.pants, .skirts, .dresses]
            case .shoes: return [.shoes]
            }
        }

        var category: ClothingCategory { categories[0] }

        func accepts(_ item: ClothingItem) -> Bool {
            switch self {
            case .hat: return item.category == .accessories && item.isHeadwearLike
            case .shirt:
                return categories.contains(item.category) || item.isScarfLike || item.isTorsoAccessoryLike
                    || item.category == .other
            case .pants: return [.pants, .skirts, .dresses].contains(item.category)
            case .shoes: return item.category == .shoes
            }
        }

        var singular: String {
            switch self {
            case .hat: return "Hat"
            case .shirt: return "Top"
            case .pants: return "Bottom"
            case .shoes: return "Shoes"
            }
        }

        var pickerTab: TryOnPickerTab {
            switch self {
            case .hat: return .accessories
            case .shirt: return .tops
            case .pants: return .bottoms
            case .shoes: return .shoes
            }
        }

        /// The body region an item is worn on.
        static func wearing(_ item: ClothingItem) -> Zone {
            if Zone.hat.accepts(item) { return .hat }
            if Zone.pants.accepts(item) { return .pants }
            if Zone.shoes.accepts(item) { return .shoes }
            return .shirt
        }

        /// Vertical extent of the generated figure, as a fraction of the canvas height from the top.
        var span: ClosedRange<CGFloat> {
            switch self {
            case .hat: return 0.03...0.22
            case .shirt: return 0.14...0.52
            case .pants: return 0.48...0.90
            case .shoes: return 0.86...1
            }
        }

        /// Width of the tap area as a fraction of the view width.
        var width: CGFloat {
            switch self {
            case .hat: return 0.52
            case .shirt: return 0.78
            case .pants: return 0.62
            case .shoes: return 0.46
            }
        }
    }

    private enum ZoomBodyRegion: String {
        case full = "Full outfit"
        case top = "Top"
        case torso = "Torso"
        case legs = "Legs"
        case feet = "Feet"

        /// Vertical band on the mini figure icon, as fractions of the figure canvas (head ≈ 0).
        var miniFigureHighlight: (x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat)? {
            switch self {
            case .full: return nil
            case .top: return (0.22, 0.02, 0.56, 0.20)
            case .torso: return (0.14, 0.18, 0.72, 0.34)
            case .legs: return (0.20, 0.50, 0.60, 0.36)
            case .feet: return (0.26, 0.84, 0.48, 0.14)
            }
        }
    }

    // MARK: - Body

    var body: some View {
        avatarArea
            .background(DSColor.background.ignoresSafeArea())
            // The figure's canvas paints opaque white, so the grid multiplies over it instead of sitting behind.
            .overlay {
                ZStack {
                    // A soft lilac glow behind the figure and a pool under the feet, for depth.
                    GeometryReader { geo in
                        RadialGradient(
                            colors: [DSColor.brand.opacity(0.30), DSColor.brand.opacity(0.10), .clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: geo.size.height * 0.42
                        )
                        .frame(width: geo.size.width * 1.3, height: geo.size.height * 0.9)
                        .position(x: geo.size.width / 2, y: geo.size.height * 0.46)
                        Ellipse()
                            .fill(DSColor.brand.opacity(0.28))
                            .frame(width: geo.size.width * 0.62, height: 26)
                            .blur(radius: 14)
                            .position(x: geo.size.width / 2, y: geo.size.height * 0.865)
                    }
                    FaintGrid()
                }
                .blendMode(.multiply)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
            .overlay {
                // Read from the model too, so the cover is already up on the frame the tab switches.
                if let request = model.pendingClosetTryOn ?? closetPlayback, tryOn.avatar != nil {
                    TryOnGeneratingOverlay(
                        closet: items,
                        look: Array(request.worn.values),
                        image: image,
                        figure: closetFigure,
                        result: closetResult,
                        figureSize: { Self.figureSize(in: $0) }
                    )
                    .id(request.id)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                } else if showsGenerating, showsFullOutfitGenerating, tryOn.avatar != nil {
                    TryOnGeneratingOverlay(
                        closet: items,
                        look: Array((pendingWorn ?? model.worn).values),
                        image: image,
                        figure: generatingFigure,
                        result: revealImage,
                        figureSize: { Self.figureSize(in: $0) }
                    )
                    .transition(.opacity)
                }
            }
            .overlay { noAvatarState }
            .overlay(alignment: .topLeading) {
                if !isTabRoot {
                    closeButton
                }
            }
            .overlay(alignment: .topLeading) { failureBanner }
            .overlay(alignment: .topTrailing) { topZoomRegionBadge }
            .overlay(alignment: .bottom) { bottomToolBar }
            .animation(.easeInOut(duration: 0.3), value: showsGenerating)
            .animation(.snappy, value: viewportScale)
            .task(id: "\(tryOn.avatar?.id ?? "")|\(wornSignature)") {
                guard !isTabRoot || !model.worn.isEmpty else { return }
                await refreshTryOnForFullScreen()
                await generateWornIfNeeded()
                refreshShareSnapshot()
            }
            .task(id: model.pendingClosetTryOn?.id) { startClosetTryOn() }
            .task(id: showsFullOutfitGenerating) { await updateGeneratingOverlay() }
            // Undo, redo or a pick from elsewhere replaces whatever was still generating.
            // The closet playback putting its own outfit on is not such a change.
            .onChange(of: wornSignature) { _, new in
                if let closetPlayback, Self.signature(of: closetPlayback.worn) == new { return }
                cancelGeneration()
            }
            .fullScreenCover(item: $picker) { tab in
                TryOnPickerSheet(
                    initialTab: tab,
                    model: model,
                    pendingWorn: pendingWorn,
                    items: items,
                    outfits: outfits,
                    image: image,
                    onPickItem: pick,
                    onPickOutfit: pick,
                    onClose: { setPicker(nil) }
                )
                .presentationBackground(.clear)
            }
            .onChange(of: model.canUndo) { _, _ in refreshShareSnapshot() }
            .onChange(of: model.canRedo) { _, _ in refreshShareSnapshot() }
            .fullScreenCover(isPresented: $showsAvatarPhotoFlow, onDismiss: {
                // The flow saves a new avatar as soon as it is generated, even if the user then closes it.
                Task {
                    await tryOn.reload()
                    await refreshTryOnForFullScreen()
                    refreshShareSnapshot()
                }
            }) {
                AvatarOnboardingView(
                    ownerId: tryOn.closetOwnerId,
                    creator: AvatarOnboardingStore.creator(ownerId: tryOn.closetOwnerId),
                    startsAtPhoto: true,
                    onFinish: { showsAvatarPhotoFlow = false },
                    onClose: { showsAvatarPhotoFlow = false }
                )
            }
    }

    @ViewBuilder
    private var noAvatarState: some View {
        if tryOn.avatar == nil {
            if tryOn.isBusy {
                TryOnGeneratingOverlay(title: "Creating your avatar")
            } else {
                DSEmptyState(
                    icon: "TablerUser",
                    title: "No avatar yet",
                    message: "Take a full-body photo to create the avatar you try outfits on.",
                    actionTitle: "Create Avatar"
                ) {
                    showsAvatarPhotoFlow = true
                }
                .accessibilityIdentifier("tryon.createAvatar")
            }
        }
    }

    private var wornSignature: String { Self.signature(of: model.worn) }

    private static func signature(of worn: [ClothingCategory: ClothingItem]) -> String {
        worn
            .map { "\($0.key.rawValue):\($0.value.id)" }
            .sorted()
            .joined(separator: "|")
    }

    private var itemIDs: Set<String> { Set(items.map(\.id)) }

    /// Matches studio try-on: sync worn slots, hydrate body-part refs, render one aligned outfit composite, then draw.
    private func refreshTryOnForFullScreen() async {
        let photos = Dictionary(
            uniqueKeysWithValues: items.compactMap { item -> (String, UIImage)? in
                guard let photo = photo(for: item) else { return nil }
                return (item.id, photo)
            }
        )
        let coordinator = GarmentBodyPartCoordinator.shared(for: tryOn.closetOwnerId)
        coordinator.registerCachedBodyParts(items: items, tryOn: tryOn)
        coordinator.backfill(items: items, photos: photos)
        await tryOn.hydrateWornBodyPartsFromCache(worn: model.worn)
        tryOn.syncWornItems(
            worn: model.worn,
            closet: items,
            uiImage: { photo(for: $0) ?? uiImage?($0) },
            avatarSource: TryOnBitmap.neutralFigure()
        )
        await tryOn.awaitBodyPartCompositeIdle()
    }

    private var closeButton: some View {
        DSCloseButton { dismiss() }
            .padding(.leading, DSSpacing.lg)
            .padding(.top, DSSpacing.sm)
    }


    @ViewBuilder
    private var failureBanner: some View {
        if let message = tryOn.message, !message.isEmpty {
            HStack(alignment: .top, spacing: DSSpacing.sm) {
                DSIcon("TablerAlertTriangle", size: 16)
                    .foregroundStyle(DSColor.destructive)
                Text(message)
                    .font(DSFont.button)
                    .foregroundStyle(DSColor.textStrong)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { tryOn.message = nil } label: {
                    DSIcon("TablerX", size: 16).foregroundStyle(DSColor.iconMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(DSSpacing.md)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
            .padding(.leading, isTabRoot ? DSSpacing.lg : DSSpacing.lg + 50 + DSSpacing.sm)
            // Leaves room for the 43 pt buttons on the right.
            .padding(.trailing, DSSpacing.lg)
            .padding(.top, DSSpacing.sm)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("tryon.error")
        }
    }

    private var avatarPhotoButton: some View {
        Button { showsAvatarPhotoFlow = true } label: {
            DSIcon("TablerUserCircle", size: 22)
                .foregroundStyle(DSColor.iconMuted)
                .frame(width: 43, height: 43)
                .background(.thinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Change avatar photo")
        .accessibilityIdentifier("tryon.avatarPhoto")
    }

    @ViewBuilder
    private var shareButton: some View {
        if let snapshot = shareSnapshot {
            ShareLink(
                item: Image(uiImage: snapshot),
                preview: SharePreview("My outfit", image: Image(uiImage: snapshot))
            ) {
                DSIcon("TablerUpload", size: 22)
                    .foregroundStyle(DSColor.iconMuted)
                    .frame(width: 43, height: 43)
                    .background(.thinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Share outfit")
            .accessibilityIdentifier("tryon.share")
        } else {
            Button(action: refreshShareSnapshot) {
                DSIcon("TablerUpload", size: 22)
                    .foregroundStyle(DSColor.iconMuted)
                    .frame(width: 43, height: 43)
                    .background(.thinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(true)
            .opacity(0.45)
            .accessibilityLabel("Share outfit")
            .accessibilityIdentifier("tryon.share")
        }
    }

    private func zoomRegionMiniFigure(_ region: ZoomBodyRegion) -> some View {
        let canvas = CGSize(width: 22, height: 34)
        return ZStack(alignment: .topLeading) {
            DSIcon("TablerMan", size: 26)
                .foregroundStyle(DSColor.iconMuted.opacity(0.9))
                .frame(width: canvas.width, height: canvas.height)

            if let band = region.miniFigureHighlight {
                let rect = RoundedRectangle(cornerRadius: 2, style: .continuous)
                rect
                    .fill(DSColor.brand.opacity(0.22))
                    .overlay(rect.stroke(DSColor.brand, lineWidth: 1.25))
                    .frame(width: band.width * canvas.width, height: band.height * canvas.height)
                    .offset(x: band.x * canvas.width, y: band.y * canvas.height)
            }
        }
        .padding(DSSpacing.xs)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
        .accessibilityIdentifier("tryon.zoom-region")
        .accessibilityLabel("Zoomed in, showing \(region.rawValue)")
    }

    @ViewBuilder
    private var topZoomRegionBadge: some View {
        if tryOn.avatar != nil, displayedZoomRegion != .full {
            zoomRegionMiniFigure(displayedZoomRegion)
                .padding(.trailing, DSSpacing.lg)
                .padding(.top, DSSpacing.sm)
        }
    }

    private var bottomToolBar: some View {
        HStack(alignment: .center, spacing: DSSpacing.sm) {
            OutfitUndoRedoButtons(
                canUndo: model.canUndo,
                canRedo: model.canRedo,
                undo: { model.undo(available: itemIDs) },
                redo: { model.redo(available: itemIDs) }
            )
            Spacer(minLength: DSSpacing.sm)
            if isTabRoot {
                avatarPhotoButton
            }
            shareButton
        }
        .padding(.horizontal, DSSpacing.sm)
        .padding(.bottom, DSSpacing.sm)
    }

    private var displayedZoomRegion: ZoomBodyRegion {
        guard viewportScale > 1.05, canvasHeight > 1 else { return .full }
        let y = figureNormalizedYAtViewportCenter
        if y < 0.14 { return .top }
        if y < 0.40 { return .torso }
        if y < 0.72 { return .legs }
        if y > 0.88 { return .feet }
        return .torso
    }

    private func viewportAnchor(from startLocation: CGPoint) -> CGPoint {
        CGPoint(
            x: startLocation.x - viewportSize.width / 2,
            y: startLocation.y - viewportSize.height / 2
        )
    }

    /// Keeps the point under `anchor` fixed on screen while scale moves from `fromScale` to `toScale`.
    private func offsetPinchingAt(anchor: CGPoint, fromScale: CGFloat, toScale: CGFloat, offset: CGSize) -> CGSize {
        guard fromScale > 0.001 else { return offset }
        let ratio = toScale / fromScale
        return CGSize(
            width: anchor.x * (1 - ratio) + offset.width * ratio,
            height: anchor.y * (1 - ratio) + offset.height * ratio
        )
    }

    /// 0 = figure head, 1 = feet — at the center of the visible viewport.
    private var figureNormalizedYAtViewportCenter: CGFloat {
        guard canvasHeight > 0, viewportScale > 1 else { return 0.5 }
        let scaledHeight = canvasHeight * viewportScale
        // Positive offset moves the figure down, revealing higher parts (lower normalized Y).
        let y = 0.5 - viewportOffset.height / scaledHeight
        return min(max(y, 0), 1)
    }

    private func clampedOffset(_ offset: CGSize, scale: CGFloat) -> CGSize {
        guard scale > 1.02, canvasWidth > 0, canvasHeight > 0, viewportSize.width > 0 else {
            return .zero
        }
        let excessW = max(0, canvasWidth * scale - viewportSize.width) / 2
        let excessH = max(0, canvasHeight * scale - viewportSize.height) / 2
        return CGSize(
            width: min(max(offset.width, -excessW), excessW),
            height: min(max(offset.height, -excessH), excessH)
        )
    }

    // MARK: - Avatar and tap zones

    private var avatarArea: some View {
        GeometryReader { geo in
            // The canvas keeps its shape; in a tall area its empty side margins run off screen.
            let size = Self.figureSize(in: geo.size)
            let height = size.height

            ZStack {
                TryOnFittedFigure(model: tryOn)
                    .allowsHitTesting(false)

                if tryOn.avatar != nil, outfitZonesAcceptTouches {
                    ForEach(Zone.allCases) { zone in
                        zoneButton(zone, in: size)
                    }
                }
            }
            .scaleEffect(viewportScale)
            .offset(viewportOffset)
            .contentShape(Rectangle())
            .highPriorityGesture(viewportMagnification)
            .simultaneousGesture(viewportPan, including: .subviews)
            .frame(width: size.width, height: size.height)
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                canvasHeight = height
                canvasWidth = size.width
                viewportSize = geo.size
            }
            .onChange(of: height) { _, newHeight in canvasHeight = newHeight }
            .onChange(of: size.width) { _, w in canvasWidth = w }
            .onChange(of: geo.size) { _, newSize in viewportSize = newSize }
        }
    }

    /// Tap-to-change-outfit zones only at full-body zoom; pinch/pan take over when zoomed or active.
    private var outfitZonesAcceptTouches: Bool {
        !isViewportGestureActive && viewportScale <= 1.02 && picker == nil
    }

    private var viewportMagnification: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                isViewportGestureActive = true
                if !pinchBeganForViewport {
                    pinchAnchorInViewport = viewportAnchor(from: value.startLocation)
                    pinchBeganForViewport = true
                }
                let next = min(max(viewportScaleBase * value.magnification, 1), Self.maxViewportScale)
                let previous = pinchScaleLast > 0 ? pinchScaleLast : viewportScaleBase
                if abs(next - previous) > 0.0001 {
                    viewportOffset = offsetPinchingAt(
                        anchor: pinchAnchorInViewport,
                        fromScale: previous,
                        toScale: next,
                        offset: viewportOffset
                    )
                }
                pinchScaleLast = next
                viewportScale = next
                viewportOffset = clampedOffset(viewportOffset, scale: next)
            }
            .onEnded { _ in
                viewportScaleBase = viewportScale
                pinchScaleLast = viewportScale
                viewportOffset = clampedOffset(viewportOffset, scale: viewportScale)
                viewportOffsetBase = viewportOffset
                pinchAnchorInViewport = .zero
                pinchBeganForViewport = false
                if viewportScale < 1.02 {
                    withAnimation(.interactiveSpring(duration: 0.35, extraBounce: 0.12)) {
                        viewportScale = 1
                        viewportScaleBase = 1
                        pinchScaleLast = 1
                        viewportOffset = .zero
                        viewportOffsetBase = .zero
                    }
                }
                isViewportGestureActive = false
            }
    }

    private var viewportPan: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard viewportScale > 1.02 else { return }
                isViewportGestureActive = true
                let raw = CGSize(
                    width: viewportOffsetBase.width + value.translation.width,
                    height: viewportOffsetBase.height + value.translation.height
                )
                viewportOffset = clampedOffset(raw, scale: viewportScale)
            }
            .onEnded { _ in
                viewportOffset = clampedOffset(viewportOffset, scale: viewportScale)
                viewportOffsetBase = viewportOffset
                isViewportGestureActive = false
            }
    }

    /// The invisible tap area over one part of the body.
    private func zoneButton(_ zone: Zone, in size: CGSize) -> some View {
        let top = zone.span.lowerBound * size.height
        let bottom = zone.span.upperBound * size.height

        return Button {
            setPicker(zone.pickerTab)
        } label: {
            Color.clear.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: zone.width * size.width, height: max(bottom - top, 44))
        .position(x: size.width / 2, y: (top + bottom) / 2)
        .accessibilityLabel("Change \(zone.singular)")
    }

    // MARK: - Picker

    /// The sheet animates itself, so the cover that hosts it appears and disappears without animation.
    private func setPicker(_ tab: TryOnPickerTab?) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { picker = tab }
    }

    // MARK: - Generation

    private var activeCacheGarmentIds: [String] {
        TryOnEditorModel.alignedCacheGarmentIds(from: pendingWorn ?? model.worn)
    }

    /// Full sparkle transition only for saved-outfit / closet full-combo apply (see `wearWhenReady`).
    private var showsFullOutfitGenerating: Bool {
        pendingWorn != nil || wornGenerations > 0
    }

    /// Shows the overlay for renders that take a while, then reveals the result before removing it.
    private func updateGeneratingOverlay() async {
        if showsFullOutfitGenerating {
            revealImage = nil
            guard !showsGenerating else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            generatingFigure = currentFigureImage()
            generatingSince = Date()
            showsGenerating = true
        } else if showsGenerating {
            // A render often queues its next job a moment after the last one ends.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            // Quick cache loads and failures just fade out.
            if tryOn.message == nil, Date().timeIntervalSince(generatingSince) > 2,
               let finished = currentFigureImage() {
                revealImage = finished
                let revealAt = max(Date(), generatingSince.addingTimeInterval(TryOnGeneratingOverlay.introDuration))
                let end = revealAt.addingTimeInterval(
                    TryOnGeneratingOverlay.revealDuration + TryOnGeneratingOverlay.holdDuration
                )
                try? await Task.sleep(for: .seconds(max(end.timeIntervalSinceNow, 0)))
                guard !Task.isCancelled else { return }
            }
            showsGenerating = false
            revealImage = nil
        }
    }

    /// The image the canvas is drawing: the active outfit render, otherwise the bare avatar.
    private func currentFigureImage() -> UIImage? {
        let active = tryOn.draft.flatMap { $0.compositeDisplayActive ? $0.compositeImagePath : nil }
        guard let path = active ?? tryOn.avatar?.canonicalImagePath else { return nil }
        return UIImage(contentsOfFile: tryOn.root.appendingPathComponent(path).path)
    }

    private static func figureSize(in area: CGSize) -> CGSize {
        let height = min(area.height, area.width / minAspect)
        return CGSize(width: height * TryOnCanvas.canonical.aspectRatio, height: height)
    }

    private func cancelGeneration() {
        generationTask?.cancel()
        generationTask = nil
        pendingWorn = nil
        if closetPlayback != nil { finishClosetTryOn() }
    }

    /// Runs `apply` straight away when `proposed` is already rendered; otherwise generates it first.
    /// With `base`, only the changed region is redrawn and the rest of the on-screen outfit is kept.
    private func wearWhenReady(
        _ proposed: [ClothingCategory: ClothingItem],
        base: AlignedOutfitSwapBase? = nil,
        apply: @escaping () -> Void
    ) {
        cancelGeneration()
        let ids = TryOnEditorModel.alignedCacheGarmentIds(from: proposed)
        guard tryOn.avatar != nil, !tryOn.canApplyAlignedCombo(garmentIds: ids) else {
            apply()
            return
        }
        tryOn.message = nil
        tryOn.activity = "Generating outfit…"
        pendingWorn = proposed
        generationTask = Task {
            let failure = await generate(ids, base: base)
            guard !Task.isCancelled else { return }
            pendingWorn = nil
            if tryOn.activity == "Generating outfit…" { tryOn.activity = nil }
            if let failure {
                tryOn.message = failure
            } else {
                apply()
            }
        }
    }

    /// Closet "Try on outfit" always plays the full animation, even when the look is cached:
    /// pieces spin past, the chosen ones merge into a blurred figure, then the outfit sharpens in.
    /// The overlay covers the avatar from the first frame, so the outfit is put on underneath it.
    /// A cached outfit takes about `TryOnGeneratingOverlay.cachedPlaybackDuration`; an uncached
    /// one waits in the blurred stage until its render is ready.
    private func startClosetTryOn() {
        guard let request = model.pendingClosetTryOn else { return }
        cancelGeneration()
        model.clearPendingClosetTryOn()
        guard tryOn.avatar != nil else {
            model.worn = request.worn
            return
        }
        tryOn.message = nil
        closetPlayback = request
        closetFigure = currentFigureImage()
        closetResult = nil
        let started = Date()
        closetTask = Task {
            let ids = TryOnEditorModel.alignedCacheGarmentIds(from: request.worn)
            if needsAlignedOutfitGeneration(garmentIds: ids), let failure = await generate(ids) {
                guard !Task.isCancelled else { return }
                tryOn.message = failure
                finishClosetTryOn()
                return
            }
            guard !Task.isCancelled else { return }
            model.worn = request.worn
            // The outfit fewer than two pieces has no render of its own; draw what the avatar shows.
            var result = tryOn.alignedOutfitImage(garmentIds: ids)
            if result == nil {
                try? await Task.sleep(for: .milliseconds(150))
                result = currentFigureImage()
            }
            guard !Task.isCancelled else { return }
            closetResult = result
            let revealAt = max(Date(), started.addingTimeInterval(TryOnGeneratingOverlay.introDuration))
            let end = revealAt.addingTimeInterval(TryOnGeneratingOverlay.revealDuration + TryOnGeneratingOverlay.holdDuration)
            try? await Task.sleep(for: .seconds(max(end.timeIntervalSinceNow, 0)))
            guard !Task.isCancelled else { return }
            finishClosetTryOn()
            refreshShareSnapshot()
        }
    }

    private func finishClosetTryOn() {
        closetTask?.cancel()
        closetTask = nil
        withAnimation(.easeOut(duration: 0.35)) { closetPlayback = nil }
        closetFigure = nil
        closetResult = nil
    }

    /// Covers outfits worn without a render, such as a single piece tried on from the closet.
    private func generateWornIfNeeded() async {
        guard tryOn.avatar != nil, tryOn.draft != nil, pendingWorn == nil else { return }
        let worn = model.worn
        let ids = TryOnEditorModel.alignedCacheGarmentIds(from: worn)
        guard needsAlignedOutfitGeneration(garmentIds: ids) else { return }
        tryOn.updateAlignedCacheContext(closet: items) { id in
            guard let item = items.first(where: { $0.id == id }) else { return nil }
            return photo(for: item)
        }
        wornGenerations += 1
        defer { wornGenerations -= 1 }
        let failure = await generate(ids)
        guard !Task.isCancelled else { return }
        if let failure {
            tryOn.message = failure
        } else {
            await refreshTryOnForFullScreen()
        }
    }

    /// Multi-piece combo missing from L1; single-piece or cached combos stay quiet.
    private func needsAlignedOutfitGeneration(garmentIds: [String]) -> Bool {
        guard tryOn.avatar != nil else { return false }
        guard garmentIds.count >= 2 else { return false }
        return !tryOn.canApplyAlignedCombo(garmentIds: garmentIds)
    }

    private func generate(_ ids: [String], base: AlignedOutfitSwapBase? = nil) async -> String? {
        tryOn.updateAlignedCacheContext(closet: items) { id in
            guard let item = items.first(where: { $0.id == id }) else { return nil }
            return photo(for: item)
        }
        let failure = await AlignedOutfitPrefetchCoordinator.shared(for: tryOn.closetOwnerId).generate(
            garmentIds: ids,
            closet: items,
            resolvePhoto: { id in
                guard let item = items.first(where: { $0.id == id }) else { return nil }
                return photo(for: item)
            },
            base: base
        )
        tryOn.reconcileOutfitCompositeIfNeeded()
        return failure
    }

    private func wornItem(in zone: Zone) -> ClothingItem? {
        switch zone {
        case .hat:
            if let item = model.worn[.accessories], item.isHeadwearLike { return item }
            return nil
        case .shirt:
            if let scarf = model.worn[.accessories], scarf.isScarfLike { return scarf }
            if let jewelry = model.worn[.accessories], jewelry.isTorsoAccessoryLike { return jewelry }
            return zone.categories.compactMap { model.worn[$0] }.first
        default:
            return zone.categories.compactMap { model.worn[$0] }.first
        }
    }

    private func photo(for item: ClothingItem) -> UIImage? {
        if let image = uiImage?(item) { return image }
        if item.imagePath.hasPrefix("/") { return UIImage(contentsOfFile: item.imagePath) }
        return nil
    }

    private func clear(_ zone: Zone) {
        model.withoutWornHistory { clearUnbatched(zone) }
    }

    /// `model.worn` as it will be after `clear(zone)`.
    private func wornAfterClearing(_ zone: Zone) -> [ClothingCategory: ClothingItem] {
        var worn = model.worn
        switch zone {
        case .hat:
            if worn[.accessories]?.isHeadwearLike == true { worn[.accessories] = nil }
        case .shirt:
            for category in zone.categories { worn[category] = nil }
            if let accessory = worn[.accessories], accessory.isScarfLike || accessory.isTorsoAccessoryLike {
                worn[.accessories] = nil
            }
        default:
            for category in zone.categories { worn[category] = nil }
        }
        return worn
    }

    private func clearUnbatched(_ zone: Zone) {
        switch zone {
        case .hat:
            if let worn = model.worn[.accessories], worn.isHeadwearLike {
                tryOn.takeOff(itemID: worn.id, category: .accessories)
                model.worn[.accessories] = nil
            }
        case .shirt:
            for category in zone.categories {
                if let worn = model.worn[category] {
                    tryOn.takeOff(itemID: worn.id, category: category)
                }
                model.worn[category] = nil
            }
            if let scarf = model.worn[.accessories], scarf.isScarfLike {
                tryOn.takeOff(itemID: scarf.id, category: .accessories)
                model.worn[.accessories] = nil
            }
            if let jewelry = model.worn[.accessories], jewelry.isTorsoAccessoryLike {
                tryOn.takeOff(itemID: jewelry.id, category: .accessories)
                model.worn[.accessories] = nil
            }
        default:
            for category in zone.categories {
                if let worn = model.worn[category] {
                    tryOn.takeOff(itemID: worn.id, category: category)
                }
                model.worn[category] = nil
            }
        }
    }

    /// The on-screen render, only when it shows exactly the pieces being worn; a stale render would
    /// carry its other pieces into the new outfit.
    private func swapBaseMatchingWorn() -> AlignedOutfitSwapBase? {
        guard let base = tryOn.alignedOutfitSwapBase() else { return nil }
        let worn = TryOnEditorModel.alignedCacheGarmentIds(from: model.worn)
        guard Set(base.garmentIds) == Set(worn) else {
            DebugLog.log("[TryOn] swap base skipped: on-screen render \(base.garmentIds) != worn \(worn); full render instead")
            return nil
        }
        return base
    }

    /// Wears a piece, or takes it off when it is already on.
    private func pick(_ item: ClothingItem) {
        let zone = Zone.wearing(item)
        let category = zone.categories.contains(item.category) ? item.category : zone.category
        let base = swapBaseMatchingWorn()
        if model.worn[category]?.id == item.id {
            cancelGeneration()
            let proposed = wornAfterClearing(zone)
            if needsAlignedOutfitGeneration(garmentIds: TryOnEditorModel.alignedCacheGarmentIds(from: proposed)) {
                wearWhenReady(proposed, base: base) { clear(zone) }
            } else {
                clear(zone)
            }
            return
        }
        var placed = item
        placed.category = category
        var proposed = model.worn
        for covered in zone.categories { proposed[covered] = nil }
        proposed[category] = placed
        cancelGeneration()
        let ids = TryOnEditorModel.alignedCacheGarmentIds(from: proposed)
        tryOn.updateAlignedCacheContext(closet: items) { id in
            guard let item = items.first(where: { $0.id == id }) else { return nil }
            return photo(for: item)
        }
        if needsAlignedOutfitGeneration(garmentIds: ids) {
            wearWhenReady(proposed, base: base) { wear(placed, in: zone) }
        } else {
            wear(placed, in: zone)
        }
    }

    private func pick(_ outfit: Outfit) {
        var proposed: [ClothingCategory: ClothingItem] = [:]
        for placement in outfit.placements {
            if let item = items.first(where: { $0.id == placement.itemId }) { proposed[item.category] = item }
        }
        guard !proposed.isEmpty else { return }
        wearWhenReady(proposed) { model.worn = proposed }
    }

    private func wear(_ placed: ClothingItem, in zone: Zone) {
        let category = placed.category
        model.withoutWornHistory {
            clearUnbatched(zone)
            model.worn[category] = placed
        }
        guard let template = TryOnTemplateID.suggested(for: category),
              let photo = photo(for: placed) else { return }
        if TryOnVersions.bodyPartTileCompositingEnabled {
            tryOn.wearFromCloset(
                item: placed,
                template: template,
                image: photo,
                avatarSource: TryOnBitmap.neutralFigure()
            )
        } else {
            tryOn.wearForAlignedOutfit(
                item: placed,
                template: template,
                image: photo,
                avatarSource: TryOnBitmap.neutralFigure()
            )
        }
    }

    private func refreshShareSnapshot() {
        shareSnapshot = renderOutfitShareImage()
    }

  private func renderOutfitShareImage() -> UIImage? {
        if let draft = tryOn.draft,
           draft.compositeDisplayActive,
           let relative = draft.compositeImagePath {
            let url = tryOn.root.appendingPathComponent(relative)
            if let composite = UIImage(contentsOfFile: url.path) {
                return composite
            }
        }
        let renderer = ImageRenderer(
            content: AvatarView(
                look: model.look,
                worn: model.worn,
                image: image,
                uiImage: uiImage,
                use3D: false
            )
            .frame(width: 320, height: 480)
        )
        renderer.scale = 3
        return renderer.uiImage
    }
}

#Preview {
    FullScreenTryOnView(
        model: OutfitStudioModel(),
        tryOn: TryOnEditorModel(ownerId: "preview"),
        items: ClothingItem.previewSamples,
        image: { _ in Image("TablerPhoto") }
    )
}

/// A hairline grid so the empty space around the avatar does not read as blank.
private struct FaintGrid: View {
    var spacing: CGFloat = 32

    var body: some View {
        Canvas { context, size in
            var lines = Path()
            for x in stride(from: 0, through: size.width, by: spacing) {
                lines.move(to: CGPoint(x: x, y: 0))
                lines.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: 0, through: size.height, by: spacing) {
                lines.move(to: CGPoint(x: 0, y: y))
                lines.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(lines, with: .color(.black.opacity(0.09)), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
