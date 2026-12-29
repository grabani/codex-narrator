import Foundation

/// An empty selection follows the newest public assistant update. A pinned
/// chat continues receiving both progress and final updates until unpinned.
struct NarrationFocus {
    private(set) var latestChatID: String?
    private(set) var selectedChatID = ""
    private var latestTimestamp = ""

    var activeChatID: String? {
        selectedChatID.isEmpty ? latestChatID : selectedChatID
    }

    mutating func select(_ id: String) { selectedChatID = id }

    mutating func baseline(chats: [NarrationChat]) {
        if latestChatID == nil { latestChatID = chats.first?.id }
    }

    mutating func updates(from events: [NarrationEvent]) -> [NarrationEvent] {
        if let newest = events.last, newest.timestamp >= latestTimestamp {
            latestTimestamp = newest.timestamp
            latestChatID = newest.chatID
        }
        return events.filter { $0.chatID == activeChatID }
    }
}
