import Foundation
package import FSRS

extension Learning {
    package typealias Grade = Rating

    package static func isMastered(intervalDays: Int?) -> Bool { (intervalDays ?? 0) >= 21 }

    static func nextReview(_ history: [(Date, Grade)], grade: Grade, at: Date) -> (due: String, days: Int) {
        var grades = history
        recordGrade(grade, at: at, in: &grades)
        return schedule(after: at, grades: grades)
    }

    static func recordGrade(_ grade: Grade, at date: Date, in grades: inout [(Date, Grade)]) {
        if let previous = grades.last, localDay(previous.0) == localDay(date) { grades.removeLast() }
        grades.append((date, grade))
    }

    static func schedule(after date: Date, grades: [(Date, Grade)]) -> (due: String, days: Int) {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: start)!
        let due = max(tomorrow, replay(grades)?.due ?? tomorrow)
        let days = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: due)).day!
        return (localDay(due), days)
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
