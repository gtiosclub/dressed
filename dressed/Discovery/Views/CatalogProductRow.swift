import SwiftUI

/// A supplied catalog result. The parent decides what opening the product means.
struct CatalogProductRow: View {
    let product: CatalogProduct
    let onTap: (String) -> Void

    var body: some View {
        Button {
            onTap(product.id)
        } label: {
            CatalogProductRowLayout {
                CatalogProductImage(product: product)
            } details: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(product.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(product.brand ?? product.sourceName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(product.category.rawValue.capitalized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let price = product.formattedPrice {
                        Text(price)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    Label(product.productURL == nil ? "View product" : "View at \(product.sourceName)", tabler: "TablerArrowUpRight", size: 12)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

/// Shared product-style row layout; a published post piece remains a snapshot, not a catalog result.
struct CatalogProductRowLayout<Artwork: View, Details: View>: View {
    let backgroundColor: Color
    let artwork: Artwork
    let details: Details

    init(
        backgroundColor: Color = Color(.secondarySystemBackground),
        @ViewBuilder artwork: () -> Artwork,
        @ViewBuilder details: () -> Details
    ) {
        self.backgroundColor = backgroundColor
        self.artwork = artwork()
        self.details = details()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            artwork
                .frame(width: 72, height: 72)
            details
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct CatalogProductImage: View {
    let product: CatalogProduct

    var body: some View {
        Group {
            if product.displayImageURL?.absoluteString.hasPrefix("/v1/contribution-photos/") == true {
                CatalogMediaImage(url: product.displayImageURL)
            } else {
        AsyncImage(url: product.displayImageURL, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
            if case .success(let image) = phase {
                image.resizable().scaledToFill().transition(.opacity)
            } else {
                GarmentArtwork(category: product.category)
                    .padding(DSSpacing.md)
            }
        }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DSColor.tile)
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
        .accessibilityHidden(true)
    }
}

extension CatalogProduct {
    var formattedPrice: String? {
        if let retailProduct {
            let offers = retailProduct.offers.filter { $0.availability == "inStock" }
            let currencies = Set(offers.compactMap(\.currency))
            let amounts = offers.compactMap { offer -> Decimal? in
                guard let amount = offer.amount else { return nil }
                return Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX"))
            }
            if currencies.count == 1, let currency = currencies.first,
               let low = amounts.min(), let high = amounts.max() {
                let lower = low.formatted(.currency(code: currency))
                return low == high ? lower : "\(lower) – \(high.formatted(.currency(code: currency)))"
            }
        }
        guard let priceCents, let currency else { return nil }
        return (Double(priceCents) / 100).formatted(.currency(code: currency))
    }
}
