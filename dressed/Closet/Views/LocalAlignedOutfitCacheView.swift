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

    var body: some View {
        NavigationStack {
            Group {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "No aligned caches",
                        tabler: "TablerArchive",
                        description: Text("Prefetched outfit PNGs appear here.")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: DSSpacing.md) {
                            ForEach(entries, id: \.cacheKey) { entry in
                                cacheCell(entry)
                            }
                        }
                        .padding(.horizontal, DSSpacing.lg)
                        .padding(.vertical, DSSpacing.md)
                    }
                }
            }
            .navigationTitle("L1 Outfits")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .background(DSColor.background)
        }
        .task { await reload() }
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

    private func reload() async {
        let library = TryOnLibrary(ownerId: ownerId)
        let snapshot = await library.snapshot()
        root = snapshot.root
        entries = await library.listAlignedOutfitCaches()
    }
}