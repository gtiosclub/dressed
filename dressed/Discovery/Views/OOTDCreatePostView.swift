import PhotosUI
import SwiftUI

struct OOTDCreatePostView: View {
    let canShare: Bool
    let isDemo: Bool
    let onShare: (PostPublicationDraft) async throws -> Void
    @StateObject private var model: PostComposerModel
    @Environment(\.dismiss) private var dismiss
    @State private var photoSelection: PhotosPickerItem?
    @State private var pieceFilter: ClothingCategory?
    @State private var shareTask: Task<Void, Never>?

    init(canShare: Bool, isDemo: Bool = false, source: (any PostCompositionSource)? = nil,
         onShare: @escaping (PostPublicationDraft) async throws -> Void) {
        self.canShare = canShare
        self.isDemo = isDemo
        self.onShare = onShare
        _model = StateObject(wrappedValue: PostComposerModel(source: source))
    }

    var body: some View {
        VStack(spacing: DSSpacing.md) {
            DSBackHeader(title: "New Post", onBack: { dismiss() })
                .disabled(model.isSharing)
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.lg) {
                    photoPicker
                    piecesSection
                    captionField
                    if let error = model.error {
                        Text(error).font(DSFont.search).foregroundStyle(DSColor.destructive)
                            .accessibilityIdentifier("ootd.shareError")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            Button {
                shareTask = Task { await model.submit(onShare: onShare) }
            } label: {
                Group {
                    if model.isSharing {
                        ProgressView().tint(DSColor.background)
                    } else {
                        Text(model.pendingDraft == nil ? "Share" : "Try Again")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.primary))
            .disabled(!canShare || (!model.canSubmit && !model.isSharing))
            .opacity(canShare && (model.canSubmit || model.isSharing) ? 1 : 0.5)
            .accessibilityLabel(model.isSharing ? "Sharing" : (model.pendingDraft == nil ? "Share" : "Try Again"))
            .accessibilityIdentifier("ootd.sharePreview")
        }
        .padding(DSSpacing.lg)
        .background(DSColor.background)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { model.load() }
        .task(id: photoSelection) { await model.loadPhoto(photoSelection) }
        .onDisappear { shareTask?.cancel() }
    }

    // MARK: - Photo

    private var photoPicker: some View {
        let photo = model.photo
        let isLoading = model.isLoadingPhoto
        return PhotosPicker(selection: $photoSelection, matching: .images) {
            // Square box first; a chosen photo fills it without changing its size.
            RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous)
                .fill(DSColor.tile)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let photo {
                        Image(uiImage: photo).resizable().scaledToFill()
                            .accessibilityLabel("Selected post photo")
                    } else if isLoading {
                        ProgressView()
                    } else {
                        VStack(spacing: DSSpacing.sm) {
                            DSIcon("TablerPhotoThin", size: 44)
                                .foregroundStyle(DSColor.iconMuted)
                            Text("Choose Photo")
                                .font(DSFont.label)
                                .foregroundStyle(DSColor.textMuted)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if photo != nil {
                        Text("Change")
                            .font(DSFont.button)
                            .foregroundStyle(DSColor.textPrimary)
                            .padding(.horizontal, DSSpacing.md)
                            .frame(height: 32)
                            .background(DSColor.glass, in: Capsule())
                            .padding(DSSpacing.md)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(model.isLocked)
        .accessibilityIdentifier("ootd.choosePhoto")
    }

    // MARK: - Pieces

    /// Categories the closet actually has, in the closet's usual order.
    private var pieceCategories: [ClothingCategory] {
        let present = Set(model.items.map(\.category))
        return ClothingCategory.allCases.filter(present.contains)
    }

    private var filteredItems: [ClothingItem] {
        guard let pieceFilter else { return model.items }
        return model.items.filter { $0.category == pieceFilter }
    }

    private var piecesSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            HStack(alignment: .firstTextBaseline) {
                Text("Pieces")
                    .font(DSFont.navTitle.weight(.semibold))
                    .foregroundStyle(DSColor.textPrimary)
                Spacer()
                if !model.outfits.isEmpty {
                    Menu {
                        ForEach(model.outfits) { outfit in
                            Button(outfit.name ?? "Outfit") { model.select(outfit) }
                                .accessibilityIdentifier("ootd.outfit.\(outfit.id)")
                        }
                    } label: {
                        Text("Use Outfit").font(DSFont.button).foregroundStyle(DSColor.brand)
                    }
                    .disabled(model.isLocked)
                    .accessibilityIdentifier("ootd.useOutfit")
                }
                if !model.selectedIds.isEmpty {
                    Text("\(model.selectedIds.count) selected")
                        .font(DSFont.label)
                        .foregroundStyle(DSColor.textMuted)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
            }

            if model.items.isEmpty {
                Text("Add pieces to your closet to tag them here.")
                    .font(DSFont.search)
                    .foregroundStyle(DSColor.textMuted)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: DSSpacing.sm) {
                        DSChip(title: "All", isSelected: pieceFilter == nil, style: .flat) { pieceFilter = nil }
                        ForEach(pieceCategories, id: \.self) { category in
                            DSChip(title: category.rawValue.capitalized, isSelected: pieceFilter == category, style: .flat) {
                                pieceFilter = category
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()

                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: DSSpacing.md) {
                        ForEach(filteredItems) { item in
                            pieceTile(item)
                        }
                    }
                    // Room for the selection marks that sit over the tiles' top corners.
                    .padding(.top, DSSpacing.sm)
                    .padding(.trailing, DSSpacing.sm)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ootd.newPost.pieces")
    }

    private func pieceTile(_ item: ClothingItem) -> some View {
        let isSelected = model.selectedIds.contains(item.id)
        let shape = RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
        return Button { model.toggle(item) } label: {
            VStack(spacing: DSSpacing.xs) {
                shape
                    .fill(DSColor.tile)
                    .frame(width: Self.tileSize, height: Self.tileSize)
                    .overlay { thumbnail(item).padding(DSSpacing.sm) }
                    .clipShape(shape)
                    .overlay { if isSelected { shape.stroke(DSColor.textPrimary, lineWidth: 2) } }
                    .overlay(alignment: .topTrailing) {
                        DSSelectionMark(isChecked: isSelected)
                            .background(Circle().fill(DSColor.background))
                            .offset(x: DSSpacing.xs, y: -DSSpacing.xs)
                    }
                Text(item.name)
                    .font(DSFont.search)
                    .foregroundStyle(DSColor.textMuted)
                    .lineLimit(1)
                    .frame(width: Self.tileSize)
            }
        }
        .buttonStyle(.dsPress(0.97))
        .disabled(model.isLocked)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("ootd.tag.\(item.id)")
    }

    private static let tileSize: CGFloat = 80

    // MARK: - Caption

    private var captionField: some View {
        VStack(alignment: .trailing, spacing: DSSpacing.xs) {
            TextField(
                "",
                text: $model.caption,
                prompt: Text("Write a caption…").foregroundStyle(DSColor.textMuted),
                axis: .vertical
            )
                .lineLimit(2...4)
                .font(DSFont.body)
                .foregroundStyle(DSColor.textPrimary)
                .tint(DSColor.textPrimary)
                .padding(DSSpacing.md)
                .frame(minHeight: 72, alignment: .topLeading)
                .background(DSColor.tile, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
                .disabled(model.isLocked)
                .accessibilityIdentifier("ootd.newPostCaption")
            // Only worth showing near the limit.
            if model.caption.count > 450 {
                Text("\(model.caption.count)/500")
                    .font(DSFont.search)
                    .monospacedDigit()
                    .foregroundStyle(model.caption.count > 500 ? DSColor.destructive : DSColor.textMuted)
            }
        }
    }

    @ViewBuilder private func thumbnail(_ item: ClothingItem) -> some View {
        if let image = model.thumbnail(for: item) {
            Image(uiImage: image).resizable().scaledToFit()
        } else {
            DSIcon("TablerPhoto", size: 24).foregroundStyle(DSColor.iconMuted)
        }
    }
}
