import SwiftUI

/// Community identity with an optional authenticated profile-photo path.
struct ProfileHeader: View {
    var avatar: Image? = nil
    let name: String
    var username: String? = nil
    /// A muted line under the name, such as the owner's closet summary.
    var detail: String? = nil
    var avatarPath: String? = nil

    @ScaledMetric(relativeTo: .title) private var avatarSize = 80.0

    var body: some View {
        HStack(alignment: .center, spacing: DSSpacing.lg) {
            avatarView
            identity
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var avatarView: some View {
        ProfilePhotoView(path: avatarPath, name: name, size: avatarSize, image: avatar)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            Text(name)
                .font(DSFont.bodyEmphasis)
                .foregroundStyle(DSColor.textPrimary)
            if let username {
                Text(username.hasPrefix("@") ? username : "@\(username)")
                    .font(DSFont.body)
                    .foregroundStyle(DSColor.textMuted)
            }
            if let detail {
                Text(detail)
                    .font(DSFont.search)
                    .foregroundStyle(DSColor.textMuted)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
