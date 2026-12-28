import Foundation

struct ScheduleItem: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name = ""
    /// فاضي = يرجّع الموقع الحقيقي
    var coordinate: Coordinate?
    var hour = 8
    var minute = 0
    /// أرقام Calendar: الأحد 1 ... السبت 7. فاضي = كل يوم
    var weekdays: Set<Int> = []
    var enabled = true

    /// آخر مرة استحق فيها هذا الموعد ضمن (from, to].
    func lastOccurrence(after from: Date, through to: Date, calendar: Calendar) -> Date? {
        guard enabled, from < to else { return nil }
        var day = calendar.startOfDay(for: to)
        while day >= calendar.startOfDay(for: from) {
            if weekdays.isEmpty || weekdays.contains(calendar.component(.weekday, from: day)),
               let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
               date > from, date <= to {
                return date
            }
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { return nil }
            day = previous
        }
        return nil
    }

    func nextOccurrence(after date: Date, calendar: Calendar) -> Date? {
        guard enabled else { return nil }
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: date)),
                  weekdays.isEmpty || weekdays.contains(calendar.component(.weekday, from: day)),
                  let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                  candidate > date else { continue }
            return candidate
        }
        return nil
    }

    var timeText: String { String(format: "%02d:%02d", hour, minute) }

    static let dayNames = ["الأحد", "الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت"]

    var daysText: String {
        if weekdays.isEmpty || weekdays.count == 7 { return "كل يوم" }
        return weekdays.sorted().map { Self.dayNames[$0 - 1] }.joined(separator: "، ")
    }
}

extension Array where Element == ScheduleItem {
    /// أحدث موعد مستحق؛ لو تراكمت مواعيد ننفذ الأخير فقط.
    func due(after from: Date, through to: Date, calendar: Calendar = .current) -> ScheduleItem? {
        compactMap { item in
            item.lastOccurrence(after: from, through: to, calendar: calendar).map { (item, $0) }
        }
        .max { $0.1 < $1.1 }?.0
    }
}
