import Foundation
import SwiftUI

/// Local-only saved article IDs. Kept outside the ownership database so
/// bookmarks require no account and never alter CloudKit schemas.
final class EditorialBookmarkStore {
    static let defaultsKey = "editorial.savedArticleIDs.v1"

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = EditorialBookmarkStore.defaultsKey) {
        self.defaults = defaults
        self.key = key
    }

    func load() -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    func save(_ ids: Set<String>) {
        defaults.set(ids.sorted(), forKey: key)
    }
}

/// App-scoped editorial state loaded lazily from Browse so app launch stays
/// completely unaffected.
@MainActor
final class EditorialStore: ObservableObject {
    static let shared = EditorialStore()

    @Published private(set) var articles: [EditorialArticle] = []
    @Published private(set) var savedArticleIDs: Set<String>

    private let bookmarks: EditorialBookmarkStore
    private var hasLoaded = false

    init(bookmarks: EditorialBookmarkStore = EditorialBookmarkStore()) {
        self.bookmarks = bookmarks
        self.savedArticleIDs = bookmarks.load()
    }

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        articles = await Task.detached(priority: .userInitiated) {
            (try? EditorialFeed.bundled())?.articles ?? []
        }.value
    }

    func isSaved(_ id: String) -> Bool {
        savedArticleIDs.contains(id)
    }

    func toggleSaved(_ id: String) {
        if savedArticleIDs.contains(id) {
            savedArticleIDs.remove(id)
        } else {
            savedArticleIDs.insert(id)
        }
        bookmarks.save(savedArticleIDs)
    }

    func article(id: String) -> EditorialArticle? {
        articles.first { $0.id == id }
    }

    func articles(matching set: CatalogSet, registry: CardGameRegistry) -> [EditorialArticle] {
        EditorialFeedFiltering.articles(matching: set, in: articles, registry: registry)
    }
}

private struct EditorialStoreKey: EnvironmentKey {
    static var defaultValue: EditorialStore { .shared }
}

extension EnvironmentValues {
    var editorialStore: EditorialStore {
        get { self[EditorialStoreKey.self] }
        set { self[EditorialStoreKey.self] = newValue }
    }
}
