@testable import FacetCore
import FSRS
import Foundation
import Testing

@Test func persistedReviewGrades() throws {
    let stored = Data("[1,2,3,4]".utf8)
    let ratings = try JSONDecoder().decode([Learning.Grade].self, from: stored)
    #expect(ratings == [.again, .hard, .good, .easy])
    #expect(try JSONEncoder().encode(Learning.Grade.allCases) == stored)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(Learning.Grade.self, from: Data("0".utf8)) }
}

// ts-fsrs 6.0.1，关闭 fuzz，每次在到期时评分。
@Test func replayReviews() throws {
    let start = Date(timeIntervalSince1970: 1767225600)
    var reviews: [(Date, Rating)] = []
    var date = start
    let history: [(Rating, Double, Double, Double)] = [
        (.again, 60, 0.212, 6.4133),
        (.hard, 390, 0.212, 7.60420977),
        (.good, 990, 0.24668919, 7.59183393),
        (.easy, 87390, 0.48892084, 6.77236542),
        (.good, 346590, 2.49174045, 6.76082142),
        (.again, 347190, 0.61883212, 8.9205324),
        (.good, 433590, 0.67108033, 8.90684024),
        (.hard, 519990, 1.30929743, 9.25953798),
    ]
    for (rating, due, stability, difficulty) in history {
        reviews.append((date, rating))
        let card = try #require(replay(reviews))
        date = start.addingTimeInterval(due)
        #expect(card.due.timeIntervalSince(start) == due)
        #expect(card.stability == stability)
        #expect(card.difficulty == difficulty)
    }
}
