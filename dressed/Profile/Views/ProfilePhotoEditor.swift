import PhotosUI
import SwiftUI

/// User-selected community profile photo. Selecting/cropping stays local until Save.
struct ProfilePhotoEditor: View {
    @ObservedObject var userProfiles: UserProfileStore
    @StateObject private var model: ProfilePhotoModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var confirmsRemoval = false
    @State private var dragOrigin: CGSize?
    @State private var zoomOrigin: CGFloat?
    @State private var selectionTask: Task<Void, Never>?

    init(ownerId: String, userProfiles: UserProfileStore) {
        self.userProfiles = userProfiles
        _model = StateObject(wrappedValue: ProfilePhotoModel(ownerId: ownerId))
    }

    private var busy: Bool { loadingPhoto || model.isBusy }
    private var existingPath: String? { userProfiles.profile(for: model.ownerId)?.avatarPath }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.lg) {
                    cropPreview
                    if model.selectedImage != nil {
                        Text("Drag to reposition. Pinch or use the slider to zoom.")
                            .font(DSFont.search).foregroundStyle(DSColor.textMuted)
                        Slider(value: $model.zoom, in: 1...4)
                            .tint(DSColor.brand)
                            .accessibilityLabel("Photo zoom")
                            .onChange(of: model.zoom) { _, _ in model.clampCrop() }
                        Button("Reset Crop") { model.zoom = 1; model.offset = .zero }
                            .buttonStyle(.ds(.text))
                    }
                    Text("Your profile photo is visible to other signed-in Dressed members.")
                        .font(DSFont.search).foregroundStyle(DSColor.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    if loadingPhoto { ProgressView("Preparing photo…") }
                    if let error = model.errorMessage {
                        Text(error).font(DSFont.body).foregroundStyle(DSColor.destructive)
                            .accessibilityIdentifier("profilePhoto.error")
                    }
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("Choose Photo", tabler: "TablerPhoto", size: 20)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.ds(.secondary))
                    .accessibilityIdentifier("profilePhoto.choose")
                    if existingPath != nil, !model.removingPhoto {
                        Button("Remove Current Photo", role: .destructive) { confirmsRemoval = true }
                            .buttonStyle(.ds(.text))
                            .accessibilityIdentifier("profilePhoto.remove")
                    }
                    if model.removingPhoto {
                        Text("Save to remove your current photo. Your initial will appear instead.")
                            .font(DSFont.body).foregroundStyle(DSColor.textMuted)
                    }
                    Button {
                        Task {
                            if await model.save(userProfiles: userProfiles) { dismiss() }
                        }
                    } label: {
                        Group {
                            if model.isBusy { ProgressView("Saving…") }
                            else { Text("Save Photo") }
                        }.frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.ds(.primary))
                    .disabled(!model.hasChanges)
                    .accessibilityIdentifier("profilePhoto.save")
                }
                .padding(DSSpacing.lg)
                .disabled(busy)
            }
            .background(DSColor.background)
            .navigationTitle("Profile Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { selectionTask?.cancel(); dismiss() }.disabled(model.isBusy)
                }
            }
            .interactiveDismissDisabled(model.isBusy)
            .confirmationDialog("Remove your profile photo?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Remove Photo", role: .destructive) { model.markForRemoval() }
                Button("Cancel", role: .cancel) {}
            }
            .task { await model.loadCurrent(path: existingPath) }
            .onChange(of: selectedPhoto) { _, item in
                guard let item else { return }
                selectionTask?.cancel()
                selectionTask = Task {
                    loadingPhoto = true
                    defer { loadingPhoto = false; selectedPhoto = nil }
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw ProfilePhotoError.invalidImage
                        }
                        try Task.checkCancellation()
                        model.preparePhoto(data)
                    } catch is CancellationError { return }
                    catch { model.errorMessage = error.localizedDescription }
                }
            }
            .onDisappear { selectionTask?.cancel() }
        }
    }

    private var cropPreview: some View {
        GeometryReader { geometry in
            let side = geometry.size.width
            ZStack {
                DSColor.tile
                if let image = model.selectedImage {
                    let scale = max(side / image.size.width, side / image.size.height) * model.zoom
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                        .offset(x: model.offset.width * side, y: model.offset.height * side)
                } else if let image = model.currentImage, !model.removingPhoto {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    DSIcon("TablerUserCircle", size: 80).foregroundStyle(DSColor.iconMuted)
                }
            }
            .frame(width: side, height: side)
            .clipped()
            .overlay {
                // Even-odd masking dims only the area outside the circular result.
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: CGSize(width: side, height: side)))
                    path.addEllipse(in: CGRect(origin: .zero, size: CGSize(width: side, height: side)))
                }
                .fill(DSColor.scrim, style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
                Circle().stroke(DSColor.background, lineWidth: 2).allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture().onChanged { value in
                guard model.selectedImage != nil else { return }
                if dragOrigin == nil { dragOrigin = model.offset }
                model.offset = CGSize(width: (dragOrigin?.width ?? 0) + value.translation.width / side,
                                      height: (dragOrigin?.height ?? 0) + value.translation.height / side)
                model.clampCrop()
            }.onEnded { _ in dragOrigin = nil })
            .simultaneousGesture(MagnifyGesture().onChanged { value in
                guard model.selectedImage != nil else { return }
                if zoomOrigin == nil { zoomOrigin = model.zoom }
                model.zoom = (zoomOrigin ?? 1) * value.magnification
                model.clampCrop()
            }.onEnded { _ in zoomOrigin = nil })
            .accessibilityLabel("Circular profile photo preview")
            .accessibilityIdentifier("profilePhoto.preview")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.zoom += 0.1
                case .decrement: model.zoom -= 0.1
                @unknown default: break
                }
                model.clampCrop()
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
