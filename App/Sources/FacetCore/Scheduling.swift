import Foundation
package import FSRS

extension Learning {
    package typealias Grade = Rating

    static func due(after date: Date, grades: [(Date, Grade)]) -> Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))!
        return max(tomorrow, replay(grades)?.due ?? tomorrow)
    }
}

func replay(_ reviews: [(date: Date, rating: Rating)]) -> Card? {
    guard let first = reviews.first else { return nil }
    let scheduler = FSRS()
    return reviews.reduce(FSRS.createCard(now: first.date)) { card, review in
        var next = scheduler.schedule(card: card, now: review.date, rating: review.rating).card
        if review.rating == .hard && next.state == .learning {
            // ts-fsrs 6.0.1 以秒求前两个学习步的均值，Swift 移植版会取整到分钟。
            let steps = scheduler.parameters.learningSteps
            next.due = review.date.addingTimeInterval((steps[0] + steps[1]) / 2)
        }
        return next
    }
}
