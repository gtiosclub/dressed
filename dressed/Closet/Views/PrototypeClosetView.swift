import SwiftUI

/// My Closet (Figma 915:526, 973:5888): a chip row, a photo grid and a floating search button.
/// Outfits is the first chip; Wishlist keeps its list as the third, so it stays on screen.
struct PrototypeClosetView: View {
    private enum Filter: Hashable {
        case outfits
        case all
        case category(ClothingCategory)
        case wishlist

        var title: String {
            switch self {
            case .outfits: "Outfits"
            case .all: "All"
            case .category(let category): category.rawValue.capitalized
            case .wishlist: "Wishlist"
            }
        }
    }

    @ObservedObject var closet: PrototypeClosetStore
    @ObservedObject var outfits: PrototypeOutfitStore
    @StateObject private var productLinks: ProductLinkStore
    @Binding var isSearching: Bool
    @Binding var searchText: String
    @State private var filter: Filter = .all
    @State private var showingOutfitEditor = false
    @State private var showingAddClothes = false
    @State private var showingContribution = false
    @State private var addDestination: AddDestination?
    private enum AddDestination { case camera, catalog }
    private let onAddClothes: () -> Void
    let onTryOn: (ClothingItem) -> Void
    let onTryOutfit: (Outfit) -> Void
    private let ownerId: String

    private let columns = [GridItem(.flexible(), spacing: DSSpacing.md), GridItem(.flexible(), spacing: DSSpacing.md)]
    private let filters: [Filter] = [.outfits, .all, .wishlist] + ClothingCategory.allCases.map(Filter.category)

    init(
        closet: PrototypeClosetStore,
        outfits: PrototypeOutfitStore,
        ownerId: String,
        isSearching: Binding<Bool> = .constant(false),
        searchText: Binding<String> = .constant(""),
        onTryOn: @escaping (ClothingItem) -> Void,
        onTryOutfit: @escaping (Outfit) -> Void,
        onAddClothes: @escaping () -> Void = {}
    ) {
        _closet = ObservedObject(wrappedValue: closet)
        _outfits = ObservedObject(wrappedValue: outfits)
        _isSearching = isSearching
        _searchText = searchText
        self.onTryOn = onTryOn
        self.onTryOutfit = onTryOutfit
        self.onAddClothes = onAddClothes
        self.ownerId = ownerId
        _productLinks = StateObject(wrappedValue: ProductLinkStore(ownerId: ownerId))
    }

    private var trimmedSearch: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visibleItems: [ClothingItem] {
        closet.items.filter { item in
            switch filter {
            case .category(let category): item.category == category
            default: true
            }
        }
        .filter { trimmedSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(trimmedSearch) }
    }

    private var visibleOutfits: [Outfit] {
        outfits.outfits.filter { trimmedSearch.isEmpty || ($0.name ?? "").localizedCaseInsensitiveContains(trimmedSearch) }
    }

    /// The piece or outfit added in the last day wears the "New" badge.
    private func isNew(_ date: Date, newest: Date?) -> Bool {
        date == newest && Date.now.timeIntervalSince(date) < 24 * 60 * 60
    }

