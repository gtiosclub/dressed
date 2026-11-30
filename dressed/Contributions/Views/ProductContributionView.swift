import PhotosUI
import SwiftUI

/// Shared catalog contribution. Private closet and Wishlist saves remain separate actions.
struct ProductContributionView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ProductContributionModel
    @State private var sourceChosen = false
    @State private var showsPhotoPicker = false
    @FocusState private var linkFocused: Bool
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var comparison: ContributionMatch?
    @State private var confirmsPublication = false
    @State private var showsHistory = false
    @State private var confirmsDraftReplacement = false
    @State private var work: Task<Void, Never>?
    private let photoRoles = ["front", "back", "detail", "tag", "on-body", "other"]

    init(ownerId: String, initialURL: String = "", showHistory: Bool = false, product: CatalogProduct? = nil, service: (any ProductContributionService)? = nil) {
        _model = StateObject(wrappedValue: ProductContributionModel(ownerId: ownerId, initialURL: initialURL, product: product, service: service))
        _showsHistory = State(initialValue: showHistory)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.lg) {
                    if let error = model.error {
                        Text(error).foregroundStyle(DSColor.destructive).accessibilityIdentifier("contribution.error")
                    }
                    if model.busy { ProgressView(model.progress).accessibilityIdentifier("contribution.progress") }
                    switch model.step {
                    case .details:
                        if sourceChosen || !model.draft.title.isEmpty || !model.draft.url.isEmpty || !model.draft.photos.isEmpty { details }
                        else { sourceSelection }
                    case .matches: matchList
                    case .preview: preview
                    case .submitted: receipt
                    }
                }
                .font(DSFont.body)
                .padding(DSSpacing.lg)
            }
            .background(DSColor.background)
            .navigationTitle(model.targetProduct == nil ? "Add Product" : "Suggest an Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { work?.cancel(); model.persist(); dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("My Contributions") {
                        showsHistory = true
                        work = Task { await model.refreshHistory() }
                    }
                    .accessibilityIdentifier("contribution.history")
                }
            }
            .photosPicker(isPresented: $showsPhotoPicker, selection: $selectedPhotos, maxSelectionCount: 8, matching: .images)
            .sheet(item: $comparison) { candidate in comparisonView(candidate) }
            .sheet(isPresented: $showsHistory) { historyView }
            .confirmationDialog("Replace your unfinished draft with this revision?", isPresented: $confirmsDraftReplacement, titleVisibility: .visible) {
                Button("Replace Draft", role: .destructive) { beginRevision() }
                Button("Keep Draft", role: .cancel) {}
            }
            .task { if showsHistory { await model.refreshHistory() } }
            .onChange(of: selectedPhotos) { _, items in
                work = Task {
                    model.busy = true; model.progress = "Preparing photos…"
                    defer { model.busy = false; selectedPhotos = [] }
                    for item in items {
                        do {
                            try Task.checkCancellation()
                            guard let data = try await item.loadTransferable(type: Data.self) else { throw ContributionError.invalidImage }
                            try model.addPhoto(data)
                        } catch { model.error = error.localizedDescription; break }
                    }
                }
            }
            .onDisappear { work?.cancel(); model.persist() }
        }
        .preferredColorScheme(.light)
    }

    private var sourceSelection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
            Text("Contribute to the shared catalog").font(DSFont.navTitle)
            Text("Help others discover a product. This is separate from adding clothing to your private closet.")
            Text("Your photos help identify the product. Only approved product images appear in Discovery.")
                .foregroundStyle(DSColor.textMuted)
            action("Paste a link", id: "contribution.start.link") {
                sourceChosen = true
                linkFocused = true
            }
            action("Upload photos", id: "contribution.start.photos") {
                sourceChosen = true
                showsPhotoPicker = true
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
            Text("Contribute a product for others to discover.").font(DSFont.navTitle)
            Text("Add photos of the same item or a retailer link. Photos upload privately for matching; nothing is published until you confirm and it is reviewed.")
                .foregroundStyle(DSColor.textMuted)
            TextField("Product name", text: $model.draft.title)
                .accessibilityIdentifier("contribution.title")
            Picker("Category", selection: $model.draft.category) {
                ForEach(ClothingCategory.allCases, id: \.rawValue) { Text($0.rawValue.capitalized).tag($0.rawValue) }
            }
            TextField("Brand (optional)", text: $model.draft.brand).accessibilityIdentifier("contribution.brand")
            TextField("Style code (optional)", text: $model.draft.styleCode)
            TextField("Color (optional)", text: $model.draft.color)
            TextField("Retailer link (optional)", text: $model.draft.url)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("contribution.url")
                .focused($linkFocused)
            Text("Your photos help identify the product. Only approved product images appear in Discovery.")
                .foregroundStyle(DSColor.textMuted)
            Text("A link is evidence to review, not a verification badge.").foregroundStyle(DSColor.textMuted)
            photoGallery(editable: true)
            if model.draft.photos.count < 8 {
                PhotosPicker(selection: $selectedPhotos, maxSelectionCount: 8 - model.draft.photos.count, matching: .images) {
                    Label("Add Photos (\(model.draft.photos.count)/8)", tabler: "TablerPlus")
                }
                .buttonStyle(.ds(.secondary))
                .accessibilityIdentifier("contribution.photos")
            }
            action(model.targetProduct == nil ? "Check Existing Products" : "Review Suggested Edit", id: "contribution.find") {
                work = Task { await model.findMatches() }
            }.disabled(!model.valid || model.busy)
            if model.matchUnavailable {
                Text("You can retry without uploading completed photos again. Your draft remains on this device.")
                    .foregroundStyle(DSColor.textMuted)
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(model.busy)
        .onChange(of: model.draft.title) { _, _ in model.persist() }
        .onChange(of: model.draft.url) { _, _ in model.persist() }
    }

    @ViewBuilder
    private func photoGallery(editable: Bool) -> some View {
        ForEach(Array(model.draft.photos.enumerated()), id: \.element.id) { index, photo in
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                if let data = photo.data, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                        .clipShape(RoundedRectangle(cornerRadius: DSRadius.md))
                        .accessibilityLabel(index == 0 ? "Proposed cover" : "Product photo \(index + 1)")
                } else if let path = photo.imageURL {
                    ContributionRemoteImage(path: path, service: model.service)
                        .accessibilityLabel("Previously uploaded product photo \(index + 1)")
                }
                if editable {
                    Picker("Photo \(index + 1) view", selection: $model.draft.photos[index].role) {
                        ForEach(photoRoles, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    HStack {
                        if index > 0 {
                            Button("Make Cover") {
                                model.draft.photos.insert(model.draft.photos.remove(at: index), at: 0); model.persist()
                            }
                            Button("Move Earlier") { model.draft.photos.swapAt(index, index - 1); model.persist() }
                        } else { Text("Proposed cover").foregroundStyle(DSColor.textMuted) }
                        Spacer()
                        Button("Remove", role: .destructive) { model.draft.photos.remove(at: index); model.persist() }
                    }.buttonStyle(.ds(.text))
                }
            }
        }
    }

    private var matchList: some View {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
            Text("Is your item already here?").font(DSFont.navTitle).accessibilityIdentifier("contribution.matches")
            Text("Compare brand, style and color. Similar photos don’t prove it is the same product.")
            if model.matches.isEmpty {
                Text("No likely matches found. You can submit a new product or ask a reviewer to help.")
            }
            ForEach(model.matches) { match in
                Button { comparison = match } label: {
                    HStack(spacing: DSSpacing.md) {
                        ContributionRemoteImage(path: match.imageURL, service: model.service)
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            Text(match.title).font(DSFont.bodyEmphasis)
                            Text([match.brand, match.color].filter { !$0.isEmpty }.joined(separator: " · "))
                            Text(match.reason).foregroundStyle(DSColor.textMuted)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.ds(.secondary)).accessibilityIdentifier("contribution.match.\(match.id)")
            }
            action("None Match—Add New Product", id: "contribution.new") { model.choose("new") }
            action("Not Sure—Ask for Review", id: "contribution.unsure") { model.choose("unsure") }
            Button("Edit Details") { model.step = .details }.buttonStyle(.ds(.text))
        }
    }

    private func comparisonView(_ match: ContributionMatch) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.lg) {
                    HStack(alignment: .top, spacing: DSSpacing.md) {
                        VStack { Text("Your item"); photoGallery(editable: false); Text(model.draft.title) }.frame(maxWidth: .infinity)
                        VStack { Text("Existing product"); ContributionRemoteImage(path: match.imageURL, service: model.service); Text(match.title); Text(match.brand); Text(match.color) }.frame(maxWidth: .infinity)
                    }
                    Text(match.reason)
                    action("Same Product", id: "contribution.same") { model.choose("same", target: match.id); comparison = nil }
                    action("Different Color or Version", id: "contribution.variant") { model.choose("variant", target: match.id); comparison = nil }
                    Text("Your choice will be reviewed. It won’t overwrite the existing product or automatically earn points.")
                        .foregroundStyle(DSColor.textMuted)
                }.padding(DSSpacing.lg)
            }.navigationTitle("Compare Products")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Back") { comparison = nil } } }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
            Text("Review Your Contribution").font(DSFont.navTitle)
            Text(model.draft.title).font(DSFont.bodyEmphasis)
            Text([model.draft.brand, model.draft.color, model.draft.category].filter { !$0.isEmpty }.joined(separator: " · "))
            photoGallery(editable: false)
            if !model.draft.url.isEmpty { Text(model.draft.url).textSelection(.enabled) }
            Text(model.draft.choice == "same" ? "Propose adding to an existing product." : model.draft.choice == "variant" ? "Propose a related variant." : model.draft.choice == "unsure" ? "Ask a reviewer to identify the product." : "Propose a new product.")
            Toggle("Show my profile in contribution credits", isOn: $model.draft.publicCredit)
                .disabled(model.draft.submissionLocked)
                .accessibilityIdentifier("contribution.credit")
            Text(model.draft.publicCredit ? "Accepted contributions link to your profile. This credits the catalog entry, not the garment’s designer." : "Public credit will say Community contributor.")
            Toggle("Share my photos in this product’s community gallery", isOn: Binding(
                get: { model.draft.shareGallery ?? false },
                set: {
                    model.draft.shareGallery = $0
                    if !$0 { model.draft.ownershipConfirmed = false }
                    model.persist()
                }
            ))
            .disabled(model.draft.submissionLocked || model.draft.photos.isEmpty)
            .accessibilityIdentifier("contribution.galleryConsent")
            Text("Optional. Reviewed community photos appear on the product page, separate from its clean catalog cover. Your closet photos stay private unless you share them here.")
                .font(DSFont.search).foregroundStyle(DSColor.textMuted)
            if model.draft.shareGallery == true {
                Toggle("I own this item", isOn: Binding(
                    get: { model.draft.ownershipConfirmed ?? false },
                    set: { model.draft.ownershipConfirmed = $0; model.persist() }
                ))
                .disabled(model.draft.submissionLocked)
                .accessibilityIdentifier("contribution.ownership")
                Text("Ownership is self-reported, not a verified purchase. Photos still need review before publication.")
                    .font(DSFont.search).foregroundStyle(DSColor.textMuted)
            }
            Text("Accepted new products: 10 points. Useful matches: 5. Useful photos/details: 3. Checked retailer links: 5. One award per product per person; duplicates and rejected submissions earn none.")
                .foregroundStyle(DSColor.textMuted)
            Toggle("I can share these photos and details in the public catalog", isOn: $confirmsPublication)
                .accessibilityIdentifier("contribution.confirm")
            action(model.draft.submissionLocked ? "Retry Submission" : "Submit for Review", id: "contribution.submit") {
                work = Task { await model.submit() }
            }.disabled(!confirmsPublication || model.busy)
            if !model.draft.submissionLocked {
                Button(model.targetProduct == nil ? "Back to Matches" : "Edit Details") {
                    model.step = model.targetProduct == nil ? .matches : .details
                }.buttonStyle(.ds(.text))
            } else {
                Text("This submission is locked for safe retry. Check My Contributions if the response was interrupted.")
            }
        }
    }

    private var receipt: some View {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
            Text(model.draft.receipt?.statusTitle ?? "Status Unavailable")
                .font(DSFont.navTitle).accessibilityIdentifier("contribution.receipt")
            Text(model.draft.title).font(DSFont.bodyEmphasis)
            Text(model.draft.receipt?.statusDetail ?? "Refresh to check the latest status.")
                .foregroundStyle(DSColor.textMuted)
            Text("\(model.draft.receipt?.points ?? 0) points awarded")
            if let reason = model.draft.receipt?.reason, !reason.isEmpty {
                Text(reason).font(DSFont.body)
                    .accessibilityIdentifier("contribution.reviewReason")
            }
            if model.draft.receipt?.state == "changes_requested" {
                action("Make Requested Changes", id: "contribution.revise") {
                    if model.revisionReplacesDraft { confirmsDraftReplacement = true }
                    else { beginRevision() }
                }.disabled(model.busy)
            }
            Button("Refresh Status") { work = Task { await model.refreshHistory() } }
                .buttonStyle(.ds(.secondary)).disabled(model.busy)
                .accessibilityIdentifier("contribution.refresh")
            if model.hasSuspendedDraft {
                Button("Return to My Draft") { model.returnToDraft() }
                    .buttonStyle(.ds(.secondary)).disabled(model.busy)
            } else {
                Button(model.targetProduct == nil ? "Add Another Product" : "Suggest Another Edit") {
                    model.startNew(); confirmsPublication = false; sourceChosen = false
                }
                .buttonStyle(.ds(.secondary)).disabled(model.busy)
                .accessibilityIdentifier("contribution.another")
            }
        }
    }

    private func beginRevision() {
        work = Task {
            await model.reviseSubmission()
            confirmsPublication = false
            sourceChosen = true
        }
    }

    private var historyView: some View {
        NavigationStack {
            List {
                Section { Text("\(model.history.points) contribution points").font(DSFont.navTitle) }
                if model.history.contributions.isEmpty { Text("No submissions yet, or the service is unavailable.") }
                ForEach(model.history.contributions) { item in
                    Button {
                        work = Task {
                            await model.openSubmission(item)
                            if model.error == nil { showsHistory = false }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            Text(item.title ?? "Product").font(DSFont.bodyEmphasis)
                            Text(item.statusTitle).foregroundStyle(DSColor.textMuted)
                            Text("\(item.points) points").font(DSFont.search)
                        }
                    }
                    .disabled(model.busy)
                    .accessibilityIdentifier("contribution.history.\(item.id)")
                }
                if model.busy { ProgressView(model.progress) }
                if let error = model.error { Text(error).foregroundStyle(DSColor.destructive) }
            }.navigationTitle("My Contributions")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showsHistory = false } } }
        }
    }

    private func action(_ title: String, id: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.ds(.primary)).accessibilityIdentifier(id)
    }
}

