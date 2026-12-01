import SwiftUI

struct OOTDItemsSheet: View {
    let post: Post
    @State private var category: String?
    @State private var sort: OOTDItemSort = .bestMatch
    @State private var savedItemIDs: Set<String> = []

    private var items: [OOTDShopItem] {
        if post.id == "demo_post_1" { return OOTDShopItem.prototypeItems }
        return post.outfitSnapshot.items.map { item in
            OOTDShopItem(id: item.sourceItemId, name: item.name, category: item.category,
                         brand: nil, price: nil, rating: nil, reviews: nil, sales: nil,
                         verified: false, productURL: item.productURL)
        }
    }

    private var categories: [String] {
        var result: [String] = []
        for item in items where !result.contains(item.categoryLabel) {
            result.append(item.categoryLabel)
        }
        return result
    }

    private var visible: [OOTDShopItem] {
        let filtered = items.filter { category == nil || $0.categoryLabel == category }
        switch sort {
        case .bestMatch: return filtered
        case .priceLow: return filtered.sorted { ($0.price ?? .greatestFiniteMagnitude) < ($1.price ?? .greatestFiniteMagnitude) }
        case .priceHigh: return filtered.sorted { ($0.price ?? 0) > ($1.price ?? 0) }
        case .bestSellers: return filtered.sorted { ($0.sales ?? 0) > ($1.sales ?? 0) }
        case .customerReview: return filtered.sorted { ($0.rating ?? 0) > ($1.rating ?? 0) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(post.id == "demo_post_1" ? OOTDItemSort.allCases : [.bestMatch]) { option in
                        Button(option.title) { sort = option }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Sort by: \(sort.title)")
                        Image("TablerChevronDown")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(Color.black.opacity(0.07), in: Capsule())
                    .frame(height: 44)
                }
                .tint(.primary)
                .accessibilityIdentifier("ootd.itemsSort")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        chip("All", value: nil)
                        ForEach(categories, id: \.self) { value in
                            chip(value, value: value)
                        }
                    }
                    .padding(.trailing, 20)
                }
            }
            .padding(.leading, 20)
            .padding(.top, 24)
            .padding(.bottom, 4)

