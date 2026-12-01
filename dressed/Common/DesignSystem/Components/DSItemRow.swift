import SwiftUI

// Piece row under an outfit: outfit detail (1280:421) and import review (1253:449).
// Light card with an inset white thumbnail, a title with an optional muted subtitle
// (such as the category), and optional trailing content (usually `DSMoreMenu`).
struct DSItemRow<Thumbnail: View, Trailing: View>: View {
    static var height: CGFloat { 72 }

    let title: String
    var subtitle: String?
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let thumbnail: () -> Thumbnail

    init(title: String, subtitle: String? = nil,
         @ViewBuilder trailing: @escaping () -> Trailing,
         @ViewBuilder thumbnail: @escaping () -> Thumbnail) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
        self.thumbnail = thumbnail
    }

    var body: some View {
        HStack(spacing: DSSpacing.md) {
            thumbnail()
                .padding(DSSpacing.xs + DSSpacing.xxs)
                .frame(width: Self.height - 2 * DSSpacing.sm, height: Self.height - 2 * DSSpacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                        .fill(DSColor.background)
                )
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                Text(title)
                    .font(DSFont.bodyEmphasis)
                    .foregroundStyle(DSColor.textStrong)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(DSFont.search)
                        .foregroundStyle(DSColor.textMuted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.leading, DSSpacing.sm)
        .padding(.trailing, Trailing.self == EmptyView.self ? DSSpacing.lg : DSSpacing.xs)
        .frame(height: Self.height)
        .background(
            RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                .fill(DSColor.raised)
                .overlay(
                    RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                        .stroke(DSColor.divider, lineWidth: 1)
                )
        )
        .accessibilityElement(children: .contain)
    }
}

extension DSItemRow where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, @ViewBuilder thumbnail: @escaping () -> Thumbnail) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() }, thumbnail: thumbnail)
    }
}

// Three grey dots that open a menu of actions: the trailing control on `DSItemRow`.
struct DSMoreMenu<Content: View>: View {
    let accessibilityLabel: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(content: content) {
            DSIcon("TablerDots", size: 20)
                .foregroundStyle(DSColor.textPlaceholder)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(accessibilityLabel)
    }
}

#Preview {
    VStack(spacing: DSSpacing.xs) {
        ForEach(["PreviewSweaterBrown", "PreviewJeans", "PreviewNecklace"], id: \.self) { name in
            DSItemRow(title: "Lorem Ipsum", subtitle: "Tops", trailing: {
                DSMoreMenu(accessibilityLabel: "More options") {
                    Button("Try On") {}
                    Button("Delete", role: .destructive) {}
                }
            }) { Image(name).resizable().scaledToFit() }
        }
        DSItemRow(title: "No actions") { Image("PreviewTeeNavy").resizable().scaledToFit() }
    }
    .padding(DSSpacing.lg)
}
