import Foundation

/// The Watchlist page's search box and genre menu (the owner's yes, 2026-12-23: "The Watchlist gets
/// a search box and a genre filter"). The box narrows the titles by name as it's typed; the menu has
/// the genres the page's titles have, and keeps those of one. Worked out once for the page each time
/// either changes, never in a card. Kept while the page is kept, and empty again at the next start:
/// nothing of it is saved.
public struct WatchlistFilter: Equatable, Sendable {
    /// What's typed in the box.
    public var words: String
    /// The genre chosen, as `genres` gives it (a word of `Recommending.genreWords`); "" for every one.
    public var genre: String

    public init(words: String = "", genre: String = "") {
        (self.words, self.genre) = (words, genre)
    }

    /// One line of the genre menu: what it keeps by, and what it says.
    public struct Genre: Equatable, Hashable, Sendable {
        public let word: String
        public let name: String
    }

    /// The genres these titles have, each once, by name: two lists' names for one genre meet
    /// ("Science Fiction" is "Sci-Fi"), and "Action & Adventure" is both Action and Adventure
    /// (`Recommending.genreWords`). Said as a title spells it where one does, else in capitals.
    public static func genres(of items: [MediaItem]) -> [Genre] {
        var spelled: [String: String] = [:]
        for item in items {
            for genre in item.genres {
                let whole = genre.trimmingCharacters(in: .whitespaces)
                for word in Recommending.genreWords(whole) {
                    if whole.lowercased() == word {
                        spelled[word] = whole
                    } else if spelled[word] == nil {
                        spelled[word] = word.capitalized
                    }
                }
            }
        }
        return spelled.map { Genre(word: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The genre that counts, of those offered: none when the one chosen isn't among them (it was
    /// chosen on the other half of the page, say).
    public func genreChosen(among offered: [Genre]) -> String {
        offered.contains { $0.word == genre } ? genre : ""
    }

    /// The titles kept: every word typed somewhere in the name (any case, any accent: "law order"
    /// finds Law & Order), and the genre chosen among theirs. In the order they came.
    public func kept(_ items: [MediaItem], offered: [Genre]) -> [MediaItem] {
        let typed = words.split(whereSeparator: \.isWhitespace).map(String.init)
        let genre = genreChosen(among: offered)
        guard !typed.isEmpty || !genre.isEmpty else { return items }
        return items.filter { item in
            let named = typed.allSatisfy {
                item.name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            guard named else { return false }
            return genre.isEmpty || item.genres.contains { Recommending.genreWords($0).contains(genre) }
        }
    }
}
