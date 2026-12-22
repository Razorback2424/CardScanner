import SwiftUI

/// Prominent horizontal editorial shelf embedded directly on the Browse landing
/// screen between the release pager and the game gallery.
struct BrowseEditorialShelf: View {
    let articles: [EditorialArticle]
    let savedArticleIDs: Set<String>
    let usableWidth: CGFloat
    let style: BrowseLandingStyle

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var headingSize: CGFloat = 22
    @ScaledMetric(relativeTo: .subheadline) private var seeAllSize: CGFloat = 14

    private var shelfArticles: [EditorialArticle] {
        Array(articles.prefix(5))
    }

    private var cardWidth: CGFloat {
        if dynamicTypeSize.isAccessibilitySize {
            return max(usableWidth, 260)
        }
        return min(max(usableWidth * 0.82, 260), 336)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Guides & News")
                    .font(.system(size: headingSize, weight: .bold, design: .serif))
                    .tracking(-0.5)
                    .foregroundStyle(style.displaySerif)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 8)

                NavigationLink(value: EditorialRoute.feed) {
                    HStack(spacing: 4) {
                        Text("See all")
                            .font(.system(size: seeAllSize, weight: .semibold))
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(style.secondaryText)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("See all guides and news")
            }

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(shelfArticles) { article in
                        NavigationLink(value: EditorialRoute.article(article.id)) {
                            BrowseEditorialTeaserCard(
                                article: article,
                                isSaved: savedArticleIDs.contains(article.id),
                                style: style
                            )
                            .frame(width: cardWidth)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

private struct BrowseEditorialTeaserCard: View {
    let article: EditorialArticle
    let isSaved: Bool
    let style: BrowseLandingStyle

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var eyebrowSize: CGFloat = 10
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) private var metaSize: CGFloat = 12

    private var isFresh: Bool { EditorialCopy.isFresh(article.summary) }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    textColumn
                    if article.summary.coverCard != nil {
                        artworkThumb(width: 72, height: 99)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    textColumn
                        .frame(maxWidth: .infinity, alignment: .leading)
                    artworkThumb(width: 68, height: 92)
                }
            }
        }
        .padding(14)
        .frame(minHeight: 118, alignment: .leading)
        .background(
            style.editorialCardBackground,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style.editorialCardBorder, lineWidth: 0.75)
        }
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            EditorialCopy.cardAccessibilityLabel(
                for: article.summary,
                isSaved: isSaved,
                isFresh: isFresh
            )
        )
        .accessibilityAddTraits(.isButton)
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if isFresh {
                    Circle()
                        .fill(style.newReleaseDot)
                        .frame(width: 6, height: 6)
                }
                Text(EditorialCopy.kicker(for: article.summary))
                    .font(.system(size: eyebrowSize, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)
            }

            Text(article.summary.title)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(style.primaryText)
                .multilineTextAlignment(.leading)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Text(EditorialCopy.compactMeta(for: article.summary))
                    .font(.system(size: metaSize, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(style.secondaryText)
                if isSaved {
                    Image(systemName: "bookmark.fill")
                        .font(.caption2)
                        .foregroundStyle(style.secondaryText)
                }
            }
        }
    }

    private func artworkThumb(width: CGFloat, height: CGFloat) -> some View {
        let mountGame = article.summary.game ?? article.summary.coverCard?.game
        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(style.mountBackground(for: mountGame))
            .frame(width: width, height: height)
            .overlay {
                if let cover = article.summary.coverCard {
                    BrowseCardImage(
                        candidateGroups: cover.candidateGroups,
                        fallbackLabel: cover.setCode.isEmpty
                            ? BrowseLandingCopy.gameFallbackInitial(for: cover.game)
                            : cover.setCode.uppercased(),
                        style: style
                    )
                    .frame(width: width * 0.72, height: (width * 0.72) / 0.727)
                    .rotationEffect(.degrees(7))
                    .shadow(color: .black.opacity(style.isDark ? 0.30 : 0.16), radius: 4, x: 0, y: 3)
                } else {
                    Image(systemName: "book.pages")
                        .font(.title3)
                        .foregroundStyle(style.secondaryText)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Full filterable editorial feed pushed from Browse's "See all" control.
struct EditorialFeedView: View {
    @ObservedObject var editorialStore: EditorialStore
    let catalog: any BrowseCatalogProviding
    let rankedGames: [CardGame]

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var mastheadSize: CGFloat = 30

    @State private var selectedTopic: EditorialTopic?
    @State private var selectedGame: CardGame?
    @State private var showsSavedOnly = false

    private var style: BrowseLandingStyle {
        BrowseLandingStyle(
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            displayScale: displayScale
        )
    }

    private var supportedGames: [CardGame] {
        let eligible = catalog.gameRegistry.games(supporting: .browse)
        let eligibleSet = Set(eligible)
        let ordered = rankedGames.filter { eligibleSet.contains($0) }
        let missing = eligible.filter { !ordered.contains($0) }
        return ordered + missing
    }

    private var filteredArticles: [EditorialArticle] {
        EditorialFeedFiltering.filter(
            editorialStore.articles,
            topic: selectedTopic,
            game: selectedGame,
            savedOnly: showsSavedOnly,
            savedIDs: editorialStore.savedArticleIDs,
            registry: catalog.gameRegistry
        )
    }

    private var isUnfiltered: Bool {
        selectedTopic == nil && selectedGame == nil && !showsSavedOnly
    }

    private var featuredArticle: EditorialArticle? {
        guard isUnfiltered else { return nil }
        return filteredArticles.first(where: \.summary.isFeatured) ?? filteredArticles.first
    }

    private var listArticles: [EditorialArticle] {
        guard let featured = featuredArticle else { return filteredArticles }
        return filteredArticles.filter { $0.id != featured.id }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Guides & News")
                        .font(.system(size: mastheadSize, weight: .bold, design: .serif))
                        .tracking(-0.7)
                        .foregroundStyle(style.displaySerif)
                        .accessibilityAddTraits(.isHeader)

                    topicChipBar
                }
                .padding(.top, 12)
                .padding(.bottom, 18)

                if filteredArticles.isEmpty {
                    emptyState
                        .padding(.top, 36)
                } else {
                    if let featured = featuredArticle {
                        NavigationLink {
                            EditorialArticleView(
                                article: featured,
                                editorialStore: editorialStore,
                                catalog: catalog
                            )
                        } label: {
                            EditorialFeedHeroCard(
                                article: featured,
                                isSaved: editorialStore.isSaved(featured.id),
                                style: style
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 22)
                    }

                    if !listArticles.isEmpty {
                        HStack(alignment: .firstTextBaseline) {
                            Text(showsSavedOnly ? "Saved" : "Latest")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(style.displaySerif)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            Text("\(listArticles.count) \(listArticles.count == 1 ? "article" : "articles")")
                                .font(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(style.secondaryText)
                        }
                        .padding(.bottom, 8)

                        ForEach(Array(listArticles.enumerated()), id: \.element.id) { index, article in
                            if index > 0 {
                                Rectangle()
                                    .fill(style.separatorColor)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: style.separatorThickness)
                            }
                            NavigationLink {
                                EditorialArticleView(
                                    article: article,
                                    editorialStore: editorialStore,
                                    catalog: catalog
                                )
                            } label: {
                                EditorialFeedRow(
                                    article: article,
                                    isSaved: editorialStore.isSaved(article.id),
                                    style: style
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .contentWidthLimit(.standard)
            .safeAreaPadding(.bottom, 28)
        }
        .background(style.canvas.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 2) {
                    Menu {
                        Button {
                            selectedGame = nil
                        } label: {
                            if selectedGame == nil {
                                Label("All games", systemImage: "checkmark")
                            } else {
                                Text("All games")
                            }
                        }
                        Divider()
                        ForEach(supportedGames) { game in
                            Button {
                                selectedGame = game
                            } label: {
                                if selectedGame == game {
                                    Label(game.label, systemImage: "checkmark")
                                } else {
                                    Text(game.label)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.body.weight(.medium))
                            .foregroundStyle(selectedGame == nil ? style.primaryText : style.newReleaseDot)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(selectedGame.map { "Filter by game, \($0.label)" } ?? "Filter by game")

                    Button {
                        showsSavedOnly.toggle()
                    } label: {
                        Image(systemName: showsSavedOnly ? "bookmark.fill" : "bookmark")
                            .font(.body.weight(.medium))
                            .foregroundStyle(showsSavedOnly ? style.newReleaseDot : style.primaryText)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showsSavedOnly ? "Showing saved articles" : "Saved articles")
                }
                .padding(.horizontal, 4)
                .appPillGlass(interactive: true)
            }
        }
    }

    private var topicChipBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if let game = selectedGame {
                    Button {
                        selectedGame = nil
                    } label: {
                        HStack(spacing: 5) {
                            Text(game.label)
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(style.canvas)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .background(style.newReleaseDot, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear game filter, \(game.label)")
                }
                topicChip(label: "All", isSelected: selectedTopic == nil) {
                    selectedTopic = nil
                }
                ForEach(EditorialTopic.allCases) { topic in
                    topicChip(label: topic.label, isSelected: selectedTopic == topic) {
                        selectedTopic = (selectedTopic == topic) ? nil : topic
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func topicChip(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isSelected ? style.canvas : style.primaryText)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(
                    isSelected ? style.displaySerif : style.editorialCardBackground,
                    in: Capsule()
                )
                .overlay {
                    if !isSelected {
                        Capsule()
                            .strokeBorder(style.editorialCardBorder, lineWidth: 0.75)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var hasSupportedSavedArticles: Bool {
        EditorialFeedFiltering.supportedArticles(
            editorialStore.articles,
            registry: catalog.gameRegistry
        ).contains { editorialStore.savedArticleIDs.contains($0.id) }
    }

    @ViewBuilder
    private var emptyState: some View {
        if showsSavedOnly && hasSupportedSavedArticles {
            ContentUnavailableView {
                Label("No matching saved guides", systemImage: "bookmark")
            } description: {
                Text("Try clearing a topic or game filter to see your saved articles.")
            } actions: {
                Button("Clear filters") {
                    selectedTopic = nil
                    selectedGame = nil
                }
                .buttonStyle(.bordered)
            }
        } else if showsSavedOnly {
            ContentUnavailableView(
                "No saved articles",
                systemImage: "bookmark",
                description: Text("Bookmark a guide to keep it handy for offline reading.")
            )
        } else {
            ContentUnavailableView {
                Label("No matching guides", systemImage: "book.pages")
            } description: {
                Text("Try clearing a topic or game filter.")
            } actions: {
                Button("Show all") {
                    selectedTopic = nil
                    selectedGame = nil
                    showsSavedOnly = false
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

private struct EditorialFeedHeroCard: View {
    let article: EditorialArticle
    let isSaved: Bool
    let style: BrowseLandingStyle

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var eyebrowSize: CGFloat = 10.5
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 24
    @ScaledMetric(relativeTo: .subheadline) private var dekSize: CGFloat = 14
    @ScaledMetric(relativeTo: .caption) private var metaSize: CGFloat = 12.5

    private var isFresh: Bool { EditorialCopy.isFresh(article.summary) }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 14) {
                    copyColumn
                    if let cover = article.summary.coverCard {
                        heroCardArt(cover, width: 112)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 14) {
                    copyColumn
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let cover = article.summary.coverCard {
                        heroCardArt(cover, width: 102)
                    }
                }
            }
        }
        .padding(18)
        .background(
            style.editorialCardBackground,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(style.editorialCardBorder, lineWidth: 0.75)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            EditorialCopy.cardAccessibilityLabel(
                for: article.summary,
                isSaved: isSaved,
                isFresh: isFresh
            )
        )
        .accessibilityAddTraits(.isButton)
    }

    private var copyColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if isFresh {
                    Circle()
                        .fill(style.newReleaseDot)
                        .frame(width: 7, height: 7)
                }
                Text(EditorialCopy.kicker(for: article.summary))
                    .font(.system(size: eyebrowSize, weight: .semibold))
                    .tracking(1.3)
                    .foregroundStyle(style.secondaryText)
            }

            Text(article.summary.title)
                .font(.system(size: titleSize, weight: .bold, design: .serif))
                .tracking(-0.5)
                .foregroundStyle(style.displaySerif)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            Text(article.summary.dek)
                .font(.system(size: dekSize))
                .foregroundStyle(style.secondaryText)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Text(EditorialCopy.compactMeta(for: article.summary, includeDate: true))
                    .font(.system(size: metaSize))
                    .monospacedDigit()
                    .foregroundStyle(style.secondaryText)
                if isSaved {
                    Image(systemName: "bookmark.fill")
                        .font(.caption2)
                        .foregroundStyle(style.secondaryText)
                }
            }
            .padding(.top, 2)
        }
    }

    private func heroCardArt(_ cover: EditorialCardReference, width: CGFloat) -> some View {
        let height = width / 0.727
        return BrowseCardImage(
            candidateGroups: cover.candidateGroups,
            fallbackLabel: cover.setCode.isEmpty
                ? BrowseLandingCopy.gameFallbackInitial(for: cover.game)
                : cover.setCode.uppercased(),
            style: style
        )
        .frame(width: width, height: height)
        .rotationEffect(.degrees(7))
        .shadow(color: .black.opacity(style.isDark ? 0.34 : 0.18), radius: 6, x: 0, y: 5)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }
}

private struct EditorialFeedRow: View {
    let article: EditorialArticle
    let isSaved: Bool
    let style: BrowseLandingStyle

    @ScaledMetric(relativeTo: .caption2) private var eyebrowSize: CGFloat = 10
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) private var metaSize: CGFloat = 12.5

    private var isFresh: Bool { EditorialCopy.isFresh(article.summary) }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            thumbnail
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if isFresh {
                        Circle()
                            .fill(style.newReleaseDot)
                            .frame(width: 6, height: 6)
                    }
                    Text(EditorialCopy.kicker(for: article.summary))
                        .font(.system(size: eyebrowSize, weight: .semibold))
                        .tracking(1.1)
                        .foregroundStyle(style.secondaryText)
                        .lineLimit(1)
                }

                Text(article.summary.title)
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(style.primaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Text(EditorialCopy.compactMeta(for: article.summary, includeDate: true))
                        .font(.system(size: metaSize))
                        .monospacedDigit()
                        .foregroundStyle(style.secondaryText)
                    if isSaved {
                        Image(systemName: "bookmark.fill")
                            .font(.caption2)
                            .foregroundStyle(style.secondaryText)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(style.secondaryText.opacity(0.6))
        }
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            EditorialCopy.cardAccessibilityLabel(
                for: article.summary,
                isSaved: isSaved,
                isFresh: isFresh
            )
        )
        .accessibilityAddTraits(.isButton)
    }

    private var thumbnail: some View {
        let mountGame = article.summary.game ?? article.summary.coverCard?.game
        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(style.mountBackground(for: mountGame))
            .frame(width: 60, height: 68)
            .overlay {
                if let cover = article.summary.coverCard {
                    BrowseCardImage(
                        candidateGroups: cover.candidateGroups,
                        fallbackLabel: cover.setCode.isEmpty
                            ? BrowseLandingCopy.gameFallbackInitial(for: cover.game)
                            : cover.setCode.uppercased(),
                        style: style
                    )
                    .frame(width: 38, height: 52)
                    .rotationEffect(.degrees(5))
                    .shadow(color: .black.opacity(style.isDark ? 0.28 : 0.14), radius: 3, x: 0, y: 2)
                } else {
                    Image(systemName: "doc.text")
                        .font(.body)
                        .foregroundStyle(style.secondaryText)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Native SwiftUI article reader with live catalog-bound card and set embeds.
struct EditorialArticleView: View {
    let article: EditorialArticle
    @ObservedObject var editorialStore: EditorialStore
    let catalog: any BrowseCatalogProviding

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 30
    @ScaledMetric(relativeTo: .title3) private var headingSize: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @ScaledMetric(relativeTo: .caption2) private var eyebrowSize: CGFloat = 11

    private var style: BrowseLandingStyle {
        BrowseLandingStyle(
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            displayScale: displayScale
        )
    }

    private var isSaved: Bool {
        editorialStore.isSaved(article.id)
    }

    private var supportedFeaturedCards: [EditorialCardReference] {
        article.featuredCards.filter { catalog.gameRegistry.supports($0.game, .browse) }
    }

    private var relatedArticles: [EditorialArticle] {
        let supportedIDs = Set(
            EditorialFeedFiltering.supportedArticles(
                editorialStore.articles,
                registry: catalog.gameRegistry
            ).map(\.id)
        )
        var seen: Set<String> = []
        return article.relatedArticleIDs.compactMap { id in
            guard id != article.id,
                  supportedIDs.contains(id),
                  seen.insert(id).inserted else { return nil }
            return editorialStore.article(id: id)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let cover = article.summary.coverCard {
                    heroArtworkBanner(cover)
                } else if let coverURL = article.summary.safeCoverImageURL {
                    heroImageBanner(coverURL)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 7) {
                        if EditorialCopy.isFresh(article.summary) {
                            Circle()
                                .fill(style.newReleaseDot)
                                .frame(width: 7, height: 7)
                        }
                        Text(EditorialCopy.kicker(for: article.summary))
                            .font(.system(size: eyebrowSize, weight: .semibold))
                            .tracking(1.3)
                            .foregroundStyle(style.secondaryText)
                    }

                    Text(article.summary.title)
                        .font(.system(size: titleSize, weight: .bold, design: .serif))
                        .tracking(-0.7)
                        .foregroundStyle(style.displaySerif)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    Text(article.summary.dek)
                        .font(.system(size: bodySize))
                        .foregroundStyle(style.secondaryText)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(EditorialCopy.bylineMeta(for: article.summary))
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(style.secondaryText)
                }

                Rectangle()
                    .fill(style.separatorColor)
                    .frame(maxWidth: .infinity)
                    .frame(height: style.separatorThickness)

                ForEach(article.blocks) { block in
                    blockView(block)
                }

                if !supportedFeaturedCards.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Cards in this guide")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(style.displaySerif)
                            .accessibilityAddTraits(.isHeader)

                        ForEach(supportedFeaturedCards) { reference in
                            EditorialCatalogCardRow(
                                reference: reference,
                                catalog: catalog,
                                style: style
                            )
                        }
                    }
                    .padding(.top, 8)
                }

                if !relatedArticles.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("More guides")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(style.displaySerif)
                            .accessibilityAddTraits(.isHeader)

                        ForEach(Array(relatedArticles.enumerated()), id: \.element.id) { index, related in
                            if index > 0 {
                                Rectangle()
                                    .fill(style.separatorColor)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: style.separatorThickness)
                            }
                            NavigationLink {
                                EditorialArticleView(
                                    article: related,
                                    editorialStore: editorialStore,
                                    catalog: catalog
                                )
                            } label: {
                                EditorialFeedRow(
                                    article: related,
                                    isSaved: editorialStore.isSaved(related.id),
                                    style: style
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
            .contentWidthLimit(.standard)
        }
        .background(style.canvas.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 2) {
                    Button {
                        editorialStore.toggleSaved(article.id)
                    } label: {
                        Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                            .font(.body.weight(.medium))
                            .foregroundStyle(isSaved ? style.newReleaseDot : style.primaryText)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isSaved ? "Remove saved article" : "Save article")

                    ShareLink(
                        item: "\(article.summary.title)\n\n\(article.summary.dek)"
                    ) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.body.weight(.medium))
                            .foregroundStyle(style.primaryText)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Share article")
                }
                .padding(.horizontal, 4)
                .appPillGlass(interactive: true)
            }
        }
    }

    private func heroArtworkBanner(_ cover: EditorialCardReference) -> some View {
        let mountGame = article.summary.game ?? cover.game
        return RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(style.mountBackground(for: mountGame))
            .frame(maxWidth: .infinity)
            .frame(height: 224)
            .overlay {
                BrowseCardImage(
                    candidateGroups: cover.candidateGroups,
                    fallbackLabel: cover.setCode.isEmpty
                        ? BrowseLandingCopy.gameFallbackInitial(for: cover.game)
                        : cover.setCode.uppercased(),
                    style: style
                )
                .frame(width: 126, height: 173)
                .rotationEffect(.degrees(7))
                .shadow(color: .black.opacity(style.isDark ? 0.36 : 0.20), radius: 9, x: 0, y: 6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityHidden(true)
    }

    private func heroImageBanner(_ url: URL) -> some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(style.mountBackground(for: article.summary.game))
            .frame(maxWidth: .infinity)
            .frame(height: 224)
            .overlay {
                CatalogCachedImage(
                    candidates: [.remote(url)],
                    targetPixelSize: 900,
                    showsPlaceholder: false,
                    contentMode: .fill
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func blockView(_ block: EditorialBlock) -> some View {
        switch block {
        case let .heading(_, text):
            Text(text)
                .font(.system(size: headingSize, weight: .bold))
                .foregroundStyle(style.displaySerif)
                .padding(.top, 6)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

        case let .paragraph(_, text):
            Text(text)
                .font(.system(size: bodySize, design: .serif))
                .foregroundStyle(style.primaryText)
                .lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)

        case let .callout(_, title, text):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(style.newReleaseDot)
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 4) {
                    if let title, !title.isEmpty {
                        Text(title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(style.displaySerif)
                    }
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(style.primaryText)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                style.calloutBackground,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )

        case let .checklist(_, title, items):
            VStack(alignment: .leading, spacing: 10) {
                if let title, !title.isEmpty {
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(style.displaySerif)
                }
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(style.secondaryText)
                            .padding(.top, 2)
                        Text(item)
                            .font(.subheadline)
                            .foregroundStyle(style.primaryText)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                style.editorialCardBackground,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(style.editorialCardBorder, lineWidth: 0.75)
            }

        case let .comparison(_, title, left, right):
            VStack(alignment: .leading, spacing: 10) {
                if let title, !title.isEmpty {
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(style.displaySerif)
                }
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 10) {
                        comparisonCard(left)
                        comparisonCard(right)
                    }
                } else {
                    HStack(alignment: .top, spacing: 10) {
                        comparisonCard(left)
                        comparisonCard(right)
                    }
                }
            }

        case let .card(_, reference):
            if catalog.gameRegistry.supports(reference.game, .browse) {
                EditorialCatalogCardRow(
                    reference: reference,
                    catalog: catalog,
                    style: style
                )
            }

        case let .set(_, reference):
            if catalog.gameRegistry.supports(reference.game, .browse) {
                EditorialSetLinkRow(
                    reference: reference,
                    catalog: catalog,
                    style: style
                )
            }
        }
    }

    private func comparisonCard(_ item: EditorialComparisonItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.label)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(style.displaySerif)
            Text(item.detail)
                .font(.footnote)
                .foregroundStyle(style.secondaryText)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            style.editorialCardBackground,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style.editorialCardBorder, lineWidth: 0.75)
        }
    }
}

/// Live catalog-bound card row: resolves exact printing, live owned count,
/// live quote, and optional exact-printing TCGplayer link. Always opens
/// `CatalogCardDetailView` so ownership writes follow ScanStash's normal
/// exact-finish confirmation flow.
struct EditorialCatalogCardRow: View {
    let reference: EditorialCardReference
    let catalog: any BrowseCatalogProviding
    let style: BrowseLandingStyle

    @EnvironmentObject private var projectionStore: CollectionProjectionStore
    @State private var resolvedSummary: CatalogCardSummary?
    @State private var resolvedDetails: CatalogCardDetails?
    @State private var quote: CatalogBrowseQuote?
    @State private var didResolve = false

    private var variant: PhysicalVariant { PhysicalVariant.resolving(reference.variantID) }

    private var ownedQuantity: Int {
        guard var summary = resolvedSummary,
              let ownership = projectionStore.snapshot?.ownership else { return 0 }
        // The row names one finish, so it counts only copies of that finish.
        if summary.masterSetVariant == nil {
            summary.masterSetVariant = variant
        }
        return ownership.quantity(of: summary)
    }

    private var thumbnailCandidateGroups: [[PokemonArtworkFallbacks.Candidate]] {
        var groups = reference.candidateGroups
        var seen: Set<URL> = Set(groups.compactMap { group in
            guard let first = group.first, case let .remote(url) = first else { return nil }
            return url
        })
        if let summary = resolvedSummary {
            for url in [summary.imageURL, summary.thumbnailURL].compactMap({ $0 }) {
                guard url.scheme?.lowercased() == "https", url.host != nil else { continue }
                let candidates = BrowseLandingArtwork.highResolutionReleaseCandidates(from: url, game: reference.game)
                guard let first = candidates.first,
                      case let .remote(primary) = first,
                      seen.insert(primary).inserted else { continue }
                groups.append(candidates)
            }
        }
        return groups
    }

    private var marketplaceDestination: TCGplayerLinkBuilder.Destination? {
        guard let details = resolvedDetails else { return nil }
        return TCGplayerLinkBuilder.destination(
            for: details.card,
            variant: variant,
            pokemonPrintRun: reference.printRun
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                destinationView
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    BrowseCardImage(
                        candidateGroups: thumbnailCandidateGroups,
                        fallbackLabel: reference.setCode.uppercased(),
                        style: style
                    )
                    .frame(width: 50, height: 69)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(reference.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(style.primaryText)
                            .lineLimit(2)

                        Text(reference.metadataLine)
                            .font(.caption)
                            .foregroundStyle(style.secondaryText)
                            .lineLimit(2)

                        if ownedQuantity > 0 {
                            Text("In your collection · \(ownedQuantity)")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(Color.green)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .trailing, spacing: 4) {
                        if let amount = quote?.amount {
                            Text(amount, format: .currency(code: "USD"))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(style.primaryText)
                            if let staleLabel = quote?.staleAlertLabel {
                                Text(staleLabel)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                            }
                        } else if didResolve {
                            Text("—")
                                .font(.subheadline)
                                .foregroundStyle(style.secondaryText)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(style.secondaryText.opacity(0.6))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let destination = marketplaceDestination {
                TCGplayerMarketplaceLink(
                    destination: destination.url,
                    accessibilityTitle: destination.accessibilityLabel,
                    accessibilityID: "editorial-tcgplayer-link"
                ) {
                    HStack(spacing: 6) {
                        Text(destination.title)
                            .font(.footnote.weight(.semibold))
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(style.primaryText)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(
                        style.canvas,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(style.editorialCardBorder, lineWidth: 0.75)
                    }
                }
            }
        }
        .padding(14)
        .background(
            style.editorialCardBackground,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style.editorialCardBorder, lineWidth: 0.75)
        }
        .task(id: reference.id) {
            await resolveCatalogCard()
        }
    }

    @ViewBuilder
    private var destinationView: some View {
        if let resolvedSummary {
            CatalogCardDetailView(
                summary: resolvedSummary,
                catalog: catalog,
                openingFinishID: reference.variantID,
                initialDetails: resolvedDetails
            )
        } else {
            CollectionCatalogDestination(
                lookup: reference.catalogLookup,
                openingFinishID: reference.variantID,
                catalog: catalog
            ) {
                ContentUnavailableView(
                    reference.name,
                    systemImage: "rectangle.portrait",
                    description: Text("This printing could not be loaded from the catalog right now.")
                )
            }
        }
    }

    private static func browseQuote(_ price: NormalizedPrice) -> CatalogBrowseQuote {
        CatalogBrowseQuote(amount: price.unitMarketPriceUSD, status: .priced,
                           asOf: price.sourceUpdatedAt, source: price.source)
    }

    private func resolveCatalogCard() async {
        // The task reruns whenever the row reappears. Keep what is on screen:
        // clearing it would also rebuild a card page opened from this row.
        defer { if !Task.isCancelled { didResolve = true } }
        do {
            let scopedSetIDs: Set<CatalogSetID> = reference.setID.isEmpty
                ? []
                : [CatalogSetID(game: reference.game, providerID: reference.setID, pokemonPrintRun: reference.printRun)]
            guard var summary = try await reference.catalogLookup.summary(in: catalog, setIDs: scopedSetIDs),
                  !Task.isCancelled else { return }

            if summary.masterSetVariant?.id != reference.variantID,
               let directory = try? await catalog.sets(for: reference.game),
               let matchingSet = directory.first(where: { $0.catalogID == summary.setID }),
               let localCards = try? await catalog.completeLocalCards(in: matchingSet),
               let exactSlot = localCards.first(where: {
                   $0.game == reference.game
                       && $0.providerID.caseInsensitiveCompare(reference.providerID) == .orderedSame
                       && $0.pokemonPrintRun == reference.printRun
                       && $0.masterSetVariant?.id == reference.variantID
               }) {
                summary = exactSlot
            }

            guard !Task.isCancelled else { return }
            resolvedSummary = summary

            if let installed = await catalog.installedDetails(for: summary),
               reference.catalogLookup.matches(installed, summary: summary) {
                resolvedDetails = installed
            } else if let loaded = try? await catalog.details(for: summary),
                      reference.catalogLookup.matches(loaded, summary: summary) {
                resolvedDetails = loaded
            }

            guard !Task.isCancelled else { return }

            if let cached = await catalog.referenceQuotes(for: summary, variants: [variant])[variant.id] {
                quote = Self.browseQuote(cached)
            }
            guard !Task.isCancelled else { return }
            if quote == nil || quote?.staleAlertLabel != nil,
               let live = try? await catalog.price(for: summary, variant: variant).usablePrice,
               !Task.isCancelled {
                quote = Self.browseQuote(live)
            }
        } catch {
            // Degrade gracefully when offline or if the printing is unavailable.
        }
    }
}

/// Live set link inside an article showing set completion progress and pushing
/// `CatalogSetCardsView`.
struct EditorialSetLinkRow: View {
    let reference: EditorialSetReference
    let catalog: any BrowseCatalogProviding
    let style: BrowseLandingStyle

    @EnvironmentObject private var projectionStore: CollectionProjectionStore
    @State private var resolvedSet: CatalogSet?

    private var completion: SetCompletion? {
        guard let resolvedSet,
              let ownership = projectionStore.snapshot?.ownership else { return nil }
        return ownership.directoryProgress(for: resolvedSet)
    }

    var body: some View {
        Group {
            if let resolvedSet {
                NavigationLink {
                    CatalogSetCardsView(set: resolvedSet, catalog: catalog)
                } label: {
                    rowContent(
                        subtitle: reference.caption,
                        completion: completion,
                        showsChevron: true
                    )
                }
                .buttonStyle(.plain)
            } else {
                rowContent(subtitle: reference.caption, completion: nil, showsChevron: false)
            }
        }
        .task(id: reference.id) {
            resolvedSet = nil
            guard let sets = try? await catalog.sets(for: reference.game),
                  !Task.isCancelled else { return }
            if !reference.providerSetID.isEmpty {
                resolvedSet = sets.first {
                    $0.providerID.caseInsensitiveCompare(reference.providerSetID) == .orderedSame
                }
            } else if !reference.code.isEmpty {
                resolvedSet = sets.first {
                    $0.code.caseInsensitiveCompare(reference.code) == .orderedSame
                }
            }
        }
    }

    private func rowContent(subtitle: String?, completion: SetCompletion?, showsChevron: Bool) -> some View {
        let progressText = completion.flatMap(BrowseLandingCopy.releaseProgressText)
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(style.mountBackground(for: reference.game))
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "square.stack.3d.up")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(style.displaySerif)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(reference.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.primaryText)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(style.secondaryText)
                        .lineLimit(2)
                }
                if let progressText {
                    Text(progressText)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(style.secondaryText)
                    if let fraction = completion?.fraction {
                        GeometryReader { proxy in
                            let clamped = min(max(fraction, 0), 1)
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(style.progressTrack)
                                Capsule()
                                    .fill(style.progressFill)
                                    .frame(width: proxy.size.width * clamped)
                            }
                        }
                        .frame(maxWidth: 150)
                        .frame(height: 2.5)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.secondaryText.opacity(0.6))
            }
        }
        .padding(14)
        .background(
            style.editorialCardBackground,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style.editorialCardBorder, lineWidth: 0.75)
        }
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Contextual guide strip shown at the top of `CatalogSetCardsView` when an
/// editorial guide references that set. Uses `@Environment(\.editorialStore)`
/// so standalone set views never require an ancestor `@EnvironmentObject`.
struct SetEditorialBanner: View {
    let set: CatalogSet
    let catalog: any BrowseCatalogProviding

    @Environment(\.editorialStore) private var editorialStore
    @Environment(\.catalogCardSelection) private var catalogCardSelection

    var body: some View {
        // Guides link to other games, whose cards a card picker cannot accept.
        if catalogCardSelection == nil {
            SetEditorialBannerContent(
                set: set,
                catalog: catalog,
                editorialStore: editorialStore
            )
        }
    }
}

private struct SetEditorialBannerContent: View {
    let set: CatalogSet
    let catalog: any BrowseCatalogProviding
    @ObservedObject var editorialStore: EditorialStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.displayScale) private var displayScale

    private var style: BrowseLandingStyle {
        BrowseLandingStyle(
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            displayScale: displayScale
        )
    }

    private var matchingArticle: EditorialArticle? {
        editorialStore.articles(matching: set, registry: catalog.gameRegistry).first
    }

    var body: some View {
        Group {
            if let article = matchingArticle {
                NavigationLink {
                    EditorialArticleView(
                        article: article,
                        editorialStore: editorialStore,
                        catalog: catalog
                    )
                } label: {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(style.newReleaseDot)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)

                        Text("\(article.summary.topic.kicker) · \(article.summary.title)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(
                        Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .contentWidthLimit(.standard)
                .accessibilityLabel("Read \(article.summary.topic.label) guide: \(article.summary.title)")
            }
        }
        .task {
            await editorialStore.loadIfNeeded()
        }
    }
}
