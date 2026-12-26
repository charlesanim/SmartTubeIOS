import Foundation

// MARK: - PostingIdentity

/// The account and channel that changes on YouTube go out under. Compare the one from when the user
/// started something with the current one, so that it never goes out under another.
@MainActor
public struct PostingIdentity: Equatable {
    private let account: Int
    private let pageId: String?

    init(account: Int, pageId: String?) {
        self.account = account
        self.pageId = pageId
    }

    public static var current: PostingIdentity {
        PostingIdentity(account: WatchLaterMembershipStore.shared.account, pageId: ActiveChannel.shared.pageId)
    }
}
