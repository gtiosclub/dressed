import SwiftUI
import UIKit

/// Internal L1 outfit composite inventory (not linked from normal navigation).
struct LocalAlignedOutfitCacheView: View {
    let ownerId: String

    private let columns = [
        GridItem(.flexible(), spacing: DSSpacing.md),
        GridItem(.flexible(), spacing: DSSpacing.md),
    ]

    @Environment(\.dismiss) private var dismiss
    @State private var entries: [AlignedOutfitCacheFile] = []
    @State private var root: URL?
    @State private var confirmsClear = false
    @State private var isClearing = false
    @State private var clearResult: String?

    var body: some View {
        NavigationStack {
            // Always a scroll view so pull-to-refresh also works while the cache is empty.
            ScrollView {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "No aligned caches",
                        tabler: "TablerArchive",
                        description: Text("Prefetched outfit PNGs appear here. Pull down to fetch new ones from Firebase.")
                    )
                    .padding(.top, DSSpacing.lg)
                } else {
                    LazyVGrid(columns: columns, spacing: DSSpacing.md) {
                        ForEach(entries, id: \.cacheKey) { entry in
                            cacheCell(entry)
                        }
                    }
                    .padding(.horizontal, DSSpacing.lg)
                    .padding(.vertical, DSSpacing.md)
                }
            }
            .refreshable { await pullFromFirebase() }
            .navigationTitle("L1 Outfits")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if isClearing {
                        ProgressView()
                    } else {
                        Button("Clear", role: .destructive) { confirmsClear = true }
                            .accessibilityIdentifier("outfitCache.clear")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .background(DSColor.background)
            .confirmationDialog(
                "Clear outfit cache?",
                isPresented: $confirmsClear,
                titleVisibility: .visible
            ) {
                Button("Clear Phone and Firebase", role: .destructive) {
                    Task { await clearCache() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Every saved outfit image is deleted from this phone and from Firebase. Outfits you try on later are generated again.")
            }
            .alert("Outfit cache", isPresented: Binding(
                get: { clearResult != nil },
                set: { if !$0 { clearResult = nil } }
            )) {
                Button("OK", role: .cancel) { clearResult = nil }
            } message: {
                Text(clearResult ?? "")
            }
        }
        .task { await reload() }
    }

    private func clearCache() async {
        isClearing = true
        defer { isClearing = false }
        do {
            let removed = try await AlignedOutfitCloudCache.clearAll(ownerId: ownerId)
            clearResult = "Removed \(removed.local) image(s) from this phone and \(removed.remote) from Firebase."
        } catch {
            clearResult = error.localizedDescription
        }
        await reload()
    }

    @ViewBuilder
    private func cacheCell(_ entry: AlignedOutfitCacheFile) -> some View {
        let shape = RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous)
        shape
            .fill(DSColor.tile)
            .aspectRatio(3 / 4, contentMode: .fit)
            .overlay {
                if let root,
                   let uiImage = UIImage(contentsOfFile: root.appendingPathComponent(entry.relativePath).path) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    DSIcon("TablerPhoto", size: 40)
                        .foregroundStyle(DSColor.textMuted)
                }
            }
            .clipShape(shape)
            .accessibilityLabel("Cached outfit")
        #if DEBUG
            .onLongPressGesture {
                UIPasteboard.general.string = entry.cacheKey
            }
        #endif
    }

    /// Downloads ready Firebase renders this phone doesn't have yet (no OpenAI calls), then redraws the grid.
    private func pullFromFirebase() async {
        let pulled = await AlignedOutfitCloudCache.reinstallHydrateFromL2(ownerId: ownerId, reason: "cache-refresh")
        DebugLog.log("[AlignedOutfitCloudCache] pull-to-refresh downloaded \(pulled) outfit image(s)")
        await reload()
    }

    private func reload() async {
        let library = TryOnLibrary(ownerId: ownerId)
        let snapshot = await library.snapshot()
        root = snapshot.root
        entries = await library.listAlignedOutfitCaches()
    }
}