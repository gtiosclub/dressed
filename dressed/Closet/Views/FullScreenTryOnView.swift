import SwiftUI

/// Full-screen try-on: faces forward, shown head to toe, with nothing cropped.
/// Tap the shirt, pants or shoes on the avatar (or the chip beside it) and a scrollable picker pops up
/// for that piece.
///
/// Why it stays uncropped (AvatarView's framing, see AvatarScene):
/// - Height: at zoom 1 the figure fills 95% of the view height, feet to head. Zooming keeps the top
///   edge fixed and crops the feet, so this view always passes zoom 1 and has no zoom slider.
/// - Width: the camera is sized by height, so a narrow view crops the arms or skirt hems. The avatar
///   area is therefore never allowed to be narrower than `minAspect` (width / height).
/// - Facing: `allowsInteraction: false` turns off the drag-to-spin and double-tap gestures, so the
///   turntable stays at yaw 0 (facing front).
/// - Overlap: the picker appears at the opposite end of the screen from the piece being changed
///   (shirt -> bottom, pants and shoes -> top), so it never covers what you are editing.
struct FullScreenTryOnView: View {
    @ObservedObject var model: OutfitStudioModel
    @Bindable var tryOn: TryOnEditorModel
    let items: [ClothingItem]
    let image: (ClothingItem) -> Image
    var uiImage: ((ClothingItem) -> UIImage?)?
    /// Kept so existing call sites can still request the flat figure. This screen draws the fitted avatar.
    var use3D: Bool = true
    /// When true, the screen is the Avatar tab root and the close control is hidden.
    var isTabRoot: Bool = false

    @Environment(\.dismiss) private var dismiss
    @State private var selectedZone: Zone?
    @State private var shareSnapshot: UIImage?
    @State private var showsAvatarPhotoFlow = false

  @State private var viewportScale: CGFloat = 1
  @State private var viewportScaleBase: CGFloat = 1
  @State private var viewportOffset: CGSize = .zero
  @State private var viewportOffsetBase: CGSize = .zero
  @State private var canvasHeight: CGFloat = 1
  @State private var canvasWidth: CGFloat = 1
  @State private var viewportSize: CGSize = .zero
  /// Last scale within an active pinch — keeps zoom roughly centered while scaling.
  @State private var pinchScaleLast: CGFloat = 1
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

        var plural: String {
            switch self {
            case .hat: return "Hats"
            case .shirt: return "Tops"
            case .pants: return "Bottoms"
            case .shoes: return "Shoes"
            }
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

        /// Pants and shoes are low on the screen, so their picker goes at the top (and vice versa).
        var panelAtTop: Bool { self != .shirt }
    }

    private enum ZoomBodyRegion: String {
        case full = "Full outfit"
        case top = "Top"
        case torso = "Torso"
        case legs = "Legs"
        case feet = "Feet"
    }

    // MARK: - Body