private struct ContributionRemoteImage: View {
    let path: String?
    let service: any ProductContributionService
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { DSIcon("TablerHanger2", size: 48).foregroundStyle(DSColor.textMuted) }
        }.frame(width: 90, height: 110)
            .task(id: path) {
                image = nil
                guard let path else { return }
                if let data = try? await service.image(path) { image = UIImage(data: data) }
            }
    }
}

struct CatalogMediaImage: View {
    let url: URL?
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { DSIcon("TablerHanger2", size: 48).foregroundStyle(DSColor.textMuted) }
        }.task(id: url) {
            image = nil
            guard let url else { return }
            if let data = try? await HTTPProductContributionService(ownerId: ContributionCurrentUser.id).image(url.absoluteString) {
                image = UIImage(data: data)
            }
        }
    }
}

struct ProductContributionEvidenceView: View {
    let product: CatalogProduct
    @State private var profiles: [String: UserProfile] = [:]
    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            if let verification = product.verification {
                Text(verification.label).font(DSFont.bodyEmphasis)
                if let checked = verification.checkedAt {
                    Text("Checked \(Date(timeIntervalSince1970: checked).formatted(date: .abbreviated, time: .omitted))")
                }
                if let url = verification.url, url.scheme == "https" {
                    Link("Retailer evidence", destination: url)
                }
                Text("Retailer evidence does not verify user photos or garment authenticity.")
                    .font(DSFont.button).foregroundStyle(DSColor.textMuted)
            }
            ForEach(product.contributions ?? []) { credit in
                let name = credit.userId.flatMap { profiles[$0]?.username } ?? "Community contributor"
                Text("\(credit.kind == "imported" ? "Imported" : credit.kind == "added" ? "Added" : "Photos/details") by \(name)")
                    .font(DSFont.button)
            }
        }.task(id: product.id) {
            let ids = (product.contributions ?? []).compactMap(\.userId)
            if !ids.isEmpty { profiles = (try? await FirebaseUserProfileFunctions().fetch(userIds: ids)) ?? [:] }
        }
    }
}

/// Catalog contribution entry, separate from Camera and OOTD publication.
struct ProductContributionEntryButton: View {
    var title = "Add product"
    var product: CatalogProduct? = nil
    @State private var isPresented = false

    var body: some View {
        Button(title) { isPresented = true }
            .buttonStyle(.ds(.secondary))
            .accessibilityIdentifier(product == nil ? "discovery.addProduct" : "catalog.suggestEdit")
            .sheet(isPresented: $isPresented) {
                ProductContributionView(ownerId: ContributionCurrentUser.id, product: product)
            }
    }
}
