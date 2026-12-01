import SwiftUI

// Floating pill above the tab bar ("Search Your Closet", "Search Styles"). Tapping opens search;
// use SearchField for the text entry itself.
struct DSFloatingSearchButton: View {
    /// Scrolling content behind the button should add this much bottom padding.
    static let height: CGFloat = 56

    let title: String
    /// Set while a search is applied: adds a trailing button that clears it.
    var onClear: (() -> Void)?
    /// Identifies the search button only; set here so the clear button keeps its own identifier.
    var identifier = ""
    let action: () -> Void

    var body: some View {
        // Siblings, not nested or overlaid on the pill, so a tap on clear never opens search.
        ZStack(alignment: .trailing) {
            searchButton
            if let onClear {
                Button(action: onClear) {
                    DSIcon("TablerCircleXFilled", size: 20)
                        .foregroundStyle(DSColor.textMuted)
                        .frame(width: Self.height, height: Self.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dsPress)
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("search.clear")
            }
        }
    }

    private var searchButton: some View {
        Button(action: action) {
            HStack(spacing: DSSpacing.xs) {
                Image("TablerSearch")
                    .resizable()
                    .frame(width: 13, height: 13)
                    .accessibilityHidden(true)
                Text(title)
                    .font(DSFont.search)
                    .tracking(0.1172)
                    .lineLimit(1)
            }
            .foregroundStyle(DSColor.textPrimary)
            // Keeps a long query clear of the clear button.
            .padding(.horizontal, onClear == nil ? DSSpacing.lg : Self.height)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .background {
                RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous)
                    .fill(DSColor.background)
                    .overlay(
                        RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous)
                            .stroke(DSColor.fieldBorder, lineWidth: 1)
                    )
                    .dsShadow(.floating)
            }
        }
        .buttonStyle(.dsPress)
        .accessibilityIdentifier(identifier)
    }
}

#Preview {
    ZStack(alignment: .bottom) {
        DSColor.tile.ignoresSafeArea()
        VStack(spacing: DSSpacing.lg) {
            DSFloatingSearchButton(title: "Search Your Closet") {}
            DSFloatingSearchButton(title: "Search Styles") {}
        }
        .padding(DSSpacing.lg)
    }
}
