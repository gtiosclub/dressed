import Combine
import SwiftUI

struct SavedOutfit: Identifiable {
    let id = UUID()
    var name: String
    var worn: [ClothingCategory: ClothingItem]
}

nonisolated final class OutfitStudioModel: ObservableObject {
    @Published var look: [AvatarPart: Int] {
        didSet { saveLook() }
    }
    @Published var worn: [ClothingCategory: ClothingItem] = [:] {
        didSet { recordWornChange() }
    }
    @Published var savedOutfits: [SavedOutfit] = []
    @Published var zoom: Double = 1
    @Published private(set) var lookSaveError: String?

    // Undo/redo for clothing selections. `worn` is changed from many places, so its didSet records
    // each change. In-memory only, like `worn` itself.
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// Set when the closet applies a full saved outfit; Avatar tab may show outfit-generation UX once.
    var expectsFullOutfitGeneratingUX = false
    private var history = UndoHistory(initial: OutfitSnapshot())
    private var isRestoring = false
    /// Nested `withoutWornHistory` calls commit once at the outermost scope (one user gesture).
    private var wornHistorySuppressed = 0

    // nil for previews, which should not read or write anyone's saved avatar.
    private let ownerId: String?

    init(ownerId: String? = nil) {
        self.ownerId = ownerId
        look = ownerId.map(AvatarLookStore.load(ownerId:)) ?? [:]
    }

    private func recordWornChange() {
        guard !isRestoring, wornHistorySuppressed == 0 else { return }
        history.commit(OutfitSnapshot(worn))
        refreshHistoryFlags()
        if let ownerId {
            StudioWornStore.save(worn, ownerId: ownerId)
        }
    }

    /// Applies several `worn` mutations as one undo step (zone clear + wear).
    func withoutWornHistory(_ work: () -> Void) {
        wornHistorySuppressed += 1
        defer {
            wornHistorySuppressed -= 1
            if wornHistorySuppressed == 0, !isRestoring {
                history.commit(OutfitSnapshot(worn))
                refreshHistoryFlags()
            }
        }
        work()
    }

    private func refreshHistoryFlags() {
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    /// Goes back one clothing change. `available` is the set of closet item ids that still exist; pieces
    /// outside it are left off. Does nothing when there is nothing to undo.
    func undo(available: Set<String>? = nil) {
        step(available: available, direction: .undo)
    }

    /// Redoes the clothing change that was just undone. See `undo(available:)`.
    func redo(available: Set<String>? = nil) {
        step(available: available, direction: .redo)
    }

    private enum HistoryDirection { case undo, redo }

    private func step(available: Set<String>?, direction: HistoryDirection) {
        let before = OutfitSnapshot(worn)
        while let snapshot = direction == .undo ? history.undo() : history.redo() {
            let applied = available.map { snapshot.keeping(only: $0) } ?? snapshot
            // A step whose only change was a piece that no longer exists looks like nothing happened, so skip it.
            if applied == before { continue }
            isRestoring = true
            worn = applied.items
            isRestoring = false
            history.replacePresent(with: applied)
            break
        }
        refreshHistoryFlags()
    }

    func clearLookSaveError() {
        lookSaveError = nil
    }

    private func saveLook() {
        guard let ownerId else { return }
        do {
            try AvatarLookStore.save(look, ownerId: ownerId)
            lookSaveError = nil
        } catch {
            lookSaveError = "Your avatar changes could not be saved: \(error.localizedDescription)"
        }
    }

    // Tapping the worn item again takes it off.
    // Tapping another item in the same category replaces it.
    func toggle(_ item: ClothingItem) {
        if worn[item.category]?.id == item.id {
            worn[item.category] = nil
        } else {
            worn[item.category] = item
        }
    }

    func saveCurrentOutfit() {
        savedOutfits.append(
            SavedOutfit(
                name: "Outfit \(savedOutfits.count + 1)",
                worn: worn
            )
        )
    }

    func wearOutfit(id: UUID) {
        if let outfit = savedOutfits.first(where: { $0.id == id }) {
            worn = outfit.worn
        }
    }

    /// Closet “Try on outfit” should use the full-outfit generating overlay when the cache is cold.
    func replaceWornFromClosetTryOn(_ worn: [ClothingCategory: ClothingItem]) {
        expectsFullOutfitGeneratingUX = true
        self.worn = worn
    }

    /// Returns whether full-outfit generating UX should run once, then clears the flag.
    func consumeFullOutfitGeneratingUX() -> Bool {
        let value = expectsFullOutfitGeneratingUX
        expectsFullOutfitGeneratingUX = false
        return value
    }

    /// Restores saved studio picks, then try-on draft slots, then closet defaults — once per launch when empty.
    func restoreWornIfEmpty(
        from items: [ClothingItem],
        tryOnDraftWorn: [ClothingCategory: ClothingItem]? = nil
    ) {
        guard worn.isEmpty else { return }
        var seeded: [ClothingCategory: ClothingItem] = [:]

        if let ownerId {
            seeded = StudioWornStore.load(ownerId: ownerId, closet: items)
        }
        if seeded.isEmpty, let tryOnDraftWorn, !tryOnDraftWorn.isEmpty {
            seeded = tryOnDraftWorn
        }
        if seeded.isEmpty {
            seeded = OutfitDefaults.defaultWorn(from: items)
        }
        guard !seeded.isEmpty else { return }
        isRestoring = true
        worn = seeded
        isRestoring = false
        history = UndoHistory(initial: OutfitSnapshot(seeded))
        refreshHistoryFlags()
        if let ownerId {
            StudioWornStore.save(worn, ownerId: ownerId)
        }
    }

    /// Applies a closet-based starter outfit once, with that outfit as the undo baseline.
    func seedDefaultOutfitIfEmpty(from items: [ClothingItem]) {
        restoreWornIfEmpty(from: items)
    }
}

// MARK: - Avatar tab (full-screen try-on)

struct ProfileView: View {
    let username: String
    let items: [ClothingItem]
    @ObservedObject var model: OutfitStudioModel
    @ObservedObject var outfits: PrototypeOutfitStore

    var closet: PrototypeClosetStore?

    let image: (ClothingItem) -> Image
    let onSignOut: () -> Void

    let uiImage: ((ClothingItem) -> UIImage?)?

    /// Created when the tab appears, never in `init`: the tabs rebuild this view inside their `body`,
    /// where constructing the observable editor registers its state as a dependency of that body.
    /// The editor then changes that state, which rebuilds the view and a new editor, forever.
    @State private var tryOn: TryOnEditorModel?

    init(
        username: String,
        items: [ClothingItem],
        model: OutfitStudioModel,
        closet: PrototypeClosetStore? = nil,
        outfits: PrototypeOutfitStore,
        onSignOut: @escaping () -> Void,
        image: @escaping (ClothingItem) -> Image = {
            _ in Image("TablerPhoto")
        },
        uiImage: ((ClothingItem) -> UIImage?)? = nil,

    ) {
        self.username = username
        self.items = items
        _model = ObservedObject(wrappedValue: model)
        self.closet = closet
        _outfits = ObservedObject(wrappedValue: outfits)
        self.onSignOut = onSignOut
        self.image = image
        self.uiImage = uiImage
    }

    private var wornSignature: String {
        model.worn
            .map { "\($0.key.rawValue):\($0.value.id)" }
            .sorted()
            .joined(separator: "|")
    }

    var body: some View {
        if let tryOn {
            studio(tryOn)
        } else {
            Color.clear.onAppear {
                let editor = TryOnEditorModel(ownerId: username)
                // Seed `model.worn` before the studio first renders so the figure and picker agree.
                if !items.isEmpty {
                    model.restoreWornIfEmpty(
                        from: items,
                        tryOnDraftWorn: editor.studioWornItems(from: items)
                    )
                }
                tryOn = editor
            }
        }
    }

    private func studio(_ tryOn: TryOnEditorModel) -> some View {
        FullScreenTryOnView(
            model: model,
            tryOn: tryOn,
            items: items,
            image: image,
            uiImage: uiImage,
            outfits: outfits,
            isTabRoot: true
        )
        .alert(
            "Avatar not saved",
            isPresented: Binding(
                get: { model.lookSaveError != nil },
                set: { if !$0 { model.clearLookSaveError() } }
            )
        ) {
            Button("OK", role: .cancel) { model.clearLookSaveError() }
        } message: {
            Text(model.lookSaveError ?? "Please try again.")
        }
        .onAppear {
            model.restoreWornIfEmpty(
                from: items,
                tryOnDraftWorn: tryOn.studioWornItems(from: items)
            )
            syncFits(tryOn)
        }
        .task {
            GarmentBodyPartCoordinator.shared(for: username).attach(tryOn: tryOn)
            await tryOn.reload()
            model.restoreWornIfEmpty(
                from: items,
                tryOnDraftWorn: tryOn.studioWornItems(from: items)
            )
            syncFits(tryOn)
            let photos = Dictionary(
                uniqueKeysWithValues: items.compactMap { item -> (String, UIImage)? in
                    guard let photo = uiImage?(item) else { return nil }
                    return (item.id, photo)
                }
            )
            GarmentBodyPartCoordinator.shared(for: username).backfill(items: items, photos: photos)
            let hydrated = await AlignedOutfitCloudCache.reinstallHydrateFromL2OncePerSession(
                ownerId: username,
                reason: "avatar-profile"
            )
            if hydrated > 0 {
                await tryOn.reload()
                syncFits(tryOn)
            }
        }
        .onChange(of: wornSignature) { _, _ in
            syncFits(tryOn)
        }
    }

    private func syncFits(_ tryOn: TryOnEditorModel) {
        tryOn.syncWornItems(
            worn: model.worn,
            closet: items,
            uiImage: { uiImage?($0) },
            avatarSource: TryOnBitmap.neutralFigure()
        )
    }
}

// MARK: - Preview

#Preview {
    ProfileView(
        username: "aditya",
        items: ClothingItem.previewSamples,
        model: OutfitStudioModel(),
        outfits: PrototypeOutfitStore(ownerId: "preview"),
        onSignOut: {}
    )
}