import SmartTubeIOSCore
import SwiftUI

// MARK: - More menu: like, dislike and their totals

extension PlayerView {

    /// Like and dislike totals for the video on screen; nil while loading, unknown or switched off.
    private var currentVoteCounts: VoteCounts? {
        guard store.settings.voteCountsEnabled else { return nil }
        return vm.voteCounts.counts(for: (vm.playerInfo?.video ?? video).id)
    }

    /// A like or dislike button's label: icon and title, with the total underneath when known.
    private func voteLabel(_ title: String, systemImage: String, count: String?) -> some View {
        VStack(spacing: 2) {
            Label(title, systemImage: systemImage)
            if let count {
                Text(count)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder var moreMenuVoteCountsRow: some View {
        if !authService.isSignedIn, let votes = currentVoteCounts {
            HStack(spacing: 24) {
                Label(votes.likesText, systemImage: AppSymbol.thumbsUp)
                Label(votes.dislikesText, systemImage: AppSymbol.thumbsDown)
            }
            .frame(maxWidth: .infinity)
            .padding()
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(votes.summary)
            .accessibilityIdentifier(AccessibilityID.Player.voteCountsRow)
            Divider()
        }
    }

    @ViewBuilder var moreMenuLikeDislikeRow: some View {
        if authService.isSignedIn {
            HStack(spacing: 0) {
                Button {
                    vm.like()
                    showMoreMenu = false
                } label: {
                    voteLabel(
                        vm.likeStatus == .like ? "Liked" : "Like",
                        systemImage: vm.likeStatus == .like
                            ? "\(AppSymbol.thumbsUp).fill" : AppSymbol.thumbsUp,
                        count: currentVoteCounts?.likesText
                    )
                    .frame(maxWidth: .infinity)
                    .padding()
                    .foregroundStyle(vm.likeStatus == .like ? Color.accentColor : .primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AccessibilityID.Player.likeRow)
                #if os(tvOS)
                .background(moreMenuFocusedRow == .like ? Color.gray.opacity(0.35) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .focused($moreMenuFocusedRow, equals: .like)
                #endif
                Divider().frame(height: 44)
                Button {
                    vm.dislike()
                    showMoreMenu = false
                } label: {
                    voteLabel(
                        vm.likeStatus == .dislike ? "Disliked" : "Dislike",
                        systemImage: vm.likeStatus == .dislike
                            ? "\(AppSymbol.thumbsDown).fill" : AppSymbol.thumbsDown,
                        count: currentVoteCounts?.dislikesText
                    )
                    .frame(maxWidth: .infinity)
                    .padding()
                    .foregroundStyle(vm.likeStatus == .dislike ? Color.accentColor : .primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AccessibilityID.Player.dislikeRow)
                #if os(tvOS)
                .background(moreMenuFocusedRow == .dislike ? Color.gray.opacity(0.35) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .focused($moreMenuFocusedRow, equals: .dislike)
                #endif
            }
            Divider()
        }
    }
}
