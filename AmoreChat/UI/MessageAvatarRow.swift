import SwiftUI

/// Shared by the transcript and layout tests. Styling remains owned by each bubble.
/// The leading/trailing gutter is measured once, and the avatar never stretches a short bubble.
struct MessageAvatarLayout: Equatable {
    static let avatarSize: CGFloat = 36
    static let avatarSpacing: CGFloat = 8
    let user: Bool
    let showAvatar: Bool
    let wide: Bool

    var avatarGutter: CGFloat { showAvatar ? Self.avatarSize + Self.avatarSpacing : 0 }
    var oppositeGutter: CGFloat { user && !wide ? 48 : 0 }
    func bodyMaximumWidth(in width: CGFloat) -> CGFloat {
        max(0, width - avatarGutter - oppositeGutter)
    }
}

struct MessageAvatarRow<Content: View, Avatar: View>: View {
    let layout: MessageAvatarLayout
    let columnWidth: CGFloat
    @ViewBuilder let content: () -> Content
    @ViewBuilder let avatar: () -> Avatar

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if layout.user { Spacer(minLength: layout.oppositeGutter) }
            if layout.showAvatar && !layout.user {
                avatar().frame(width: MessageAvatarLayout.avatarSize, height: MessageAvatarLayout.avatarSize)
                Spacer().frame(width: MessageAvatarLayout.avatarSpacing)
            }
            content()
                .frame(maxWidth: layout.bodyMaximumWidth(in: columnWidth),
                       alignment: layout.user ? .trailing : .leading)
                .layoutPriority(1)
            if layout.showAvatar && layout.user {
                Spacer().frame(width: MessageAvatarLayout.avatarSpacing)
                avatar().frame(width: MessageAvatarLayout.avatarSize, height: MessageAvatarLayout.avatarSize)
            }
            if !layout.user { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, alignment: layout.user ? .trailing : .leading)
    }
}
