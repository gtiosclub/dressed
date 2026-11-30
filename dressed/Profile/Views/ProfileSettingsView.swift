import SwiftUI

struct ProfileSettingsView: View {
    let onEditProfile: () -> Void
    let onSignOut: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmingSignOut = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.lg) {
                    settingsSection("Account") {
                        Button(action: onEditProfile) {
                            HStack(spacing: DSSpacing.md) {
                                DSIcon("TablerUserCircle", size: 20)
                                    .foregroundStyle(DSColor.iconMuted)
                                Text("Edit Profile")
                                    .foregroundStyle(DSColor.textPrimary)
                                Spacer()
                                DSIcon("TablerChevronRight", size: 20)
                                    .foregroundStyle(DSColor.iconMuted)
                            }
                            .font(DSFont.body)
                            .padding(DSSpacing.lg)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    settingsSection("App") {
                        informationRow("Profile Appearance", value: "Light")
                        Divider().overlay(DSColor.divider)
                            .padding(.horizontal, DSSpacing.lg)
                        informationRow("Orientation", value: "Automatic")
                    }

                    settingsSection("About") {
                        informationRow("Version", value: version)
                        Divider().overlay(DSColor.divider)
                            .padding(.horizontal, DSSpacing.lg)
                        informationRow("Build", value: bundleValue("CFBundleVersion"))
                    }

                    Button {
                        confirmingSignOut = true
                    } label: {
                        Text("Sign Out")
                            .foregroundStyle(DSColor.destructive)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.ds(.secondary))
                    .padding(.top, DSSpacing.sm)
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.background)
            .preferredColorScheme(.light)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    DSCircleButton(content: .icon("TablerX"), accessibilityLabel: "Close Settings") {
                        dismiss()
                    }
                }
            }
            .confirmationDialog("Sign out of Dressed?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive, action: onSignOut)
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func settingsSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            Text(title)
                .font(DSFont.search)
                .foregroundStyle(DSColor.textMuted)
                .padding(.horizontal, DSSpacing.md)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: content)
                .background(DSColor.tile, in: RoundedRectangle(cornerRadius: DSRadius.md))
        }
    }

    private func informationRow(_ title: String, value: String) -> some View {
        HStack(spacing: DSSpacing.md) {
            Text(title)
                .foregroundStyle(DSColor.textPrimary)
            Spacer()
            Text(value)
                .foregroundStyle(DSColor.textMuted)
                .multilineTextAlignment(.trailing)
        }
        .font(DSFont.body)
        .padding(DSSpacing.lg)
        .accessibilityElement(children: .combine)
    }

    private var version: String {
        bundleValue("CFBundleShortVersionString")
    }

    private func bundleValue(_ key: String) -> String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Not available"
        }
        return value
    }
}

#Preview {
    ProfileSettingsView(onEditProfile: {}, onSignOut: {})
}