    var body: some View {
        avatarArea
            .background(DSColor.background.ignoresSafeArea())
            .overlay { noAvatarState }
            .overlay {
                if let zone = selectedZone {
                    panel(for: zone)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: zone.panelAtTop ? .top : .bottom)
                        .padding(.top, zone.panelAtTop ? 72 : 0)
                        .padding(.bottom, zone.panelAtTop ? 0 : DSSpacing.sm)
                        .transition(.move(edge: zone.panelAtTop ? .top : .bottom).combined(with: .opacity))
                }
            }
            .overlay(alignment: .topLeading) {
                if !isTabRoot {
                    closeButton
                }
            }
            .overlay(alignment: .topLeading) { failureBanner }
            .overlay(alignment: .top) {
                AlignedOutfitGeneratingBanner(
                    ownerId: tryOn.closetOwnerId,
                    garmentIds: alignedStudioGarmentIds,
                    activity: tryOn.activity,
                    isTabRoot: isTabRoot
                )
            }
            .overlay(alignment: .bottom) { bottomToolBar }
            .onReceive(NotificationCenter.default.publisher(for: .alignedOutfitCacheReady)) { notification in
                guard let userId = notification.userInfo?[AlignedOutfitCacheRequest.ownerIdKey] as? String,
                      userId == tryOn.closetOwnerId else { return }
                tryOn.reconcileOutfitCompositeIfNeeded()
            }
            .animation(.snappy, value: selectedZone)
            .animation(.snappy, value: viewportScale)
            .task(id: tryOn.closetOwnerId) {
                guard isTabRoot else { return }
                let hydrated = await AlignedOutfitCloudCache.reinstallHydrateFromL2OncePerSession(
                    ownerId: tryOn.closetOwnerId,
                    reason: "avatar-tab"
                )
                if hydrated > 0 {
                    await tryOn.reload()
                    tryOn.reconcileOutfitCompositeIfNeeded()
                }
            }
            .task(id: wornSignature) {
                await refreshTryOnForFullScreen()
                refreshShareSnapshot()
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
                VStack(spacing: DSSpacing.md) {
                    ProgressView()
                    Text("Creating your avatar")
                        .font(DSFont.body)
                        .foregroundStyle(DSColor.textMuted)
                }
                .accessibilityElement(children: .combine)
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

    private var wornSignature: String {
        model.worn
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


    private var alignedStudioGarmentIds: [String] {
        TryOnEditorModel.alignedCacheGarmentIds(from: model.worn)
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

    private func zoomRegionBadge(_ region: ZoomBodyRegion) -> some View {
        HStack(spacing: DSSpacing.xs) {
            DSIcon("TablerArrowsDiagonalMinimize2", size: 14)
            Text(region.rawValue)
                .font(DSFont.badge.weight(.semibold))
        }
        .foregroundStyle(DSColor.textStrong)
        .padding(.horizontal, DSSpacing.sm)
        .padding(.vertical, DSSpacing.xs)
        .background(.thinMaterial, in: Capsule())
        .accessibilityIdentifier("tryon.zoom-region")
        .accessibilityLabel("Zoomed in, showing \(region.rawValue)")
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
            if let region = zoomRegionLabel {
                zoomRegionBadge(region)
            }
            if isTabRoot {
                avatarPhotoButton
            }
            shareButton
        }
        .padding(.horizontal, DSSpacing.sm)
        .padding(.bottom, DSSpacing.sm)
    }

    private var zoomRegionLabel: ZoomBodyRegion? {
        guard viewportScale > 1.05, canvasHeight > 1 else { return nil }
        let y = figureNormalizedYAtViewportCenter
        if y < 0.14 { return .top }
        if y < 0.40 { return .torso }
        if y < 0.72 { return .legs }
        if y > 0.88 { return .feet }
        return .torso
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
            let height = min(geo.size.height, geo.size.width / Self.minAspect)
            let size = CGSize(width: geo.size.width, height: height)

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
            .simultaneousGesture(viewportPan)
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
        !isViewportGestureActive && viewportScale <= 1.02 && selectedZone == nil
    }

    private var viewportMagnification: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                isViewportGestureActive = true
                let next = min(max(viewportScaleBase * value, 1), Self.maxViewportScale)
                let previous = pinchScaleLast > 0 ? pinchScaleLast : viewportScale
                if previous > 1.001, next != previous {
                    let ratio = next / previous
                    viewportOffset = CGSize(
                        width: viewportOffset.width * ratio,
                        height: viewportOffset.height * ratio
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

    private func toggle(_ zone: Zone) {
        selectedZone = selectedZone == zone ? nil : zone
    }

    /// The invisible tap area over one part of the body. It lights up while its picker is open.
    private func zoneButton(_ zone: Zone, in size: CGSize) -> some View {
        let top = zone.span.lowerBound * size.height
        let bottom = zone.span.upperBound * size.height
        let isSelected = selectedZone == zone

        return Button {
            toggle(zone)
        } label: {
            RoundedRectangle(cornerRadius: DSRadius.md)
                .fill(isSelected ? DSColor.brand.opacity(0.14) : Color.clear)
                .overlay {
                    RoundedRectangle(cornerRadius: DSRadius.md)
                        .strokeBorder(
                            isSelected ? DSColor.brand : Color.clear,
                            style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                        )
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: zone.width * size.width, height: max(bottom - top, 44))
        .position(x: size.width / 2, y: (top + bottom) / 2)
        .accessibilityLabel("Change \(zone.singular)")
    }

    // MARK: - Picker

    private func panel(for zone: Zone) -> some View {
        let options = items.filter { zone.accepts($0) }
        let wornItem = wornItem(in: zone)

        return VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack {
                Text(zone.plural)
                    .font(DSFont.bodyEmphasis)
                Spacer()
                if wornItem != nil {
                    Button("Take off") { clear(zone) }
                        .font(DSFont.body)
                }
                Button("Done") { selectedZone = nil }
                    .font(DSFont.button)
            }

            if options.isEmpty {
                Text("No \(zone.plural.lowercased()) in your closet yet")
                    .font(DSFont.body)
                    .foregroundStyle(DSColor.textMuted)
                    .frame(maxWidth: .infinity, minHeight: 96)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DSSpacing.sm) {
                        ForEach(options) { item in
                            optionButton(item)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 3)
                }
            }
        }
        .padding(DSSpacing.md)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DSRadius.md))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .padding(.horizontal, DSSpacing.sm)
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

    private func wear(_ item: ClothingItem, in zone: Zone) {
        let category = zone.categories.contains(item.category) ? item.category : zone.category
        if model.worn[category]?.id == item.id {
            clear(zone)
            return
        }
        var placed = item
        placed.category = category
        var proposed = model.worn
        proposed[category] = placed
        model.withoutWornHistory {
            clearUnbatched(zone)
            model.worn[category] = placed
        }
        applyWornGarment(placed, category: category)
        let cacheIds = TryOnEditorModel.alignedCacheGarmentIds(from: model.worn)
        tryOn.updateAlignedCacheContext(closet: items) { id in
            guard let item = items.first(where: { $0.id == id }) else { return nil }
            return photo(for: item)
        }
        if cacheIds.count >= 2 {
            tryOn.requestAlignedOutfitCacheIfNeeded(garmentIds: cacheIds)
        }
    }

    private func applyWornGarment(_ placed: ClothingItem, category: ClothingCategory) {
        guard let template = TryOnTemplateID.suggested(for: category) else {
            return
        }
        guard let photo = photo(for: placed) else {
            return
        }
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

    private func optionButton(_ item: ClothingItem) -> some View {
        let isWorn = Zone.allCases.contains { wornItem(in: $0)?.id == item.id }

        return Button {
            guard let zone = selectedZone else { return }
            wear(item, in: zone)
        } label: {
            VStack(spacing: 4) {
                image(item)
                    .resizable()
                    .scaledToFit()
                    .padding(6)
                    .frame(width: 76, height: 76)
                    .background(DSColor.thumbnail, in: RoundedRectangle(cornerRadius: DSRadius.md))
                    .overlay {
                        RoundedRectangle(cornerRadius: DSRadius.md)
                            .stroke(isWorn ? DSColor.brand : .clear, lineWidth: 3)
                    }
                Text(item.name)
                    .font(DSFont.badge)
                    .lineLimit(1)
                    .foregroundStyle(DSColor.textMuted)
                    .frame(width: 76)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(isWorn ? .isSelected : [])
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

/// Capsule “Generating” while an on-demand combo render is in flight.
private struct AlignedOutfitGeneratingBanner: View {
    let ownerId: String
    let garmentIds: [String]
    let activity: String?
    var isTabRoot: Bool = false

    @Bindable private var tracker: AlignedOutfitGenerationTracker

    init(ownerId: String, garmentIds: [String], activity: String?, isTabRoot: Bool = false) {
        self.ownerId = ownerId
        self.garmentIds = garmentIds
        self.activity = activity
        self.isTabRoot = isTabRoot
        _tracker = Bindable(wrappedValue: AlignedOutfitGenerationTracker.shared(for: ownerId))
    }

    var body: some View {
        let generating = tracker.isGenerating(garmentIds: garmentIds) || activity == "Generating outfit…"
        if generating, garmentIds.count >= 2 {
            HStack(spacing: DSSpacing.sm) {
                ProgressView()
                Text("Generating")
                    .font(DSFont.button)
                    .foregroundStyle(DSColor.textStrong)
            }
            .padding(.horizontal, DSSpacing.md)
            .padding(.vertical, DSSpacing.sm)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, isTabRoot ? DSSpacing.lg : 72)
            .accessibilityIdentifier("tryon.generating")
        }
    }
}