            ScrollView {
                if visible.isEmpty {
                    ContentUnavailableView("No pieces in this post", tabler: "TablerHanger2",
                                           description: Text("The author did not include a clothing breakdown."))
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(visible) { item in
                            itemRow(item)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 46)
                }
            }
        }
        .background(.white)
        .preferredColorScheme(.light)
    }

    private func chip(_ title: String, value: String?) -> some View {
        Button { category = value } label: {
            Text(title).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(category == value ? .white : .black)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(category == value ? .black : Color.black.opacity(0.07), in: Capsule())
                .frame(height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ootd.category.\(title)")
    }

    private func itemRow(_ item: OOTDShopItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            GarmentArtwork(category: item.category)
                .padding(10)
                .frame(width: 96, height: 96)
                .background(.white, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                if let brand = item.brand {
                    Text(brand)
                        .font(.system(size: 13))
                        .foregroundStyle(.black.opacity(0.55))
                }
                itemName(item)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.black)
                    .lineLimit(2)
                    .padding(.top, item.brand == nil ? 0 : 2)
                if let rating = item.rating, let reviews = item.reviews {
                    HStack(spacing: 4) {
                        Image("TablerStar")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 13, height: 13)
                        Text(rating.formatted(.number.precision(.fractionLength(1))))
                        Text("(\(reviews))").foregroundStyle(.black.opacity(0.55))
                    }
                    .font(.system(size: 13))
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
                if let price = item.price {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(price.formatted(.currency(code: "USD").precision(.fractionLength(0))))
                            .font(.system(size: 17, weight: .semibold))
                        if item.verified {
                            Label("Verified by creator", tabler: "TablerRosetteDiscountCheck")
                                .font(.system(size: 13))
                                .foregroundStyle(.black.opacity(0.55))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .padding(.trailing, 36)
        }
        .padding(12)
        .background(Color.black.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .topTrailing) {
            Button {
                if !savedItemIDs.insert(item.id).inserted { savedItemIDs.remove(item.id) }
            } label: {
                Image(savedItemIDs.contains(item.id) ? "TablerBookmarkFilled" : "TablerBookmark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(savedItemIDs.contains(item.id) ? "Saved" : "Save") \(item.name)")
            .accessibilityIdentifier("ootd.saveItem.\(item.id)")
            .padding(2)
        }
    }

    @ViewBuilder private func itemName(_ item: OOTDShopItem) -> some View {
        if let url = item.productURL, url.scheme == "https", url.host != nil,
           url.host?.hasSuffix(".example") != true {
            Link(item.name, destination: url)
        } else {
            Text(item.name)
        }
    }
}

private enum OOTDItemSort: String, CaseIterable, Identifiable {
    case bestMatch, priceLow, priceHigh, bestSellers, customerReview

    var id: Self { self }
    var title: String {
        switch self {
        case .bestMatch: "Best match"
        case .priceLow: "Price: Low to high"
        case .priceHigh: "Price: High to low"
        case .bestSellers: "Best sellers"
        case .customerReview: "Avg customer review"
        }
    }
}

private struct OOTDShopItem: Identifiable {
    let id: String
    let name: String
    let category: ClothingCategory
    let brand: String?
    let price: Double?
    let rating: Double?
    let reviews: Int?
    let sales: Int?
    let verified: Bool
    let productURL: URL?

    var categoryLabel: String {
        if id.hasPrefix("jacket-") { return "Jacket" }
        return switch category {
        case .outerwear:
            name.localizedCaseInsensitiveContains("jacket") || name.localizedCaseInsensitiveContains("blazer")
                ? "Jacket" : "Outerwear"
        case .pants: "Pants"
        case .accessories: name.localizedCaseInsensitiveContains("belt") ? "Belt" : "Accessories"
        case .shoes: "Shoes"
        default: category.rawValue.capitalized
        }
    }

    private static func sample(_ id: String, _ name: String, _ category: ClothingCategory,
                               _ brand: String, _ price: Double, _ rating: Double,
                               _ reviews: Int, _ sales: Int, verified: Bool = false) -> Self {
        .init(id: id, name: name, category: category, brand: brand, price: price,
              rating: rating, reviews: reviews, sales: sales, verified: verified, productURL: nil)
    }

    static let prototypeItems: [Self] = [
        sample("jacket-1", "Vintage leather jacket", .outerwear, "Arlo & Finch", 189, 4.6, 212, 540, verified: true),
        sample("jacket-2", "Oversized moto jacket", .outerwear, "Northline", 245, 4.3, 98, 310),
        sample("jacket-3", "Washed suede bomber", .outerwear, "Hale", 168, 4.7, 340, 720),
        sample("pants-1", "Pleated wool trousers", .pants, "Maison Verde", 98, 4.5, 164, 480, verified: true),
        sample("pants-2", "Wide-leg tailored pants", .pants, "Hale", 84, 4.2, 120, 390),
        sample("pants-3", "Relaxed pleat trouser", .pants, "Arlo & Finch", 112, 4.7, 271, 610),
        sample("belt-1", "Leather belt", .accessories, "Hale", 48, 4.6, 305, 910, verified: true),
        sample("belt-2", "Woven leather belt", .accessories, "Studio Kiln", 56, 4.4, 142, 430),
        sample("belt-3", "Classic dress belt", .accessories, "Maison Verde", 64, 4.8, 410, 780),
        sample("shoes-1", "Chunky loafers", .shoes, "Arlo & Finch", 156, 4.5, 233, 520, verified: true),
        sample("shoes-2", "Penny loafer", .shoes, "Hale", 128, 4.3, 176, 350),
        sample("shoes-3", "Derby shoe", .shoes, "Maison Verde", 174, 4.7, 289, 640)
    ]
}

/// Lets a feed drop a post whose photo cannot be loaded instead of showing a placeholder tile.
struct PostArtworkUnavailableAction {
    let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }
    func callAsFunction(_ postId: String) { handler(postId) }
}

extension EnvironmentValues {
    @Entry var postArtworkUnavailable: PostArtworkUnavailableAction?
    /// Set by the Outfit Preview: show the whole photo at its own proportions instead of filling a fixed box.
    @Entry var postArtworkShowsWholePhoto = false
}

struct PostArtwork: View {
    let post: Post
    var cornerRadius: CGFloat = DSRadius.lg
    @StateObject private var model = PublishedPostImageModel()
    @Environment(\.postArtworkUnavailable) private var onUnavailable
    @Environment(\.postArtworkShowsWholePhoto) private var showsWholePhoto

    var body: some View {
        Group {
            if showsWholePhoto, let image = model.image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if showsWholePhoto {
                filled.aspectRatio(DSPostCard<EmptyView>.defaultPhotoAspectRatio, contentMode: .fit)
            } else {
                filled
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.image == nil ? "Post image unavailable" : "Outfit photo")
        .task(id: post.id + "|" + post.mediaPath) {
            await model.load(post)
            if !Task.isCancelled, model.image == nil { onUnavailable?(post.id) }
        }
    }

    private var filled: some View {
        GeometryReader { geometry in
            ZStack {
                DSColor.tile
                if let image = model.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                } else if model.isLoading {
                    Text("Loading outfit…")
                        .font(DSFont.search)
                        .foregroundStyle(DSColor.textMuted)
                } else {
                    VStack(spacing: DSSpacing.sm) {
                        DSIcon("TablerPhoto", size: 24)
                        Text("Post image unavailable").font(DSFont.search)
                    }
                    .foregroundStyle(DSColor.textMuted)
                }
            }
        }
    }
}
