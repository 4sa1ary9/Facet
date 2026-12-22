import Foundation

extension Learning {
    package enum Completion: Hashable, Sendable {
        case reading(String)
        case point(String)
    }

    package struct Day: Identifiable, Sendable {
        package let date: Date
        package let count: Int
        package var id: String { localDay(date) }
        package var level: Int {
            switch count {
            case 0: 0
            case 1: 1
            case 2...3: 2
            case 4...5: 3
            default: 4
            }
        }
    }

    package struct Overview: Sendable {
        package let days: [Day]
        package let recentDays: Int
        package let due: [Day]
        package let overdue: Int
    }

    package var recordedDays: [String] {
        Set(history.keys).union(readingHistory.keys).sorted(by: >)
    }

    package func completed(on day: String) -> [Completion] {
        let articles = (readingHistory[day] ?? []).sorted().map(Completion.reading)
        return articles + (history[day] ?? []).sorted().map(Completion.point)
    }

    package func overview(calendar: Calendar = .current) -> Overview {
        let today = calendar.startOfDay(for: date)
        func offset(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: today)! }
        let weekday = (calendar.component(.weekday, from: today) - calendar.firstWeekday + 7) % 7
        // 整页阅读与知识点已在重放时合并。保留路径失效的历史记录。
        let days = (-(25 * 7 + weekday)...0).map { n in
            let date = offset(n)
            let key = localDay(date)
            return Day(date: date, count: (history[key]?.count ?? 0) + (readingHistory[key]?.count ?? 0))
        }
        var counts = [String: Int]()
        var overdue = 0
        for point in points.values {
            guard let due = point.due else { continue }
            if due < day { overdue += 1 }
            counts[max(day, due), default: 0] += 1
        }
        let due = (0..<7).map { n in
            let date = offset(n)
            return Day(date: date, count: counts[localDay(date)] ?? 0)
        }
        return Overview(days: days, recentDays: days.suffix(7).count { $0.count > 0 }, due: due, overdue: overdue)
    }
}
