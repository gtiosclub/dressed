import SwiftUI

enum TryOnPickerTab: String, CaseIterable, Identifiable {
    case outfits, tops, jackets, accessories, bottoms, shoes

    var id: Self { self }
    var title: String { rawValue.capitalized }

    var categories: [ClothingCategory] {
        switch self {
        case .outfits: []
        case .tops: [.tops, .other]
        case .jackets: [.outerwear]
        case .accessories: [.accessories]
        case .bottoms: [.pants, .skirts, .dresses]
        case .shoes: [.shoes]
        }
    }
}

/// The avatar's closet picker: a bottom sheet with category pills over a two-column grid, and a search
/// mode that puts the field above the keyboard. Present it in a clear full-screen cover so it also
/// covers the tab bar. It only reports picks; the try-on screen decides what to wear.
struct TryOnPickerSheet: View {
    @ObservedObject var model: OutfitStudioModel
    let pendingWorn: [ClothingCategory: ClothingItem]?
    let items: [ClothingItem]
    let outfits: PrototypeOutfitStore?
    let image: (ClothingItem) -> Image
    let onPickItem: (ClothingItem) -> Void
    let onPickOutfit: (Outfit) -> Void
    let onClose: () -> Void

    @State private var tab: TryOnPickerTab
    @State private var isSearching = false
    @State private var query = ""
    @State private var isShown = false
    @State private var dragOffset: CGFloat = 0
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Share of the screen the browsing sheet covers, leaving the avatar's upper body in view.
    private static let heightFraction: CGFloat = 0.48
    private static let trailingFade: CGFloat = 40
    private let columns = [GridItem(.flexible(), spacing: DSSpacing.md), GridItem(.flexible(), spacing: DSSpacing.md)]

