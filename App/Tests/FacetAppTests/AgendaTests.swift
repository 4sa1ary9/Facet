import Foundation
import Testing
@testable import FacetApp

struct AgendaTests {
    private let days = AgendaRange.days(from: .now)

    private func date(_ day: Int, _ hour: Int) -> Date {
        Calendar.current.date(byAdding: .hour, value: hour, to: days[day].start)!
    }

    @Test func remindersFollowTheSelectedRange() {
        let items = [("逾期", -1), ("今天", 0), ("明天", 1), ("周内", 6)].map { title, day in
            Agenda.Reminder(id: title, title: title, due: Calendar.current.date(byAdding: .day, value: day, to: days[0].start)!, timed: false)
        }
        func titles(_ range: AgendaRange) -> [String] { range.group(items, in: days).flatMap(\.items).map(\.title) }
        #expect(titles(.today) == ["逾期", "今天"])
        #expect(titles(.tomorrow) == ["明天"])
        #expect(titles(.week) == ["逾期", "今天", "明天", "周内"])
        #expect(AgendaRange.week.group(items, in: days).map(\.date) == [nil, days[0].start, days[1].start, days[6].start])
    }

    @Test func eventsAppearOnEveryDayTheyCover() {
        let trip = Agenda.Event(id: "出差", title: "出差", start: date(0, 20), end: date(2, 9), allDay: false)
        let late = Agenda.Event(id: "跨零点", title: "跨零点", start: date(3, 22), end: days[4].start, allDay: false)
        #expect(AgendaRange.today.group([trip, late], in: days).map(\.date) == [days[0].start])
        #expect(AgendaRange.threeDays.group([trip, late], in: days).map(\.date) == days[0..<3].map(\.start))
        #expect(AgendaRange.week.group([trip, late], in: days).map(\.date) == days[0..<4].map(\.start))
        #expect(trip.time(on: days[0].start).hasSuffix(" 起"))
        #expect(trip.time(on: days[1].start) == "全天")
        #expect(trip.time(on: days[2].start).hasPrefix("至 "))
        #expect(late.time(on: days[3].start).contains("–"))
    }
}