    var body: some View {
        VStack(spacing: 0) {
            chipRow.zIndex(1)
            Group {
                switch filter {
                case .outfits: outfitsContent
                case .wishlist: wishlistContent
                default: piecesContent
                }
            }
            .id(filter)
            .transition(.opacity)
        }
        .animation(.easeOut(duration: 0.2), value: filter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DSColor.background)
        .overlay(alignment: .bottom) {
            if filter != .wishlist { floatingBar }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $showingOutfitEditor) {
            PrototypeOutfitEditorView(closet: closet, outfits: outfits)
        }
        .sheet(isPresented: $showingAddClothes, onDismiss: {
            switch addDestination {
            case .camera: onAddClothes()
            case .catalog: showingContribution = true
            case nil: break
            }
            addDestination = nil
        }) {
            addClothesSheet
        }
        .sheet(isPresented: $showingContribution) {
            ProductContributionView(ownerId: ownerId)
        }
        .onAppear {
            closet.reload()
            outfits.reload()
            productLinks.reload()
            AlignedOutfitPrefetchCoordinator.shared(for: ownerId).backfillUncachedCombos(
                closet: closet.items,
                resolvePhoto: { id in
                    guard let item = closet.items.first(where: { $0.id == id }) else { return nil }
                    return closet.image(for: item)
                }
            )
        }
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DSSpacing.sm) {
                ForEach(filters, id: \.self) { option in
                    DSChip(title: option.title, isSelected: filter == option) { filter = option }
                        .accessibilityIdentifier("closet.filter.\(option.title)")
                }
            }
            .padding(.horizontal, DSSpacing.lg)
            .padding(.top, DSSpacing.md)
            .padding(.bottom, DSSpacing.md)
        }
        // Solid bar up to the top of the screen, so the grid scrolls underneath without showing through.
        .background(DSColor.background)
        // Soft edge, so the glow fades into the bar. It fits inside the grid's top padding.
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [DSColor.background, DSColor.background.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: DSSpacing.lg)
                .offset(y: DSSpacing.lg)
                .allowsHitTesting(false)
        }
    }

    private var floatingBar: some View {
        HStack(spacing: DSSpacing.sm) {
            DSFloatingSearchButton(
                title: trimmedSearch.isEmpty ? "Search Your Closet" : trimmedSearch,
                onClear: trimmedSearch.isEmpty ? nil : { searchText = "" },
                identifier: "closet.searchButton"
            ) {
                isSearching = true
            }
            if filter == .outfits {
                DSFloatingActionButton(accessibilityLabel: "New Outfit") { showingOutfitEditor = true }
                    .disabled(closet.items.isEmpty || closet.error != nil)
                    .accessibilityIdentifier("closet.newOutfit")
            } else {
                DSFloatingActionButton(accessibilityLabel: "Add your own clothes") { showingAddClothes = true }
                    .accessibilityIdentifier("closet.addClothes")
            }
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.bottom, DSSpacing.sm)
    }

    private var addClothesSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DSSpacing.lg) {
                HStack(alignment: .top, spacing: DSSpacing.md) {
                    VStack(alignment: .leading, spacing: DSSpacing.xs) {
                        Text("Missing something?").font(DSFont.navTitle)
                        Text("Add your own clothes.")
                            .font(DSFont.body).foregroundStyle(DSColor.textMuted)
                    }
                    Spacer(minLength: 0)
                    DSCircleButton(content: .icon("TablerX"), accessibilityLabel: "Close") {
                        showingAddClothes = false
                    }
                }
                Text("Scan a piece or choose a photo to add it to your private closet.")
                    .font(DSFont.body)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    addDestination = .camera
                    showingAddClothes = false
                } label: {
                    Label("Scan or Upload", tabler: "TablerCamera", size: 20)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.ds(.primary))
                .accessibilityIdentifier("closet.addClothes.private")

                Divider().overlay(DSColor.divider)
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    Text("Help build the catalog").font(DSFont.bodyEmphasis)
                    Text("Submit a product link or photos for review. Only approved product images appear in Discovery.")
                        .font(DSFont.search).foregroundStyle(DSColor.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        addDestination = .catalog
                        showingAddClothes = false
                    } label: {
                        Label("Contribute a Product", tabler: "TablerPlus", size: 20)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.ds(.secondary))
                    .accessibilityIdentifier("closet.addClothes.contribute")
                }
            }
            .foregroundStyle(DSColor.textPrimary)
            .padding(DSSpacing.lg)
        }
        .background(DSColor.background)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// Room for the floating bar so the last row can scroll clear of it.
    private var bottomInset: CGFloat { DSFloatingSearchButton.height + 2 * DSSpacing.lg }

    @ViewBuilder
    private var wishlistContent: some View {
        if let error = productLinks.error {
            DSEmptyState(icon: "TablerAlertTriangle", title: "Couldn’t load Wishlist", message: error)
        } else if productLinks.links.isEmpty {
            DSEmptyState(icon: "TablerHeart", title: "No saved links",
                         message: "Paste a product link in Camera or share one to Dressed.")
        } else {
            List {
                ForEach(productLinks.links) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.name).font(DSFont.bodyEmphasis)
                        Text(item.category.rawValue.capitalized)
                            .foregroundStyle(DSColor.textMuted)
                        Text(item.productURL.host ?? "Product link")
                            .font(.footnote)
                            .foregroundStyle(DSColor.textMuted)
                        Link("Open product page", destination: item.productURL)
                    }
                    .accessibilityElement(children: .contain)
                }
                .onDelete { offsets in
                    for index in offsets {
                        try? productLinks.delete(id: productLinks.links[index].id)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder
    private var piecesContent: some View {
        Group {
            if let error = closet.error {
                DSEmptyState(icon: "TablerAlertTriangle", title: "Couldn’t load closet", message: error,
                             actionTitle: "Try Again") { closet.reload() }
            } else if closet.items.isEmpty {
                DSEmptyState(icon: "TablerHanger2", title: "Your closet is empty",
                             message: "Missing something? Add your own clothes.",
                             actionTitle: "Add a Piece") { showingAddClothes = true }
            } else if visibleItems.isEmpty {
                DSEmptyState(icon: "TablerSearch", title: "No matching pieces",
                             message: "Try another name or category.",
                             actionTitle: trimmedSearch.isEmpty ? nil : "Clear Search",
                             action: trimmedSearch.isEmpty ? nil : { searchText = "" })
            } else {
                let newest = closet.items.map(\.createdAt).max()
                ScrollView {
                    LazyVGrid(columns: columns, spacing: DSSpacing.md) {
                        ForEach(visibleItems) { item in
                            let highlighted = isNew(item.createdAt, newest: newest)
                            NavigationLink(value: item.id) {
                                DSTile(isHighlighted: highlighted) { pieceImage(item) }
                                    .overlay(alignment: .topLeading) {
                                        if highlighted { DSBadge(text: "New").padding(14) }
                                    }
                            }
                            .buttonStyle(.dsPress(0.98))
                            .accessibilityLabel(item.name)
                            .accessibilityIdentifier("closet.piece.\(item.id)")
                        }
                    }
                    .padding(.horizontal, DSSpacing.lg)
                    // Room for the newest tile's glow, which the chip bar would otherwise cut off.
                    .padding(.top, DSSpacing.lg)
                    .padding(.bottom, bottomInset)
                }
                .scrollClipDisabled()
            }
        }
        .navigationDestination(for: String.self) { id in
            PrototypeItemDetailView(
                closet: closet,
                ownerId: ownerId,
                itemID: id,
                onTryOn: onTryOn
            )
        }
    }

    @ViewBuilder
    private var outfitsContent: some View {
        if let error = outfits.error {
            DSEmptyState(icon: "TablerAlertTriangle", title: "Couldn’t load outfits", message: error,
                         actionTitle: "Try Again") { outfits.reload() }
        } else if outfits.outfits.isEmpty {
            DSEmptyState(icon: "TablerCopy", title: "No outfits yet",
                         message: "Choose pieces from your closet to make an outfit.",
                         actionTitle: closet.items.isEmpty ? nil : "New Outfit",
                         action: closet.items.isEmpty ? nil : { showingOutfitEditor = true })
        } else if visibleOutfits.isEmpty {
            DSEmptyState(icon: "TablerSearch", title: "No matching outfits",
                         message: "Try another name.",
                         actionTitle: trimmedSearch.isEmpty ? nil : "Clear Search",
                         action: trimmedSearch.isEmpty ? nil : { searchText = "" })
        } else {
            let newest = outfits.outfits.map(\.createdAt).max()
            ScrollView {
                LazyVGrid(columns: columns, spacing: DSSpacing.md) {
                    ForEach(visibleOutfits) { outfit in
                        let pieces = outfit.placements.compactMap { closet.item(id: $0.itemId) }
                        NavigationLink {
                            PrototypeOutfitDetailView(outfit: outfit, closet: closet, outfits: outfits,
                                                      onTryOutfit: onTryOutfit, onTryOn: onTryOn)
                        } label: {
                            DSOutfitCollage(count: min(4, pieces.count),
                                            isHighlighted: isNew(outfit.createdAt, newest: newest)) { index in
                                pieceImage(pieces[index])
                            }
                            .overlay(alignment: .topLeading) {
                                if isNew(outfit.createdAt, newest: newest) { DSBadge(text: "New").padding(14) }
                            }
                        }
                        .buttonStyle(.dsPress(0.98))
                        .accessibilityLabel(outfit.name ?? "Outfit")
                        .accessibilityIdentifier("closet.outfit.\(outfit.id)")
                    }
                }
                .padding(.horizontal, DSSpacing.lg)
                // Room for the newest tile's glow, which the chip bar would otherwise cut off.
                .padding(.top, DSSpacing.lg)
                .padding(.bottom, bottomInset)
            }
            .scrollClipDisabled()
        }
    }

    @ViewBuilder
    private func pieceImage(_ item: ClothingItem) -> some View {
        if let image = closet.image(for: item) {
            Image(uiImage: image).resizable().scaledToFit()
        } else {
            DSIcon("TablerPhoto", size: 40).foregroundStyle(DSColor.textMuted)
        }
    }
}

struct PrototypeItemDetailView: View {
    @ObservedObject var closet: PrototypeClosetStore
    let ownerId: String
    let itemID: String
    let onTryOn: (ClothingItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isEditing = false
    @State private var name = ""
    @State private var category: ClothingCategory = .other
    @State private var confirmsDeletion = false
    @State private var actionError: String?
    @State private var addedLabelTapCount = 0
    @State private var showsLocalCacheInspector = false

    private var item: ClothingItem? { closet.item(id: itemID) }

    var body: some View {
        Group {
            if let item {
                Form {
                    Section {
                        if let image = closet.image(for: item) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                                .frame(maxHeight: 340)
                                .accessibilityLabel("Photo of \(item.name)")
                        } else {
                            ContentUnavailableView("Photo unavailable", tabler: "TablerPhoto")
                                .frame(maxWidth: .infinity)
                        }
                    }

                    Section {
                        if isEditing {
                            TextField("Name", text: $name)
                            Picker("Category", selection: $category) {
                                ForEach(ClothingCategory.allCases, id: \.self) { option in
                                    Text(option.rawValue.capitalized).tag(option)
                                }
                            }
                        } else {
                            LabeledContent("Name", value: item.name)
                            LabeledContent("Category", value: item.category.rawValue.capitalized)
                            LabeledContent("Added", value: item.createdAt.formatted(date: .abbreviated, time: .omitted))
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    guard !isEditing else { return }
                                    addedLabelTapCount += 1
                                    if addedLabelTapCount >= 12 {
                                        addedLabelTapCount = 0
                                        showsLocalCacheInspector = true
                                    }
                                }
                        }
                    }

                    if isEditing {
                        Section {
                            Button("Save Changes", action: saveChanges)
                                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Cancel", role: .cancel) { isEditing = false }
                        }
                    } else {
                        Section {
                            Button("Edit Piece") {
                                name = item.name
                                category = item.category
                                isEditing = true
                            }
                            Button {
                                onTryOn(item)
                                dismiss()
                            } label: {
                                Label("Try On", tabler: "TablerUserCircle")
                            }
                            Button("Delete Piece", role: .destructive) { confirmsDeletion = true }
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .listRowBackground(DSColor.background)
                .background(DSColor.background)
                .confirmationDialog("Delete this piece?", isPresented: $confirmsDeletion) {
                    Button("Delete Piece", role: .destructive, action: deletePiece)
                } message: {
                    Text("The piece and its private photo will be removed from this device.")
                }
            } else {
                ContentUnavailableView("Piece unavailable", tabler: "TablerHanger2",
                                       description: Text("It may have been deleted."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DSColor.background.ignoresSafeArea())
            }
        }
        .background(DSColor.background.ignoresSafeArea())
        .preferredColorScheme(.light)
        .navigationTitle(isEditing ? "Edit Piece" : "Piece Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(DSColor.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .sheet(isPresented: $showsLocalCacheInspector) {
            LocalAlignedOutfitCacheView(ownerId: ownerId)
        }
        .alert("Couldn’t update piece", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "Please try again.")
        }
    }

    private func saveChanges() {
        do {
            try closet.updateDetails(id: itemID, name: name, category: category)
            isEditing = false
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func deletePiece() {
        do {
            try closet.delete(id: itemID)
            dismiss()
        } catch {
            actionError = error.localizedDescription
            if closet.item(id: itemID) == nil { dismiss() }
        }
    }
}
