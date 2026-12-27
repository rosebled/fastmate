import Combine
import Foundation

private extension Dictionary where Key == String, Value == NSNumber {
    // Extracts total unread count from a dictionary with folder name -> count
    var unreadCount: Int {
        mapValues(\.intValue)
            .reduce(0, { $0 + $1.value })
    }
}

extension WebViewController {
    var unreadCountPublisher: AnyPublisher<Int, Never> {
        let inboxCount = publisher(for: \.inboxUnreadCount)

        let allFoldersCount = publisher(for: \.allFoldersUnreadCount)

        let watchedFolders = UserDefaults.standard.publisher(for: \.watchedFolders)
            .map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }}

        let specificFoldersCount = publisher(for: \.mailboxes)
            .combineLatest(watchedFolders)
            .map { mailboxes, watchedFolders in
                mailboxes.filter { title, _ in watchedFolders.contains(title) }
            }
            .map(\.unreadCount)

        return UserDefaults.standard.publisher(for: \.watchedFolderType)
            .map { type -> AnyPublisher<Int, Never> in
                switch type {
                case .inbox: return inboxCount.eraseToAnyPublisher()
                case .all: return allFoldersCount.eraseToAnyPublisher()
                case .specific: return specificFoldersCount.eraseToAnyPublisher()
                }
            }
            .switchToLatest()
            .eraseToAnyPublisher()
    }
}