    init(
        initialTab: TryOnPickerTab,
        model: OutfitStudioModel,
        pendingWorn: [ClothingCategory: ClothingItem]?,
        items: [ClothingItem],
        outfits: PrototypeOutfitStore?,
        image: @escaping (ClothingItem) -> Image,
        onPickItem: @escaping (ClothingItem) -> Void,
        onPickOutfit: @escaping (Outfit) -> Void,
        onClose: @escaping () -> Void
    ) {
        _tab = State(initialValue: initialTab)
        self.model = model
        self.pendingWorn = pendingWorn
        self.items = items
        self.outfits = outfits
        self.image = image
        self.onPickItem = onPickItem
        self.onPickOutfit = onPickOutfit
        self.onClose = onClose
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                DSColor.scrim
                    .ignoresSafeArea()
                    .opacity(isShown ? 1 : 0)
                    .onTapGesture(perform: close)
                    .accessibilityLabel("Close picker")
                    .accessibilityAddTraits(.isButton)

                if isShown {
                    sheet(height: geo.size.height)
                        .offset(y: dragOffset)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                }
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) { isShown = true }
        }
        .accessibilityAction(.escape, close)
        // A pick that has to be generated makes way for the generating animation.
        .onChange(of: pendingWorn != nil) { _, isGenerating in
            if isGenerating { close() }
        }
    }

    private func close() {
        searchFocused = false
        withAnimation(.easeIn(duration: 0.22)) {
            isShown = false
        } completion: {
            onClose()
        }
    }

    private func sheet(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            Group {
                if isSearching { searchRow } else { tabRow }
            }
            .padding(.vertical, DSSpacing.md)
            .contentShape(Rectangle())
            .gesture(dismissDrag)

            if !isSearching {
                grid
                    .frame(height: max(height * Self.heightFraction - 68, 0))
            } else if !trimmedQuery.isEmpty {
                grid
                    .frame(maxHeight: height * Self.heightFraction)
            }
        }
        .frame(maxWidth: .infinity)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: DSRadius.lg, topTrailingRadius: DSRadius.lg, style: .continuous)
                .fill(DSColor.background)
                .ignoresSafeArea(.container, edges: .bottom)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tryon.picker")
    }

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { dragOffset = max($0.translation.height, 0) }
            .onEnded { value in
                if value.predictedEndTranslation.height > 120 {
                    close()
                } else {
                    withAnimation(.snappy) { dragOffset = 0 }
                }
            }
    }

    // MARK: - Header

    private var tabs: [TryOnPickerTab] {
        TryOnPickerTab.allCases.filter { $0 != .outfits || outfits != nil }
    }

    private var tabRow: some View {
        HStack(spacing: 0) {
            Button {
                isSearching = true
            } label: {
                DSIcon("TablerSearch", size: 20)
                    .foregroundStyle(DSColor.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(DSColor.tile))
            }
            .buttonStyle(.dsPress)
            .accessibilityLabel("Search \(tab.title)")
            .accessibilityIdentifier("tryon.picker.search")
            .padding(.leading, DSSpacing.lg)

            pills
        }
    }

    private var pills: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DSSpacing.sm) {
                    ForEach(tabs) { option in
                        DSChip(title: option.title, isSelected: tab == option, style: .flat) { tab = option }
                            .id(option)
                            .accessibilityIdentifier("tryon.picker.tab.\(option.rawValue)")
                    }
                }
                // Resting pills sit clear of both faded edges.
                .padding(.leading, DSSpacing.sm)
                .padding(.trailing, Self.trailingFade)
            }
            .mask(pillFade)
            .onAppear { proxy.scrollTo(tab, anchor: .center) }
            .onChange(of: tab) { _, new in
                withAnimation(.snappy) { proxy.scrollTo(new, anchor: .center) }
            }
        }
    }

    /// Fades pills out at both ends, so they never run into the search button or the sheet's rounded corner.
    private var pillFade: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: DSSpacing.sm)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: Self.trailingFade)
        }
    }

    private var searchRow: some View {
        HStack(spacing: DSSpacing.md) {
            HStack(spacing: DSSpacing.md) {
                DSIcon("TablerSearch", size: 18)
                    .foregroundStyle(DSColor.textPrimary)
                TextField("", text: $query,
                          prompt: Text("Search \(tab.title)").foregroundStyle(DSColor.textMuted))
                    .font(DSFont.search)
                    .tint(DSColor.textPrimary)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .focused($searchFocused)
                    .accessibilityIdentifier("tryon.picker.searchField")
            }
            .padding(.horizontal, DSSpacing.lg)
            .frame(height: DSFloatingSearchButton.height)
            .background(Capsule().fill(DSColor.tile))
            .overlay(Capsule().strokeBorder(DSColor.textPrimary, lineWidth: 2))

            Button("Cancel", action: endSearch)
                .font(DSFont.button)
                .foregroundStyle(DSColor.textPrimary)
                .frame(minHeight: 44)
        }
        .padding(.horizontal, DSSpacing.lg)
        // The field exists only now, so focus it once it is on screen.
        .onAppear { searchFocused = true }
    }

    private func endSearch() {
        searchFocused = false
        query = ""
        isSearching = false
    }

    // MARK: - Grid

    private var trimmedQuery: String {
        isSearching ? query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    private func matches(_ name: String) -> Bool {
        trimmedQuery.isEmpty || name.localizedCaseInsensitiveContains(trimmedQuery)
    }

    private var shownItems: [ClothingItem] {
        items.filter { tab.categories.contains($0.category) && matches($0.name) }
    }

    private var shownOutfits: [Outfit] {
        (outfits?.outfits ?? []).filter { matches($0.name ?? "") }
    }

    private var emptyMessage: String? {
        guard tab == .outfits ? shownOutfits.isEmpty : shownItems.isEmpty else { return nil }
        if !trimmedQuery.isEmpty { return "No matches for “\(trimmedQuery)”" }
        if tab == .outfits { return outfits?.error ?? "No saved outfits yet" }
        return "No \(tab.title.lowercased()) in your closet yet"
    }

    private var grid: some View {
        ScrollView {
            if let emptyMessage {
                Text(emptyMessage)
                    .font(DSFont.body)
                    .foregroundStyle(DSColor.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(DSSpacing.lg)
            } else {
                LazyVGrid(columns: columns, spacing: DSSpacing.md) {
                    if tab == .outfits {
                        ForEach(shownOutfits) { outfitTile($0) }
                    } else {
                        ForEach(shownItems) { itemTile($0) }
                    }
                }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.vertical, DSSpacing.xxs)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .id(tab)
    }

    private var shownWorn: [ClothingCategory: ClothingItem] { pendingWorn ?? model.worn }

    private func itemTile(_ item: ClothingItem) -> some View {
        let isPicked = shownWorn.values.contains { $0.id == item.id }

        return Button {
            onPickItem(item)
            if isSearching { endSearch() }
        } label: {
            DSTile(isPicked: isPicked) {
                image(item).resizable().scaledToFit()
            }
        }
        .buttonStyle(.dsPress(0.97))
        .accessibilityLabel(item.name)
        .accessibilityHint(isPicked ? "Takes it off" : "Tries it on")
        .accessibilityIdentifier("tryon.picker.piece")
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private func outfitTile(_ outfit: Outfit) -> some View {
        let pieces = outfit.placements.compactMap { placement in items.first { $0.id == placement.itemId } }
        let isPicked = !pieces.isEmpty && Set(shownWorn.values.map(\.id)) == Set(pieces.map(\.id))

        return Button {
            onPickOutfit(outfit)
            if isSearching { endSearch() }
        } label: {
            DSOutfitCollage(count: min(pieces.count, 4)) { index in
                image(pieces[index]).resizable().scaledToFit()
            }
            .overlay {
                if isPicked {
                    RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous)
                        .strokeBorder(DSColor.brand, lineWidth: 2)
                }
            }
            .overlay(alignment: .topLeading) {
                if isPicked {
                    DSSelectionMark(isChecked: true, tint: DSColor.brand).padding(14)
                }
            }
        }
        .buttonStyle(.dsPress(0.97))
        .disabled(pieces.isEmpty)
        .accessibilityLabel(outfit.name ?? "Outfit")
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

#Preview {
    TryOnPickerSheet(
        initialTab: .tops,
        model: OutfitStudioModel(),
        pendingWorn: nil,
        items: ClothingItem.previewSamples,
        outfits: PrototypeOutfitStore(ownerId: "preview"),
        image: { _ in Image("TablerPhoto") },
        onPickItem: { _ in },
        onPickOutfit: { _ in },
        onClose: {}
    )
}
