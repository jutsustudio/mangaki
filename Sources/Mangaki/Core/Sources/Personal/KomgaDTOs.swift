import Foundation

/// Spring-style pagination envelope used everywhere in Komga's REST API.
struct KomgaPage<T: Decodable>: Decodable {
    let content: [T]
    let totalElements: Int
    let last: Bool

    enum CodingKeys: String, CodingKey { case content, totalElements, last }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        totalElements = try container.decodeIfPresent(Int.self, forKey: .totalElements) ?? 0
        // Only an explicit `false` continues pagination; a missing flag stops
        // it, which is the safe direction.
        last = try container.decodeIfPresent(Bool.self, forKey: .last) ?? true
        content = try container.decodeLossyArray(T.self, forKey: .content)
    }
}

/// `/api/v1/series/...`
struct KomgaSeries: Decodable {
    let id: String
    let name: String
    let booksCount: Int?
    let metadata: Metadata?
    /// Aggregated from the books: Komga keeps authors and dates per book.
    let booksMetadata: BooksMetadata?

    struct Metadata: Decodable {
        let status: String?              // ONGOING / ENDED / ABANDONED / HIATUS
        let summary: String?
        let publisher: String?
        let ageRating: Int?
        let genres: [String]?
        let tags: [String]?
        let title: String?
        /// LEFT_TO_RIGHT / RIGHT_TO_LEFT / VERTICAL / WEBTOON
        let readingDirection: String?
        let alternateTitles: [AlternateTitle]?
        /// manga / manhwa / manhua / comic. Not in Komga itself: the
        /// self-hosted replacement server adds it, real Komga omits it.
        let type: String?
    }

    struct BooksMetadata: Decodable {
        let authors: [Author]?
        let releaseDate: String?
    }

    struct AlternateTitle: Decodable {
        let title: String
    }

    struct Author: Decodable {
        let name: String
        let role: String?
    }
}

/// `/api/v1/series/{id}/books`
struct KomgaBook: Decodable {
    let id: String
    let name: String
    let number: Float
    let media: Media?
    let metadata: Metadata?
    let created: String?

    struct Media: Decodable {
        let pagesCount: Int?
    }

    struct Metadata: Decodable {
        let title: String?
        let releaseDate: String?
        /// Chapter number as a float, so `10.5` survives. The top-level
        /// `number` is only the book's position in the series.
        let numberSort: Double?
        let authors: [KomgaSeries.Author]?
    }
}

/// `/api/v1/books/{id}/pages`
struct KomgaPagePayload: Decodable {
    let number: Int
    let width: Int?
    let height: Int?
}
